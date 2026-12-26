import Foundation

/// Safety limiter at the very end of the chain. Fully automatic: no settings.
///
/// The curves boost by up to about 6 dB (10 dB with a strong per-track correction), so loud
/// masters could go past full scale. Instead of turning everything down all the time, this
/// looks 2 ms ahead and lowers the level only around the peaks that would clip.
///
/// `process` runs on the audio thread: every buffer is allocated in `init`, and it takes no locks.
final class Limiter {
    static let ceiling: Float = 0.944          // -0.5 dBFS
    private static let size = 1024             // power of two, longer than 2 ms at 384 kHz
    private let mask = Limiter.size - 1
    private let lookahead: Int
    private let release: Float

    private let delayLeft: UnsafeMutablePointer<Float>
    private let delayRight: UnsafeMutablePointer<Float>
    private let held: UnsafeMutablePointer<Float>       // last `lookahead` gain values, for smoothing
    private let minValue: UnsafeMutablePointer<Float>   // sliding minimum: candidate gains...
    private let minIndex: UnsafeMutablePointer<Int>     // ...and the sample each came from
    private var head = 0
    private var tail = 0
    private var position = 0
    private var envelope: Float = 1
    private var sum: Double

    init(sampleRate: Double) {
        lookahead = max(2, min(Limiter.size - 1, Int(sampleRate * 0.002)))
        release = Float(1 - exp(-1 / (sampleRate * 0.15)))     // ~150 ms recovery
        delayLeft = Limiter.buffer(0)
        delayRight = Limiter.buffer(0)
        held = Limiter.buffer(1)
        minValue = Limiter.buffer(1)
        minIndex = UnsafeMutablePointer<Int>.allocate(capacity: Limiter.size)
        minIndex.initialize(repeating: 0, count: Limiter.size)
        sum = Double(lookahead)
    }

    deinit {
        delayLeft.deallocate()
        delayRight.deallocate()
        held.deallocate()
        minValue.deallocate()
        minIndex.deallocate()
    }

    private static func buffer(_ value: Float) -> UnsafeMutablePointer<Float> {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: size)
        p.initialize(repeating: value, count: size)
        return p
    }

    /// Audio thread. Applies volume, then limits both channels together, in place.
    func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?,
                 count: Int, volume: Float) {
        guard count > 0 else { return }
        for i in 0..<count {
            let l = left[i] * volume
            let r = right.map { $0[i] * volume } ?? l
            let peak = max(abs(l), abs(r))
            let needed: Float = peak > Limiter.ceiling ? Limiter.ceiling / peak : 1

            // Sliding minimum of the needed gain over the lookahead window.
            while tail > head && minValue[(tail - 1) & mask] >= needed { tail -= 1 }
            minValue[tail & mask] = needed
            minIndex[tail & mask] = position
            tail += 1
            if minIndex[head & mask] <= position - lookahead { head += 1 }
            let minimum = minValue[head & mask]

            // Instant drop, slow recovery, then averaged over the window so there are no steps.
            envelope = min(minimum, envelope + (1 - envelope) * release)
            sum += Double(envelope) - Double(held[(position - lookahead) & mask])
            held[position & mask] = envelope
            let gain = min(1, Float(sum / Double(lookahead)))

            delayLeft[position & mask] = l
            delayRight[position & mask] = r
            let out = (position - lookahead + 1) & mask
            left[i] = max(-Limiter.ceiling, min(Limiter.ceiling, delayLeft[out] * gain))
            right?[i] = max(-Limiter.ceiling, min(Limiter.ceiling, delayRight[out] * gain))
            position &+= 1
        }
    }
}
