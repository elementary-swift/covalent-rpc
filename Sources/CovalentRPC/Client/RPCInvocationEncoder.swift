public import Distributed
public import Serialization
import SerializationJSON

public struct RPCInvocationEncoder: DistributedTargetInvocationEncoder {
    public typealias SerializationRequirement = CommonSerializable & CommonDeserializable

    /// The recorded arguments as a JSON array.
    private(set) var body: [UInt8] = [.openBracket]
    private var substitutions = 0

    init() {}

    /// A call through a `@Resolvable` stub records the stub's type, which the server replaces with
    /// the served actor's. A second substitution means the method itself is generic, which isn't
    /// supported.
    public mutating func recordGenericSubstitution<T>(_ type: T.Type) throws {
        substitutions += 1
        if substitutions > 1 { throw RPCError.genericMethod }
    }

    public mutating func recordArgument<Value: CommonSerializable & CommonDeserializable>(
        _ argument: RemoteCallArgument<Value>
    ) throws {
        if body.count > 1 { body.append(.comma) }
        try JSONSerializer().serialize(argument.value) { bytes throws(SerializationError) in
            self.body.append(addingCapacity: bytes.byteCount) { output in
                for index in bytes.byteOffsets { output.append(bytes[index]) }
            }
        }
    }

    public mutating func recordErrorType<E: Error>(_ type: E.Type) throws {}

    public mutating func recordReturnType<R: CommonSerializable & CommonDeserializable>(_ type: R.Type) throws {}

    public mutating func doneRecording() throws {
        body.append(.closeBracket)
    }
}
