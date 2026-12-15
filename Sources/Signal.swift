import Foundation

/// Two independent EQ stages keep the actual Q of both filters, even on the same band.
struct EQChain: Equatable {
    var app = EQ.flat
    var appQ = EQ.flatQ
    var device = EQ.flat
    var deviceQ = EQ.flatQ
    var clean = false

    func sections(rate: Double) -> [[Double]] {
        var result: [[Double]] = []
        for (gains, widths) in [(app, appQ), (device, deviceQ)] {
            for i in 0..<EQ.bands where abs(gains[i]) >= 0.05 {
                result.append(EQ.coefficients(band: i, gainDB: Double(gains[i]), q: Double(widths[i]), fs: rate))
            }
        }
        return result
    }

    /// Compute on a curve change only, outside the callback. Manual trim and boost remain intentional.
    static func correction(_ coeff: [[Double]]) -> Float {
        guard !coeff.isEmpty else { return 1 }
        var maxPower = 1.0
        for i in 0...513 {
            let omega = i == 0 ? 0 : Double.pi * pow(2, Double(i - 513) / 48)
            let c = cos(omega), s = sin(omega), c2 = 2*c*c-1, s2 = 2*s*c
            var power = 1.0
            for k in coeff {
                let a = k[0]+k[1]*c+k[2]*c2, b = k[1]*s+k[2]*s2
                let d = 1+k[3]*c+k[4]*c2, e = k[3]*s+k[4]*s2
                power *= (a*a+b*b)/(d*d+e*e)
            }
            maxPower = max(maxPower, power)
        }
        return Float(1 / sqrt(maxPower))
    }
}

struct RenderSettings: Equatable {
    var gain: Float
    var balance: Float = 0
    var compressor = 0
    var chain = EQChain()
    var level = false
}

private struct Block {
    var gain: Float = 1
    var balance: Float = 0
    var comp = 0
    var level = false
    var clean = false
    var version: UInt32 = 0
    var count = 0
    var trim: Float = 1
    let coeff = UnsafeMutablePointer<Double>.allocate(capacity: 100)
}

/// Owned for the lifetime of one tap. All storage allocated before the first IOProc.
final class StereoEngine {
    private let blocks = UnsafeMutablePointer<Block>.allocate(capacity: 3)
    private let words = UnsafeMutablePointer<TiniWord>.allocate(capacity: 3)
    #if TINI_LIVE_TEST
    private let probeInput = UnsafeMutablePointer<TiniWord>.allocate(capacity: 1)
    func takeInputPeak() -> Float { Float(bitPattern: tini_swap(probeInput, 0)) }
    #endif
    private let history = UnsafeMutablePointer<Double>.allocate(capacity: 160)
    private let previous = UnsafeMutablePointer<Double>.allocate(capacity: 100)
    private let rate: Float
    private let fadeFrames: Int
    private let atk: Float, release: Float, recovery: Float
    private var writer: UInt32 = 0
    private var reader: UInt32 = 2
    private var last: RenderSettings?
    private var cached: [[Double]] = []
    private var correction: Float = 1
    private var version: UInt32 = 0
    private var oldCount = 0, fade = 0
    private var oldTrim: Float = 1
    private var envelope: Float = 0, reduction: Float = 1
    private var gain: Float = 1, balance: Float = 0
    private var initialized = false
    private var power: Float = 0, levelGain: Float = 1
    private let follow: Float, ease: Float

    init(rate: Double) {
        self.rate = Float(rate)
        follow = 1 - exp(-1 / (self.rate * 0.35))
        ease = 1 - exp(-1 / (self.rate * 1.2))
        fadeFrames = max(1, Int(rate * 0.012))
        atk = 1 - exp(-1 / (self.rate * 0.008))
        release = 1 - exp(-1 / (self.rate * 0.12))
        recovery = 1 - exp(-1 / (self.rate * 0.08))
        for i in 0..<3 {
            (blocks+i).initialize(to: Block())
            blocks[i].coeff.initialize(repeating: 0, count: 100)
            tini_init(words+i, i == 0 ? 1 : 0)
        }
        #if TINI_LIVE_TEST
        tini_init(probeInput, 0)
        #endif
        history.initialize(repeating: 0, count: 160)
        previous.initialize(repeating: 0, count: 100)
    }

    deinit {
        for i in 0..<3 { blocks[i].coeff.deallocate() }
        #if TINI_LIVE_TEST
        probeInput.deallocate()
        #endif
        blocks.deinitialize(count: 3)
        blocks.deallocate(); history.deallocate(); previous.deallocate(); words.deallocate()
    }

    // UI thread only. Multiple pending updates coalesce to the latest complete configuration.
    func publish(_ p: RenderSettings) {
        guard p != last else { return }
        if p.chain != last?.chain {
            cached = p.chain.sections(rate: Double(rate))
            correction = p.chain.clean ? EQChain.correction(cached) : 1
            version &+= 1
        }
        last = p
        let i = Int(writer)
        blocks[i].gain = p.gain
        blocks[i].balance = max(-1, min(1, p.balance))
        blocks[i].comp = max(0, min(3, p.compressor))
        blocks[i].clean = p.chain.clean
        blocks[i].level = p.level
        blocks[i].version = version
        blocks[i].count = cached.count
        blocks[i].trim = correction
        for (j,k) in cached.enumerated() {
            for n in 0..<5 { blocks[i].coeff[5*j+n] = k[n] }
        }
        writer = tini_swap(words, writer | 4) & 3
    }

    func takePeak() -> Float { Float(bitPattern: tini_swap(words+1, 0)) }
    func takeLimited() -> Bool { tini_swap(words+2, 0) != 0 }
    func meter(_ peak: Float) { tini_peak(words+1, peak.bitPattern) }

    @inline(__always) private func eq(_ x: Float, _ coeff: UnsafeMutablePointer<Double>,
                                     _ n: Int, _ h: UnsafeMutablePointer<Double>) -> Float {
        var v = Double(x)
        for j in 0..<n {
            let c = coeff + j*5, z = h + j*2
            let y = c[0]*v + z[0]
            z[0] = c[1]*v - c[3]*y + z[1]
            z[1] = c[2]*v - c[4]*y
            v = y
        }
        return Float(v)
    }

    /// Input is deinterleaved in preallocated scratch memory. Only the audio thread touches filter history.
    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, frames: Int, au: AUProcessor? = nil) {
        guard frames > 0 else { return }
        #if TINI_LIVE_TEST
        var inputPeak: Float = 0
        for i in 0..<frames { inputPeak = max(inputPeak, abs(l[i]), abs(r[i])) }
        tini_peak(probeInput, inputPeak.bitPattern)
        #endif
        if fade == 0 && tini_read(words) & 4 != 0 {
            let old = blocks[Int(reader)]
            // Save the old coefficients before returning the slot to the writer.
            previous.update(from: old.coeff, count: old.count*5)
            reader = tini_swap(words, reader) & 3
            let new = blocks[Int(reader)]
            if !initialized {
                gain = new.gain; balance = new.balance; initialized = true
            } else if old.version != new.version {
                oldCount = old.count; oldTrim = old.trim
                (history+80).update(from: history, count: 80)
                history.update(repeating: 0, count: 80)
                fade = fadeFrames
            }
        }
        let b = blocks[Int(reader)]
        let filtering = b.count > 0 || fade > 0
        if filtering {
            for i in 0..<frames {
                if !l[i].isFinite { l[i] = 0 }
                if !r[i].isFinite { r[i] = 0 }
                let a = eq(l[i], b.coeff, b.count, history) * b.trim
                let c = eq(r[i], b.coeff, b.count, history+40) * b.trim
                if fade > 0 {
                    let t = Float(fade) / Float(fadeFrames)
                    l[i] = a*(1-t) + eq(l[i], previous, oldCount, history+80)*oldTrim*t
                    r[i] = c*(1-t) + eq(r[i], previous, oldCount, history+120)*oldTrim*t
                    fade -= 1
                } else { l[i] = a; r[i] = c }
            }
        }
        au?.processRT(left: l, right: r, frames: frames)
        // Cap ramps at 5 ms, even with long audio buffers.
        let ramp = min(frames, max(1, Int(rate * 0.005)))
        let step = (b.gain-gain)/Float(ramp), panStep = (b.balance-balance)/Float(ramp)
        let limit = filtering || gain > 1 || b.gain > 1 || b.comp > 0 || au != nil
        let (threshold, ratio, makeup) = Compressor.params(b.comp)
        var peak: Float = 0, limited = false
        if b.comp == 0 { envelope = 0 }
        if !b.clean { reduction = 1 }
        for i in 0..<frames {
            var x = l[i].isFinite ? l[i] : 0, y = r[i].isFinite ? r[i] : 0
            if b.comp > 0 {
                let a = max(abs(x),abs(y))
                envelope += (a > envelope ? atk : release)*(a-envelope)
                let g = envelope > threshold ? pow(envelope/threshold, ratio-1)*makeup : makeup
                x *= g; y *= g
            }
            // Per-app RMS leveling only attenuates; hand-set faders and ducking remain downstream.
            if b.level {
                let energy = 0.5*(x*x+y*y)
                power += follow*(min(energy,1e6)-power)
                let target: Float = max(0.25,min(1,0.126/sqrt(max(power,0.000001))))
                levelGain += (target < levelGain ? follow : ease)*(target-levelGain)
            } else if levelGain < 0.9999 {
                power = 0; levelGain += atk*(1-levelGain)
            } else { power = 0; levelGain = 1 }
            x *= gain * levelGain * (1-max(0,balance)); y *= gain * levelGain * (1+min(0,balance))
            let m = max(abs(x),abs(y))
            if b.clean {
                reduction += (1-reduction)*recovery
                if m*reduction > Limiter.ceiling { reduction = Limiter.ceiling/m }
                if reduction < 0.999 { limited = true }
                x *= reduction; y *= reduction
            } else if limit {
                if m > Limiter.knee { limited = true }
                x = Limiter.soft(x); y = Limiter.soft(y)
            } else {
                x = max(-1,min(1,x)); y = max(-1,min(1,y))
            }
            l[i] = x; r[i] = y
            peak = max(peak,abs(x),abs(y))
            if i < ramp {
                gain += step; balance += panStep
                if i+1 == ramp { gain = b.gain; balance = b.balance }
            }
        }
        meter(peak)
        if limited { _ = tini_swap(words+2,1) }
    }
}
