import Foundation

final class GeminiTranslationSession: NSObject, TranslationSession, URLSessionWebSocketDelegate, @unchecked Sendable {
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
    private var setupContinuation: CheckedContinuation<Void, Error>?
    private var setupComplete = false

    init(apiKey: String, sourceTranscriptionEnabled: Bool) {
        self.apiKey = apiKey
        self.sourceTranscriptionEnabled = sourceTranscriptionEnabled
        super.init()
    }

    func connect() async throws {
        try await validateAPIAndModelAccess()
        var components = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        let urlSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        self.urlSession = urlSession
        let socket = urlSession.webSocketTask(with: components.url!)
        self.socket = socket
        try await withCheckedThrowingContinuation { continuation in
            openContinuation = continuation
            socket.resume()
        }
        receiveTask = Task { [weak self] in await self?.receiveLoop() }
        async let setupReady: Void = waitForSetupComplete()
        var setup: [String: Any] = [
            "model": "models/gemini-3.5-live-translate-preview",
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "translationConfig": ["targetLanguageCode": "ja", "echoTargetLanguage": false]
            ],
            "outputAudioTranscription": [:]
        ]
        if sourceTranscriptionEnabled { setup["inputAudioTranscription"] = [:] }
        try await sendJSON(["setup": setup])
        try await setupReady
    }

    func send(audio: Data) async {
        guard setupComplete, socket?.state == .running else { return }
        try? await sendJSON([
            "realtimeInput": ["audio": [
                "data": audio.base64EncodedString(),
                "mimeType": "audio/pcm;rate=16000"
            ]]
        ])
    }

    func close() async {
        socket?.cancel(with: .normalClosure, reason: nil)
        receiveTask?.cancel()
        urlSession?.invalidateAndCancel()
        urlSession = nil
        setupComplete = false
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
        let message = reason.flatMap { String(data: $0, encoding: .utf8) }
        if let continuation = openContinuation {
            continuation.resume(throwing: SessionError.connectionClosed(message))
            openContinuation = nil
        }
        if let continuation = setupContinuation {
            continuation.resume(throwing: SessionError.connectionClosed(message))
            setupContinuation = nil
        }
        if closeCode != .normalClosure {
            onError?(message.map { "Gemini closed the connection: \($0)" } ?? "Gemini closed the connection (code \(closeCode.rawValue)).")
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        if let continuation = openContinuation {
            continuation.resume(throwing: error)
            openContinuation = nil
        }
        if let continuation = setupContinuation {
            continuation.resume(throwing: error)
            setupContinuation = nil
        }
        onError?("Gemini connection failed: \(error.localizedDescription)")
    }

    private func waitForSetupComplete() async throws {
        if setupComplete { return }
        try await withCheckedThrowingContinuation { setupContinuation = $0 }
    }

    private func sendJSON(_ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let text = String(data: data, encoding: .utf8) else {
            throw SessionError.invalidJSONEncoding
        }
        guard let socket, socket.state == .running else {
            throw SessionError.socketUnavailable(httpStatus: (socket?.response as? HTTPURLResponse)?.statusCode)
        }
        do {
            try await socket.send(.string(text))
        } catch {
            let status = (socket.response as? HTTPURLResponse)?.statusCode
            throw SessionError.sendFailed(underlying: error.localizedDescription, httpStatus: status)
        }
    }

    private func validateAPIAndModelAccess() async throws {
        var components = URLComponents(
            string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-live-translate-preview"
        )!
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        let (data, response) = try await URLSession.shared.data(from: components.url!)
        guard let http = response as? HTTPURLResponse else {
            throw SessionError.preflight("Gemini preflight returned no HTTP response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let error = root?["error"] as? [String: Any]
            let message = error?["message"] as? String ?? String(data: data, encoding: .utf8) ?? "Unknown error"
            throw SessionError.preflight("Gemini model check failed (HTTP \(http.statusCode)): \(message)")
        }
    }

    private enum SessionError: LocalizedError {
        case invalidJSONEncoding
        case connectionClosed(String?)
        case api(String)
        case preflight(String)
        case socketUnavailable(httpStatus: Int?)
        case sendFailed(underlying: String, httpStatus: Int?)

        var errorDescription: String? {
            switch self {
            case .invalidJSONEncoding: "Could not encode the Gemini setup message."
            case .connectionClosed(let reason):
                reason.map { "Gemini closed the WebSocket: \($0)" } ?? "Gemini closed the WebSocket before setup completed."
            case .api(let message): message
            case .preflight(let message): message
            case .socketUnavailable(let status):
                status.map { "Gemini WebSocket is unavailable (HTTP \($0))." } ?? "Gemini WebSocket is unavailable before setup."
            case .sendFailed(let underlying, let status):
                if let status {
                    "Gemini setup send failed (HTTP \(status)): \(underlying)"
                } else {
                    "Gemini setup send failed: \(underlying)"
                }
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
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if root["setupComplete"] != nil {
            setupComplete = true
            setupContinuation?.resume()
            setupContinuation = nil
            return
        }
        if let error = root["error"] as? [String: Any] {
            let message = error["message"] as? String ?? "Gemini Live API error"
            if let continuation = setupContinuation {
                continuation.resume(throwing: SessionError.api(message))
                setupContinuation = nil
            } else {
                onError?(message)
            }
            return
        }
        if let text = Self.transcriptionText(
            in: root,
            matching: ["inputTranscription", "input_transcription", "sourceTranscription", "source_transcription"]
        ) {
            onSourceTranscript?(text)
        }
        if let text = Self.transcriptionText(
            in: root,
            matching: ["outputTranscription", "output_transcription", "translationTranscription", "translation_transcription"]
        ) {
            onOutputTranscript?(text)
        }
        guard let content = root["serverContent"] as? [String: Any] else { return }
        guard let turn = content["modelTurn"] as? [String: Any], let parts = turn["parts"] as? [[String: Any]] else { return }
        for part in parts {
            guard let inline = part["inlineData"] as? [String: Any],
                  let encoded = inline["data"] as? String,
                  let audio = Data(base64Encoded: encoded) else { continue }
            onAudio?(audio)
        }
    }

    private static func transcriptionText(in value: Any, matching keys: Set<String>) -> String? {
        if let dictionary = value as? [String: Any] {
            for (key, nestedValue) in dictionary {
                if keys.contains(key),
                   let transcription = nestedValue as? [String: Any],
                   let text = (transcription["text"] ?? transcription["delta"]) as? String,
                   !text.isEmpty {
                    return text
                }
            }
            for nestedValue in dictionary.values {
                if let text = transcriptionText(in: nestedValue, matching: keys) { return text }
            }
        } else if let array = value as? [Any] {
            for nestedValue in array {
                if let text = transcriptionText(in: nestedValue, matching: keys) { return text }
            }
        }
        return nil
    }
}
