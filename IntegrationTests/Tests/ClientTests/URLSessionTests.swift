#if !os(WASI)
import CovalentRPC
import CovalentRPCURLSession
import Foundation
import TestService
import Testing

private func probe(_ url: URL? = nil) throws -> $Probe {
    let server = try #require(
        url ?? ProcessInfo.processInfo.environment["COVALENT_TEST_SERVER"].flatMap(URL.init(string:)),
        "Set COVALENT_TEST_SERVER, or run IntegrationTests/run.sh"
    )
    let transport = RPCHTTPTransport(executor: URLSessionExecutor(baseURL: server), options: .init(basePath: "/rpc"))
    return CovalentClient(transport: transport).resolve($Probe.self)
}

@Test func valueRoundTrips() async throws {
    #expect(try await probe().add(2, 3) == 5)
}

@Test func failedCallThrowsItsError() async throws {
    await #expect(throws: RPCError(.permissionDenied, "Not yours.")) { _ = try await probe().refuse() }
}

@Test func streamRoundTrips() async throws {
    #expect(try await values(of: probe().count(to: 5)) == [1, 2, 3, 4, 5])
}

@Test func errorMidStreamEndsIt() async throws {
    var values: [Int] = []
    await #expect(throws: RPCError(.failedPrecondition, "Refused.")) {
        for try await value in try await probe().fail(after: 2) { values.append(value) }
    }
    #expect(values == [0, 1])
}

@Test func leavingTheLoopStopsTheProducer() async throws {
    let id = UUID().uuidString
    for try await value in try await probe().endless(id) where value == 3 {
        break
    }
    #expect(try await probe().stopped(id))
}

@Test func cancellingAWaitingCallThrowsCancellation() async throws {
    let probe = try probe()
    let call = Task { try await probe.hang() }
    try await Task.sleep(for: .milliseconds(50))
    call.cancel()
    await #expect(throws: CancellationError.self) { _ = try await call.value }
}

@Test func unreachableServerThrowsWhatURLSessionThrows() async throws {
    await #expect(throws: URLError.self) { _ = try await probe(URL(string: "http://127.0.0.1:9")).add(1, 1) }
}
#endif
