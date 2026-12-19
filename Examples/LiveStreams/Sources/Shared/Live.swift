import CovalentRPC
import Distributed
import Serialization

/// Two kinds of streams: one that ends, and one that goes on for as long as someone listens.
@Resolvable
public protocol Live: RPCService {
    /// Counts down from `start` to zero, one number every fifth of a second.
    distributed func countdown(from start: Int) async throws -> RPCStream<Int>

    /// The number of clicks so far, then every new one, from everybody.
    distributed func clicks() async throws -> RPCStream<Int>

    /// Adds a click.
    distributed func click() async throws
}

extension Live {
    public static var serviceName: String { "live" }
}
