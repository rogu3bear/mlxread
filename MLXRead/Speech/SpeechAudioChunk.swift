import Foundation

/// A contiguous run of mono PCM samples produced by a speech engine.
struct SpeechAudioChunk: Sendable {
    /// Mono float32 samples in [-1, 1].
    let samples: [Float]
    /// Authoritative sample rate for these samples.
    let sampleRate: Double
    /// Monotonic index within the generation, starting at 0.
    let index: Int

    var duration: TimeInterval {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / sampleRate
    }
}

/// Delay each gap until the next nonempty audio arrives. Only two sizes of
/// silence are needed per generation, even for thousands of paragraphs.
struct SpeechChunkSequence {
    let sampleRate: Double
    let pauseScale: Double
    private var buffers: [Int: [Float]] = [:]
    private var pending: ChunkPause = .none
    private var index = 0

    init(sampleRate: Double, pauseScale: Double = 1) {
        self.sampleRate = sampleRate
        self.pauseScale = pauseScale
    }

    mutating func finishPiece(_ pause: ChunkPause) {
        if index > 0 && pause.seconds > pending.seconds { pending = pause }
    }

    mutating func append(_ samples: [Float], emit: (SpeechAudioChunk) -> Void) {
        guard !samples.isEmpty else { return }
        let frames = Int((pending.seconds * pauseScale * sampleRate).rounded())
        if frames > 0 {
            if buffers[frames] == nil { buffers[frames] = Array(repeating: 0, count: frames) }
            if let silence = buffers[frames] {
                emit(SpeechAudioChunk(samples: silence, sampleRate: sampleRate, index: index))
                index += 1
            }
        }
        pending = .none
        emit(SpeechAudioChunk(samples: samples, sampleRate: sampleRate, index: index))
        index += 1
    }
}
