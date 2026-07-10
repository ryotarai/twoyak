@preconcurrency import AVFoundation

final class OriginalAudioPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "info.ryotarai.twoyak.original-playback", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var currentFormat: AVAudioFormat?

    func enqueue(_ source: AVAudioPCMBuffer, volume: Float) {
        guard let copy = Self.copy(source) else { return }
        queue.async { [weak self] in
            self?.schedule(copy, volume: volume)
        }
    }

    func stop() {
        queue.sync {
            node?.stop()
            engine?.stop()
            node = nil
            engine = nil
            currentFormat = nil
        }
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, volume: Float) {
        guard let playableBuffer = Self.makePlayable(buffer) else { return }
        do {
            if currentFormat != playableBuffer.format {
                node?.stop()
                engine?.stop()
                let engine = AVAudioEngine()
                let node = AVAudioPlayerNode()
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: playableBuffer.format)
                try engine.start()
                node.play()
                self.engine = engine
                self.node = node
                currentFormat = playableBuffer.format
            }
            node?.volume = max(0, min(1, volume))
            node?.scheduleBuffer(playableBuffer)
        } catch {
            // Capture remains active; the view model reports capture/API errors separately.
        }
    }

    private static func makePlayable(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let channelCount = min(max(source.format.channelCount, 1), 2)
        guard source.format.sampleRate > 0,
              let targetFormat = AVAudioFormat(
                standardFormatWithSampleRate: source.format.sampleRate,
                channels: channelCount
              ) else { return nil }

        if source.format == targetFormat { return source }
        guard let converter = AVAudioConverter(from: source.format, to: targetFormat) else { return nil }
        let ratio = targetFormat.sampleRate / source.format.sampleRate
        let capacity = AVAudioFrameCount((Double(source.frameLength) * ratio).rounded(.up)) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
        let inputState = ConverterInputState()
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, state in
            if inputState.supplied {
                state.pointee = .endOfStream
                return nil
            }
            inputState.supplied = true
            state.pointee = .haveData
            return source
        }
        guard status != .error, conversionError == nil, output.frameLength > 0 else { return nil }
        return output
    }

    private static func copy(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let destination = AVAudioPCMBuffer(
            pcmFormat: source.format,
            frameCapacity: source.frameLength
        ) else { return nil }
        destination.frameLength = source.frameLength
        let sourceBuffers = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let destinationBuffers = UnsafeMutableAudioBufferListPointer(destination.mutableAudioBufferList)
        guard sourceBuffers.count == destinationBuffers.count else { return nil }
        for index in sourceBuffers.indices {
            guard let sourceData = sourceBuffers[index].mData,
                  let destinationData = destinationBuffers[index].mData else { continue }
            let byteCount = Int(sourceBuffers[index].mDataByteSize)
            destinationData.copyMemory(from: sourceData, byteCount: byteCount)
            destinationBuffers[index].mDataByteSize = sourceBuffers[index].mDataByteSize
        }
        return destination
    }

    private final class ConverterInputState: @unchecked Sendable {
        var supplied = false
    }
}
