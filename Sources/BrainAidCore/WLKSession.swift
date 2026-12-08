import Foundation

/// One streaming transcription session (one WLK `/asr` WebSocket).
public protocol TranscriptionSession: AnyObject, Sendable {
    /// Ends when the connection closes or fails.
    var messages: AsyncStream<WLKMessage> { get }
    func send(_ pcm: Data) async throws
    /// Signals end of audio; the server drains and sends `readyToStop`.
    func finish() async
    func cancel()
}

public final class WLKSession: TranscriptionSession, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    public let messages: AsyncStream<WLKMessage>

    public init(port: Int) {
        let ws = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/asr")!)
        let (stream, cont) = AsyncStream.makeStream(of: WLKMessage.self)
        // WLK resends every line on each update; the 1 MiB default is too small for long calls.
        ws.maximumMessageSize = 16 << 20
        cont.onTermination = { _ in ws.cancel(with: .goingAway, reason: nil) }
        task = ws
        messages = stream
        ws.resume()
        Task {
            while true {
                do {
                    switch try await ws.receive() {
                    case .string(let s): cont.yield(WLKMessage.parse(Data(s.utf8)))
                    case .data(let d): cont.yield(WLKMessage.parse(d))
                    @unknown default: break
                    }
                } catch {
                    cont.finish()
                    return
                }
            }
        }
    }

    public func send(_ pcm: Data) async throws { try await task.send(.data(pcm)) }

    public func finish() async { try? await task.send(.data(Data())) }

    public func cancel() { task.cancel(with: .normalClosure, reason: nil) }
}
