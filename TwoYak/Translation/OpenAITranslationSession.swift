import Foundation
import OSLog

final class OpenAITranslationSession: NSObject, TranslationSession, URLSessionWebSocketDelegate, @unchecked Sendable {
    var onAudio: (@Sendable (Data) -> Void)?
    var onSourceTranscript: (@Sendable (String) -> Void)?
    var onOutputTranscript: (@Sendable (String) -> Void)?
    var onError: (@Sendable (String) -> Void)?

    private let apiKey: String
    private let sourceTranscriptionEnabled: Bool
    private var urlSession: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var openContinuation: CheckedContinuation<Void, Error>?
    private let logger = Logger(subsystem: "info.ryotarai.twoyak.app", category: "OpenAIRealtime")

    init(apiKey: String, sourceTranscriptionEnabled: Bool) {
        self.apiKey = apiKey
        self.sourceTranscriptionEnabled = sourceTranscriptionEnabled
        super.init()
    }

    func connect() async throws {
        let url = URL(string: "wss://api.openai.com/v1/realtime/translations?model=gpt-realtime-translate")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("twoyak-macos", forHTTPHeaderField: "OpenAI-Safety-Identifier")
        let urlSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        self.urlSession = urlSession
        let socket = urlSession.webSocketTask(with: request)
        self.socket = socket
        try await withCheckedThrowingContinuation { continuation in
            openContinuation = continuation
            socket.resume()
        }
        receiveTask = Task { [weak self] in await self?.receiveLoop() }
        var audio: [String: Any] = ["output": ["language": "ja"]]
        if sourceTranscriptionEnabled {
            audio["input"] = ["transcription": ["model": "gpt-realtime-whisper"]]
        }
        try await sendJSON([
            "type": "session.update",
            "session": ["audio": audio]
        ])
    }

    func send(audio: Data) async {
        try? await sendJSON([
            "type": "session.input_audio_buffer.append",
            "audio": audio.base64EncodedString()
        ])
    }

    func close() async {
        try? await sendJSON(["type": "session.close"])
        try? await Task.sleep(for: .milliseconds(300))
        socket?.cancel(with: .normalClosure, reason: nil)
        receiveTask?.cancel()
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        openContinuation?.resume()
        openContinuation = nil
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        if let continuation = openContinuation {
            continuation.resume(throwing: SessionError.connectionClosed)
            openContinuation = nil
        }
    }

    private func sendJSON(_ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let text = String(data: data, encoding: .utf8) else {
            throw SessionError.invalidJSONEncoding
        }
        try await socket?.send(.string(text))
    }

    private enum SessionError: LocalizedError {
        case invalidJSONEncoding
        case connectionClosed

        var errorDescription: String? {
            switch self {
            case .invalidJSONEncoding: "Could not encode the OpenAI session message."
            case .connectionClosed: "OpenAI closed the WebSocket before it connected."
            }
        }
    }

    private func receiveLoop() async {
        do {
            while !Task.isCancelled, let socket {
                let message = try await socket.receive()
                let data: Data
                switch message {
                case .data(let value): data = value
                case .string(let value): data = Data(value.utf8)
                @unknown default: continue
                }
                handle(data)
            }
        } catch {
            if !Task.isCancelled { onError?(error.localizedDescription) }
        }
    }

    private func handle(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { return }
        logForDebugging(event, type: type)
        let normalizedType = type.lowercased()
        let transcript = (event["delta"] ?? event["text"] ?? event["transcript"]) as? String
        if normalizedType.contains("input"), normalizedType.contains("transcript"), let transcript, !transcript.isEmpty {
            onSourceTranscript?(transcript)
            return
        }
        if normalizedType.contains("output"), normalizedType.contains("transcript"), let transcript, !transcript.isEmpty {
            onOutputTranscript?(transcript)
            return
        }
        switch type {
        case "session.output_audio.delta":
            if let value = event["delta"] as? String, let audio = Data(base64Encoded: value) { onAudio?(audio) }
        case "error":
            let error = event["error"] as? [String: Any]
            onError?(error?["message"] as? String ?? "OpenAI Realtime API error")
        default: break
        }
    }

    private func logForDebugging(_ event: [String: Any], type: String) {
        var sanitized = event
        let normalizedType = type.lowercased()
        if normalizedType.contains("output_audio"), normalizedType.hasSuffix(".delta") { return }
        if normalizedType.contains("output_transcript"), normalizedType.hasSuffix(".delta") { return }
        if normalizedType.contains("audio"), let delta = sanitized["delta"] as? String {
            sanitized["delta"] = "<audio base64: \(delta.count) characters>"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: sanitized, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            logger.debug("event type: \(type, privacy: .public)")
            return
        }
        logger.debug("\(json, privacy: .public)")
    }
}
