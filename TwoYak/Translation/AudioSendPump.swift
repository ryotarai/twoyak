import Foundation

final class AudioSendPump: @unchecked Sendable {
    private let continuation: AsyncStream<Data>.Continuation
    private let task: Task<Void, Never>

    init(session: TranslationSession) {
        let (stream, continuation) = AsyncStream<Data>.makeStream(
            bufferingPolicy: .bufferingNewest(20)
        )
        self.continuation = continuation
        self.task = Task {
            for await audio in stream {
                guard !Task.isCancelled else { break }
                await session.send(audio: audio)
            }
        }
    }

    func enqueue(_ audio: Data) {
        continuation.yield(audio)
    }

    func stop() {
        continuation.finish()
        task.cancel()
    }
}
