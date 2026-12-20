# LiveStreams

Two distributed methods that return an `RPCStream`: a countdown that ends, and a click counter that every open page shares live. The page is an [ElementaryUI](https://github.com/elementary-swift/elementary-ui) app in Embedded Swift, the server runs on [Hummingbird](https://github.com/hummingbird-project/hummingbird).

## The RPC part

[Shared](Sources/Shared/Live.swift):

```swift
@Resolvable
public protocol Live: RPCService {
    distributed func countdown(from start: Int) async throws -> RPCStream<Int>
    distributed func clicks() async throws -> RPCStream<Int>
    distributed func click() async throws
}
```

[Server](Sources/Server/LiveActor.swift):

```swift
distributed func countdown(from start: Int) -> RPCStream<Int> {
    RPCStream { write in
        for value in (0...start).reversed() {
            try await write(value)
            try await Task.sleep(for: .milliseconds(200))
        }
    }
}
```

[Browser](Sources/WebApp/ContentView.swift):

```swift
for try await number in try await live.countdown(from: 10) {
    value = number
}
```

Cancelling the task that iterates aborts the request, and the server stops counting.

## Run

```sh
swiftly install
npm install
swift run Server
npm run dev
```

Open the page in two tabs and click in one of them.
