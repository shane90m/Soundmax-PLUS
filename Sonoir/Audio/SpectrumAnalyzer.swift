import Foundation
import Accelerate

/// Measures the average energy of the incoming (pre-EQ) audio in the same 10 octave bands as the EQ.
///
/// The audio thread only copies samples into a ring buffer (SMOutput). All FFT work happens on a
/// background queue, so playback is never affected.
final class SpectrumAnalyzer {
    static let bandCenters: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    // FFT: 8192 points ≈ 5.9 Hz resolution at 48 kHz, enough to resolve the 32 Hz band.
    private let log2n: vDSP_Length = 13
    private let fftSize = 8192
    private let fftSetup: FFTSetup
    private var window: [Float]

    // Ring buffer written by the audio thread (single writer) and read by `queue` (single reader).
    private let capacity = 1 << 16          // ~1.4 s at 48 kHz
    let render = SMCreate()!
    private var scratch = [Float](repeating: 0, count: 65536)

    // Everything below is only touched on `queue`.
    private let queue = DispatchQueue(label: "SoundMax.SpectrumAnalyzer", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var scratchR = [Float](repeating:0,count:65536)
    private var pendingR = [Float]()
    private var pending: [Float] = []
    private var bandPower = [Double](repeating: 0, count: 10)
    private var frames = 0
    private var level = TrackLevel()
    private var recording:RecordingMeter?
    private var bins64=[Int]()
    func captureRecording(_ enable:Bool) {
        queue.sync {
            resetLocked()
            recording=enable ? RecordingMeter(sampleRate) : nil
        }
    }
    func recordingSnapshot()->RecordingProfile? {
        queue.sync { drain(); return recording?.snapshot() }
    }
    var trackCut:Float { queue.sync { level.reduction } }
    private var sampleRate: Double = 48_000
    private var bandBins: [Range<Int>] = []

    init() {
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        computeBandBins()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.2, repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.resume()
        self.timer = timer
    }

    deinit {
        timer?.cancel()
        vDSP_destroy_fftsetup(fftSetup)
        SMFree(render)
    }

    // MARK: - Control (any thread)

    /// When false, the audio thread skips copying entirely.
    var isActive: Bool {
        get { SMAnalysisEnabled(render) }
        set { SMEnableAnalysis(render, newValue) }
    }

    func setSampleRate(_ rate: Double) {
        queue.sync {
            guard rate > 0, rate != self.sampleRate else { return }
            self.sampleRate = rate
            self.computeBandBins()
            self.resetLocked()
        }
    }

    /// Start a fresh measurement (e.g. new track).
    func reset() {
        queue.sync { resetLocked() }
    }

    /// Average level per band in dB (relative units), plus how many non-silent FFT frames went in.
    func snapshot() -> (levels: [Float], frames: Int) {
        queue.sync {
            drain()
            let levels = bandPower.map { power -> Float in
                let avg = frames > 0 ? power / Double(frames) : 0
                return Float(10 * log10(avg + 1e-20))
            }
            return (levels, Int(Double(frames) * Double(fftSize) * 6 / sampleRate))
        }
    }

    private func resetLocked() {
        _ = SMRead(render, nil, nil, Int32(capacity))
        pendingR.removeAll(keepingCapacity:true)
        pending.removeAll(keepingCapacity: true)
        bandPower = [Double](repeating: 0, count: 10)
        frames = 0
        level = TrackLevel()
        if recording != nil { recording=RecordingMeter(sampleRate) }
    }

    private func computeBandBins() {
        let binWidth = sampleRate / Double(fftSize)
        let half = fftSize / 2
        bins64=(0..<half).map { k in
            let f=Double(k)*binWidth
            return f>=20 && f<20480 ? min(63,Int(log2(f/20)*6.4)) : -1
        }
        bandBins = Self.bandCenters.map { center in
            let low = max(1, Int((center / 2.0.squareRoot()) / binWidth))
            let high = min(half - 1, Int((center * 2.0.squareRoot()) / binWidth))
            return low < half ? low..<max(low + 1, high + 1) : 0..<0
        }
    }

    private func drain() {
        let n = Int(SMRead(render, &scratch, &scratchR, Int32(capacity)))
        guard n > 0 else { return }
        pendingR.append(contentsOf:scratchR.prefix(n))
        pending.append(contentsOf: scratch.prefix(n))

        while pending.count >= fftSize {
            let left = Array(pending.prefix(fftSize)), right = Array(pendingR.prefix(fftSize))
            var l:Float = 0, r:Float = 0
            vDSP_measqv(left,1,&l,vDSP_Length(fftSize))
            vDSP_measqv(right,1,&r,vDSP_Length(fftSize))
            recording?.feed(left,right)
            if (l+r)*0.5 >= 1e-5 {
                level.add(Double(l+r)*0.5,seconds:Double(fftSize)/sampleRate)
                analyzeFrame(left)
                analyzeFrame(right)
                recording?.endFrame(fftSize)
                frames += 1
            }
            pendingR.removeFirst(fftSize)
            pending.removeFirst(fftSize)
        }
    }

    private func analyzeFrame(_ samples: [Float]) {
        var windowed = [Float](repeating: 0, count: fftSize)
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))

        let half = fftSize / 2
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var magnitudes = [Float](repeating: 0, count: half)

        real.withUnsafeMutableBufferPointer { realPtr in
            imag.withUnsafeMutableBufferPointer { imagPtr in
                var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                windowed.withUnsafeBufferPointer { inPtr in
                    inPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                magnitudes.withUnsafeMutableBufferPointer { magPtr in
                    vDSP_zvmags(&split, 1, magPtr.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }

        recording?.spectrum(magnitudes,map:bins64)
        for (band, bins) in bandBins.enumerated() {
            var sum: Double = 0
            for k in bins { sum += Double(magnitudes[k]) }
            bandPower[band] += sum * 0.5
        }
    }
}

