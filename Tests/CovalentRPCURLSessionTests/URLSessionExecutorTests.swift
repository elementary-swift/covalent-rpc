import CovalentRPC
import CovalentRPCURLSession
import Distributed
import Foundation
import HTTPTypes
import Synchronization
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Resolvable
protocol Counter: RPCService {
    distributed func add(_ a: Int, _ b: Int) async throws -> Int
    distributed func reset() async throws
    distributed func refuse() async throws -> Int
    distributed func count(to last: Int) async throws -> RPCStream<Int>
    distributed func endless() async throws -> RPCStream<Int>
    distributed func hang() async throws -> Int
}

extension Counter {
    static var serviceName: String { "counter" }
}

distributed actor CounterActor: Counter {
    /// Told when `endless` stops producing.
    private let stopped: AsyncStream<Void>.Continuation?

    init(actorSystem: CovalentActorSystem, stopped: AsyncStream<Void>.Continuation? = nil) {
        self.actorSystem = actorSystem
        self.stopped = stopped
    }

    distributed func add(_ a: Int, _ b: Int) -> Int { a + b }

    distributed func reset() {}

    distributed func refuse() throws -> Int {
        throw RPCError(.permissionDenied, "Not yours.")
    }

    distributed func count(to last: Int) -> RPCStream<Int> {
        RPCStream { write in
            for value in 1...last { try await write(value) }
        }
    }

    distributed func endless() -> RPCStream<Int> {
        let stopped = stopped
        return RPCStream { write in
            defer { stopped?.yield() }
            var value = 0
            while true {
                try await write(value)
                value += 1
            }
        }
    }

    distributed func hang() async throws -> Int {
        try await Task.sleep(for: .seconds(60))
        return 0
    }
}

/// Answers requests to its hosts with their servers, in place of the network.
final class LoopbackProtocol: URLProtocol {
    /// `URLSession` lets a protocol call its client from any thread.
    private struct Loader: @unchecked Sendable {
        let `protocol`: LoopbackProtocol
    }

    private static let servers = Mutex<[String: CovalentServer]>([:])
    private static let received = Mutex<[String: [URLRequest]]>([:])

    /// A host for `server` that no other test uses.
    static func host(for server: CovalentServer) -> String {
        let host = "\(UUID().uuidString.lowercased()).test"
        servers.withLock { $0[host] = server }
        return host
    }

    static func requests(to host: String) -> [URLRequest] {
        received.withLock { $0[host] ?? [] }
    }

    private let response = Mutex<Task<Void, Never>?>(nil)

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return servers.withLock { $0[host] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        let host = request.url!.host!
        let server = Self.servers.withLock { $0[host]! }
        Self.received.withLock { $0[host, default: []].append(request) }

        var head = HTTPRequest(method: .post, scheme: nil, authority: nil, path: request.url!.path)
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            head.headerFields.append(HTTPField(name: HTTPField.Name(name)!, value: value))
        }
        let body = Self.body(of: request)
        let url = request.url!
        let loader = Loader(protocol: self)
        let task = Task {
            let this = loader.protocol
            let response = await server.respond(to: head, body: body.span)
            var fields: [String: String] = [:]
            for field in response.head.headerFields { fields[field.name.rawName] = field.value }
            let urlResponse = HTTPURLResponse(
                url: url,
                statusCode: response.head.status.code,
                httpVersion: "HTTP/1.1",
                headerFields: fields
            )!
            this.report { $0.urlProtocol(this, didReceive: urlResponse, cacheStoragePolicy: .notAllowed) }
            do {
                try await response.streamBody { chunk in
                    try Task.checkCancellation()
                    this.report { $0.urlProtocol(this, didLoad: chunk.withUnsafeBufferPointer { Data(buffer: $0) }) }
                }
                this.report { $0.urlProtocolDidFinishLoading(this) }
            } catch {
                this.report { $0.urlProtocol(this, didFailWithError: error) }
            }
        }
        response.withLock { $0 = task }
    }

    override func stopLoading() {
        response.withLock { $0?.cancel() }
    }

    /// Skipped once `stopLoading` cancelled the response: FoundationNetworking traps when a stopped
    /// protocol calls its client.
    private func report(_ call: (any URLProtocolClient) -> Void) {
        guard !Task.isCancelled, let client else { return }
        call(client)
    }

    /// `URLSession` hands a protocol the body as a stream.
    private static func body(of request: URLRequest) -> [UInt8] {
        if let body = request.httpBody { return Array(body) }
        guard let stream = request.httpBodyStream else { return [] }
        stream.open()
        defer { stream.close() }
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            bytes += buffer[..<count]
        }
        return bytes
    }
}

private func loopback(stopped: AsyncStream<Void>.Continuation? = nil) -> (host: String, executor: URLSessionExecutor) {
    var server = CovalentServer(basePath: "/rpc", heartbeat: nil)
    server.serve(perCall: { CounterActor(actorSystem: $0, stopped: stopped) })
    let host = LoopbackProtocol.host(for: server)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LoopbackProtocol.self]
    return (host, URLSessionExecutor(baseURL: URL(string: "https://\(host)/")!, configuration: configuration))
}

private func counter(_ executor: URLSessionExecutor) -> $Counter {
    CovalentClient(transport: RPCHTTPTransport(executor: executor, options: .init(basePath: "/rpc"))).resolve($Counter.self)
}

private func values<Element>(of stream: RPCStream<Element>) async throws(RPCError) -> [Element] {
    var values: [Element] = []
    for try await value in stream { values.append(value) }
    return values
}

@Test func valueRoundTrips() async throws {
    let (host, executor) = loopback()
    #expect(try await counter(executor).add(2, 3) == 5)
    try await counter(executor).reset()

    let request = try #require(LoopbackProtocol.requests(to: host).first)
    #expect(request.url?.absoluteString.hasPrefix("https://\(host)/rpc/counter/") == true)
    #expect(request.value(forHTTPHeaderField: "content-type") == "application/json")
}

@Test func failedCallThrowsItsError() async throws {
    let (_, executor) = loopback()
    await #expect(throws: RPCError(.permissionDenied, "Not yours.")) { _ = try await counter(executor).refuse() }
}

@Test func streamRoundTrips() async throws {
    let (_, executor) = loopback()
    #expect(try await values(of: counter(executor).count(to: 5)) == [1, 2, 3, 4, 5])
}

@Test func leavingTheLoopCancelsTheRequest() async throws {
    let (stopped, continuation) = AsyncStream<Void>.makeStream()
    let (_, executor) = loopback(stopped: continuation)
    for try await value in try await counter(executor).endless() where value == 3 {
        break
    }
    var iterator = stopped.makeAsyncIterator()
    await iterator.next()
}

@Test func cancellingAWaitingCallThrowsCancellation() async throws {
    let (_, executor) = loopback()
    let call = Task { try await counter(executor).hang() }
    try await Task.sleep(for: .milliseconds(50))
    call.cancel()
    await #expect(throws: CancellationError.self) { _ = try await call.value }
}

@Test func unreachableServerThrowsWhatURLSessionThrows() async throws {
    let executor = URLSessionExecutor(baseURL: URL(string: "http://127.0.0.1:9")!)
    await #expect(throws: URLError.self) { _ = try await counter(executor).add(1, 1) }
}
