import Serialization
import SerializationJSON

/// A stream a method returned, as the server sees it: with its element type erased.
///
/// The result handler only learns a method's return type at run time, so it tells a stream apart
/// by casting to this. `callerError` says what the caller sees of an error the stream fails with.
protocol RPCEncodedStream: Sendable {
    /// Writes the stream's JSON Lines as its values come, and a heartbeat line each time
    /// `waitForHeartbeat` returns while none do. Stops when `chunk` throws, e.g. once the client
    /// is gone, and rethrows what it throws.
    ///
    /// The host's timer, e.g. `Task.sleep`, waits for a heartbeat: Embedded Swift has none of its
    /// own.
    func write(
        waitForHeartbeat: (@Sendable () async throws -> Void)?,
        callerError: @escaping @Sendable (any Error) -> RPCError,
        to chunk: (Span<UInt8>) async throws -> Void
    ) async throws
}

extension RPCStream: RPCEncodedStream {
    func write(
        waitForHeartbeat: (@Sendable () async throws -> Void)?,
        callerError: @escaping @Sendable (any Error) -> RPCError,
        to chunk: (Span<UInt8>) async throws -> Void
    ) async throws {
        var values = makeAsyncIterator()
        guard let waitForHeartbeat else {
            while try await JSONLine.next(of: &values, callerError: callerError).write(to: chunk, callerError: callerError) {}
            return
        }
        // A child task reads each line, so a heartbeat can go out while it waits. A child task
        // that is done says which it was: `true` for a line, `false` for a heartbeat.
        var line: JSONLine<Element>?
        let readLine = ReadLine { line = await JSONLine.next(of: &values, callerError: callerError) }
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask { await readLine.run() }
            group.addTask { try await beat(after: waitForHeartbeat) }
            while let isLine = try await group.next() {
                if isLine {
                    guard try await line.take()!.write(to: chunk, callerError: callerError) else { break }
                    group.addTask { await readLine.run() }
                } else {
                    _ = try await JSONLine<Element>.heartbeat.write(to: chunk, callerError: callerError)
                    group.addTask { try await beat(after: waitForHeartbeat) }
                }
            }
            group.cancelAll()
        }
    }
}

/// Reads a stream's next line in a child task. Only one task runs it at a time, and the parent
/// looks at the line only once that task is done.
private struct ReadLine: @unchecked Sendable {
    let read: () async -> Void

    /// Reads the line, and returns `true`.
    func run() async -> Bool {
        await read()
        return true
    }
}

/// Waits for the next heartbeat, and returns `false`.
private func beat(after wait: @Sendable () async throws -> Void) async throws -> Bool {
    try await wait()
    return false
}

extension JSONLine {
    /// The line for a stream's next value, its end, or what it failed with as its caller sees it.
    static func next(
        of values: inout RPCStream<Element>.AsyncIterator,
        callerError: (any Error) -> RPCError
    ) async -> Self {
        do {
            guard let value = try await values.read() else {
                // Many sequences end, rather than throw, once the task is cancelled.
                try Task.checkCancellation()
                return .end
            }
            return .value(value)
        } catch {
            return .failure(callerError(error))
        }
    }

    /// Lends the line, `\n` included, to `chunk`. A value that doesn't encode goes as a failure
    /// instead. Returns whether the stream goes on after it.
    func write(
        to chunk: (Span<UInt8>) async throws -> Void,
        callerError: (any Error) -> RPCError
    ) async throws -> Bool {
        switch self {
        case .value(let value):
            let one: InlineArray<1, Element> = [value]
            let encoded: GrowableSerializationBytes
            do {
                encoded = try JSONSerializer().serialize(one)
            } catch {
                return try await Self.failure(callerError(error)).write(to: chunk, callerError: callerError)
            }
            var json = encoded
            json.append(.newline)
            try await chunk(json.span)
            return true
        case .heartbeat:
            try await chunk("[]\n".utf8Span.span)
            return true
        case .end:
            try await chunk("null\n".utf8Span.span)
            return false
        case .failure(let error):
            var json = error.json
            json.append(.newline)
            try await chunk(json.span)
            return false
        }
    }
}

extension UInt8 {
    fileprivate static let newline = UInt8(ascii: "\n")
}
