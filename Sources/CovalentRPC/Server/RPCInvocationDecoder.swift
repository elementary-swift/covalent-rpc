public import Distributed
public import Serialization
import SerializationJSON

public struct RPCInvocationDecoder: DistributedTargetInvocationDecoder {
    public typealias SerializationRequirement = CommonSerializable & CommonDeserializable

    /// A copy, as the runtime requires a decoder that is copyable and escapable, so it can't
    /// borrow the arguments.
    private let body: [UInt8]
    /// Where to look for the next argument: past the last one's `,`, or before the array's `]`.
    private var position: Int
    private var decoded = 0
    private let actorType: any DistributedActor.Type

    #if !hasFeature(Embedded)
    init(_ call: RPCCall, actorType: any DistributedActor.Type) throws(RPCError) {
        guard isStubMethod(call.target.span) else { throw .unsupportedTarget }
        var json = JSONScanner(call.body)
        guard json.skip(.openBracket) else { throw .malformedBody }
        self.body = Array(copying: call.body)
        self.position = json.position
        self.actorType = actorType
    }
    #endif

    /// A `@Resolvable` protocol's methods are generic over the actor, so the served actor's type
    /// is the one substitution, and the runtime checks that it conforms to the protocol.
    ///
    /// The runtime checks nothing for a method that isn't generic: it would run a method of any
    /// other actor type on the served actor. So `init` only lets a protocol's methods through.
    public mutating func decodeGenericSubstitutions() throws -> [Any.Type] { [actorType] }

    /// Takes each argument from where the last one ended, and checks what follows it, so a broken
    /// body fails at the argument before the fault. Arguments past the method's last are ignored:
    /// the runtime doesn't say which one is the last.
    public mutating func decodeNextArgument<Argument: CommonSerializable & CommonDeserializable>() throws -> Argument {
        let bytes = body.span
        var json = JSONScanner(bytes, from: position)
        if json.skip(.closeBracket) {
            guard json.isAtEnd() else { throw RPCError.malformedBody }
            throw RPCError.missingArgument
        }
        guard let argument = json.skipValue() else { throw RPCError.malformedBody }
        let end = json.position
        if json.skip(.comma) {
            guard let next = json.peek(), next != .closeBracket else { throw RPCError.malformedBody }
            position = json.position
        } else {
            guard json.skip(.closeBracket), json.isAtEnd() else { throw RPCError.malformedBody }
            // The next call finds the `]`, and that the method asks for one argument too many.
            position = end
        }
        decoded += 1
        do {
            return try JSONDeserializer().deserialize(Argument.self, from: bytes.bytes.extracting(argument))
        } catch {
            throw RPCError(.invalidArgument, "Argument \(decoded) does not decode: \(error)")
        }
    }

    public mutating func decodeErrorType() throws -> Any.Type? { nil }

    public mutating func decodeReturnType() throws -> Any.Type? { nil }
}

/// Records how a call ended, for the server to answer with.
public final class RPCResultHandler: DistributedTargetInvocationResultHandler {
    public typealias SerializationRequirement = CommonSerializable & CommonDeserializable

    private var reply: RPCReply?
    private var thrown: (any Error)?

    init() {}

    public func onReturn<Success: CommonSerializable & CommonDeserializable>(value: Success) async throws {
        #if !hasFeature(Embedded)
        // The runtime calls this generically, with the method's return type, so only a cast can
        // tell a stream apart. The type is checked first: a cast of the value alone would also
        // find a stream inside an `Optional`, which the client reads as a value.
        if Success.self is any RPCEncodedStream.Type, let stream = value as? any RPCEncodedStream {
            reply = .stream(stream)
            return
        }
        #endif
        reply = .value(try JSONSerializer().serialize(value))
    }

    public func onReturnVoid() async throws {
        reply = .void
    }

    #if hasFeature(Embedded)
    // Embedded Swift only calls remote actors, so it never runs a call to report on.
    public func onThrow(error: any Error) async throws {
        thrown = error
    }
    #else
    public func onThrow<Err: Error>(error: Err) async throws {
        thrown = error
    }

    /// Hands out the reply, once. Throws what the method threw.
    func takeReply() throws -> RPCReply {
        if let thrown { throw thrown }
        guard let reply = reply.take() else { throw RPCError.opaque }
        return reply
    }
    #endif
}

#if !hasFeature(Embedded)
/// Whether a target is a method of a `@Resolvable` protocol's stub, which mangles as
/// `<length><module><length>$<protocol>…`. Only a macro can declare a `$` name.
private func isStubMethod(_ target: Span<UInt8>) -> Bool {
    var position = 0
    var moduleLength = 0
    while position < target.count, let digit = target[position].digit {
        moduleLength = moduleLength * 10 + digit
        guard moduleLength <= target.count else { return false }
        position += 1
    }
    guard position > 0 else { return false }
    position += moduleLength
    // A leading 0 marks a name that repeats words of the module's, e.g. `$Greeter` in `Greeter`.
    if position < target.count, target[position] == UInt8(ascii: "0") { position += 1 }
    while position < target.count, target[position].digit != nil { position += 1 }
    return position < target.count && target[position] == UInt8(ascii: "$")
}

extension UInt8 {
    fileprivate var digit: Int? {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(self) ? Int(self &- UInt8(ascii: "0")) : nil
    }
}
#endif
