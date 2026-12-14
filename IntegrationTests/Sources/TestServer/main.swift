import CovalentRPC
import Hummingbird
import TestService

// Serves `Probe` at `/rpc` on 127.0.0.1, port $PORT or 8090.
var rpc = CovalentServer(basePath: "/rpc")
rpc.serve(perCall: ProbeActor.init)
let server = rpc

let router = Router()
router.post("rpc/**") { request, _ -> Response in
    let body = try await request.body.collect(upTo: 1 << 20)
    let response = await server.respond(to: request.head, body: body.readableBytesUInt8Span)
    return Response(
        status: response.head.status,
        headers: response.head.headerFields,
        body: ResponseBody { writer in
            try await response.streamBody {
                var buffer = ByteBuffer()
                buffer.writeBytes($0.bytes)
                try await writer.write(buffer)
            }
            try await writer.finish(nil)
        }
    )
}

let port = Int(Environment().get("PORT") ?? "") ?? 8090
try await Application(router: router, configuration: .init(address: .hostname("127.0.0.1", port: port)))
    .runService()
