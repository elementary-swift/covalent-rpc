public import CovalentRPC
public import Distributed
import Serialization
import Synchronization

/// What the integration tests call, the same for every executor.
@Resolvable
public protocol Probe: RPCService {
    distributed func add(_ a: Int, _ b: Int) async throws -> Int
    distributed func refuse() async throws -> Int
    distributed func count(to last: Int) async throws -> RPCStream<Int>
    distributed func fail(after count: Int) async throws -> RPCStream<Int>
    /// Counts until the client goes away.
    distributed func endless(_ id: String) async throws -> RPCStream<Int>
    /// Whether `endless(id)` stopped within a few seconds.
    distributed func stopped(_ id: String) async throws -> Bool
    /// Answers after a minute.
    distributed func hang() async throws -> Int
}

extension Probe {
    public static var serviceName: String { "probe" }
}

private let stoppedStreams = Mutex<Set<String>>([])

public distributed actor ProbeActor: Probe {
    public init(actorSystem: CovalentActorSystem) {
        self.actorSystem = actorSystem
    }

    public distributed func add(_ a: Int, _ b: Int) -> Int { a + b }

    public distributed func refuse() throws -> Int {
        throw RPCError(.permissionDenied, "Not yours.")
    }

    public distributed func count(to last: Int) -> RPCStream<Int> {
        RPCStream { write in
            for value in 1...last { try await write(value) }
        }
    }

    public distributed func fail(after count: Int) -> RPCStream<Int> {
        RPCStream { write in
            for value in 0..<count { try await write(value) }
            throw RPCError(.failedPrecondition, "Refused.")
        }
    }

    public distributed func endless(_ id: String) -> RPCStream<Int> {
        RPCStream { write in
            defer { _ = stoppedStreams.withLock { $0.insert(id) } }
            var value = 0
            while true {
                try await write(value)
                value += 1
            }
        }
    }

    public distributed func stopped(_ id: String) async throws -> Bool {
        for _ in 0..<500 {
            if stoppedStreams.withLock({ $0.contains(id) }) { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    public distributed func hang() async throws -> Int {
        try await Task.sleep(for: .seconds(60))
        return 0
    }
}

public func values<Element>(of stream: RPCStream<Element>) async throws(RPCError) -> [Element] {
    var values: [Element] = []
    for try await value in stream { values.append(value) }
    return values
}
