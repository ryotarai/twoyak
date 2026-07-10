@preconcurrency import AVFoundation

final class PCMConverter: @unchecked Sendable {
    private let outputFormat: AVAudioFormat

    init(sampleRate: Double) {
        outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)!
    }

    func convert(_ input: AVAudioPCMBuffer) -> Data? {
        guard let converter = AVAudioConverter(from: input.format, to: outputFormat) else { return nil }
        let ratio = outputFormat.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        let inputState = InputState()
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if inputState.supplied {
                state.pointee = .endOfStream
                return nil
            }
            inputState.supplied = true
            state.pointee = .haveData
            return input
        }
        guard status != .error, error == nil else { return nil }
        let byteCount = Int(output.frameLength) * Int(output.format.streamDescription.pointee.mBytesPerFrame)
        guard let bytes = output.audioBufferList.pointee.mBuffers.mData else { return nil }
        return Data(bytes: bytes, count: byteCount)
    }

    private final class InputState: @unchecked Sendable {
        var supplied = false
    }
}
