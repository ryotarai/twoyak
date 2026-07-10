import AVFoundation

final class AudioPlayer: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!
    private let queue = DispatchQueue(label: "info.ryotarai.twoyak.playback")

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    func start() throws {
        try engine.start()
        node.play()
    }

    func enqueue(_ data: Data) {
        queue.async { [self] in
            let frames = AVAudioFrameCount(data.count / MemoryLayout<Int16>.size)
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
            buffer.frameLength = frames
            data.withUnsafeBytes { raw in
                guard let source = raw.baseAddress, let destination = buffer.audioBufferList.pointee.mBuffers.mData else { return }
                destination.copyMemory(from: source, byteCount: data.count)
            }
            node.scheduleBuffer(buffer)
        }
    }

    func stop() {
        node.stop()
        engine.stop()
    }
}
