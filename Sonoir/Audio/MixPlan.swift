import Foundation

// One output plan. No changes to the curve, fingerprint or speaker's hardware level.
struct MixPlan {
    var bands:[Float]
    var gain:Float
    var reserve:Float = 0
    var match:Float = 0
    static func make(_ base:[Float], volume:Float, rate:Double, speaker:Bool,
                     compensate:Bool, match:Float, protect:Bool) -> MixPlan {
        var b=base
        // Gentle ten-band approximation for MR4, deliberately omit sub-bass lift.
        // Based on measurements.spinorama.org/speakers/Edifier%20MR4/ASR/index_asr_eq.html
        if speaker {
            let offset:[Float]=[0,0,-0.3,0,-0.5,0,0,0.7,0,-1.2]
            for i in b.indices { b[i]+=offset[i] }
            b[0]=min(b[0],0)
        }
        if compensate {
            // Slider position is an attenuation proxy, not a calibrated SPL reading.
            let amount=min(1,max(0,-20*log10(max(volume,0.001))/22))
            let shape:[Float]=[0,1.6,1,0.4,0,0,0,0,0.4,0.6]
            for i in b.indices {
                let remaining=max(0,(i<4 ? Float(5) : 3)-b[i])
                b[i]+=min(remaining,shape[i]*amount)
            }
        }
        b=b.map {min(12,max(-12,$0))}
        let risk=Float(Headroom.peak(b,rate:rate))+20*log10(max(volume,0.00001))
        let reserve:Float=protect ? min(4,max(0,risk-2)*0.65) : 0
        // Share attenuation between normalisation and headroom, never stack both.
        let cut=max(reserve,min(4,max(0,match)))
        return MixPlan(bands:b,gain:volume*pow(10,-cut/20),reserve:reserve,match:cut-reserve)
    }
}

// Gated stereo energy estimator on the spectrum queue. Freeze after 40 active seconds.
// This is an approximate track level matcher, not a LUFS meter or a compressor.
struct TrackLevel {
    private var energy=0.0, seconds=0.0
    mutating func add(_ power:Double, seconds span:Double) {
        guard power.isFinite, power>=0.0001, seconds<40, span>0 else {return}
        let length=min(span,40-seconds)
        seconds+=length
        energy+=power*length
    }
    var reduction:Float {
        guard seconds>=11.99 else {return 0}
        return Float(min(4,max(0,10*log10(energy/seconds)+16)))
    }
}
