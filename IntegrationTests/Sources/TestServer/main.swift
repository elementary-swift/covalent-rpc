import CovalentRPC
import Foundation
import Hummingbird
import TestService

// Serves `Probe` at `/rpc` on a free port, and prints its URL once it listens.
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

let app = Application(
    router: router,
    configuration: .init(address: .hostname("127.0.0.1", port: 0)),
    onServerRunning: { channel in
        // Unbuffered, so `run.sh` sees it while the server runs.
        FileHandle.standardOutput.write(Data("http://127.0.0.1:\(channel.localAddress!.port!)\n".utf8))
    }
)
try await app.runService()
