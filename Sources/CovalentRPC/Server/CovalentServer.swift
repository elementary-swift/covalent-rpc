#if !hasFeature(Embedded)

public import Distributed
import Serialization

/// Hosts services and answers calls to them. Plug ``respond(to:body:)`` into any HTTP server.
///
/// ```swift
/// var server = CovalentServer(basePath: "/rpc")
/// server.serve(perCall: GreeterActor.init)
///
/// // In the HTTP handler for POST /rpc/*:
/// let response = await server.respond(to: request, body: body)
/// // Answer with `response.head`, then stream the body into the host's writer:
/// try await response.streamBody { bytes in try await writer.write(bytes) }
/// ```
///
/// A call runs in the task that asks for the response, and a stream in the one that sends its
/// body, so task-locals the host binds (e.g. the signed-in user from its auth middleware) are
/// visible inside the distributed method.
public struct CovalentServer: Sendable {
    private enum Service {
        case perCall(@Sendable (CovalentActorSystem) -> any DistributedActor)
        case shared(any DistributedActor)
    }

    private let system = CovalentActorSystem(transport: nil)
    private var services: [RPCActorID: Service] = [:]
    let basePath: String
    let heartbeat: Duration?
    private let onError: @Sendable (any Error) -> Void

    /// - Parameters:
    ///   - basePath: Where the host mounts CovalentRPC, e.g. `/rpc`. No trailing slash.
    ///   - heartbeat: How often an idle stream sends a `[]` line, so proxies keep it open. `nil` sends none.
    ///   - onError: Sees every error whose details a call hides from its caller.
    public init(
        basePath: String = "",
        heartbeat: Duration? = .seconds(15),
        onError: @escaping @Sendable (any Error) -> Void = { _ in }
    ) {
        self.basePath = basePath
        self.heartbeat = heartbeat
        self.onError = onError
    }

    /// Serves `S.serviceName` with a new actor for each call, which lives as long as the call.
    ///
    /// Calls run concurrently.
    public mutating func serve<S: RPCService>(perCall make: @escaping @Sendable (CovalentActorSystem) -> S) {
        register(S.self, .perCall(make))
    }

    /// Serves `S.serviceName` with one actor for the life of the server, for state shared between calls.
    ///
    /// Calls run one at a time, as the actor isolates them.
    public mutating func serve<S: RPCService>(shared make: (CovalentActorSystem) -> S) {
        register(S.self, .shared(make(system)))
    }

    private mutating func register<S: RPCService>(_: S.Type, _ service: Service) {
        let id = RPCActorID(S.self)
        precondition(services[id] == nil, "\(id) is served twice.")
        services[id] = service
    }

    /// Runs a call up to its reply. A stream runs once its reply is sent.
    func reply(to call: RPCCall) async -> RPCReply {
        switch services[call.actorID] {
        case .perCall(let make): return await reply(to: call, on: make(system))
        case .shared(let actor): return await reply(to: call, on: actor)
        case nil: return .failure(.unknownActor(call.actorID))
        }
    }

    private func reply<Act: DistributedActor>(to call: RPCCall, on actor: Act) async -> RPCReply {
        let handler = RPCResultHandler()
        do {
            var decoder = try RPCInvocationDecoder(call, actorType: Act.self)
            try await system.executeDistributedTarget(
                on: actor,
                target: RemoteCallTarget(runtimeName(call.target)),
                invocationDecoder: &decoder,
                handler: handler
            )
            return try handler.takeReply()
        } catch {
            return .failure(callerError(for: error))
        }
    }

    /// What the caller sees of an error a call or its stream failed with. The details of an error
    /// that isn't meant for the caller go to `onError` only.
    func callerError(for error: any Error) -> RPCError {
        switch error {
        case let error as any RPCErrorConvertible:
            return error.rpcError
        case is CancellationError:
            return .cancelled
        case let error as ExecuteDistributedTargetError:
            // The runtime's message names its internals.
            onError(error)
            return error.errorCode == .targetAccessorNotFound ? .unknownMethod : .mismatchedCall
        default:
            onError(error)
            return .opaque
        }
    }
}

extension CovalentClient {
    /// Calls the server's actors in-process, e.g. in tests.
    public init(server: CovalentServer) {
        self.init(transport: InProcessTransport(server: server))
    }
}

/// The standard runtime's name for a target, in one allocation.
private func runtimeName(_ target: UTF8Span) -> String {
    var name = "$s"
    name.reserveCapacity(2 + target.count)
    name.append(target)
    return name
}

/// Calls a server in the same process, and reads its reply as it would come over HTTP: a value
/// straight from the encoder's buffer, a stream as the server writes it, heartbeats included.
struct InProcessTransport: RPCTransport {
    let server: CovalentServer

    func call(_ call: sending RPCCall, expecting reply: RPCReplyKind) async throws -> sending any RPCBodyReader & ~Copyable {
        switch await server.reply(to: call) {
        case .value(let json):
            guard reply == .value else { throw RPCError.mismatchedCall }
            return ValueBody(json: json)
        case .void:
            guard reply == .value else { throw RPCError.mismatchedCall }
            return ValueBody(json: nil)
        case .stream(let stream):
            guard reply == .stream else { throw RPCError.mismatchedCall }
            return StreamBody(stream, server: server)
        case .failure(let error):
            throw error
        }
    }

    /// Reads a stream's body as the server writes it for HTTP, in a task of its own: each chunk
    /// waits until it is read. Dropping it stops the stream.
    struct StreamBody: RPCBodyReader {
        private let chunks: Channel<[UInt8]>
        private let writer: ScopedTask

        init(_ stream: any RPCEncodedStream, server: CovalentServer) {
            let chunks = Channel<[UInt8]>()
            self.chunks = chunks
            writer = ScopedTask {
                do {
                    try await stream.write(
                        waitForHeartbeat: server.waitForHeartbeat,
                        callerError: server.callerError(for:),
                        to: { try await chunks.send([UInt8](copying: $0)) }
                    )
                    chunks.finish()
                } catch {
                    chunks.finish(throwing: error)
                }
            }
        }

        mutating func next(_ chunk: (Span<UInt8>) throws -> Void) async throws -> Bool {
            guard let bytes = try await chunks.next() else { return false }
            try chunk(bytes.span)
            return true
        }
    }

    /// Lends a value's JSON once, or nothing for `Void`.
    struct ValueBody: RPCBodyReader, ~Copyable {
        var json: GrowableSerializationBytes?

        mutating func next(_ chunk: (Span<UInt8>) throws -> Void) async throws -> Bool {
            guard let json = json.take() else { return false }
            try chunk(json.span)
            return true
        }
    }
}

#endif
