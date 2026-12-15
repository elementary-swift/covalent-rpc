import HTTPTypes
import NewCodable
import Synchronization
import Testing

@testable import CovalentRPC

/// Lends its chunks one by one.
struct ChunkReader: RPCBodyReader {
    private var chunks: [[UInt8]]

    init(_ chunks: [[UInt8]]) {
        self.chunks = chunks
    }

    mutating func next(_ chunk: (Span<UInt8>) throws -> Void) async throws -> Bool {
        guard !chunks.isEmpty else { return false }
        let bytes = chunks.removeFirst()
        try chunk(bytes.span)
        return true
    }
}

/// Answers every request with the same response, lent in chunks of `chunkSize` bytes.
final class StaticHTTPExecutor: RPCHTTPExecutor {
    let status: HTTPResponse.Status
    let body: [UInt8]
    let chunkSize: Int?
    let requests = Mutex<[HTTPRequest]>([])

    init(status: HTTPResponse.Status, body: String, chunkSize: Int? = nil) {
        self.status = status
        self.body = Array(body.utf8)
        self.chunkSize = chunkSize
    }

    func perform(_ request: HTTPRequest, body _: Span<UInt8>) async throws -> sending RPCHTTPResponse<ChunkReader> {
        requests.withLock { $0.append(request) }
        let size = max(1, chunkSize ?? body.count)
        let chunks = stride(from: 0, to: body.count, by: size).map { Array(body[$0..<min(body.count, $0 + size)]) }
        return RPCHTTPResponse(head: HTTPResponse(status: status), body: ChunkReader(chunks))
    }
}

/// A whole response, written as a host would.
struct Recorded {
    var head: HTTPResponse
    var body: [UInt8] = []

    var text: String { String(decoding: body, as: UTF8.self) }

    /// Answers the client with this response.
    func replayed(chunkSize: Int? = nil) -> StaticHTTPExecutor {
        StaticHTTPExecutor(status: head.status, body: text, chunkSize: chunkSize)
    }

    init(_ server: CovalentServer, answering request: HTTPRequest, body: Span<UInt8>) async throws {
        let response = await server.respond(to: request, body: body)
        head = response.head
        var written: [UInt8] = []
        try await response.streamBody { written += Array(copying: $0) }
        self.body = written
    }
}

private func streamServer(heartbeat: Duration? = .seconds(15)) -> CovalentServer {
    var server = CovalentServer(basePath: "/rpc", heartbeat: heartbeat)
    server.serve(perCall: { StreamActor(actorSystem: $0) })
    return server
}

private func httpStreams(_ executor: some RPCHTTPExecutor) -> $Streams {
    CovalentClient(transport: RPCHTTPTransport(executor: executor, options: .init(basePath: "/rpc"))).resolve($Streams.self)
}

/// A request the client sent, kept to send it again.
private struct Sent {
    var request: HTTPRequest
    var body: [UInt8]
}

/// Records the request the client sends for `call`, without answering it.
private final class RequestRecorder: RPCHTTPExecutor {
    let sent = Mutex<Sent?>(nil)

    func perform(_ request: HTTPRequest, body: Span<UInt8>) async throws -> sending RPCHTTPResponse<ChunkReader> {
        let body = Array(copying: body)
        sent.withLock { $0 = Sent(request: request, body: body) }
        throw CancellationError()
    }
}

private func sent(_ call: (any Streams) async throws -> Void) async throws -> Sent {
    let recorder = RequestRecorder()
    try? await call(httpStreams(recorder))
    return try #require(recorder.sent.withLock { $0 })
}

private func respond(to sent: Sent, server: CovalentServer = streamServer()) async throws -> Recorded {
    try await Recorded(server, answering: sent.request, body: sent.body.span)
}

// MARK: - Streams over HTTP

@Test(arguments: [nil, 1, 3, 64])
func streamDecodesWhereverItsChunksSplit(chunkSize: Int?) async throws {
    let count = try await sent { _ = try await $0.count(to: 5) }
    #expect(count.request.headerFields[.accept] == "application/jsonl")
    let recorded = try await respond(to: count)
    #expect(recorded.text == "[1]\n[2]\n[3]\n[4]\n[5]\nnull\n")
    #expect(try await values(of: httpStreams(recorded.replayed(chunkSize: chunkSize)).count(to: 5)) == [1, 2, 3, 4, 5])
}

@Test func errorBeforeTheStreamKeepsItsStatus() async throws {
    let refuse = try await sent { _ = try await $0.refuse() }
    let recorded = try await respond(to: refuse)
    #expect(recorded.head.status == .forbidden)
    #expect(recorded.text == #"{"code":"permission_denied","message":"Not yours."}"#)
}

@Test func errorMidStreamIsTheLastLine() async throws {
    let fail = try await sent { _ = try await $0.fail(after: 2) }
    let recorded = try await respond(to: fail)
    #expect(recorded.head.status == .ok)
    #expect(recorded.head.headerFields[.contentType] == "application/jsonl")
    #expect(recorded.text == "[0]\n[1]\n{\"code\":\"failed_precondition\",\"message\":\"Refused.\"}\n")

    var values: [Int] = []
    await #expect(throws: RPCError(.failedPrecondition, "Refused.")) {
        for try await value in try await httpStreams(recorded.replayed()).fail(after: 2) {
            values.append(value)
        }
    }
    #expect(values == [0, 1])
}

@Test func nilValuesAreValuesNotTheEnd() async throws {
    let gaps = try await sent { _ = try await $0.gaps() }
    let recorded = try await respond(to: gaps)
    #expect(recorded.text == "[1]\n[null]\n[3]\nnull\n")
    #expect(try await values(of: httpStreams(recorded.replayed()).gaps()) == [1, nil, 3])
}

@Test func heartbeatsGoOutWhileTheStreamWaits() async throws {
    let slow = try await sent { _ = try await $0.slow() }
    let recorded = try await respond(to: slow, server: streamServer(heartbeat: .milliseconds(10)))
    // A heartbeat may also fall between the last value and the end.
    let lines = recorded.text.split(separator: "\n")
    #expect(lines.contains("[]"))
    #expect(lines.filter { $0 != "[]" } == ["[1]", "[2]", "null"])
    #expect(try await values(of: httpStreams(recorded.replayed(chunkSize: 2)).slow()) == [1, 2])
}

@Test func streamWithoutAnEndLineIsInterrupted() async throws {
    let cut = StaticHTTPExecutor(status: .ok, body: "[1]\n[2")
    var values: [Int] = []
    await #expect(throws: RPCError.interruptedStream) {
        for try await value in try await httpStreams(cut).count(to: 3) { values.append(value) }
    }
    #expect(values == [1])
}

@Test func framesMayHaveWhitespaceAround() async throws {
    let spaced = StaticHTTPExecutor(status: .ok, body: "[1]\r\n [ ] \r\n [ 2 ] \n\tnull\r\n")
    #expect(try await values(of: httpStreams(spaced).count(to: 2)) == [1, 2])
}

@Test(arguments: ["[1,2]", #"{"later":1}"#, #""text""#, "true", "", "nul", "[1"])
func lineThatIsNoFrameFailsTheStream(line: String) async throws {
    let unknown = StaticHTTPExecutor(status: .ok, body: "[1]\n\(line)\n[2]\nnull\n")
    var values: [Int] = []
    await #expect(throws: RPCError.malformedResponse) {
        for try await value in try await httpStreams(unknown).count(to: 2) { values.append(value) }
    }
    #expect(values == [1])
}

@Test func linesAfterTheEndAreIgnored() async throws {
    let after = StaticHTTPExecutor(status: .ok, body: "[1]\nnull\n[2]\n")
    #expect(try await values(of: httpStreams(after).count(to: 2)) == [1])
}

@Test func failedResponseHeadThrowsItsError() async throws {
    let denied = StaticHTTPExecutor(status: .unauthorized, body: #"{"code":"unauthenticated","message":"Sign in."}"#)
    await #expect(throws: RPCError(.unauthenticated, "Sign in.")) { _ = try await values(of: httpStreams(denied).count(to: 1)) }

    let proxy = StaticHTTPExecutor(status: .badGateway, body: "Upstream down.")
    await #expect(throws: RPCError(.unavailable, "Upstream down.")) { _ = try await values(of: httpStreams(proxy).count(to: 1)) }
}

@Test func undecodableValueIsMalformed() async throws {
    let wrong = StaticHTTPExecutor(status: .ok, body: "[\"one\"]\nnull\n")
    await #expect(throws: RPCError.malformedResponse) { _ = try await values(of: httpStreams(wrong).count(to: 1)) }
}

/// Answers as a host that sends a response in one piece.
private func collected(_ sent: Sent) async throws -> (HTTPResponse, String) {
    let response = await streamServer().respond(to: sent.request, body: sent.body.span)
    return (response.head, String(decoding: Array(copying: try response.collectedBody), as: UTF8.self))
}

@Test func collectedBodyIsTheWholeBody() async throws {
    let value = try await collected(sent { _ = try await $0.maybe(false) })
    #expect(value.0.status == .ok)
    #expect(value.1 == "null")

    let void = try await collected(sent { try await $0.click() })
    #expect(void.0.status == .noContent)
    #expect(void.1.isEmpty)

    let failure = try await collected(sent { _ = try await $0.refuse() })
    #expect(failure.0.status == .forbidden)
    #expect(RPCError(json: Array(failure.1.utf8).span) == RPCError(.permissionDenied, "Not yours."))
}

@Test func collectingAStreamStopsADebugBuild() async throws {
    let exit = try await #require(processExitsWith: .failure, observing: [\.standardErrorContent]) {
        _ = try? await collected(sent { _ = try await $0.count(to: 1) })
    }
    #expect(String(decoding: exit.standardErrorContent, as: UTF8.self).contains(RPCError.uncollectableStream.message))
}

@Test func collectingStopsPastItsLimit() async throws {
    var body = ChunkReader([Array(repeating: 1, count: 3), Array(repeating: 2, count: 3)])
    await #expect(throws: RPCError.bodyTooLarge(maxBytes: 5)) { _ = try await body.collect(maxBytes: 5) }
    var exact = ChunkReader([Array(repeating: 1, count: 3), Array(repeating: 2, count: 2)])
    #expect(try await exact.collect(maxBytes: 5).count == 5)
}
