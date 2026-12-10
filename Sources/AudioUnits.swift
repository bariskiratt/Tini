import AudioToolbox
import Carbon.HIToolbox
import Foundation
import ServiceManagement
import AppKit

// MARK: - macOS Audio Unit (AUv2) discovery & RT-safe host

struct AUDescriptor: Codable, Hashable, Identifiable {
    let type: UInt32
    let subType: UInt32
    let manufacturer: UInt32
    let name: String

    var id: String { "\(type):\(subType):\(manufacturer)" }
    var isApple: Bool { manufacturer == kAudioUnitManufacturer_Apple }

    var componentDescription: AudioComponentDescription {
        AudioComponentDescription(componentType: type, componentSubType: subType,
                                  componentManufacturer: manufacturer,
                                  componentFlags: 0, componentFlagsMask: 0)
    }
}

struct AUParamInfo: Identifiable {
    let id: AudioUnitParameterID
    let name: String
    let min: Float
    let max: Float
    let defaultValue: Float
    let unitName: String
}

enum AUCatalog {
    /// Curated built-in macOS Audio Units first, followed by installed 3rd-party effect AUs.
    static let curatedSubTypes: [(OSType, String)] = [
        (kAudioUnitSubType_DynamicsProcessor, "Apple: Dinamik İşlemci (Kompresör)"),
        (kAudioUnitSubType_PeakLimiter,       "Apple: Tepe Sınırlayıcı (Limiter)"),
        (kAudioUnitSubType_MatrixReverb,      "Apple: Yankı (Reverb)"),
        (kAudioUnitSubType_LowPassFilter,     "Apple: Alçak Geçiren Filtre"),
        (kAudioUnitSubType_HighPassFilter,    "Apple: Yüksek Geçiren Filtre"),
        (kAudioUnitSubType_Delay,             "Apple: Gecikme (Delay)"),
        (kAudioUnitSubType_Distortion,        "Apple: Bozulma (Distortion)"),
    ]

    static let available: [AUDescriptor] = {
        var result: [AUDescriptor] = []
        var seen: Set<String> = []
        // Curated Apple effects first
        for (sub, label) in curatedSubTypes {
            var desc = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: sub,
                                                 componentManufacturer: kAudioUnitManufacturer_Apple,
                                                 componentFlags: 0, componentFlagsMask: 0)
            if AudioComponentFindNext(nil, &desc) != nil {
                let d = AUDescriptor(type: desc.componentType, subType: sub,
                                     manufacturer: kAudioUnitManufacturer_Apple, name: label)
                result.append(d)
                seen.insert(d.id)
            }
        }
        // Any other installed effect Audio Units (3rd party or extra Apple ones)
        var anyDesc = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0,
                                                componentManufacturer: 0, componentFlags: 0, componentFlagsMask: 0)
        var comp = AudioComponentFindNext(nil, &anyDesc)
        while let c = comp {
            var cd = AudioComponentDescription()
            var cfName: Unmanaged<CFString>?
            if AudioComponentGetDescription(c, &cd) == noErr,
               AudioComponentCopyName(c, &cfName) == noErr,
               let rawName = cfName?.takeRetainedValue() as String? {
                let d = AUDescriptor(type: cd.componentType, subType: cd.componentSubType,
                                     manufacturer: cd.componentManufacturer, name: rawName)
                if !seen.contains(d.id), !d.isApple {
                    result.append(d)
                    seen.insert(d.id)
                }
            }
            comp = AudioComponentFindNext(c, &anyDesc)
        }
        return result
    }()
}

/// Real-time safe wrapper around one macOS AudioUnit effect instance.
/// Input/output scratch buffers are preallocated once in `init`; `render` does zero allocation or Swift ARC.
final class AUProcessor {
    static let maxFrames = 4096
    let descriptor: AUDescriptor
    private(set) var unit: AudioUnit?
    private let inL: UnsafeMutablePointer<Float>
    private let inR: UnsafeMutablePointer<Float>
    private let outL: UnsafeMutablePointer<Float>
    private let outR: UnsafeMutablePointer<Float>
    private let outABL: UnsafeMutableAudioBufferListPointer
    /// Shared raw state passed to the C render input callback.
    private let ctx: UnsafeMutablePointer<RenderContext>
    private var sampleTime: Double = 0
    private var activeFlag: UnsafeMutablePointer<Int32>

    struct RenderContext {
        var inL: UnsafeMutablePointer<Float>
        var inR: UnsafeMutablePointer<Float>
        var frames: UInt32
    }

    init?(descriptor: AUDescriptor, sampleRate: Double, params: [UInt32: Float] = [:]) {
        self.descriptor = descriptor
        inL = .allocate(capacity: AUProcessor.maxFrames)
        inR = .allocate(capacity: AUProcessor.maxFrames)
        outL = .allocate(capacity: AUProcessor.maxFrames)
        outR = .allocate(capacity: AUProcessor.maxFrames)
        inL.initialize(repeating: 0, count: AUProcessor.maxFrames)
        inR.initialize(repeating: 0, count: AUProcessor.maxFrames)
        outL.initialize(repeating: 0, count: AUProcessor.maxFrames)
        outR.initialize(repeating: 0, count: AUProcessor.maxFrames)
        outABL = AudioBufferList.allocate(maximumBuffers: 2)
        outABL[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: UnsafeMutableRawPointer(outL))
        outABL[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: UnsafeMutableRawPointer(outR))
        ctx = .allocate(capacity: 1)
        ctx.initialize(to: RenderContext(inL: inL, inR: inR, frames: 0))
        activeFlag = .allocate(capacity: 1)
        activeFlag.initialize(to: 1)

        var cd = descriptor.componentDescription
        guard let comp = AudioComponentFindNext(nil, &cd) else { cleanup(); return nil }
        var au: AudioUnit?
        guard AudioComponentInstanceNew(comp, &au) == noErr, let au else { cleanup(); return nil }
        unit = au

        var maxF = UInt32(AUProcessor.maxFrames)
        AudioUnitSetProperty(au, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                             &maxF, UInt32(MemoryLayout<UInt32>.size))

        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        )
        AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                             &asbd, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        AudioUnitSetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0,
                             &asbd, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))

        var cb = AURenderCallbackStruct(inputProc: AUProcessor.inputCallback, inputProcRefCon: UnsafeMutableRawPointer(ctx))
        guard AudioUnitSetProperty(au, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                   &cb, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr else {
            cleanup(); return nil
        }

        guard AudioUnitInitialize(au) == noErr else { cleanup(); return nil }
        for (pid, val) in params {
            AudioUnitSetParameter(au, pid, kAudioUnitScope_Global, 0, val, 0)
        }
    }

    var enabled: Bool {
        get { activeFlag.pointee != 0 }
        set { activeFlag.pointee = newValue ? 1 : 0 }
    }

    func setParameter(_ id: AudioUnitParameterID, value: Float) {
        guard let au = unit else { return }
        AudioUnitSetParameter(au, id, kAudioUnitScope_Global, 0, value, 0)
    }

    func getParameter(_ id: AudioUnitParameterID) -> Float {
        guard let au = unit else { return 0 }
        var v: AudioUnitParameterValue = 0
        AudioUnitGetParameter(au, id, kAudioUnitScope_Global, 0, &v)
        return v
    }

    func parameters() -> [AUParamInfo] {
        guard let au = unit else { return [] }
        var size: UInt32 = 0
        guard AudioUnitGetPropertyInfo(au, kAudioUnitProperty_ParameterList, kAudioUnitScope_Global, 0, &size, nil) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioUnitParameterID>.size
        var ids = [AudioUnitParameterID](repeating: 0, count: count)
        guard AudioUnitGetProperty(au, kAudioUnitProperty_ParameterList, kAudioUnitScope_Global, 0, &ids, &size) == noErr else {
            return []
        }
        return ids.prefix(12).compactMap { pid in
            var info = AudioUnitParameterInfo()
            var isz = UInt32(MemoryLayout<AudioUnitParameterInfo>.size)
            guard AudioUnitGetProperty(au, kAudioUnitProperty_ParameterInfo, kAudioUnitScope_Global, pid, &info, &isz) == noErr else {
                return nil
            }
            let name: String
            if info.flags.contains(.flag_HasCFNameString), let cf = info.cfNameString {
                name = cf.takeUnretainedValue() as String
            } else {
                name = withUnsafeBytes(of: info.name) { raw in
                    let bytes = raw.prefix { $0 != 0 }
                    return String(decoding: bytes, as: UTF8.self)
                }
            }
            let unitStr: String
            switch info.unit {
            case .decibels: unitStr = "dB"
            case .hertz: unitStr = "Hz"
            case .seconds: unitStr = "s"
            case .milliseconds: unitStr = "ms"
            case .percent: unitStr = "%"
            default: unitStr = ""
            }
            guard info.maxValue > info.minValue else { return nil }
            return AUParamInfo(id: pid, name: name.isEmpty ? Lf("Parametre %d", Int(pid)) : name,
                               min: info.minValue, max: info.maxValue, defaultValue: info.defaultValue, unitName: unitStr)
        }
    }

    /// Real-time render callback pulled by AudioUnitRender.
    private static let inputCallback: AURenderCallback = { refCon, _, _, _, inNumberFrames, ioData in
        guard let ioData else { return noErr }
        let c = refCon.assumingMemoryBound(to: RenderContext.self)
        let n = min(Int(inNumberFrames), Int(c.pointee.frames))
        let abl = UnsafeMutableAudioBufferListPointer(ioData)
        if abl.count >= 1, let dst = abl[0].mData?.assumingMemoryBound(to: Float.self) {
            memcpy(dst, c.pointee.inL, n * 4)
        }
        if abl.count >= 2, let dst = abl[1].mData?.assumingMemoryBound(to: Float.self) {
            memcpy(dst, c.pointee.inR, n * 4)
        }
        return noErr
    }

    /// Processes stereo non-interleaved buffers in-place on the real-time audio thread.
    func processRT(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard activeFlag.pointee != 0, let au = unit, frames > 0, frames <= AUProcessor.maxFrames else { return }
        memcpy(inL, left, frames * 4)
        memcpy(inR, right, frames * 4)
        ctx.pointee.frames = UInt32(frames)

        var flags = AudioUnitRenderActionFlags()
        var ts = AudioTimeStamp()
        ts.mSampleTime = sampleTime
        ts.mFlags = .sampleTimeValid
        sampleTime += Double(frames)

        outABL[0].mDataByteSize = UInt32(frames * 4)
        outABL[0].mData = UnsafeMutableRawPointer(outL)
        outABL[1].mDataByteSize = UInt32(frames * 4)
        outABL[1].mData = UnsafeMutableRawPointer(outR)

        if AudioUnitRender(au, &flags, &ts, 0, UInt32(frames), outABL.unsafeMutablePointer) == noErr {
            memcpy(left, outL, frames * 4)
            memcpy(right, outR, frames * 4)
        }
    }

    private func cleanup() {
        if let au = unit {
            AudioUnitUninitialize(au)
            AudioComponentInstanceDispose(au)
            unit = nil
        }
    }

    deinit {
        cleanup()
        free(outABL.unsafeMutablePointer)
        inL.deallocate(); inR.deallocate(); outL.deallocate(); outR.deallocate()
        ctx.deallocate(); activeFlag.deallocate()
    }
}

// MARK: - Launch at Login (SMAppService)

enum LoginItem {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    static func setEnabled(_ on: Bool) -> Bool {
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            return isEnabled
        } catch {
            return isEnabled
        }
    }
}

// MARK: - Global Keyboard Shortcuts (Carbon RegisterEventHotKey — no Accessibility prompt needed)

@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()
    enum Action: UInt32 {
        case togglePanel = 1      // ⌃⌥T
        case muteFrontApp = 2     // ⌃⌥M
        case volumeUp = 3         // ⌃⌥↑
        case volumeDown = 4       // ⌃⌥↓
    }

    private var handler: EventHandlerRef?
    private var refs: [EventHotKeyRef] = []
    private var onAction: ((Action) -> Void)?
    private(set) var enabled = false

    func configure(enabled: Bool, onAction: @escaping (Action) -> Void) {
        self.onAction = onAction
        unregisterAll()
        self.enabled = enabled
        guard enabled else { return }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return noErr }
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            if let act = Action(rawValue: hkID.id) {
                DispatchQueue.main.async { MainActor.assumeIsolated { mgr.onAction?(act) } }
            }
            return noErr
        }, 1, &eventType, selfPtr, &handler)

        let mods = UInt32(controlKey | optionKey)
        let bindings: [(UInt32, Action)] = [
            (UInt32(kVK_ANSI_T), .togglePanel),
            (UInt32(kVK_ANSI_M), .muteFrontApp),
            (UInt32(kVK_UpArrow), .volumeUp),
            (UInt32(kVK_DownArrow), .volumeDown),
        ]
        for (keyCode, act) in bindings {
            let hkID = EventHotKeyID(signature: 0x54494E49, id: act.rawValue) // 'TINI'
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(keyCode, mods, hkID, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                refs.append(ref)
            }
        }
    }

    func unregisterAll() {
        for r in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
        if let h = handler { RemoveEventHandler(h); handler = nil }
    }

    /// Clicks Tını's menu bar status item to open/close the MenuBarExtra popover from a global hotkey.
    static func toggleMenuBarPanel() {
        for win in NSApp.windows {
            if let cls = NSClassFromString("NSStatusBarWindow"), win.isKind(of: cls),
               let content = win.contentView {
                func findButton(_ v: NSView) -> NSStatusBarButton? {
                    if let b = v as? NSStatusBarButton { return b }
                    for sub in v.subviews { if let b = findButton(sub) { return b } }
                    return nil
                }
                if let btn = findButton(content) {
                    btn.performClick(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    return
                }
            }
        }
    }
}
