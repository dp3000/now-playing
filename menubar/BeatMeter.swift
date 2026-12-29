import Foundation
import simd

// Five parallel band-pass filters. Only the first five lanes represent bars.
// State belongs to the audio callback. No audio buffers leave that callback.
struct BeatMeter {
    typealias Levels = SIMD8<Float>
    private let window: Int
    private var gain = Levels.zero
    private var feedback1 = Levels.zero
    private var feedback2 = Levels.zero
    private var x1: Float = 0, x2: Float = 0
    private var y1 = Levels.zero, y2 = Levels.zero
    private var power = Levels.zero
    private var count = 0
    private var average = Levels.zero
    private var peaks = Levels.zero
    private var lastBass: Float = 0
    private var pulse: Float = 0
    private var cooldown = 0

    init(sampleRate: Double) {
        window = max(1, Int(sampleRate / 100)) // 10 ms regardless of device buffer size
        for (index, frequency) in [75.0, 240, 800, 2500, 8000].enumerated() {
            let angle = 2 * Double.pi * min(frequency / sampleRate, 0.43)
            let alpha = sin(angle) / 2
            gain[index] = Float(alpha / (1 + alpha))
            feedback1[index] = Float(2 * cos(angle) / (1 + alpha))
            feedback2[index] = Float((alpha - 1) / (1 + alpha))
        }
    }

    // Preserve short drum hits even when a callback spans several windows.
    mutating func consume(_ samples: UnsafeBufferPointer<Float>) -> Levels? {
        var result: Levels?
        for sample in samples {
            let x = sample.isFinite ? min(1, max(-1, sample)) : 0
            let y = gain * (x - x2) + feedback1 * y1 + feedback2 * y2
            x2 = x1
            x1 = x
            y2 = y1
            y1 = y
            power += y * y
            count += 1
            if count == window {
                let rms = (power / Float(window)).squareRoot()
                result = simd_max(result ?? .zero, measure(rms))
                count = 0
                power = .zero
            }
        }
        return result
    }

    private mutating func measure(_ rms: Levels) -> Levels {
        // Normalize against recent peaks, with a shared floor so quiet bands
        // and background noise don't turn into full-height bars.
        peaks = simd_max(rms, peaks * 0.994)
        let reference = simd_max(peaks, Levels(repeating: max(0.018, peaks.max() * 0.4)))
        let strength = simd_max(.zero, rms - 0.0005) / reference
        let attack = simd_max(.zero, (rms - average) / reference)

        // A bass onset accents all five bars. The short holdoff rejects
        // double triggers from a sustained kick without imposing a tempo.
        let bass = rms[0] + 0.45 * rms[1]
        let baseline = average[0] + 0.45 * average[1]
        pulse *= 0.88
        cooldown = max(0, cooldown - 1)
        if cooldown == 0, rms[0] > rms.max() * 0.28,
           bass > lastBass * 1.12, bass > baseline * 1.5 + 0.003 {
            pulse = min(1, (bass - baseline) * 1.8 / reference[0])
            cooldown = 14
        }
        lastBass = bass
        average += (rms - average) * 0.06
        let accent = Levels(0.42, 0.34, 0.21, 0.26, 0.16, 0, 0, 0) * pulse
        return simd_min(Levels(repeating: 1), strength * 0.55 + attack * 0.48 + accent)
    }
}
