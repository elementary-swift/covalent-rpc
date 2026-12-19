public import Serialization
import Synchronization

/// A sequence of values a distributed method sends one by one, e.g. progress or live updates.
///
/// Return it from a distributed method, and build it on the server from any `AsyncSequence` or
/// with a closure that writes the values:
///
/// ```swift
/// distributed func countdown(from start: Int) -> RPCStream<Int> {
///     RPCStream { write in
///         for value in (0...start).reversed() {
///             try await write(value)
///             try await Task.sleep(for: .seconds(1))
///         }
///     }
/// }
/// ```
///
/// Calling the method makes the call, and throws if it fails before the stream starts. The stream
/// then reads its values. Cancelling the iterating task, or dropping the stream, cancels the call
/// on the server.
///
/// ```swift
/// for try await value in try await counter.countdown(from: 3) { print(value) }
/// ```
///
/// A stream, and each of its copies, can be iterated once. It fails with what the method throws
/// while producing, ``RPCError/Code/cancelled`` when the iterating task is cancelled,
/// ``RPCError/Code/unavailable`` when the connection breaks, and
/// ``RPCError/Code/failedPrecondition`` when it is iterated again.
public struct RPCStream<Element: CommonSerializable & CommonDeserializable>: AsyncSequence, Sendable {
    public typealias Failure = RPCError

    /// Starts the sequence, and returns what reads its next value. Taken by the first iteration.
    private let start: Once<() -> () async throws -> Element?>

    /// A stream of the values of `elements`.
    public init<Elements: AsyncSequence & Sendable>(
        _ elements: Elements
    ) where Elements.Element == Element, Element: SendableMetatype {
        start = Once {
            var iterator = elements.makeAsyncIterator()
            return { try await iterator.next(isolation: #isolation) }
        }
    }

    /// A stream whose values `produce` writes. It runs in a task of its own once the stream is
    /// read, and each `write` waits until its value is taken, so a slow reader slows it down.
    ///
    /// `write` throws `CancellationError` once the stream is no longer read, e.g. when the client
    /// leaves.
    public init(
        _ produce: @escaping @Sendable (_ write: (Element) async throws -> Void) async throws -> Void
    ) where Element: Sendable {
        start = Once {
            let channel = Channel<Element>()
            let producer = ScopedTask {
                do {
                    try await produce(channel.send)
                    channel.finish()
                } catch {
                    channel.finish(throwing: error)
                }
            }
            return {
                // Held while the stream is read: dropping it cancels the producer.
                _ = producer
                return try await channel.next()
            }
        }
    }

    public func makeAsyncIterator() -> AsyncIterator {
        guard let start = start.take() else { return AsyncIterator(read: { throw RPCError.iteratedTwice }) }
        return AsyncIterator(read: start())
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        public typealias Failure = RPCError

        /// Reads the next value, and throws what the sequence throws, as the server needs it.
        let read: () async throws -> Element?

        public mutating func next() async throws(RPCError) -> Element? {
            try await next(isolation: nil)
        }

        public mutating func next(isolation actor: isolated (any Actor)?) async throws(RPCError) -> Element? {
            do {
                return try await read()
            } catch {
                throw RPCError(streamFailure: error)
            }
        }
    }
}

/// Only so a distributed method can return it: its values travel apart from the result. Anywhere
/// else, e.g. as an argument or inside an `Optional`, it neither encodes nor decodes.
extension RPCStream: CommonSerializable, CommonDeserializable {
    public func serialize(to serializer: consuming some CommonSerializer & ~Copyable & ~Escapable) throws(SerializationError) {
        throw .unsupportedType("RPCStream")
    }

    public static func deserialize(
        from deserializer: consuming some CommonDeserializer & ~Copyable & ~Escapable
    ) throws(DeserializationError) -> Self {
        throw .unsupportedType("RPCStream")
    }
}

extension RPCError {
    /// The error a stream fails with: its own, or one that says why it stopped.
    init(streamFailure error: any Error) {
        switch error {
        #if hasFeature(Embedded)
        // Embedded Swift can't cast to a protocol, and only calls streams, which fail with this.
        case let error as RPCError: self = error
        #else
        case let error as any RPCErrorConvertible: self = error.rpcError
        #endif
        case is CancellationError: self = .cancelled
        default:
            #if hasFeature(Embedded)
            self.init(.unavailable, "The stream was interrupted.")
            #else
            self.init(.unavailable, "The stream was interrupted: \(error)")
            #endif
        }
    }

    static let iteratedTwice = Self(.failedPrecondition, "A stream can be iterated only once.")
}

/// A value that the copies of a `Sendable` type share, until one of them takes it.
final class Once<Value: ~Copyable>: Sendable {
    private let value: Mutex<Value?>

    init(_ value: consuming sending Value) {
        self.value = Mutex(value)
    }

    /// The value the first time, `nil` after.
    func take() -> sending Value? {
        // `withLock` has to leave the value in a region of its own. Region checking sees that
        // when the value is moved out whole, but not through `Optional.take()`.
        value.withLock { value -> sending Value? in
            let taken = consume value
            value = nil
            return taken
        }
    }
}

/// A task that is cancelled once nothing holds it anymore.
final class ScopedTask {
    private let task: Task<Void, Never>

    init(_ operation: sending @escaping @isolated(any) () async -> Void) {
        task = Task(operation: operation)
    }

    deinit {
        task.cancel()
    }
}

/// Hands values from one task to another: `send` returns once its value is read, and throws
/// `CancellationError` once the reader is cancelled, or its task is, so a producer stops.
final class Channel<Element: Sendable>: Sendable {
    private struct State {
        var element: Element?
        /// The sender, waiting until `element` is read.
        var sender: CheckedContinuation<Void, any Error>?
        /// The reader, waiting for an element or the end.
        var reader: CheckedContinuation<Void, Never>?
        /// Set once finished; `nil` inside means without an error.
        var end: (any Error)??
        var isClosed = false

        var isReady: Bool {
            element != nil || end != nil || isClosed
        }
    }

    private let state = Mutex(State())

    // A continuation is resumed only once the lock is released: resuming one waits for its task's
    // own lock, which cancelling that task holds while it runs `close()`.

    /// Waits until `element` is read. Throws `CancellationError` once the channel is closed.
    func send(_ element: Element) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (sender: CheckedContinuation<Void, any Error>) in
                let (isClosed, reader) = state.withLock { state -> (Bool, CheckedContinuation<Void, Never>?) in
                    guard !state.isClosed else { return (true, nil) }
                    state.element = .some(element)
                    state.sender = sender
                    return (false, state.reader.take())
                }
                if isClosed {
                    sender.resume(throwing: CancellationError())
                } else {
                    reader?.resume()
                }
            }
        } onCancel: {
            close()
        }
    }

    /// Ends the elements, after the one waiting to be read.
    func finish(throwing error: (any Error)? = nil) {
        let reader = state.withLock { state in
            state.end = .some(error)
            return state.reader.take()
        }
        reader?.resume()
    }

    /// The next element, or `nil` once finished. Rethrows what it finished with, and throws
    /// `CancellationError` once closed.
    func next() async throws -> Element? {
        while true {
            let (next, sender) = state.withLock {
                state -> (Result<Element?, any Error>?, CheckedContinuation<Void, any Error>?) in
                if let element = state.element.take() {
                    return (.success(.some(element)), state.sender.take())
                }
                if let end = state.end {
                    return (end.map { .failure($0) } ?? .success(nil), nil)
                }
                return (state.isClosed ? .failure(CancellationError()) : nil, nil)
            }
            sender?.resume()
            if let next { return try next.get() }
            await withTaskCancellationHandler {
                await withCheckedContinuation { (reader: CheckedContinuation<Void, Never>) in
                    let isReady = state.withLock { state in
                        if !state.isReady { state.reader = reader }
                        return state.isReady
                    }
                    if isReady { reader.resume() }
                }
            } onCancel: {
                close()
            }
        }
    }

    /// Stops the channel: a waiting or later `send` throws `CancellationError`.
    private func close() {
        let (sender, reader) = state.withLock { state in
            state.isClosed = true
            state.element = nil
            return (state.sender.take(), state.reader.take())
        }
        sender?.resume(throwing: CancellationError())
        reader?.resume()
    }
}
