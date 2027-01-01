import Foundation
import Synchronization

public extension URLSession {
    /// Loads something that should be small, and hangs up when it is not, whatever length the server announced.
    func load(_ request: URLRequest, upTo limit: Int) async throws(RepoProblem) -> (Data, HTTPURLResponse) {
        let task = dataTask(with: request), collector = Collector(limit: limit)
        task.delegate = collector
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                collector.start(task, continuation)
            }
        } onCancel: {
            task.cancel()
        }
        return try result.get()
    }
}

private final class Collector: NSObject, URLSessionDataDelegate {
    typealias Answer = Result<(Data, HTTPURLResponse), RepoProblem>

    private struct State {
        var data = Data()
        var isTooLarge = false
        var continuation: CheckedContinuation<Answer, Never>?
    }

    private let state = Mutex(State())
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func start(_ task: URLSessionDataTask, _ continuation: CheckedContinuation<Answer, Never>) {
        state.withLock { $0.continuation = continuation }
        task.resume()
    }

    func urlSession(_: URLSession, dataTask task: URLSessionDataTask, didReceive data: Data) {
        let isTooLarge = state.withLock { state in
            state.isTooLarge = state.data.count + data.count > limit
            if !state.isTooLarge { state.data.append(data) }
            return state.isTooLarge
        }
        if isTooLarge { task.cancel() }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, data, isTooLarge) = state.withLock { state in
            defer { state.continuation = nil }
            return (state.continuation, state.data, state.isTooLarge)
        }
        if isTooLarge {
            continuation?.resume(returning: .failure(.tooLarge))
        } else if let response = task.response as? HTTPURLResponse, error == nil {
            continuation?.resume(returning: .success((data, response)))
        } else {
            continuation?.resume(returning: .failure(.unreachable((error as? URLError)?.code ?? .unknown)))
        }
    }
}
