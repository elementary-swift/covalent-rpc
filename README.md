# CovalentRPC - Distributed actors over HTTP
> 🏷️ Formerly **ActorRPC** (and before that **SwiftRPC**, naming things is hard...)

Define your API as a Swift protocol, implement it as a [distributed actor](https://developer.apple.com/documentation/distributed) on the server, and call it from any client. No schema, no codegen.

Works with Embedded Swift in the browser!

> [!WARNING]
> **Early proof of concept. Not ready for use.**
> Alpha releases only. The API and the wire format will change without notice. Requires a Swift `6.5.x` snapshot.
>
> ```swift
> .package(url: "https://github.com/elementary-swift/covalent-rpc.git", exact: "0.1.0-alpha.0")
> ```

## Live demo

[**>> TreasureHunt <<**](https://treasure-hunt.examples.elementary.codes) is a browser game that calls its server on AWS Lambda. Source in [Examples/TreasureHunt](Examples/TreasureHunt).

## What it looks like

**Shared:** the contract.

```swift
@Resolvable
public protocol DeepThought: RPCService {
    distributed func answer(to question: String) async throws -> Int
}

extension DeepThought {
    public static var serviceName: String { "deep-thought" }
}
```

**Server:** implement it.

```swift
distributed actor DeepThoughtActor: DeepThought {
    distributed func answer(to question: String) async throws -> Int {
        try await Task.sleep(for: .seconds(7_500_000 * 365 * 24 * 60 * 60))
        return 42
    }
}
```

**Browser:** call it.

```swift
let deepThought = client.resolve($DeepThought.self)

let answer = try await deepThought.answer(to: "Life, the Universe and Everything") // 42
```

## Streams

A method that returns an `RPCStream` sends its values one by one, as they come:

```swift
@Resolvable
public protocol Ticker: RPCService {
    distributed func ticks() async throws -> RPCStream<Int>
}

distributed actor TickerActor: Ticker {
    distributed func ticks() -> RPCStream<Int> {
        RPCStream { write in
            for tick in 1... {
                try await write(tick)
                try await Task.sleep(for: .seconds(1))
            }
        }
    }
}

for try await tick in try await ticker.ticks() { print(tick) }
```

Over HTTP the values arrive as [JSON Lines](https://jsonlines.org), with a heartbeat line while the stream is idle. Cancelling the iterating task cancels the call on the server; a client that disappears is noticed within a heartbeat or two. A dropped connection fails the stream with `RPCError.Code.unavailable`. See [Examples/LiveStreams](Examples/LiveStreams).

## Setup

The browser sends calls with `fetch`, from `CovalentRPCFetch`:

```swift
let client = CovalentClient(transport: RPCHTTPTransport(executor: FetchExecutor(), options: .init(basePath: "/rpc")))
```

An app on macOS or iOS sends them with `URLSession`, from `CovalentRPCURLSession`:

```swift
let executor = URLSessionExecutor(baseURL: URL(string: "https://api.example.com")!)
let client = CovalentClient(transport: RPCHTTPTransport(executor: executor, options: .init(basePath: "/rpc")))
```

The server answers them from your HTTP handler:

```swift
var server = CovalentServer(basePath: "/rpc")
server.serve(perCall: DeepThoughtActor.init)

// In your handler for POST /rpc/*:
let response = await server.respond(to: request, body: body)
// Answer with `response.head`, then stream the body into your framework's writer:
try await response.streamBody { bytes in try await writer.write(bytes) }
```

A host that sends a response in one piece, e.g. a Lambda function behind an API Gateway HTTP API, takes the whole body at once instead. That throws for a method that returns an `RPCStream`, which such a host can't serve:

```swift
let json = String(copying: try UTF8Span(validating: response.collectedBody))
```
