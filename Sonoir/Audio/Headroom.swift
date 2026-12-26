import Foundation

// Estimate overlapping filter response on the control thread. Only intervene
// if the linked limiter actually attenuates by >1 dB for sustained periods.
struct Headroom {
    private var previous: (frames:UInt64, stressed:UInt64) = (0,0)
    private var pressure = 0
    private(set) var trim:Float = 0
    static func peak(_ gains:[Float], rate:Double) -> Double {
        let frequencies:[Double] = [32,64,125,250,500,1000,2000,4000,8000,16000]
        let coefficients = zip(frequencies,gains).map { f,g -> (Double,Double,Double) in
            let w = 2*Double.pi*f/rate
            return (cos(w),pow(sin(w)/2.8,2),pow(10,Double(g)/20))
        }
        var peak = 0.0
        for i in 0...120 {
            let w = 2*Double.pi*20*pow(2,Double(i)/12)/rate
            let c = cos(w), ss = sin(w)*sin(w)
            var db = 0.0
            for (center,alpha,gain) in coefficients {
                let x = (c-center)*(c-center), y = alpha*ss
                db += 10*log10((x+y*gain)/(x+y/gain))
            }
            peak = max(peak,db)
        }
        return peak
    }
    mutating func update(frames:UInt64, stressed:UInt64, gains:[Float], rate:Double, volume:Float) {
        defer { previous = (frames,stressed) }
        guard frames > previous.frames, stressed >= previous.stressed else { return }
        let fraction = Double(stressed-previous.stressed)/Double(frames-previous.frames)
        let risk = Self.peak(gains,rate:rate) + 20*log10(max(0.0001,Double(volume))) + 0.5
        pressure = fraction > 0.15 ? max(0,pressure)+1 : fraction < 0.02 ? min(0,pressure)-1 : 0
        if pressure >= 2 && risk > 0 {
            trim = min(3,trim+0.5)
            pressure = 0
        } else if pressure <= -4 || risk <= 0 {
            trim = max(0,trim-0.25)
            pressure = 0
        }
    }
    func apply(_ gains:[Float]) -> [Float] { gains.map { $0 > 0 ? max(0,$0-trim) : $0 } }
}
