public import CovalentRPC
public import Foundation
public import HTTPTypes
import Synchronization

#if canImport(FoundationNetworking)
public import FoundationNetworking
#endif

/// Sends requests with `URLSession`, and reads responses as they arrive.
///
/// Cancelling the task that waits for a response or reads its body cancels its request.
///
/// ```swift
/// let transport = RPCHTTPTransport(
///     executor: URLSessionExecutor(baseURL: URL(string: "https://api.example.com")!),
///     options: .init(basePath: "/rpc")
/// )
/// ```
public final class URLSessionExecutor: RPCHTTPExecutor {
    /// Prefixed to every request path, e.g. `https://api.example.com`.
    public let baseURL: URL
    private let session: URLSession
    private let receivers: Receivers

    /// Sends requests in a session of its own, made with `configuration`.
    public init(baseURL: URL, configuration: URLSessionConfiguration = .default) {
        self.baseURL = baseURL
        let receivers = Receivers()
        self.receivers = receivers
        session = URLSession(configuration: configuration, delegate: receivers, delegateQueue: nil)
    }

    deinit {
        // The session holds its delegate until it is invalidated. Requests still running finish.
        session.finishTasksAndInvalidate()
    }

    public nonisolated(nonsending) func perform(
        _ request: HTTPRequest,
        body: Span<UInt8>
    ) async throws -> sending RPCHTTPResponse<BodyReader> {
        var base = baseURL.absoluteString
        if base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + (request.path ?? "")) else { throw URLError(.badURL) }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method.rawValue
        for field in request.headerFields {
            urlRequest.addValue(field.value, forHTTPHeaderField: field.name.rawName)
        }
        urlRequest.httpBody = body.withUnsafeBufferPointer { Data(buffer: $0) }

        let task = session.dataTask(with: urlRequest)
        let (chunks, sink) = AsyncThrowingStream<Data, any Error>.makeStream()
        sink.onTermination = { termination in
            if case .cancelled = termination { task.cancel() }
        }

        let head: HTTPResponse
        do {
            head = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { waiter in
                    receivers.expect(task, head: waiter, body: sink)
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
        return RPCHTTPResponse(head: head, body: BodyReader(chunks: chunks.makeAsyncIterator(), task: task))
    }

    /// Reads a response body as `URLSession` receives it. Releasing it before the body ends cancels
    /// the request.
    ///
    /// The session doesn't wait for the body to be read: what arrives meanwhile is buffered.
    public struct BodyReader: RPCBodyReader, ~Copyable {
        var chunks: AsyncThrowingStream<Data, any Error>.Iterator
        let task: URLSessionDataTask
        var ended = false

        public nonisolated(nonsending) mutating func next(_ chunk: (Span<UInt8>) throws -> Void) async throws -> Bool {
            let data: Data?
            do {
                data = try await chunks.next(isolation: #isolation)
            } catch {
                ended = true
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
            guard let data else {
                // The stream ends early when the task reading it is cancelled.
                try Task.checkCancellation()
                ended = true
                return false
            }
            try chunk(data.span)
            return true
        }

        deinit {
            if !ended { task.cancel() }
        }
    }
}

/// Passes each task's response on to whoever waits for it.
private final class Receivers: NSObject, URLSessionDataDelegate, Sendable {
    private struct Receiver {
        /// Taken once the head arrives.
        var head: CheckedContinuation<HTTPResponse, any Error>?
        var body: AsyncThrowingStream<Data, any Error>.Continuation
    }

    private let receivers = Mutex<[Int: Receiver]>([:])

    /// Call before resuming `task`.
    func expect(
        _ task: URLSessionTask,
        head: CheckedContinuation<HTTPResponse, any Error>,
        body: AsyncThrowingStream<Data, any Error>.Continuation
    ) {
        receivers.withLock { $0[task.taskIdentifier] = Receiver(head: head, body: body) }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let waiter = receivers.withLock { $0[dataTask.taskIdentifier]?.head.take() }
        if let response = response as? HTTPURLResponse {
            var head = HTTPResponse(status: HTTPResponse.Status(code: response.statusCode))
            for case (let name as String, let value as String) in response.allHeaderFields {
                guard let name = HTTPField.Name(name) else { continue }
                head.headerFields.append(HTTPField(name: name, value: value))
            }
            waiter?.resume(returning: head)
            completionHandler(.allow)
        } else {
            waiter?.resume(throwing: URLError(.badServerResponse))
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let body = receivers.withLock { $0[dataTask.taskIdentifier]?.body }
        body?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let receiver = receivers.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let head = receiver.head {
            // Failed before the head arrived, e.g. the server is unreachable.
            head.resume(throwing: error ?? URLError(.badServerResponse))
        }
        receiver.body.finish(throwing: error)
    }
}
