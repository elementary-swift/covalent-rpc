import Serialization
import SerializationJSON

/// How an ``RPCStream`` travels over HTTP, as [JSON Lines](https://jsonlines.org): one JSON value
/// per line, each ended by `\n`.
///
/// - `[<value>]`: the next value, in an array of one, so any value can be told from the lines below
/// - `[]`: a heartbeat that keeps idle connections open
/// - `null`: the stream ended
/// - `{"code":…,"message":…}`: the stream failed, with the same JSON as a failed call's body
///
/// A stream ends with exactly one `null` or failure line; a body that stops before one means the
/// connection broke. Any other line fails the stream.
///
/// The server writes each ``JSONLine``, and the client reads them with ``JSONLinesValues``.
enum JSONLines {
    /// The type JSON Lines suggests; not yet registered.
    static let contentType = "application/jsonl"
}

/// A line of a stream's JSON Lines, as the server writes it.
enum JSONLine<Element: CommonSerializable & CommonDeserializable> {
    case value(Element)
    case heartbeat
    case end
    case failure(RPCError)
}

/// A stream's values, read from its JSON Lines as the body arrives. Skips heartbeats, throws what a
/// failure line says, and ``RPCError/interruptedStream`` for a body that stops before the stream
/// ends.
struct JSONLinesValues<Element: CommonSerializable & CommonDeserializable>: AsyncSequence, Sendable {
    /// Taken by the one iteration ``RPCStream`` allows.
    private let body: Once<any RPCBodyReader & ~Copyable>

    init(_ body: consuming sending any RPCBodyReader & ~Copyable) {
        self.body = Once(body)
    }

    func makeAsyncIterator() -> AsyncIterator {
        guard let body = body.take() else { preconditionFailure("RPCStream iterates its values once.") }
        return AsyncIterator(reader: JSONLinesReader(body))
    }

    struct AsyncIterator: AsyncIteratorProtocol {
        fileprivate let reader: JSONLinesReader

        mutating func next(isolation actor: isolated (any Actor)?) async throws -> Element? {
            try await reader.next(Element.self)
        }
    }
}

/// Holds the body, which can't be copied, for the iterator, which has to be. Only the iterating
/// task uses it.
private final class JSONLinesReader {
    /// Dropped once the stream ends or fails, which ends the request.
    private var body: (any RPCBodyReader & ~Copyable)?
    private var lines = LineSplitter()
    private var bodyEnded = false

    init(_ body: consuming any RPCBodyReader & ~Copyable) {
        self.body = consume body
    }

    func next<Element: CommonSerializable & CommonDeserializable>(_: Element.Type) async throws -> Element? {
        guard var body = body.take() else { return nil }
        var element: Element?
        while true {
            var frame = try lines.next { try Frame($0) { element = try Self.decode(Element.self, from: $0) } }
            if case nil = frame {
                guard !bodyEnded else { throw RPCError.interruptedStream }
                bodyEnded = try await !body.next { chunk in
                    frame = try lines.next(in: chunk) { try Frame($0) { element = try Self.decode(Element.self, from: $0) } }
                }
            }
            switch frame {
            case .value?:
                self.body = consume body
                return element
            case .heartbeat?, nil:
                continue
            case .end?:
                try? await drain(&body)
                return nil
            case .failure(let error)?:
                try? await drain(&body)
                throw error
            }
        }
    }

    /// Reads what follows the last line, so the request completes rather than being aborted. A
    /// connection that breaks meanwhile changes nothing: the stream is complete.
    private func drain(_ body: inout any RPCBodyReader & ~Copyable) async throws {
        while !bodyEnded {
            bodyEnded = try await !body.next { _ in }
        }
    }

    /// Decodes a value, which comes as `[<value>]`.
    private static func decode<Element: CommonSerializable & CommonDeserializable>(
        _: Element.Type,
        from json: Span<UInt8>
    ) throws(RPCError) -> Element {
        do {
            return try JSONDeserializer().deserialize(InlineArray<1, Element>.self, from: json.bytes)[0]
        } catch {
            throw .malformedResponse
        }
    }
}

/// What a line says, as the client reads it.
private enum Frame {
    /// The line is the value, as `[<value>]`; decoding it checks it.
    case value
    case heartbeat
    case end
    case failure(RPCError)

    /// Tells `line` apart by its first byte, and lends it to `value` if it is a value's line.
    init(_ line: Span<UInt8>, lending value: (Span<UInt8>) throws -> Void) throws {
        var json = JSONScanner(line)
        switch json.peek() {
        case .openBracket?:
            _ = json.skip(.openBracket)
            if json.skip(.closeBracket), json.isAtEnd() {
                self = .heartbeat
            } else {
                try value(line)
                self = .value
            }
        case .openBrace?:
            guard let error = RPCError(json: line) else { throw RPCError.malformedResponse }
            self = .failure(error)
        default:
            guard json.skipNull(), json.isAtEnd() else { throw RPCError.malformedResponse }
            self = .end
        }
    }
}

/// Splits a body's chunks into lines, and lends each in place: straight from the chunk while
/// nothing is kept over, and otherwise from the bytes kept over from earlier chunks.
private struct LineSplitter: ~Copyable {
    /// Lines not yet lent, and the start of a line a chunk cut off.
    private var kept = UniqueArray<UInt8>()
    /// Where the next kept line starts.
    private var start = 0
    /// Where to look on for the next line break, so no byte is scanned twice.
    private var scanned = 0

    /// Lends the next whole kept line, without its `\n`, to `body`. Returns `nil` while none is
    /// kept.
    mutating func next<Return>(_ body: (Span<UInt8>) throws -> Return) rethrows -> Return? {
        let buffer = kept.span
        var newline = scanned
        while newline < buffer.count, buffer[newline] != .newline { newline += 1 }
        guard newline < buffer.count else {
            scanned = newline
            return nil
        }
        let line = start..<newline
        start = newline + 1
        scanned = start
        return try body(buffer.extracting(line))
    }

    /// Takes in the next chunk. While nothing is kept over, lends the chunk's first whole line to
    /// `body` from the chunk itself and keeps the rest. Otherwise keeps the whole chunk and
    /// returns `nil`, for ``next(_:)`` to lend its lines.
    mutating func next<Return>(in chunk: Span<UInt8>, _ body: (Span<UInt8>) throws -> Return) rethrows -> Return? {
        guard start == kept.count else {
            removeLent()
            kept.append(copying: chunk)
            return nil
        }
        kept.removeAll()
        start = 0
        var newline = 0
        while newline < chunk.count, chunk[newline] != .newline { newline += 1 }
        guard newline < chunk.count else {
            kept.append(copying: chunk)
            scanned = kept.count
            return nil
        }
        kept.append(copying: chunk.extracting(droppingFirst: newline + 1))
        scanned = 0
        return try body(chunk.extracting(first: newline))
    }

    /// Drops the lines already lent, so a chunk is kept after the line it continues.
    private mutating func removeLent() {
        guard start > 0 else { return }
        kept.removeSubrange(0..<start)
        scanned -= start
        start = 0
    }
}

extension RPCError {
    static let interruptedStream = Self(.unavailable, "The stream ended before the server finished it.")
}

extension UInt8 {
    fileprivate static let newline = UInt8(ascii: "\n")
}
