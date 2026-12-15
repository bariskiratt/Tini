import AppKit
import CoreAudio
import SwiftUI
import Accelerate

/// Device snapshots never change explicit routes, timed mutes or a user's mute choice.
struct DeviceMemory: Codable {
    var enabled = false
    var snapshots: [String: [String: AppSetting]] = [:]
    var bindings: [String: String] = [:]
    var onCall: String?

    static func merge(_ source: [String: AppSetting], into current: [String: AppSetting]) -> [String: AppSetting] {
        var result = source
        for key in Set(source.keys).union(current.keys) {
            let old = current[key] ?? AppSetting()
            if old.deviceUID != nil { result[key] = old; continue }
            var next = source[key] ?? AppSetting()
            next.muted = old.muted
            next.deviceUID = nil
            result[key] = next == AppSetting() ? nil : next
        }
        return result
    }
}

/// The audio thread fills one window, then hands it to the panel via an atomic flag.
/// FFT, windowing and smoothing all happen at display rate outside Core Audio.
final class SpectrumProbe {
    static let n = 2048, bands = 28
    private let flag = UnsafeMutablePointer<TiniWord>.allocate(capacity: 1)
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: n)
    private var offset = 0
    private let fft = vDSP_create_fftsetup(11, FFTRadix(kFFTRadix2))
    private var window = [Float](repeating:0, count:n)
    init() {
        tini_init(flag,0)
        samples.initialize(repeating:0,count:Self.n)
        vDSP_hann_window(&window, vDSP_Length(Self.n), Int32(vDSP_HANN_NORM))
    }
    deinit {
        if let fft { vDSP_destroy_fftsetup(fft) }
        samples.deallocate(); flag.deallocate()
    }
    func push(_ p: UnsafePointer<Float>, frames: Int, stride: Int, right: UnsafePointer<Float>? = nil) {
        guard frames > 0, stride > 0, tini_read(flag) == 0 else { return }
        let count = min(Self.n-offset,frames)
        for i in 0..<count {
            let l = p[i*stride], r = right?[i*stride] ?? l
            let x = (l+r)*0.5
            samples[offset+i] = x.isFinite ? x : 0
        }
        offset += count
        if offset == Self.n { offset = 0; _ = tini_swap(flag,1) }
    }

    func read(rate: Double) -> [Float]? {
        guard tini_read(flag) == 1, let fft else { return nil }
        let n = Self.n
        var re = [Float](repeating:0,count:n), im = re
        vDSP_vmul(samples,1,window,1,&re,1,vDSP_Length(n))
        _ = tini_swap(flag,0)
        re.withUnsafeMutableBufferPointer { a in
            im.withUnsafeMutableBufferPointer { b in
                var split = DSPSplitComplex(realp:a.baseAddress!, imagp:b.baseAddress!)
                vDSP_fft_zip(fft,&split,1,11,FFTDirection(FFT_FORWARD))
            }
        }
        var out = [Float](repeating:0,count:Self.bands)
        let ceiling = min(20000, rate/2)
        for i in 1..<(n/2) {
            let f = Double(i)*rate/Double(n)
            if f > ceiling { break }
            let k = max(0,min(Self.bands-1,Int(log(f/32)/log(ceiling/32)*Double(Self.bands))))
            let power = (re[i]*re[i]+im[i]*im[i])*16/Float(n*n)
            out[k] = max(out[k], min(1,(10*log10(max(1e-8,power))+66)/66))
        }
        return out
    }
}

struct SpectrumStrip: View {
    let values: [Float]
    var body: some View {
        HStack(spacing:8) {
            Text("32 Hz")
            Canvas { ctx, size in
                let dx = size.width/CGFloat(SpectrumProbe.bands)
                for i in 0..<SpectrumProbe.bands {
                    let level = i < values.count ? CGFloat(values[i]) : 0
                    let h = max(2,size.height*level)
                    let rect = CGRect(x:CGFloat(i)*dx+1.5,y:size.height-h,width:max(1,dx-3),height:h)
                    ctx.fill(Path(roundedRect:rect,cornerRadius:2),with:.color(Palette.accent.opacity(0.34+0.66*level)))
                }
            }
            Text("20 kHz")
        }
        .font(.system(size:T.micro,design:.rounded)).foregroundStyle(.secondary)
        .frame(height:26).padding(.horizontal,12).padding(.vertical,6)
        .accessibilityElement(children:.ignore).accessibilityLabel(L("Frekans spektrumu"))
    }
}

@MainActor
extension Mixer {
    func automationMenu(calls: Bool) -> PopupItem {
        let current = calls ? memory.onCall : currentOutputUID.flatMap { memory.bindings[$0] }
        var items: [PopupItem] = [
            .item(title:L("Otomasyon kapalı"),checked:current == nil) { self.bindProfile(nil,calls:calls) }
        ]
        if profiles.isEmpty {
            items.append(.item(title:L("Önce Profiller’den bir düzen kaydet"),disabled:true) {})
        }
        for profile in profiles {
            items.append(.item(title:profile.name,checked:current == profile.name) {
                self.bindProfile(profile.name,calls:calls)
            })
        }
        let device = device(currentOutputUID)?.name ?? L("Çıkış")
        return .submenu(title:calls ? L("Görüşme sırasında") : Lf("%@ seçildiğinde",device),items:items)
    }

    func spotifyScroll(_ delta: CGFloat) -> Int {
        let id = NowPlaying.spotifyID
        var amount = setting(id).gain
        let limit = max(1,amount)
        amount = max(0,min(limit, amount+Float(delta)))
        update(id) { $0.gain = amount }
        return Int((amount*100).rounded())
    }
}
