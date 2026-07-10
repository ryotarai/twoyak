import Foundation

enum TranslationProvider: String, CaseIterable, Identifiable {
    case openAI
    case gemini

    var id: Self { self }
    var title: String {
        switch self {
        case .openAI: "OpenAI GPT Realtime Translate"
        case .gemini: "Gemini Live Translate"
        }
    }

    var inputSampleRate: Double {
        switch self {
        case .openAI: 24_000
        case .gemini: 16_000
        }
    }
}

protocol TranslationSession: AnyObject, Sendable {
    var onAudio: (@Sendable (Data) -> Void)? { get set }
    var onSourceTranscript: (@Sendable (String) -> Void)? { get set }
    var onOutputTranscript: (@Sendable (String) -> Void)? { get set }
    var onError: (@Sendable (String) -> Void)? { get set }
    func connect() async throws
    func send(audio: Data) async
    func close() async
}
