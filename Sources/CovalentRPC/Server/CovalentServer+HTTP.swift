#if !hasFeature(Embedded)

public import HTTPTypes
import Serialization

extension CovalentServer {
    /// Answers a `POST` to `<basePath>/<serviceName>/<target>`. The host sends the response's head,
    /// then its body.
    ///
    /// - A result is `200` with JSON, or `204` for `Void`.
    /// - An ``RPCStream`` is `200` with JSON Lines, which run as the body is sent, with a
    ///   heartbeat line while no value comes.
    /// - A failure is JSON of its `code` and `message`, with the status that fits the code.
    ///
    /// The request must be `application/json`, which a page on another origin can only send if the
    /// host's CORS policy allows it.
    public func respond(to request: HTTPRequest, body: Span<UInt8>) async -> Response {
        guard request.method == .post else {
            return Response(RPCError(.invalidArgument, "Calls are POST requests."), status: .methodNotAllowed)
        }
        guard request.headerFields[.contentType]?.lowercased().hasPrefix("application/json") == true else {
            return Response(RPCError(.invalidArgument, "Calls are application/json."), status: .unsupportedMediaType)
        }
        guard let path = request.path, let call = RPCCall(path: path.utf8Span, basePath: basePath, body: body) else {
            return Response(.malformedPath)
        }
        return Response(await reply(to: call), server: self)
    }

    /// The answer to a call: a head for the host to send, and a body it sends with either
    /// ``streamBody(_:)`` or ``collectedBody``.
    public struct Response: ~Copyable, Sendable {
        fileprivate enum Body: ~Copyable, Sendable {
            case bytes(GrowableSerializationBytes)
            case stream(any RPCEncodedStream, CovalentServer)
        }

        /// The status and header fields.
        public let head: HTTPResponse
        private let body: Body

        private init(head: HTTPResponse, body: consuming Body) {
            self.head = head
            self.body = body
        }

        fileprivate init(_ reply: consuming RPCReply, server: CovalentServer) {
            switch consume reply {
            case .value(let json): self.init(head: .json, body: .bytes(json))
            case .void: self.init(head: .noContent, body: .bytes(GrowableSerializationBytes()))
            case .stream(let stream): self.init(head: .stream, body: .stream(stream, server))
            case .failure(let error): self.init(error)
            }
        }

        fileprivate init(_ error: RPCError, status: HTTPResponse.Status? = nil) {
            self.init(head: .failure(status ?? error.code.status), body: .bytes(error.json))
        }

        /// Lends the body to `chunk`, piece by piece. A stream runs meanwhile, and stops when
        /// `chunk` throws, e.g. once the client is gone; this rethrows what `chunk` throws.
        public func streamBody(_ chunk: (Span<UInt8>) async throws -> Void) async throws {
            switch body {
            case .bytes(let bytes):
                guard !bytes.isEmpty else { return }
                try await chunk(bytes.span)
            case .stream(let stream, let server):
                try await stream.write(waitForHeartbeat: server.waitForHeartbeat, callerError: server.callerError(for:), to: chunk)
            }
        }

        /// The whole body at once, for a host that sends a response in one piece, e.g. a Lambda
        /// function behind an API Gateway HTTP API.
        ///
        /// A stream can't be collected: for one this throws, and stops a debug build. Send it with
        /// ``streamBody(_:)`` instead.
        public var collectedBody: Span<UInt8> {
            @_lifetime(borrow self)
            get throws(RPCError) {
                switch body {
                case .bytes(let bytes):
                    return bytes.span
                case .stream:
                    assertionFailure(RPCError.uncollectableStream.message)
                    throw .uncollectableStream
                }
            }
        }
    }
}

extension CovalentServer {
    /// Waits for the next heartbeat; `nil` sends none.
    var waitForHeartbeat: (@Sendable () async throws -> Void)? {
        heartbeat.map { interval in { @Sendable in try await Task.sleep(for: interval) } }
    }
}

extension HTTPResponse {
    fileprivate static let json = Self(status: .ok, headerFields: [.contentType: "application/json"])
    fileprivate static let noContent = Self(status: .noContent)
    fileprivate static let stream = Self(
        status: .ok,
        headerFields: [.contentType: JSONLines.contentType, .cacheControl: "no-store"]
    )

    fileprivate static func failure(_ status: Status) -> Self {
        Self(status: status, headerFields: [.contentType: "application/json"])
    }
}

extension RPCError {
    static let malformedPath = Self(.notFound, "The path is not /<serviceName>/<target>.")
    static let uncollectableStream = Self(
        .unimplemented,
        "The method returns an RPCStream, which can't be collected. Send it with streamBody(_:) instead."
    )
}

#endif
