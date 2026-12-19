import Serialization

/// What a call answered with. A value stays in the encoder's buffer, so a transport copies it
/// only once: into its own.
enum RPCReply: ~Copyable, Sendable {
    // TODO: GrowableSerializationBytes is likely to leave Serialization; switch to whatever owns the bytes then.
    case value(GrowableSerializationBytes)
    case void
    /// Runs once the reply is sent, as its body is written or read.
    case stream(any RPCEncodedStream)
    case failure(RPCError)
}
