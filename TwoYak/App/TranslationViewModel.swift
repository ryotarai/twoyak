import Foundation
import Combine

@MainActor
final class TranslationViewModel: ObservableObject {
    @Published var provider: TranslationProvider = .openAI {
        didSet { loadAPIKey() }
    }
    @Published var apiKey = ""
    @Published var sourceTranscript = ""
    @Published var outputTranscript = ""
    @Published var status = "Ready"
    @Published var errorMessage: String?
    @Published private(set) var isRunning = false
    @Published private(set) var inputLevel = 0.0
    @Published private(set) var capturedChunks = 0
    @Published private(set) var capturedBytes = 0
    @Published private(set) var inputAudioSeconds = 0.0
    @Published private(set) var outputAudioSeconds = 0.0
    @Published private(set) var availableApplications: [CapturableApplication] = []
    @Published var selectedBundleIdentifier: String?
    @Published var originalVolume = 0.25 {
        didSet { volumeState.value = Float(originalVolume) }
    }
    @Published var sourceTranscriptionEnabled = false

    private var session: TranslationSession?
    private var capture: SystemAudioCapture?
    private var player: AudioPlayer?
    private var converter: PCMConverter?
    private var sendPump: AudioSendPump?
    private var originalPlayer: OriginalAudioPlayer?
    private let volumeState = LockedVolume(value: 0.25)

    var estimatedCostUSD: Double {
        switch provider {
        case .openAI:
            inputAudioSeconds / 60 * (0.034 + (sourceTranscriptionEnabled ? 0.017 : 0))
        case .gemini:
            inputAudioSeconds / 60 * 0.0053 + outputAudioSeconds / 60 * 0.0315
        }
    }

    init() {
        loadAPIKey()
    }

    func toggle() async {
        if isRunning { await stop() } else { await start() }
    }

    func refreshApplications() async {
        do {
            availableApplications = try await SystemAudioCapture.availableApplications()
            if let selectedBundleIdentifier,
               !availableApplications.contains(where: { $0.bundleIdentifier == selectedBundleIdentifier }) {
                self.selectedBundleIdentifier = nil
            }
        } catch {
            errorMessage = "Could not list audio applications: \(error.localizedDescription)"
        }
    }

    private func start() async {
        errorMessage = nil
        sourceTranscript = ""
        outputTranscript = ""
        inputLevel = 0
        capturedChunks = 0
        capturedBytes = 0
        inputAudioSeconds = 0
        outputAudioSeconds = 0
        status = "Connecting…"

        do {
            try KeychainStore.set(apiKey, for: provider.rawValue)
        } catch {
            errorMessage = "Could not save the API key: \(error.localizedDescription)"
            status = "Ready"
            return
        }

        let session: TranslationSession = switch provider {
        case .openAI:
            OpenAITranslationSession(
                apiKey: apiKey,
                sourceTranscriptionEnabled: sourceTranscriptionEnabled
            )
        case .gemini:
            GeminiTranslationSession(
                apiKey: apiKey,
                sourceTranscriptionEnabled: sourceTranscriptionEnabled
            )
        }
        let capture = SystemAudioCapture()
        let player = AudioPlayer()
        let converter = PCMConverter(sampleRate: provider.inputSampleRate)
        let sendPump = AudioSendPump(session: session)
        let originalPlayer = OriginalAudioPlayer()
        let volumeState = self.volumeState
        let activeProvider = provider

        session.onAudio = { [weak self] audio in
            player.enqueue(audio)
            let seconds = Double(audio.count) / (24_000 * 2)
            Task { @MainActor in
                self?.outputAudioSeconds += seconds
                self?.status = "Interpreting"
            }
        }
        session.onSourceTranscript = { [weak self] text in
            Task { @MainActor in self?.sourceTranscript += text }
        }
        session.onOutputTranscript = { [weak self] text in
            Task { @MainActor in self?.outputTranscript += text }
        }
        session.onError = { [weak self] message in
            Task { @MainActor in self?.errorMessage = message }
        }
        capture.onAudio = { buffer in
            originalPlayer.enqueue(buffer, volume: volumeState.value)
            guard let data = converter.convert(buffer) else { return }
            let level = pcm16RMS(data)
            let seconds = Double(data.count) / (activeProvider.inputSampleRate * 2)
            Task { @MainActor [weak self] in
                self?.inputLevel = level
                self?.capturedChunks += 1
                self?.capturedBytes += data.count
                self?.inputAudioSeconds += seconds
            }
            sendPump.enqueue(data)
        }
        capture.onError = { [weak self] message in
            Task { @MainActor in self?.errorMessage = message }
        }

        do {
            try player.start()
            try await session.connect()
            try await capture.start(bundleIdentifier: selectedBundleIdentifier)
            self.session = session
            self.capture = capture
            self.player = player
            self.converter = converter
            self.sendPump = sendPump
            self.originalPlayer = originalPlayer
            isRunning = true
            status = "Listening"
        } catch {
            await session.close()
            await capture.stop()
            player.stop()
            originalPlayer.stop()
            sendPump.stop()
            errorMessage = error.localizedDescription
            status = "Ready"
        }
    }

    private func stop() async {
        status = "Stopping…"
        await capture?.stop()
        sendPump?.stop()
        originalPlayer?.stop()
        await session?.close()
        player?.stop()
        session = nil
        capture = nil
        player = nil
        converter = nil
        sendPump = nil
        originalPlayer = nil
        isRunning = false
        status = "Ready"
    }

    private func loadAPIKey() {
        do {
            apiKey = try KeychainStore.value(for: provider.rawValue) ?? ""
        } catch {
            apiKey = ""
            errorMessage = "Could not read the API key: \(error.localizedDescription)"
        }
    }
}

private final class LockedVolume: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Float

    init(value: Float) { storedValue = value }

    var value: Float {
        get { lock.withLock { storedValue } }
        set { lock.withLock { storedValue = newValue } }
    }
}

private func pcm16RMS(_ data: Data) -> Double {
    data.withUnsafeBytes { rawBuffer in
        let samples = rawBuffer.bindMemory(to: Int16.self)
        guard !samples.isEmpty else { return 0 }
        var sum = 0.0
        for sample in samples {
            let normalized = Double(sample) / Double(Int16.max)
            sum += normalized * normalized
        }
        return min(1, sqrt(sum / Double(samples.count)))
    }
}
