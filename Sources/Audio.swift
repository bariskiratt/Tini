import AudioToolbox
import CoreAudio
import Foundation

// MARK: - Core Audio property helpers

extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    func addr(_ sel: AudioObjectPropertySelector,
              _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    func has(_ sel: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var a = addr(sel, scope)
        return AudioObjectHasProperty(self, &a)
    }

    func settable(_ sel: AudioObjectPropertySelector,
                  _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var a = addr(sel, scope)
        var ok: DarwinBoolean = false
        return AudioObjectIsPropertySettable(self, &a, &ok) == noErr && ok.boolValue
    }

    func get<T>(_ sel: AudioObjectPropertySelector,
                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default def: T) -> T {
        var a = addr(sel, scope)
        var size = UInt32(MemoryLayout<T>.size)
        var v = def
        let st = withUnsafeMutableBytes(of: &v) { AudioObjectGetPropertyData(self, &a, 0, nil, &size, $0.baseAddress!) }
        return st == noErr ? v : def
    }

    func ids(_ sel: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = addr(sel, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var arr = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(self, &a, 0, nil, &size, &arr) == noErr else { return [] }
        return arr
    }

    func string(_ sel: AudioObjectPropertySelector) -> String? {
        var a = addr(sel)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var s: Unmanaged<CFString>? = nil
        guard AudioObjectGetPropertyData(self, &a, 0, nil, &size, &s) == noErr else { return nil }
        return s?.takeRetainedValue() as String?
    }

    @discardableResult
    func set<T>(_ sel: AudioObjectPropertySelector,
                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: T) -> OSStatus {
        var a = addr(sel, scope)
        var v = value
        return withUnsafeBytes(of: &v) {
            AudioObjectSetPropertyData(self, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0.baseAddress!)
        }
    }
}

// MARK: - Devices

struct AudioDevice: Identifiable, Hashable {
    enum Kind: Hashable { case builtIn, bluetooth, display, usb, other }
    let id: AudioObjectID
    let uid: String
    let name: String
    var kind: Kind = .other

    /// SF Symbol that reads as this kind of device.
    func symbol(input: Bool = false) -> String {
        if input { return kind == .bluetooth ? "airpodspro" : "mic" }
        if name.localizedCaseInsensitiveContains("airpods") { return "airpodspro" }
        switch kind {
        case .builtIn: return "laptopcomputer"
        case .bluetooth: return "headphones"
        case .display: return "display"
        case .usb: return "hifispeaker"
        case .other: return "speaker.wave.2"
        }
    }
}

enum Devices {
    static let ourPrefix = "tini.tap."
    static let output = kAudioObjectPropertyScopeOutput
    static let input = kAudioObjectPropertyScopeInput

    static func list(_ scope: AudioObjectPropertyScope) -> [AudioDevice] {
        AudioObjectID.system.ids(kAudioHardwarePropertyDevices).compactMap { d in
            guard !d.ids(kAudioDevicePropertyStreams, scope).isEmpty,
                  let uid = d.string(kAudioDevicePropertyDeviceUID), !uid.hasPrefix(ourPrefix),
                  let name = d.string(kAudioObjectPropertyName) else { return nil }
            let t: UInt32 = d.get(kAudioDevicePropertyTransportType, default: UInt32(0))
            let kind: AudioDevice.Kind
            switch t {
            case kAudioDeviceTransportTypeBuiltIn: kind = .builtIn
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: kind = .bluetooth
            case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: kind = .display
            case kAudioDeviceTransportTypeUSB: kind = .usb
            default: kind = .other
            }
            return AudioDevice(id: d, uid: uid, name: name, kind: kind)
        }
    }

    // Default devices: output, input, and the one alerts / sound effects play on.
    static func get(_ sel: AudioObjectPropertySelector) -> AudioObjectID {
        AudioObjectID.system.get(sel, default: AudioObjectID(0))
    }
    static func set(_ sel: AudioObjectPropertySelector, _ id: AudioObjectID) {
        AudioObjectID.system.set(sel, kAudioObjectPropertyScopeGlobal, id)
    }

    /// nil when the device has no software volume (e.g. most HDMI outputs).
    static func volume(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Float? {
        guard id != 0, id.has(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope) else { return nil }
        return id.get(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope, default: Float(0))
    }

    static func canSetVolume(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        id != 0 && id.settable(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope)
    }

    static func setVolume(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope, _ v: Float) {
        id.set(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope, max(0, min(1, v)))
    }

    static func isMuted(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        id.get(kAudioDevicePropertyMute, scope, default: UInt32(0)) != 0
    }

    static func setMuted(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope, _ on: Bool) {
        id.set(kAudioDevicePropertyMute, scope, UInt32(on ? 1 : 0))
    }

    // Alert (sound effects) volume has no Core Audio property; the Standard Additions command reads/writes it.
    private static let readAlert = NSAppleScript(source: "alert volume of (get volume settings)")
    static func alertVolume() -> Float? {
        var err: NSDictionary?
        guard let r = readAlert?.executeAndReturnError(&err), err == nil else { return nil }
        return Float(r.int32Value) / 100
    }
    static func setAlertVolume(_ v: Float) {
        var err: NSDictionary?
        NSAppleScript(source: "set volume alert volume \(Int((max(0, min(1, v)) * 100).rounded()))")?.executeAndReturnError(&err)
    }
}

// MARK: - EQ (RBJ biquads: low shelf, 8 peaks, high shelf) + preamp

enum EQ {
    static let bands = 10
    static let freqs: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let labels = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static let maxDB: Float = 12
    static let maxPreamp: Float = 12
    static let flat = [Float](repeating: 0, count: bands)
    /// About one octave wide: neighbouring bands of an octave-spaced graphic EQ blend smoothly.
    static let defaultQ: Float = 1.4
    static let flatQ = [Float](repeating: defaultQ, count: bands)
    /// Bandwidth choices for the eight peak bands (shelves keep a fixed slope).
    static let qChoices: [(q: Float, name: String)] = [(0.7, "Geniş"), (1.4, "Orta"), (2.5, "Dar"), (4.0, "Çok dar")]
    static func isShelf(_ band: Int) -> Bool { band == 0 || band == bands - 1 }
    static func qName(_ q: Float) -> String { qChoices.min { abs($0.q - q) < abs($1.q - q) }?.name ?? "Orta" }

    struct Preset: Identifiable { let name: String; let gains: [Float]; var id: String { name } }
    static let flatName = "Düz (Kapalı)"
    static let presets: [Preset] = [
        Preset(name: flatName,      gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        Preset(name: "Bas+",        gains: [6, 6, 5, 3, 1, 0, 0, 0, 0, 0]),
        Preset(name: "Bas−",        gains: [-6, -6, -5, -3, -1, 0, 0, 0, 0, 0]),
        Preset(name: "Tiz+",        gains: [0, 0, 0, 0, 0, 0, 1, 3, 5, 6]),
        Preset(name: "Tiz−",        gains: [0, 0, 0, 0, 0, 0, -1, -3, -5, -6]),
        Preset(name: "Konuşma",     gains: [-6, -5, -3, -1, 1, 3, 4, 3, 1, 0]),
        Preset(name: "Canlı",       gains: [5, 4, 2, 0, -1, -1, 0, 2, 4, 5]),
        Preset(name: "Akustik",     gains: [3, 3, 2, 1, 1, 1, 2, 3, 3, 2]),
        Preset(name: "Laptop hoparlörü", gains: [-6, -3, 2, 3, 1, 0, 0, 1, 2, 1]),
    ]

    /// Acoustic AutoEQ headphone & speaker target-curve compensations (Harman target approximation, 10 bands).
    static let headphonePresets: [Preset] = [
        // Gentle listening preset, not a lab calibration. Kept separate from AutoEQ profiles.
        Preset(name: "AirPods Pro 3 · Dengeli", gains: [-1.5,-1,-0.5,0,0,0.5,1,0.5,-0.5,0.5]),
        Preset(name: "AirPods Pro (2. Nesil)",     gains: [-2.0, -1.5, -1.0, 0.0, 0.5, 0.5, 1.5, 1.0, -1.0, 2.0]),
        Preset(name: "AirPods Max",                gains: [-1.5, -1.0, -0.5, 0.0, 0.5, 1.0, 2.5, 2.0, -0.5, 1.5]),
        Preset(name: "AirPods (3. Nesil)",         gains: [4.5, 3.0, 0.5, -1.0, -0.5, 0.5, 1.5, 1.0, 0.5, 2.0]),
        Preset(name: "Sony WH-1000XM5",            gains: [-3.5, -4.0, -3.5, -1.5, 0.5, 1.0, 2.5, 1.5, 0.0, 1.5]),
        Preset(name: "Sony WH-1000XM4",            gains: [-4.5, -5.0, -4.0, -2.0, 0.5, 1.5, 2.5, 1.0, -0.5, 1.5]),
        Preset(name: "Bose QC Ultra",              gains: [-3.0, -2.5, -1.5, 0.0, 0.5, 1.0, 2.0, 1.0, -1.0, 1.0]),
        Preset(name: "Sennheiser HD 650",          gains: [4.0, 2.5, 0.0, -1.0, -0.5, 0.0, 0.5, 1.5, 1.5, 2.0]),
        Preset(name: "MacBook Pro (Dengeli)",      gains: [-3.0, -1.5, 1.0, 1.5, 0.5, 0.0, 0.5, 1.0, 1.5, 1.0]),
    ]

    static var allBuiltInPresets: [Preset] { presets + headphonePresets }

    static func presetName(_ g: [Float]) -> String {
        allBuiltInPresets.first { p in p.gains.count == g.count && zip(p.gains, g).allSatisfy { abs($0 - $1) < 0.05 } }?.name ?? "Özel"
    }

    static func isFlat(_ g: [Float]) -> Bool { g.allSatisfy { abs($0) < 0.05 } }

    /// dB → linear factor (preamp).
    static func linear(_ db: Float) -> Float { pow(10, db / 20) }

    /// Old saves had 5 bands at 60, 250, 1k, 4k, 12k Hz. Each new band takes the old curve's value at its own
    /// frequency, linearly interpolated on a log-frequency axis (ends held flat). Anything else becomes flat.
    static let oldFreqs: [Double] = [60, 250, 1000, 4000, 12000]
    static func migrate(_ old: [Float]) -> [Float] {
        if old.count == bands { return old }
        guard old.count == oldFreqs.count else { return flat }
        return freqs.map { f in
            if f <= oldFreqs[0] { return old[0] }
            if f >= oldFreqs[oldFreqs.count - 1] { return old[old.count - 1] }
            let i = oldFreqs.lastIndex { $0 <= f }!
            let t = log(f / oldFreqs[i]) / log(oldFreqs[i + 1] / oldFreqs[i])
            let v = Double(old[i]) + t * Double(old[i + 1] - old[i])
            return Float((v * 2).rounded() / 2)    // same 0.5 dB grid as the faders
        }
    }

    /// Normalised [b0, b1, b2, a1, a2] for one band.
    static func coefficients(band: Int, gainDB: Double, q: Double = Double(defaultQ), fs: Double) -> [Double] {
        let A = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * min(freqs[band], fs * 0.45) / fs
        let cs = cos(w0), sn = sin(w0)
        var b0, b1, b2, a0, a1, a2: Double
        if band == 0 || band == bands - 1 {
            let alpha = sn / 2 * 2.0.squareRoot()      // shelf slope S = 1
            let k = 2 * A.squareRoot() * alpha
            if band == 0 {
                b0 = A * ((A + 1) - (A - 1) * cs + k); b1 = 2 * A * ((A - 1) - (A + 1) * cs)
                b2 = A * ((A + 1) - (A - 1) * cs - k); a0 = (A + 1) + (A - 1) * cs + k
                a1 = -2 * ((A - 1) + (A + 1) * cs); a2 = (A + 1) + (A - 1) * cs - k
            } else {
                b0 = A * ((A + 1) + (A - 1) * cs + k); b1 = -2 * A * ((A - 1) + (A + 1) * cs)
                b2 = A * ((A + 1) + (A - 1) * cs - k); a0 = (A + 1) - (A - 1) * cs + k
                a1 = 2 * ((A - 1) - (A + 1) * cs); a2 = (A + 1) - (A - 1) * cs - k
            }
        } else {
            let alpha = sn / (2 * max(q, 0.1))
            b0 = 1 + alpha * A; b1 = -2 * cs; b2 = 1 - alpha * A
            a0 = 1 + alpha / A; a1 = -2 * cs; a2 = 1 - alpha / A
        }
        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    /// |H(f)| of the whole cascade times the preamp, used for the curve in the UI and by the self-test.
    static func magnitude(_ gains: [Float], q qs: [Float] = flatQ, preamp: Float = 0, at f: Double, fs: Double = 48000) -> Double {
        let w = 2 * Double.pi * f / fs
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        var m = Double(linear(preamp))
        for b in 0..<min(bands, gains.count, qs.count) where abs(gains[b]) > 0.01 {
            let k = coefficients(band: b, gainDB: Double(gains[b]), q: Double(qs[b]), fs: fs)
            let nr = k[0] + k[1] * c1 + k[2] * c2, ni = -(k[1] * s1 + k[2] * s2)
            let dr = 1 + k[3] * c1 + k[4] * c2, di = -(k[3] * s1 + k[4] * s2)
            m *= ((nr * nr + ni * ni) / (dr * dr + di * di)).squareRoot()
        }
        return m
    }
}

// MARK: - Soft limiter (stateless, no look-ahead)

/// Linear below the knee, then a tanh curve that approaches but never reaches full scale. The slope is 1 at the
/// knee, so there is no corner (a hard clip at ±1 would crackle with Overdrive 4×). Runs on the RT thread:
/// a plain function, no allocation, no state.
enum Limiter {
    static let knee: Float = 0.85
    static let ceiling: Float = 0.99
    @inline(__always) static func soft(_ y: Float) -> Float {
        let a = abs(y)
        guard a > 0.85 else { return y }
        let span: Float = 0.14   // ceiling - knee; slope is 1 at the knee and output stays ≤ 0.99 (< 1 in Float32)
        let out = 0.85 + span * tanh((a - 0.85) / span)
        return y < 0 ? -out : out
    }
}

// MARK: - Smart Compressor (RT-safe loudness maximizer / dynamic range compressor)

/// Stateless helper operating on a raw envelope scalar: lifts quiet speech/videos while taming peaks before the limiter.
enum Compressor {
    /// Strength 1 = Hafif, 2 = Orta, 3 = Güçlü.
    @inline(__always) static func params(_ level: Int) -> (thresh: Float, invRatio: Float, makeup: Float) {
        switch level {
        case 1: return (0.126, 1.0 / 2.5, 1.585)   // -18 dB, 2.5:1, +4.0 dB
        case 2: return (0.079, 1.0 / 3.5, 2.113)   // -22 dB, 3.5:1, +6.5 dB
        default: return (0.050, 1.0 / 5.0, 2.985)  // -26 dB, 5.0:1, +9.5 dB
        }
    }

    @inline(__always) static func process(_ x: Float, env: inout Float, level: Int, fs: Float) -> Float {
        let a = abs(x)
        let atk = 1.0 - exp(-1.0 / max(fs * 0.008, 1))
        let rel = 1.0 - exp(-1.0 / max(fs * 0.120, 1))
        env += (a > env ? atk : rel) * (a - env)
        let (th, invR, makeup) = params(level)
        guard env > th else { return x * makeup }
        let compressed = th * pow(env / th, invR)
        let gain = (compressed / max(env, 1e-6)) * makeup
        return x * gain
    }
}

// MARK: - One app's tap: capture its audio, apply EQ + AU + balance + compressor + gain, play to a device (or only meter it)

/// Scratch counters for the legacy tone test. Playback controls use StereoEngine's atomic mailbox.
final class AppTap {
    let state = UnsafeMutablePointer<Float>.allocate(capacity: 13)
    private var engine: StereoEngine?
    private(set) var spectrum: SpectrumProbe?
    private let auScratchL: UnsafeMutablePointer<Float>?
    private let auScratchR: UnsafeMutablePointer<Float>?
    let auProcessor: AUProcessor?
    let deviceUID: String?          // nil = meter-only tap (original audio keeps playing untouched)
    let objects: Set<AudioObjectID>
    private(set) var sampleRate: Double = 48000
    private var tapID = AudioObjectID(0)
    private var aggID = AudioObjectID(0)
    private var procID: AudioDeviceIOProcID?

    struct Failure: Error, Equatable, CustomStringConvertible {
        let step: String; let status: OSStatus
        var description: String { "\(step) failed (\(status))" }

        /// User-facing text in the UI language; the raw step/code only goes in the tooltip.
        var message: String {
            switch status {
            case OSStatus(kAudioHardwareBadObjectError), OSStatus(kAudioHardwareBadDeviceError):
                return L("Uygulama ya da cihaz bu sırada kapandı. Ses yeniden başlayınca Tını tekrar dener.")
            case OSStatus(kAudioDevicePermissionsError), OSStatus(kAudioHardwareIllegalOperationError):
                return L("Ses yakalama izni yok. Gizlilik ve Güvenlik › Ses Kaydı bölümünde Tını'yı aç.")
            default:
                switch step {
                case "aggregate", "ioproc", "start":
                    return L("Seçilen çıkış cihazı açılamadı. Başka bir cihaz seç ya da cihazı yeniden bağla.")
                default:
                    return L("Ses yakalanamadı. Tını'nın ses kaydı izni kapalı olabilir: Sistem Ayarları › Gizlilik ve Güvenlik.")
                }
            }
        }
        var code: String { "\(step) · \(status)" }
        /// Only permission problems get the "open System Settings" button.
        var isPermission: Bool {
            switch status {
            case OSStatus(kAudioDevicePermissionsError): return true
            case OSStatus(kAudioHardwareBadObjectError), OSStatus(kAudioHardwareBadDeviceError): return false
            default: return !["aggregate", "ioproc", "start"].contains(step)
            }
        }
    }

    /// `deviceUID == nil` creates a meter-only tap: unmuted, no output, used for level meters of untouched apps.
    /// `global == true` taps the whole system mix (meter only if `deviceUID == nil`, or real System EQ if `deviceUID != nil`).
    init(objects: Set<AudioObjectID>, deviceUID: String?, gain: Float, chain: EQChain = EQChain(),
         balance: Float = 0, compressor: Int = 0, level: Bool = false, auDescriptor: AUDescriptor? = nil, auParams: [UInt32: Float] = [:],
         global: Bool = false, excluding: [AudioObjectID] = [], spectrum: Bool = false) throws {
        self.objects = objects
        self.deviceUID = deviceUID
        state.initialize(repeating: 0, count: 13)
        let meterOnly = deviceUID == nil

        let desc = global ? CATapDescription(stereoGlobalTapButExcludeProcesses: excluding)
                          : CATapDescription(stereoMixdownOfProcesses: Array(objects))
        desc.uuid = UUID()
        desc.muteBehavior = meterOnly ? .unmuted : .mutedWhenTapped
        desc.isPrivate = true
        var st = AudioHardwareCreateProcessTap(desc, &tapID)
        guard st == noErr else {
            self.auProcessor = nil; self.auScratchL = nil; self.auScratchR = nil
            cleanup(); throw Failure(step: "tap", status: st)
        }

        let tapFormat: AudioStreamBasicDescription = tapID.get(kAudioTapPropertyFormat, default: AudioStreamBasicDescription())
        let tapChannels = max(Int(tapFormat.mChannelsPerFrame), 1)
        if tapFormat.mSampleRate > 0 { sampleRate = tapFormat.mSampleRate }

        var aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: meterOnly ? "Tını meter" : (global ? "Tını system" : "Tını tap"),
            kAudioAggregateDeviceUIDKey: Devices.ourPrefix + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        if let uid = deviceUID {
            aggDesc[kAudioAggregateDeviceMainSubDeviceKey] = uid
            aggDesc[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: uid]]
        }
        st = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID)
        guard st == noErr else {
            self.auProcessor = nil; self.auScratchL = nil; self.auScratchR = nil
            cleanup(); throw Failure(step: "aggregate", status: st)
        }
        // The IOProc runs at the aggregate's rate; EQ coefficients and AU must match it.
        let aggRate: Float64 = aggID.get(kAudioDevicePropertyNominalSampleRate, default: Float64(0))
        if aggRate > 0 { sampleRate = aggRate }
        let dsp = StereoEngine(rate: sampleRate)
        engine = dsp
        dsp.publish(RenderSettings(gain: gain, balance: balance, compressor: compressor, chain: chain, level: level))
        let analyzer = spectrum && meterOnly ? SpectrumProbe() : nil
        self.spectrum = analyzer
        if !meterOnly, let aud = auDescriptor {
            self.auProcessor = AUProcessor(descriptor: aud, sampleRate: sampleRate, params: auParams)
        } else { self.auProcessor = nil }
        func scratch() -> UnsafeMutablePointer<Float>? {
            guard !meterOnly else { return nil }
            let p = UnsafeMutablePointer<Float>.allocate(capacity: AUProcessor.maxFrames)
            p.initialize(repeating: 0, count: AUProcessor.maxFrames)
            return p
        }
        self.auScratchL = scratch()
        self.auScratchR = scratch()
        let s = state, au = auProcessor, sl = auScratchL, sr = auScratchR
        st = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { _, inData, _, outData, _ in
            AppTap.render(inData, outData, tapChannels, s, dsp, meterOnly, au, sl, sr, analyzer)
        }
        guard st == noErr else { cleanup(); throw Failure(step: "ioproc", status: st) }
        st = AudioDeviceStart(aggID, procID)
        guard st == noErr else { cleanup(); throw Failure(step: "start", status: st) }
    }

    func configure(_ p: RenderSettings) { engine?.publish(p) }
    func takePeak() -> Float { engine?.takePeak() ?? 0 }
    #if TINI_LIVE_TEST
    func takeInputPeak() -> Float { engine?.takeInputPeak() ?? 0 }
    #endif
    func takeLimited() -> Bool { engine?.takeLimited() ?? false }
    var rateChanged: Bool {
        guard aggID != 0 else { return false }
        let live: Float64 = aggID.get(kAudioDevicePropertyNominalSampleRate, default: 0)
        return live > 0 && abs(live - sampleRate) > 0.5
    }

    /// Real-time render: tap streams are the last input buffers. Meter-only taps just measure the peak.
    static func render(_ inData: UnsafePointer<AudioBufferList>,
                               _ outData: UnsafeMutablePointer<AudioBufferList>,
                               _ tapChannels: Int,
                               _ s: UnsafeMutablePointer<Float>,
                               _ dsp: StereoEngine,
                               _ meterOnly: Bool,
                               _ au: AUProcessor?,
                               _ auL: UnsafeMutablePointer<Float>?,
                               _ auR: UnsafeMutablePointer<Float>?, _ analyzer: SpectrumProbe? = nil) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
        let outs = UnsafeMutableAudioBufferListPointer(outData)
        for b in outs { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }

        // Find where the tap's buffers start (counted from the end).
        var first = ins.count, ch = 0
        while first > 0 && ch < tapChannels {
            first -= 1
            ch += Int(ins[first].mNumberChannels)
        }
        guard ch > 0 else { return }

        if meterOnly {
            if let analyzer, let left = ins[first].mData?.assumingMemoryBound(to:Float.self) {
                let stride = max(1,Int(ins[first].mNumberChannels))
                var frames = Int(ins[first].mDataByteSize)/(4*stride)
                var right: UnsafePointer<Float>?
                if stride > 1 { right = UnsafePointer(left+1) }
                else if first+1 < ins.count, let data = ins[first+1].mData {
                    frames = min(frames, Int(ins[first+1].mDataByteSize)/4)
                    right = UnsafePointer(data.assumingMemoryBound(to:Float.self))
                }
                analyzer.push(left,frames:frames,stride:stride,right:right)
            }
            var peak: Float = 0
            for bi in first..<ins.count {
                guard let d = ins[bi].mData?.assumingMemoryBound(to: Float.self) else { continue }
                let n = Int(ins[bi].mDataByteSize) / 4
                for i in 0..<n { let a = abs(d[i]); if a > peak { peak = a } }
            }
            dsp.meter(peak)
            return
        }

        // Helper to locate a tap input channel inside `ins`.
        func findInput(_ want: Int) -> (UnsafeMutablePointer<Float>, Int, Int, Int)? {
            var k = 0, bi = first
            while bi < ins.count {
                let n = Int(ins[bi].mNumberChannels)
                if want >= k, want < k + n, let d = ins[bi].mData?.assumingMemoryBound(to: Float.self) {
                    let iFrames = Int(ins[bi].mDataByteSize) / (4 * max(n, 1))
                    return (d, n, want - k, iFrames)
                }
                k += n; bi += 1
            }
            return nil
        }

        guard let sl = auL, let sr = auR, let left = findInput(0) else { return }
        guard let right = ch == 1 ? left : findInput(1) else { return }
        func destination(_ want: Int) -> (UnsafeMutablePointer<Float>, Int, Int)? {
            var k = 0
            for b in outs {
                let n = Int(b.mNumberChannels)
                if want >= k, want < k+n, let data = b.mData?.assumingMemoryBound(to: Float.self) {
                    return (data+(want-k), n, Int(b.mDataByteSize)/(4*n))
                }
                k += n
            }
            return nil
        }
        guard let dl = destination(0) else { return }
        let dr = destination(1)
        let total = min(left.3, right.3, dl.2, dr?.2 ?? dl.2)
        var start = 0
        while start < total {
            let frames = min(total-start, AUProcessor.maxFrames)
            for i in 0..<frames {
                sl[i] = left.0[(start+i)*left.1+left.2]
                sr[i] = right.0[(start+i)*right.1+right.2]
                s[2] += sl[i]*sl[i]
            }
            dsp.process(sl, sr, frames: frames, au: au)
            for i in 0..<frames {
                dl.0[(start+i)*dl.1] = sl[i]
                if let dr { dr.0[(start+i)*dr.1] = sr[i] }
                s[3] += sl[i]*sl[i]; s[12] += sr[i]*sr[i]
            }
            start += frames
        }
        s[4] += Float(total)
    }

    /// Stop order: stop → destroy IOProc → destroy aggregate → destroy tap.
    func stop() { cleanup() }

    private func cleanup() {
        if aggID != 0, let p = procID { AudioDeviceStop(aggID, p); AudioDeviceDestroyIOProcID(aggID, p) }
        procID = nil
        if aggID != 0 { AudioHardwareDestroyAggregateDevice(aggID); aggID = 0 }
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID); tapID = 0 }
    }

    deinit {
        cleanup()
        auScratchL?.deallocate()
        auScratchR?.deallocate()
        state.deallocate()
    }
}

// MARK: - Input level: an IOProc on the default input device that only measures the peak

/// Runs only while the panel is visible and only when microphone access is already granted (never prompts on its own).
final class InputMeter {
    let peak = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    /// Samples delivered by the IOProc (preallocated, written on the audio thread). Lets the self-test tell
    /// "no callbacks" apart from "callbacks with digital silence".
    let samples = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    let deviceID: AudioObjectID
    private var procID: AudioDeviceIOProcID?

    init?(device: AudioObjectID) {
        deviceID = device
        peak.initialize(to: 0)
        samples.initialize(to: 0)
        guard device != 0 else { return nil }
        let p = peak, c = samples
        var st = AudioDeviceCreateIOProcIDWithBlock(&procID, device, nil) { _, inData, _, _, _ in
            let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            var m = p[0]
            for b in ins {
                guard let d = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let n = Int(b.mDataByteSize) / 4
                c[0] += Double(n)
                for i in 0..<n { let a = abs(d[i]); if a > m { m = a } }
            }
            p[0] = m
        }
        guard st == noErr else { return nil }
        st = AudioDeviceStart(device, procID)
        guard st == noErr else { stop(); return nil }
    }

    func takePeak() -> Float { let v = peak[0]; peak[0] = 0; return v }

    func stop() {
        if let p = procID { AudioDeviceStop(deviceID, p); AudioDeviceDestroyIOProcID(deviceID, p) }
        procID = nil
    }

    deinit { stop(); peak.deallocate(); samples.deallocate() }
}
