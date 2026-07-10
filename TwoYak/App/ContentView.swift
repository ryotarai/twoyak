import SwiftUI

struct ContentView: View {
    @ObservedObject var model: TranslationViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            transcript
            Divider()
            controls
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task { await model.refreshApplications() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.and.person.filled")
                .font(.system(size: 26))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("TwoYak").font(.title2.bold())
                Text("Live system-audio interpreter")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Circle()
                .fill(model.isRunning ? .green : .secondary.opacity(0.35))
                .frame(width: 9, height: 9)
            Text(model.status)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(20)
    }

    private var transcript: some View {
        HStack(spacing: 0) {
            transcriptColumn(title: "Source", text: model.sourceTranscript)
            Divider()
            transcriptColumn(title: "Japanese", text: model.outputTranscript)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func transcriptColumn(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased())
                .font(.caption.bold()).foregroundStyle(.secondary)
            ScrollView {
                Text(text.isEmpty ? "Waiting for speech…" : text)
                    .foregroundStyle(text.isEmpty ? .tertiary : .primary)
                    .font(.system(size: 17, weight: .regular, design: .rounded))
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "waveform")
                    .foregroundStyle(model.inputLevel > 0.001 ? .green : .secondary)
                ProgressView(value: min(1, model.inputLevel * 8))
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 220)
                Text(inputLevelLabel)
                    .font(.caption.monospacedDigit())
                    .frame(width: 64, alignment: .trailing)
                Text("\(model.capturedChunks) chunks · \(formattedBytes)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(estimatedCostLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("Estimated paid-tier API cost for this session")
                Text(model.capturedChunks == 0 && model.isRunning ? "No PCM received" : "System audio input")
                    .font(.caption)
                    .foregroundStyle(model.capturedChunks == 0 && model.isRunning ? .orange : .secondary)
            }
            HStack(spacing: 12) {
                Picker("Audio source", selection: $model.selectedBundleIdentifier) {
                    Text("All system audio").tag(String?.none)
                    ForEach(model.availableApplications) { application in
                        Text(application.name).tag(Optional(application.bundleIdentifier))
                    }
                }
                .frame(width: 250)
                .disabled(model.isRunning)
                Button {
                    Task { await model.refreshApplications() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh running applications")
                .disabled(model.isRunning)
                Spacer()
            }
            HStack(spacing: 12) {
                Image(systemName: "speaker.wave.1")
                    .foregroundStyle(.secondary)
                Text("Original audio")
                    .font(.callout)
                Slider(value: $model.originalVolume, in: 0...1)
                    .frame(maxWidth: 260)
                Text("\(Int((model.originalVolume * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 42, alignment: .trailing)
                Spacer()
            }
            HStack(spacing: 12) {
                Toggle("Source transcript", isOn: $model.sourceTranscriptionEnabled)
                    .toggleStyle(.switch)
                    .disabled(model.isRunning)
                Text("Adds source-language transcription and may increase API cost")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            HStack(spacing: 12) {
                Picker("Provider", selection: $model.provider) {
                    ForEach(TranslationProvider.allCases) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
                .frame(width: 210)
                SecureField("API key (saved in Keychain)", text: $model.apiKey)
                    .textFieldStyle(.roundedBorder)
                Button(model.isRunning ? "Stop" : "Start interpreting") {
                    Task { await model.toggle() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.isRunning && model.apiKey.isEmpty)
            }
            if let error = model.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
    }

    private var inputLevelLabel: String {
        guard model.inputLevel > 0 else { return "−∞ dB" }
        return String(format: "%.0f dB", 20 * log10(model.inputLevel))
    }

    private var formattedBytes: String {
        ByteCountFormatter.string(fromByteCount: Int64(model.capturedBytes), countStyle: .memory)
    }

    private var estimatedCostLabel: String {
        String(format: "Est. $%.4f", model.estimatedCostUSD)
    }
}
