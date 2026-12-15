import AVFoundation
import AppKit
import CoreAudio
import Foundation

/// Maps helper processes (WebKit, Chrome helpers…) to the app the user sees.
private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
private let responsiblePID: ResponsibleFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(sym, to: ResponsibleFn.self)
}()

struct AudioApp: Identifiable {
    let id: String            // bundle id ("pid:N" only for the self-test target)
    let name: String
    let icon: NSImage?
    let objects: Set<AudioObjectID>
    let isPlaying: Bool
    var isRunning: Bool { !objects.isEmpty }
}

/// Built-in effects a row can show; "Efekt ekle" adds a removed/optional one back.
enum Effect: String, Codable, CaseIterable, Identifiable {
    case overdrive, compressor, eq
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overdrive: return "Ses Yükseltici (Overdrive)"
        case .compressor: return "Akıllı Yükseltme (Kompresör)"
        case .eq: return "10 Bantlı Ekolayzır"
        }
    }
}

/// Every field added after the first release is Optional: older saved JSON must still decode.
struct AppSetting: Codable, Equatable {
    var gain: Float = 1
    var muted = false
    var deviceUID: String? = nil   // nil = follow system output
    var eq: [Float]? = nil         // 10 band gains in dB; nil = flat (old 5-band saves are migrated at load)
    var q: [Float]? = nil          // 10 band Q values; nil = default (only the 8 peak bands use it)
    var eqOff: Bool? = nil         // bypass: keeps the bands and preamp but plays flat (nil = on)
    var preamp: Float? = nil       // EQ preamp in dB (±12); nil = 0
    var driveOn: Bool? = nil       // Volume Overdrive on (nil = off)
    var drive: Int? = nil          // Overdrive multiplier 1…4 (nil = 2); kept while Overdrive is off
    var removedFX: [Effect]? = nil // effects the user removed from the row
    var balance: Float? = nil      // L/R stereo balance (−1…+1, nil = 0 center)
    var compOn: Bool? = nil        // Smart Compressor / Loudness on (nil = off)
    var compLevel: Int? = nil      // 1 = Hafif, 2 = Orta, 3 = Güçlü (nil = 2)
    var compShown: Bool? = nil     // explicitly added to the row tray
    var auEffect: AUDescriptor? = nil
    var auEnabled: Bool? = nil     // nil = on when auEffect != nil
    var auParams: [UInt32: Float]? = nil

    var eqGains: [Float] { eq.flatMap { $0.count == EQ.bands ? $0 : nil } ?? EQ.flat }
    var eqQs: [Float] { q.flatMap { $0.count == EQ.bands ? $0 : nil } ?? EQ.flatQ }
    var preampDB: Float { max(-EQ.maxPreamp, min(EQ.maxPreamp, preamp ?? 0)) }
    var eqShaped: Bool { !EQ.isFlat(eqGains) || abs(preampDB) >= 0.05 }
    var eqOn: Bool { eqOff != true }
    var eqActive: Bool { eqShaped && eqOn && has(.eq) }
    var eqEffective: [Float] { eqActive ? eqGains : EQ.flat }

    var balanceValue: Float { max(-1, min(1, balance ?? 0)) }
    var compStrength: Int { max(1, min(3, compLevel ?? 2)) }
    var compActive: Bool { compOn == true && has(.compressor) }
    var auActive: Bool { auEffect != nil && auEnabled != false }

    /// Effects shown in the row: Overdrive + EQ are shown by default (unless removed); Compressor is shown when added/on.
    var effects: [Effect] {
        var list: [Effect] = []
        let removed = removedFX ?? []
        if !removed.contains(.overdrive) { list.append(.overdrive) }
        if (compShown == true || compOn == true) && !removed.contains(.compressor) { list.append(.compressor) }
        if !removed.contains(.eq) { list.append(.eq) }
        return list
    }
    func has(_ fx: Effect) -> Bool { effects.contains(fx) }

    var driveMultiplier: Int { max(1, min(4, drive ?? 2)) }
    var driveActive: Bool { driveOn == true && has(.overdrive) && driveMultiplier > 1 }
    var hasActiveFX: Bool { driveActive || eqActive || compActive || auActive || abs(balanceValue) >= 0.01 }

    /// The single linear factor the tap applies: volume × Overdrive × preamp (when the EQ is active).
    var outputGain: Float {
        guard !muted else { return 0 }
        return gain * Float(driveActive ? driveMultiplier : 1) * (eqActive ? EQ.linear(preampDB) : 1)
    }

    /// Neutral apps get no tap at all: their audio is left completely untouched.
    var isNeutral: Bool {
        gain == 1 && !muted && deviceUID == nil && !eqActive && !driveActive
            && abs(balanceValue) < 0.01 && !compActive && !auActive
    }

    /// Old 5-band saves → 10 bands (curve resampled, Q reset); wrong-length arrays → flat. Returns true if changed.
    mutating func migrate() -> Bool {
        var changed = false
        if let e = eq, e.count != EQ.bands { eq = EQ.migrate(e); q = nil; changed = true }
        if let qq = q, qq.count != EQ.bands { q = nil; changed = true }
        if let e = eq, EQ.isFlat(e) { eq = nil; changed = true }
        return changed
    }
}

/// System-wide output 10-band EQ stored per output device UID (supports AutoEQ headphone profiles per device).
struct SystemEQSetting: Codable, Equatable {
    var eq: [Float]? = nil
    var q: [Float]? = nil
    var preamp: Float? = nil
    var eqOff: Bool? = nil

    var eqGains: [Float] { eq.flatMap { $0.count == EQ.bands ? $0 : nil } ?? EQ.flat }
    var eqQs: [Float] { q.flatMap { $0.count == EQ.bands ? $0 : nil } ?? EQ.flatQ }
    var preampDB: Float { max(-EQ.maxPreamp, min(EQ.maxPreamp, preamp ?? 0)) }
    var eqShaped: Bool { !EQ.isFlat(eqGains) || abs(preampDB) >= 0.05 }
    var eqOn: Bool { eqOff != true }
    var eqActive: Bool { eqShaped && eqOn }
    var eqEffective: [Float] { eqActive ? eqGains : EQ.flat }
}

/// An EQ curve the user saved under their own name (bands + Q).
struct SavedPreset: Codable, Equatable, Identifiable {
    var name: String
    var gains: [Float]
    var q: [Float]
    var id: String { name }
    func matches(_ gains: [Float], _ qs: [Float]) -> Bool {
        self.gains.count == EQ.bands && self.q.count == EQ.bands &&
        zip(self.gains, gains).allSatisfy { abs($0 - $1) < 0.05 } && zip(self.q, qs).allSatisfy { abs($0 - $1) < 0.01 }
    }
    func matches(_ s: AppSetting) -> Bool { matches(s.eqGains, s.eqQs) }
    mutating func migrate() -> Bool {
        guard gains.count != EQ.bands || q.count != EQ.bands else { return false }
        gains = EQ.migrate(gains); q = EQ.flatQ
        return true
    }
}

/// Named mixer scene (Quick Config / Profil) persisted in UserDefaults.
struct QuickProfile: Codable, Equatable, Identifiable {
    var name: String
    var settings: [String: AppSetting]
    var systemEQ: [String: SystemEQSetting]?
    var ducking: Bool?
    var id: String { name }
}

enum BuiltInProfile: String, CaseIterable, Identifiable {
    case focus = "Odak"
    case meeting = "Toplantı"
    case media = "Film / Müzik"
    case reset = "Varsayılan (Sıfırla)"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .focus: return "moon.fill"
        case .meeting: return "video.fill"
        case .media: return "sparkles.tv"
        case .reset: return "arrow.counterclockwise"
        }
    }
}

/// A tap/device failure shown in the UI language; the raw step and OSStatus stay in the tooltip.
/// `text` is computed from the stored cause, so a banner that is already open follows a language switch.
struct Problem: Equatable {
    let app: String
    let failure: AppTap.Failure?
    var code: String
    var permission = false
    var text: String { "\(app): \(failure?.message ?? L("ses ayarı uygulanamadı."))" }

    init(app: String, _ error: Error) {
        self.app = app
        if let f = error as? AppTap.Failure { failure = f; code = f.code; permission = f.isPermission }
        else { failure = nil; code = "\(error)" }
    }

    static let privacyURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
}

@MainActor
final class Mixer: ObservableObject {
    static let systemEQID = "·system"
    static let commBundleIDs: Set<String> = [
        "com.apple.FaceTime", "us.zoom.xos", "com.microsoft.teams", "com.microsoft.teams2",
        "com.hnc.Discord", "com.tinyspeck.slackmacgap", "com.cisco.webexmeetingsapp", "com.webex.meetingmanager",
        "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram"
    ]

    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var outputs: [AudioDevice] = []
    @Published private(set) var inputs: [AudioDevice] = []
    @Published private(set) var defaultOutput: AudioObjectID = 0
    @Published private(set) var defaultInput: AudioObjectID = 0
    @Published private(set) var effectsOutput: AudioObjectID = 0
    @Published private(set) var outputVolume: Float? = nil
    @Published private(set) var outputMuted = false
    @Published private(set) var inputVolume: Float? = nil
    @Published private(set) var inputMuted = false
    @Published private(set) var alertVolume: Float? = nil
    @Published private(set) var settings: [String: AppSetting] = [:]
    @Published private(set) var systemEQByDevice: [String: SystemEQSetting] = [:]
    @Published private(set) var favorites: Set<String> = []
    @Published var lastError: Problem?
    @Published private(set) var captureBlocked = false
    private var gate = CaptureGate()

    func retryCapture() {
        gate.reset()
        captureBlocked = false
        lastError = nil
        refresh()
    }

    private func makeTap(_ key: String, _ name: String, _ create: () throws -> AppTap) -> AppTap? {
        guard gate.allows(key, now: ProcessInfo.processInfo.systemUptime) else { return nil }
        do {
            let tap = try create()
            if lastError?.app == name && !captureBlocked { lastError = nil }
            return tap
        } catch {
            if let failure = error as? AppTap.Failure {
                gate.failed(key, error: failure, now: ProcessInfo.processInfo.systemUptime)
                if gate.blocked { captureBlocked = true }
            }
            lastError = Problem(app: name, error)
            return nil
        }
    }
    @Published private(set) var micAuthorized = false
    @Published var expandedFX: String?          // app id or Mixer.systemEQID whose effects tray is open
    @Published var collapsed: Set<String> = []  // collapsed cards ("sistem", "uygulamalar")
    @Published private(set) var userPresets: [SavedPreset] = []
    @Published private(set) var profiles: [QuickProfile] = []
    @Published private(set) var activeProfileName: String? = nil
    @Published private(set) var timedMutes: [String: Date] = [:]
    @Published private(set) var cleanAudio = false
    @Published private(set) var memory = DeviceMemory()
    @Published private(set) var spectrumEnabled = false
    @Published private(set) var compactMode = false
    @Published private(set) var leveling = false
    private var previousDevice: String?
    private var beforeCall: [String: AppSetting]?
    private var inCall = false
    private var wakeObserver: NSObjectProtocol?
    private var savesPreferences: Bool { !isPreview && alwaysShowPID == nil }

    func setSpectrum(_ on: Bool) {
        spectrumEnabled = on
        if savesPreferences { UserDefaults.standard.set(on,forKey:"spectrumEnabled") }
        systemTap?.stop(); systemTap = nil
        syncSystemMeters()
    }
    func setCompact(_ on: Bool) {
        compactMode = on
        if savesPreferences { UserDefaults.standard.set(on,forKey:"compactMode") }
    }
    func setLeveling(_ on: Bool) {
        leveling = on
        if savesPreferences { UserDefaults.standard.set(on,forKey:"leveling") }
        refresh()
    }
    private func storeMemory() {
        if savesPreferences, let data = try? JSONEncoder().encode(memory) {
            UserDefaults.standard.set(data, forKey:"deviceMemory")
        }
    }
    func rememberDevices(_ on: Bool) {
        memory.enabled = on
        if on, let uid = currentOutputUID { memory.snapshots[uid] = beforeCall ?? settings }
        storeMemory()
    }
    func bindProfile(_ name: String?, calls: Bool) {
        if calls { memory.onCall = name }
        else if let uid = currentOutputUID { memory.bindings[uid] = name }
        storeMemory()
    }

    // Apply only app effects and levels automatically. Global device EQ stays device-specific.
    func transition(to uid: String?, calling: Bool) {
        guard let uid else { return }
        let changed = uid != previousDevice
        guard changed || calling != inCall else { return }
        var base = beforeCall ?? settings
        if changed {
            if memory.enabled, let prior = previousDevice {
                memory.snapshots[prior] = base
                storeMemory()
            }
            let bound = profiles.first { $0.name == memory.bindings[uid] }
            if let saved = bound?.settings ?? (memory.enabled ? memory.snapshots[uid] : nil) {
                base = DeviceMemory.merge(saved,into:base)
            }
            previousDevice = uid
        }
        inCall = calling
        beforeCall = nil
        var next = base
        if calling, let profile = profiles.first(where: { $0.name == memory.onCall }) {
            beforeCall = base
            next = DeviceMemory.merge(profile.settings,into:base)
        }
        // Preserve mutes set or cleared during a call as well.
        next = DeviceMemory.merge(next,into:settings)
        if next != settings {
            settings = next
            activeProfileName = nil
            if savesPreferences, let data = try? JSONEncoder().encode(base) {
                UserDefaults.standard.set(data,forKey:"settings")
            }
        }
    }

    func toggleEQComparison(_ id: String) {
        if id == Self.systemEQID {
            updateSystemEQ { if $0.eqShaped { $0.eqOff = $0.eqOn ? true : nil } }
        } else {
            update(id) { if $0.eqShaped { $0.eqOff = $0.eqOn ? true : nil } }
        }
    }
    @Published private(set) var waitForDevice = false
    @Published private(set) var duckingEnabled = false
    @Published private(set) var duckingActive = false
    @Published private(set) var launchAtLogin = false
    @Published private(set) var hotkeysEnabled = false
    @Published private(set) var airPodsMode: AirPodsGuard.Mode = .off   // AirPods otomatik geçiş kilidi
    @Published var statusToast: String? = nil

    private(set) var taps: [String: AppTap] = [:]
    private(set) var meterTaps: [String: AppTap] = [:]
    private(set) var metering = false
    private(set) var systemTap: AppTap?          // global meter-only tap: real system output level
    private(set) var systemEQTap: AppTap?        // global processing tap when System Output EQ is active
    private var systemExcluded: [AudioObjectID] = []
    private var systemEQExcluded: [AudioObjectID] = []
    private var systemEQDeviceUID: String? = nil
    private(set) var inputMeter: InputMeter?
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private var timer: Timer?
    private var savedAlertVolume: Float = 0.75
    private var lastCommAudio: Date = .distantPast
    private var toastTask: DispatchWorkItem?
    let isPreview: Bool
    private let alwaysShowPID: pid_t?

    /// Fake, deterministic state for `--snapshot` renders (no Core Audio, no taps).
    static func preview(empty: Bool = false, expanded: String? = nil, mic: Bool = true, bypass: Bool = false,
                        custom: Bool = false, sysEQ: Bool = false) -> Mixer {
        let m = Mixer(preview: true)
        let ws = NSWorkspace.shared
        func icon(_ path: String) -> NSImage? {
            let bid = ["Spotify": "com.spotify.client", "Music": "com.apple.Music", "FaceTime": "com.apple.FaceTime",
                       "Google Chrome": "com.google.Chrome", "Safari": "com.apple.Safari", "Podcasts": "com.apple.podcasts"][(path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")]
            if let bid, let url = ws.urlForApplication(withBundleIdentifier: bid) { return ws.icon(forFile: url.resolvingSymlinksInPath().path) }
            return FileManager.default.fileExists(atPath: path) ? ws.icon(forFile: path) : nil
        }
        m.outputs = [AudioDevice(id: 1, uid: "spk", name: "MacBook Pro Speakers", kind: .builtIn),
                     AudioDevice(id: 2, uid: "airpods", name: "AirPods Pro", kind: .bluetooth),
                     AudioDevice(id: 3, uid: "hdmi", name: "LG UltraFine", kind: .display)]
        m.inputs = [AudioDevice(id: 11, uid: "mic", name: "MacBook Pro Microphone", kind: .builtIn),
                    AudioDevice(id: 12, uid: "airpods-in", name: "AirPods Pro", kind: .bluetooth)]
        m.defaultOutput = 1
        m.defaultInput = 11
        m.effectsOutput = 1
        m.outputVolume = 0.5
        m.inputVolume = 0.71
        m.alertVolume = 0.8
        m.favorites = ["com.spotify.client", "com.apple.Music"]
        m.micAuthorized = mic
        m.duckingEnabled = true
        m.profiles = [QuickProfile(name: Loc.shared.lang == .en ? "Night Work" : "Gece Çalışma", settings: [:], systemEQ: nil, ducking: true)]
        if sysEQ {
            m.systemEQByDevice["spk"] = SystemEQSetting(eq: EQ.headphonePresets.last?.gains, preamp: 0)
        }
        if empty {
            m.lastError = Problem(app: "Spotify", AppTap.Failure(step: "tap", status: OSStatus(kAudioDevicePermissionsError)))
            return m
        }
        m.apps = [
            AudioApp(id: "com.spotify.client", name: "Spotify", icon: icon("/Applications/Spotify.app"), objects: [1], isPlaying: true),
            AudioApp(id: "com.apple.Music", name: "Music", icon: icon("/System/Applications/Music.app"), objects: [], isPlaying: false),
            AudioApp(id: "com.apple.FaceTime", name: "FaceTime", icon: icon("/System/Applications/FaceTime.app"), objects: [5], isPlaying: true),
            AudioApp(id: "com.google.Chrome", name: "Google Chrome", icon: icon("/Applications/Google Chrome.app"), objects: [3], isPlaying: true),
            AudioApp(id: "com.apple.Safari", name: "Safari", icon: icon("/Applications/Safari.app"), objects: [2], isPlaying: true),
            AudioApp(id: "com.apple.podcasts", name: "Podcasts", icon: icon("/System/Applications/Podcasts.app"), objects: [6], isPlaying: false),
        ]
        m.userPresets = [SavedPreset(name: Loc.shared.lang == .en ? "Night" : "Gece", gains: [-3, -2, 0, 1, 2, 2, 1, 0, -2, -4], q: EQ.flatQ)]
        m.settings = [
            "com.spotify.client": AppSetting(gain: 1.5, muted: false, deviceUID: "airpods", eq: [6, 6, 5, 3, 1, 0, 0, 0, 0, 0],
                                             eqOff: bypass ? true : nil, preamp: -2, driveOn: true, drive: 2,
                                             compOn: true, compLevel: 2, compShown: true),
            "com.google.Chrome": AppSetting(gain: 1, muted: true, deviceUID: nil),
            "com.apple.Safari": AppSetting(gain: 0.6, muted: false, deviceUID: nil, eq: [-6, -5, -3, -1, 1, 3, 4, 3, 1, 0],
                                           q: [1.4, 1.4, 1.4, 1.4, 1.4, 2.5, 1.4, 1.4, 1.4, 1.4]),
            "com.apple.FaceTime": AppSetting(eq: [-3, -2, 0, 1, 2, 2, 1, 0, -2, -4], removedFX: [.overdrive]),
            "com.apple.podcasts": AppSetting(gain: 0.8),
        ]
        if custom {
            m.settings["com.spotify.client"]?.eq = [4, 3, 2, -2, -1, 0, 1, 2, 3, 3]
            m.settings["com.spotify.client"]?.q = [1.4, 1.4, 1.4, 4.0, 1.4, 1.4, 1.4, 1.4, 1.4, 1.4]
        }
        m.expandedFX = expanded
        if bypass { m.collapsed = ["sistem"] }
        return m
    }

    private init(preview: Bool) { isPreview = preview; alwaysShowPID = nil }

    init(alwaysShow pid: pid_t? = nil) {
        isPreview = false
        alwaysShowPID = pid
        let d = UserDefaults.standard
        if pid == nil {
            if let data = d.data(forKey: "settings"),
               let saved = try? JSONDecoder().decode([String: AppSetting].self, from: data) {
                let (migrated, changed) = Mixer.migrate(saved)
                settings = migrated
                if changed, let out = try? JSONEncoder().encode(migrated) { d.set(out, forKey: "settings") }
            }
            if let data = d.data(forKey: "systemEQByDevice"),
               let saved = try? JSONDecoder().decode([String: SystemEQSetting].self, from: data) {
                systemEQByDevice = saved
            }
            favorites = Set(d.stringArray(forKey: "favorites") ?? [])
            if let data = d.data(forKey: "eqPresets"), var saved = try? JSONDecoder().decode([SavedPreset].self, from: data) {
                var changed = false
                for i in saved.indices where saved[i].migrate() { changed = true }
                userPresets = saved
                if changed, let out = try? JSONEncoder().encode(saved) { d.set(out, forKey: "eqPresets") }
            }
            if let data = d.data(forKey: "profiles"),
               let saved = try? JSONDecoder().decode([QuickProfile].self, from: data) {
                profiles = saved
            }
            if let data = d.data(forKey:"deviceMemory"), let saved = try? JSONDecoder().decode(DeviceMemory.self,from:data) {
                memory = saved
            }
            spectrumEnabled = d.bool(forKey:"spectrumEnabled")
            compactMode = d.bool(forKey:"compactMode")
            leveling = d.bool(forKey:"leveling")
            cleanAudio = d.bool(forKey: "cleanAudio")
            waitForDevice = d.bool(forKey: "waitForDevice")
            duckingEnabled = d.bool(forKey: "duckingEnabled")
            hotkeysEnabled = d.object(forKey: "hotkeysEnabled") == nil ? false : d.bool(forKey: "hotkeysEnabled")
            launchAtLogin = LoginItem.isEnabled
            AirPodsGuard.shared.onEvent = { [weak self] msg in
                MainActor.assumeIsolated { self?.showToast(msg) }
            }
            setAirPodsMode(AirPodsGuard.Mode(rawValue: d.string(forKey: "airPodsMode") ?? "") ?? .off)
        }

        for sel in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices,
                    kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice,
                    kAudioHardwarePropertyDefaultSystemOutputDevice] {
            var a = AudioObjectID.system.addr(sel)
            AudioObjectAddPropertyListenerBlock(.system, &a, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        if pid == nil {
            configureHotkeys()
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline:.now()+0.8) { [weak self] in
                    guard let self else { return }
                    let visible = self.metering
                    self.setMetering(false)
                    self.taps.values.forEach { $0.stop() }
                    self.taps.removeAll()
                    self.systemEQTap?.stop(); self.systemEQTap = nil
                    self.refresh()
                    if visible { self.setMetering(true) }
                }
            }
        }
        refresh()
    }

    static func migrate(_ saved: [String: AppSetting]) -> ([String: AppSetting], Bool) {
        var out = saved, changed = false
        for (k, var s) in saved where s.migrate() { out[k] = s == AppSetting() ? nil : s; changed = true }
        return (out, changed)
    }

    // MARK: System EQ helpers

    var currentOutputUID: String? {
        outputs.first { $0.id == defaultOutput }?.uid
    }

    var currentSystemEQ: SystemEQSetting {
        guard let uid = currentOutputUID else { return SystemEQSetting() }
        return systemEQByDevice[uid] ?? SystemEQSetting()
    }

    func updateSystemEQ(_ change: (inout SystemEQSetting) -> Void) {
        guard let uid = currentOutputUID else { return }
        var s = systemEQByDevice[uid] ?? SystemEQSetting()
        change(&s)
        if EQ.isFlat(s.eqGains) { s.eq = nil }
        if abs(s.preampDB) < 0.05 { s.preamp = nil }
        if !s.eqShaped { s.eqOff = nil }
        systemEQByDevice[uid] = s == SystemEQSetting() ? nil : s
        if !isPreview, let data = try? JSONEncoder().encode(systemEQByDevice) {
            UserDefaults.standard.set(data, forKey: "systemEQByDevice")
        }
        for id in Array(taps.keys) where taps[id]?.deviceUID == uid { apply(id) }
        syncSystemEQTap()
    }

    func applySystemEQPreset(_ p: EQ.Preset) {
        updateSystemEQ {
            $0.eq = p.gains; $0.q = nil
            if EQ.isFlat(p.gains) { $0.preamp = nil }
            $0.eqOff = nil
        }
    }

    func systemPresetName(_ s: SystemEQSetting) -> String {
        let builtIn = EQ.presetName(s.eqGains)
        if builtIn != "Özel" { return builtIn }
        return userPresets.first { $0.matches(s.eqGains, s.eqQs) }?.name ?? "Özel"
    }

    // MARK: Reading state

    func refresh() {
        guard !isPreview else { return }
        outputs = Devices.list(Devices.output)
        inputs = Devices.list(Devices.input)
        defaultOutput = Devices.get(kAudioHardwarePropertyDefaultOutputDevice)
        defaultInput = Devices.get(kAudioHardwarePropertyDefaultInputDevice)
        effectsOutput = Devices.get(kAudioHardwarePropertyDefaultSystemOutputDevice)
        outputVolume = Devices.canSetVolume(defaultOutput, Devices.output) ? Devices.volume(defaultOutput, Devices.output) : nil
        outputMuted = Devices.isMuted(defaultOutput, Devices.output)
        inputVolume = Devices.canSetVolume(defaultInput, Devices.input) ? Devices.volume(defaultInput, Devices.input) : nil
        inputMuted = Devices.isMuted(defaultInput, Devices.input)
        if metering || alertVolume == nil { alertVolume = Devices.alertVolume() }
        micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized

        // Expire any finished timed mutes
        let now = Date()
        for (id, expiry) in timedMutes where now >= expiry {
            timedMutes.removeValue(forKey: id)
            update(id) { $0.muted = false }
        }

        struct Group { var name: String; var icon: NSImage?; var objects: Set<AudioObjectID> = []; var playing = false }
        var groups: [String: Group] = [:]
        var ownObjects: [AudioObjectID] = []
        let ownBundle = Bundle.main.bundleIdentifier
        for obj in AudioObjectID.system.ids(kAudioHardwarePropertyProcessObjectList) {
            let pid: pid_t = obj.get(kAudioProcessPropertyPID, default: pid_t(-1))
            if pid == ownPID { ownObjects.append(obj); continue }
            guard pid > 0 else { continue }
            let owner = responsiblePID?(pid) ?? pid
            if owner == ownPID { ownObjects.append(obj); continue }
            let running = [NSRunningApplication(processIdentifier: owner), NSRunningApplication(processIdentifier: pid)]
                .compactMap { $0 }.first(where: Mixer.isUserApp)
            let key: String, name: String, icon: NSImage?
            if pid == alwaysShowPID {
                // Never include the launching app's audio in an isolated self-test.
                key = "pid:\(pid)"; name = key; icon = nil
            } else if let r = running, let bid = r.bundleIdentifier, bid != ownBundle {
                key = bid; name = r.localizedName ?? bid; icon = r.icon
            } else {
                continue
            }
            var g = groups[key] ?? Group(name: name, icon: icon)
            g.objects.insert(obj)
            let playing: UInt32 = obj.get(kAudioProcessPropertyIsRunningOutput, default: UInt32(0))
            g.playing = g.playing || playing != 0
            groups[key] = g
        }

        var list: [AudioApp] = groups.map { key, g in
            AudioApp(id: key, name: g.name, icon: g.icon, objects: g.objects, isPlaying: g.playing)
        }
        for key in favorites where groups[key] == nil {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) else { continue }
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            list.append(AudioApp(id: key, name: name, icon: NSWorkspace.shared.icon(forFile: url.path), objects: [], isPlaying: false))
        }
        apps = list.sorted(by: order)

        // Auto-ducking detection: if any call/comm app is playing audio, smoothly duck non-comm media apps to 25%.
        let commPlaying = apps.contains { Mixer.commBundleIDs.contains($0.id) && $0.isPlaying }
        if commPlaying { lastCommAudio = now }
        let calling = commPlaying || now.timeIntervalSince(lastCommAudio) < 2.0
        transition(to: currentOutputUID, calling: calling)
        let shouldDuck = duckingEnabled && calling && beforeCall == nil
        if shouldDuck != duckingActive { duckingActive = shouldDuck }

        for app in apps { apply(app.id) }
        for key in taps.keys where groups[key] == nil { taps.removeValue(forKey: key)?.stop() }
        for key in meterTaps.keys where groups[key] == nil { meterTaps.removeValue(forKey: key)?.stop() }
        syncSystemEQTap(ownObjects: ownObjects)
        syncSystemMeters()
    }

    private static func isUserApp(_ r: NSRunningApplication) -> Bool {
        guard r.bundleIdentifier != nil else { return false }
        switch r.activationPolicy {
        case .regular: return true
        case .accessory: return r.bundleURL?.path.contains("/Applications/") ?? false
        default: return false
        }
    }

    private func order(_ a: AudioApp, _ b: AudioApp) -> Bool {
        let ka = (favorites.contains(a.id) ? 0 : 1, a.isPlaying ? 0 : 1, a.name.lowercased())
        let kb = (favorites.contains(b.id) ? 0 : 1, b.isPlaying ? 0 : 1, b.name.lowercased())
        return ka < kb
    }

    func setting(_ id: String) -> AppSetting { settings[id] ?? AppSetting() }
    func device(_ uid: String?) -> AudioDevice? { uid.flatMap { u in outputs.first { $0.uid == u } } }

    var summary: String {
        let playing = apps.filter(\.isPlaying).count
        let routed = apps.filter { setting($0.id).deviceUID != nil }.count
        let muted = apps.filter { setting($0.id).muted }.count
        var parts = [playing == 0 ? L("Sessiz") : playing == 1 ? L("1 uygulama çalıyor") : Lf("%d uygulama çalıyor", playing)]
        if routed > 0 { parts.append(Lf("%d yönlendirildi", routed)) }
        if muted > 0 { parts.append(Lf("%d sessizde", muted)) }
        return parts.joined(separator: " · ")
    }

    // MARK: Changing state

    func update(_ id: String, _ change: (inout AppSetting) -> Void) {
        var s = setting(id)
        change(&s)
        if EQ.isFlat(s.eqGains) { s.eq = nil }
        if abs(s.preampDB) < 0.05 { s.preamp = nil }
        if !s.eqShaped { s.eqOff = nil }
        if abs(s.balanceValue) < 0.01 { s.balance = nil }
        if s.removedFX?.isEmpty == true { s.removedFX = nil }
        if s.auParams?.isEmpty == true { s.auParams = nil }
        if !s.muted { timedMutes.removeValue(forKey: id) }
        settings[id] = s == AppSetting() ? nil : s
        activeProfileName = nil
        if beforeCall != nil {
            var baseline = beforeCall?[id] ?? AppSetting()
            baseline.muted = s.muted
            baseline.deviceUID = s.deviceUID
            beforeCall?[id] = baseline == AppSetting() ? nil : baseline
        }
        let persistent = beforeCall ?? settings
        if memory.enabled, let uid = previousDevice ?? currentOutputUID {
            memory.snapshots[uid] = persistent
            storeMemory()
        }
        if savesPreferences, let data = try? JSONEncoder().encode(persistent) { UserDefaults.standard.set(data, forKey: "settings") }
        let previous = taps[id]
        apply(id)
        if previous !== taps[id] { syncSystemEQTap() }
    }

    func toggleFavorite(_ id: String) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
        guard !isPreview else { return }
        UserDefaults.standard.set(Array(favorites).sorted(), forKey: "favorites")
        refresh()
    }

    func applyPreset(_ p: EQ.Preset, to id: String) {
        if id == Mixer.systemEQID { applySystemEQPreset(p); return }
        update(id) {
            $0.eq = p.gains; $0.q = nil
            if EQ.isFlat(p.gains) { $0.preamp = nil }
            $0.eqOff = nil
        }
    }

    func removeEffect(_ fx: Effect, from id: String) {
        update(id) {
            switch fx {
            case .overdrive: $0.driveOn = nil; $0.drive = nil
            case .compressor: $0.compOn = nil; $0.compLevel = nil; $0.compShown = nil
            case .eq: $0.eq = nil; $0.q = nil; $0.eqOff = nil; $0.preamp = nil
            }
            if fx != .compressor {
                var r = $0.removedFX ?? []
                if !r.contains(fx) { r.append(fx) }
                $0.removedFX = r
            }
        }
    }

    func addEffect(_ fx: Effect, to id: String) {
        update(id) {
            $0.removedFX = $0.removedFX?.filter { $0 != fx }
            if fx == .compressor { $0.compShown = true; $0.compOn = true }
        }
    }

    func attachAU(_ desc: AUDescriptor, to id: String) {
        update(id) {
            $0.auEffect = desc
            $0.auEnabled = true
            $0.auParams = nil
        }
    }

    func removeAU(from id: String) {
        update(id) {
            $0.auEffect = nil
            $0.auEnabled = nil
            $0.auParams = nil
        }
    }

    func setAUParam(_ paramID: UInt32, value: Float, for id: String) {
        taps[id]?.auProcessor?.setParameter(paramID, value: value)
        update(id) {
            var p = $0.auParams ?? [:]
            p[paramID] = value
            $0.auParams = p
        }
    }

    func auProcessor(for id: String) -> AUProcessor? { taps[id]?.auProcessor }

    // MARK: Timed Mute

    func muteFor(_ id: String, minutes: Int) {
        timedMutes[id] = Date().addingTimeInterval(Double(minutes * 60))
        update(id) { $0.muted = true }
    }

    func cancelTimedMute(_ id: String, unmute: Bool = true) {
        timedMutes.removeValue(forKey: id)
        if unmute { update(id) { $0.muted = false } }
    }

    func timedMuteRemaining(_ id: String) -> String? {
        guard let exp = timedMutes[id] else { return nil }
        let rem = max(0, Int(exp.timeIntervalSinceNow.rounded()))
        guard rem > 0 else { return nil }
        let m = rem / 60, s = rem % 60
        return String(format: "%d:%02d", m, s)
    }

    // MARK: Quick Profiles (Hızlı Profiller)

    func applyBuiltInProfile(_ kind: BuiltInProfile) {
        switch kind {
        case .reset:
            resetAll()
            activeProfileName = nil
            showToast(L("Tüm ayarlar sıfırlandı"))
        case .focus:
            let muteSet: Set<String> = ["com.google.Chrome", "com.apple.Safari", "com.tinyspeck.slackmacgap", "com.hnc.Discord"]
            let musicSet: Set<String> = ["com.spotify.client", "com.apple.Music"]
            for app in apps {
                if muteSet.contains(app.id) { update(app.id) { $0.muted = true } }
                else if musicSet.contains(app.id) { update(app.id) { $0.gain = 0.4 } }
            }
            activeProfileName = kind.rawValue
            showToast(L("Odak profili uygulandı"))
        case .meeting:
            // Preserve media levels and explicit mutes. Only duck while there is call audio.
            for app in apps where Mixer.commBundleIDs.contains(app.id) {
                update(app.id) { $0.gain = 1 }
            }
            setDucking(true)
            activeProfileName = kind.rawValue
            showToast(L("Toplantı profili uygulandı"))
        case .media:
            let lively = EQ.presets.first { $0.name == "Canlı" }
            for app in apps {
                update(app.id) {
                    if ["com.spotify.client", "com.apple.Music", "com.apple.Safari", "com.google.Chrome"].contains(app.id) {
                        $0.eq = lively?.gains; $0.eqOff = nil
                    }
                }
            }
            activeProfileName = kind.rawValue
            showToast(L("Film / Müzik profili uygulandı"))
        }
    }

    func saveCurrentProfile(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        profiles.removeAll { $0.name == n }
        profiles.append(QuickProfile(name: n, settings: settings, systemEQ: systemEQByDevice, ducking: duckingEnabled))
        activeProfileName = n
        storeProfiles()
        showToast(Lf("\"%@\" profili kaydedildi", n))
    }

    func applyProfile(_ p: QuickProfile) {
        for id in Array(settings.keys) where p.settings[id] == nil {
            update(id) { $0 = AppSetting() }
        }
        for (id, s) in p.settings {
            update(id) { $0 = s }
        }
        if let seq = p.systemEQ {
            systemEQByDevice = seq
            if !isPreview, let data = try? JSONEncoder().encode(systemEQByDevice) {
                UserDefaults.standard.set(data, forKey: "systemEQByDevice")
            }
            for id in Array(taps.keys) { apply(id) }
            syncSystemEQTap()
        }
        if let d = p.ducking { setDucking(d) }
        activeProfileName = p.name
        showToast(Lf("\"%@\" uygulandı", p.name))
    }

    func deleteProfile(_ name: String) {
        memory.bindings = memory.bindings.filter { $0.value != name }
        if memory.onCall == name { memory.onCall = nil }
        storeMemory()
        profiles.removeAll { $0.name == name }
        if activeProfileName == name { activeProfileName = nil }
        storeProfiles()
    }

    private func storeProfiles() {
        guard !isPreview, let data = try? JSONEncoder().encode(profiles) else { return }
        UserDefaults.standard.set(data, forKey: "profiles")
    }

    // MARK: Settings (Ducking, Launch at Login, Global Hotkeys)

    func setCleanAudio(_ on: Bool) {
        cleanAudio = on
        guard !isPreview else { return }
        if alwaysShowPID == nil { UserDefaults.standard.set(on, forKey: "cleanAudio") }
        refresh()
    }

    func setWaitForDevice(_ on: Bool) {
        waitForDevice = on
        guard !isPreview else { return }
        if alwaysShowPID == nil { UserDefaults.standard.set(on, forKey: "waitForDevice") }
        refresh()
    }

    func waiting(_ setting: AppSetting) -> Bool {
        waitForDevice && setting.deviceUID != nil && device(setting.deviceUID) == nil
    }

    func setDucking(_ on: Bool) {
        duckingEnabled = on
        if !on { duckingActive = false }
        if !isPreview {
            UserDefaults.standard.set(on, forKey: "duckingEnabled")
            refresh()
        }
    }

    func setAirPodsMode(_ m: AirPodsGuard.Mode) {
        airPodsMode = m
        guard !isPreview else { return }
        UserDefaults.standard.set(m.rawValue, forKey: "airPodsMode")
        AirPodsGuard.shared.mode = m
    }

    func setLaunchAtLogin(_ on: Bool) {
        guard !isPreview else { launchAtLogin = on; return }
        launchAtLogin = LoginItem.setEnabled(on)
    }

    func setHotkeysEnabled(_ on: Bool) {
        hotkeysEnabled = on
        if !isPreview {
            UserDefaults.standard.set(on, forKey: "hotkeysEnabled")
            configureHotkeys()
        }
    }

    private func configureHotkeys() {
        HotkeyManager.shared.configure(enabled: hotkeysEnabled) { [weak self] action in
            guard let self else { return }
            switch action {
            case .togglePanel:
                HotkeyManager.toggleMenuBarPanel()
            case .muteFrontApp:
                if let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                   let app = self.apps.first(where: { $0.id == bid }) {
                    self.update(app.id) { $0.muted.toggle() }
                    self.showToast("\(app.name): \(self.setting(app.id).muted ? L("sessizde") : L("ses açık"))")
                }
            case .volumeUp:
                if let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                   let app = self.apps.first(where: { $0.id == bid }) {
                    let g = min(2.0, ((self.setting(app.id).gain + 0.1) * 10).rounded() / 10)
                    self.update(app.id) { $0.gain = g; $0.muted = false }
                    self.showToast("\(app.name): \(Lpct(Int((g * 100).rounded())))")
                }
            case .volumeDown:
                if let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                   let app = self.apps.first(where: { $0.id == bid }) {
                    let g = max(0.0, ((self.setting(app.id).gain - 0.1) * 10).rounded() / 10)
                    self.update(app.id) { $0.gain = g }
                    self.showToast("\(app.name): \(Lpct(Int((g * 100).rounded())))")
                }
            }
        }
    }

    func showToast(_ msg: String) {
        statusToast = msg
        toastTask?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.statusToast = nil }
        }
        toastTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    // MARK: Presets

    func presetName(_ s: AppSetting) -> String {
        let builtIn = EQ.presetName(s.eqGains)
        if builtIn != "Özel" { return builtIn }
        return userPresets.first { $0.matches(s) }?.name ?? "Özel"
    }

    func savePreset(_ name: String, from id: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        let gains: [Float], qs: [Float]
        if id == Mixer.systemEQID {
            let s = currentSystemEQ; gains = s.eqGains; qs = s.eqQs
        } else {
            let s = setting(id); gains = s.eqGains; qs = s.eqQs
        }
        userPresets.removeAll { $0.name == n }
        userPresets.append(SavedPreset(name: n, gains: gains, q: qs))
        storePresets()
    }

    func deletePreset(_ name: String) {
        userPresets.removeAll { $0.name == name }
        storePresets()
    }

    private func storePresets() {
        guard !isPreview, let data = try? JSONEncoder().encode(userPresets) else { return }
        UserDefaults.standard.set(data, forKey: "eqPresets")
    }

    func resetAll() {
        for id in Array(settings.keys) { update(id) { $0 = AppSetting() } }
        timedMutes.removeAll()
        if let uid = currentOutputUID {
            systemEQByDevice.removeValue(forKey: uid)
            if !isPreview, let data = try? JSONEncoder().encode(systemEQByDevice) {
                UserDefaults.standard.set(data, forKey: "systemEQByDevice")
            }
            syncSystemEQTap()
        }
        expandedFX = nil
        refresh()
    }

    func setOutputVolume(_ v: Float) {
        outputVolume = v
        if !isPreview { Devices.setVolume(defaultOutput, Devices.output, v) }
    }
    func setInputVolume(_ v: Float) {
        inputVolume = v
        if !isPreview { Devices.setVolume(defaultInput, Devices.input, v) }
    }
    func setAlertVolume(_ v: Float) {
        alertVolume = v
        if !isPreview { Devices.setAlertVolume(v) }
    }
    func toggleOutputMute() {
        outputMuted.toggle()
        if !isPreview { Devices.setMuted(defaultOutput, Devices.output, outputMuted) }
    }
    func toggleInputMute() {
        inputMuted.toggle()
        if !isPreview { Devices.setMuted(defaultInput, Devices.input, inputMuted) }
    }
    func toggleAlertMute() {
        let v = alertVolume ?? 0
        if v > 0 { savedAlertVolume = v; setAlertVolume(0) } else { setAlertVolume(savedAlertVolume) }
    }

    func setDefaultOutput(_ id: AudioObjectID) {
        Devices.set(kAudioHardwarePropertyDefaultOutputDevice, id); refresh()
    }
    func setDefaultInput(_ id: AudioObjectID) {
        Devices.set(kAudioHardwarePropertyDefaultInputDevice, id); refresh()
    }
    func setEffectsOutput(_ id: AudioObjectID) {
        Devices.set(kAudioHardwarePropertyDefaultSystemOutputDevice, id); refresh()
    }

    // MARK: Tap Lifecycle

    private func isDucked(_ id: String) -> Bool {
        duckingActive && !Mixer.commBundleIDs.contains(id)
    }

    static func plan(_ s: AppSetting, device: SystemEQSetting, clean: Bool,
                     ducked: Bool, waiting: Bool) -> RenderSettings {
        let trim = device.eqActive ? EQ.linear(device.preampDB) : 1
        let gain: Float = waiting ? 0 : s.outputGain * trim * (ducked ? 0.25 : 1)
        return RenderSettings(gain: gain, balance: s.balanceValue, compressor: s.compActive ? s.compStrength : 0,
            chain: EQChain(app: s.eqEffective, appQ: s.eqQs, device: device.eqEffective, deviceQ: device.eqQs, clean: clean))
    }

    private func apply(_ id: String) {
        guard !isPreview else { return }
        let s = setting(id)
        let ducked = isDucked(id)
        let level = leveling && !Mixer.commBundleIDs.contains(id)
        guard let app = apps.first(where: { $0.id == id }), app.isRunning, (!s.isNeutral || ((ducked || level) && app.isPlaying)) else {
            if let t = taps.removeValue(forKey: id) { t.stop(); syncSystemMeters() }
            if let app = apps.first(where: { $0.id == id }) { syncMeter(app) }
            return
        }
        let defaultUID = outputs.first { $0.id == defaultOutput }?.uid
        let wanted = s.deviceUID.flatMap { uid in outputs.contains { $0.uid == uid } ? uid : nil } ?? defaultUID
        guard let uid = wanted else {
            if waiting(s) { taps[id]?.configure(RenderSettings(gain: 0)) }
            return
        }
        var plan = Mixer.plan(s, device: systemEQByDevice[uid] ?? SystemEQSetting(),
                              clean: cleanAudio, ducked: ducked, waiting: waiting(s))
        plan.level = level
        let wantAU = s.auActive ? s.auEffect : nil
        if let t = taps[id], t.deviceUID == uid, t.objects == app.objects,
           t.auProcessor?.descriptor == wantAU, !t.rateChanged {
            t.configure(plan)
            return
        }
        taps.removeValue(forKey: id)?.stop()
        meterTaps.removeValue(forKey: id)?.stop()
        taps[id] = makeTap(id, app.name) {
            try AppTap(objects: app.objects, deviceUID: uid, gain: plan.gain, chain: plan.chain,
                                  balance: plan.balance, compressor: plan.compressor, level: plan.level, auDescriptor: wantAU, auParams: s.auParams ?? [:])
        }
        syncSystemMeters()
    }

    /// Applies the per-device 10-band System Output EQ to all non-per-app-tapped audio when active.
    private func syncSystemEQTap(ownObjects: [AudioObjectID]? = nil) {
        guard !isPreview else { return }
        let seq = currentSystemEQ
        guard seq.eqActive, let uid = currentOutputUID else {
            systemEQTap?.stop(); systemEQTap = nil; systemEQDeviceUID = nil; systemEQExcluded = []
            return
        }
        let own = ownObjects ?? AudioObjectID.system.ids(kAudioHardwarePropertyProcessObjectList).filter {
            let p: pid_t = $0.get(kAudioProcessPropertyPID, default: pid_t(-1))
            return p == ownPID || (responsiblePID?(p) ?? p) == ownPID
        }
        let excluded = Array(Set(own + taps.values.flatMap(\.objects))).sorted()
        let plan = Mixer.plan(AppSetting(), device: seq, clean: cleanAudio, ducked: false, waiting: false)
        if let t = systemEQTap, systemEQDeviceUID == uid, systemEQExcluded == excluded, !t.rateChanged {
            t.configure(plan)
            return
        }
        systemEQTap?.stop()
        systemEQDeviceUID = uid
        systemEQExcluded = excluded
        systemEQTap = makeTap("system-eq", L("Sistem EQ")) {
            try AppTap(objects: [], deviceUID: uid, gain: plan.gain, chain: plan.chain,
                       global: true, excluding: excluded)
        }
    }

    // MARK: Meters (only while the panel is visible)

    func setMetering(_ on: Bool) {
        guard !isPreview, on != metering else { return }
        metering = on
        if on { refresh() } else {
            for t in meterTaps.values { t.stop() }
            meterTaps.removeAll()
            syncSystemMeters()
        }
    }

    private func syncSystemMeters() {
        guard !isPreview else { return }
        if metering {
            let excluded = taps.values.flatMap(\.objects).sorted()
            if systemTap == nil || excluded != systemExcluded {
                systemTap?.stop()
                systemExcluded = excluded
                systemTap = makeTap("system-meter", L("Çıkış")) {
                    try AppTap(objects: [], deviceUID: nil, gain: 1, global: true, excluding: excluded, spectrum: spectrumEnabled)
                }
            }
            let defaultInKind = inputs.first { $0.id == defaultInput }?.kind
            if micAuthorized, defaultInKind != .bluetooth {
                if inputMeter?.deviceID != defaultInput {
                    inputMeter?.stop()
                    inputMeter = InputMeter(device: defaultInput)
                }
            } else {
                inputMeter?.stop(); inputMeter = nil
            }
        } else {
            systemTap?.stop(); systemTap = nil
            inputMeter?.stop(); inputMeter = nil
        }
    }

    func requestMicAccess() {
        guard !isPreview else { return }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .denied {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.refresh() } }
        }
    }

    func takeSystemPeaks() -> (output: Float?, input: Float?) {
        let eqPeak = systemEQTap?.takePeak()
        let tapPeak = systemTap?.takePeak()
        let outPeak: Float? = switch (tapPeak, eqPeak) {
        case let (a?, b?): max(a, b)
        case let (a?, nil): a
        case let (nil, b?): b
        case (nil, nil): nil
        }
        return (outPeak, inputMeter?.takePeak())
    }

    private func syncMeter(_ app: AudioApp) {
        let want = metering && taps[app.id] == nil && app.isPlaying && app.isRunning
        guard want else { meterTaps.removeValue(forKey: app.id)?.stop(); return }
        if meterTaps[app.id]?.objects == app.objects { return }
        meterTaps.removeValue(forKey: app.id)?.stop()
        meterTaps[app.id] = makeTap("meter." + app.id, app.name) {
            try AppTap(objects: app.objects, deviceUID: nil, gain: 1)
        }
    }

    func takePeaks() -> [String: Float] {
        var out: [String: Float] = [:]
        for app in apps {
            if let t = taps[app.id] { out[app.id] = t.takePeak() }
            else if let t = meterTaps[app.id] { out[app.id] = t.takePeak() }
        }
        return out
    }

    func stopAll() {
        HotkeyManager.shared.unregisterAll()
        for t in taps.values { t.stop() }
        for t in meterTaps.values { t.stop() }
        taps.removeAll()
        meterTaps.removeAll()
        systemEQTap?.stop(); systemEQTap = nil
        systemTap?.stop(); systemTap = nil
        inputMeter?.stop(); inputMeter = nil
    }
}

/// Level meters live in their own object so a 20 Hz update only redraws the meter views.
@MainActor
final class Meters: ObservableObject {
    @Published private(set) var limiting: Set<String> = []
    @Published private(set) var spectrum: [Float] = []
    private var limitUntil: [String: Date] = [:]
    @Published private(set) var levels: [String: Float] = [:]
    @Published private(set) var system: Float = 0
    @Published private(set) var input: Float = 0
    @Published private(set) var holds: [String: Float] = [:]
    @Published private(set) var systemHold: Float = 0
    @Published private(set) var inputHold: Float = 0
    private var holdAge: [String: Int] = [:]
    private weak var mixer: Mixer?
    private var timer: Timer?

    init(mixer: Mixer?) { self.mixer = mixer }

    static func preview(_ levels: [String: Float], system: Float = 0, input: Float = 0, limiting: Set<String> = []) -> Meters {
        let m = Meters(mixer: nil)
        m.levels = levels
        m.spectrum = (0..<SpectrumProbe.bands).map { index -> Float in
            let x = Double(index)
            let a: Double = 0.24 * sin(x * 1.7)
            let b: Double = 0.20 * cos(x * 0.35)
            return Float(0.52 + a + b)
        }
        m.limiting = limiting
        m.system = system
        m.input = input
        m.holds = levels.mapValues { min(1, $0 + 0.09) }
        m.systemHold = system > 0 ? min(1, system + 0.08) : 0
        m.inputHold = input > 0 ? min(1, input + 0.12) : 0
        return m
    }

    func start() {
        guard let mixer, !mixer.isPreview, timer == nil else { return }
        mixer.setMetering(true)
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        guard let mixer, !mixer.isPreview else { return }
        timer?.invalidate(); timer = nil
        mixer.setMetering(false)
        limiting = []; limitUntil = [:]; spectrum = []
        levels = [:]; system = 0; input = 0
        holds = [:]; systemHold = 0; inputHold = 0; holdAge = [:]
    }

    private func hold(_ key: String, _ level: Float, _ old: Float) -> Float {
        if level >= old { holdAge[key] = 0; return level }
        let age = (holdAge[key] ?? 0) + 1
        holdAge[key] = age
        return age < 20 ? old : max(level, old - 0.02)
    }

    static func normalise(_ peak: Float) -> Float {
        guard peak > 0.000_01 else { return 0 }
        return max(0, min(1, (20 * log10(peak) + 54) / 54))
    }

    private func tick() {
        guard let mixer else { return }
        if mixer.spectrumEnabled, let tap = mixer.systemTap {
            let fresh = tap.spectrum?.read(rate:tap.sampleRate)
            let values = (0..<SpectrumProbe.bands).map { i in
                max(fresh?[i] ?? 0, i < spectrum.count ? spectrum[i] - 0.09 : 0)
            }
            if values != spectrum { spectrum = values }
        } else if !spectrum.isEmpty { spectrum = [] }
        let peaks = mixer.takePeaks()
        var next: [String: Float] = [:]
        for app in mixer.apps {
            let v = Meters.normalise(peaks[app.id] ?? 0)
            let old = levels[app.id] ?? 0
            let l = max(v, old - 0.04)
            if l > 0.005 { next[app.id] = l }
        }
        let now = Date()
        limitUntil = limitUntil.filter { $0.value > now }
        for (id,tap) in mixer.taps where tap.takeLimited() { limitUntil[id] = now.addingTimeInterval(0.6) }
        let lit = Set(limitUntil.keys)
        if lit != limiting { limiting = lit }
        if next != levels { levels = next }
        var nh: [String: Float] = [:]
        for app in mixer.apps {
            let h = hold(app.id, next[app.id] ?? 0, holds[app.id] ?? 0)
            if h > 0.005 { nh[app.id] = h }
        }
        if nh != holds { holds = nh }
        let (outPeak, inPeak) = mixer.takeSystemPeaks()
        let rawSys = outPeak.map(Meters.normalise) ?? (next.values.max() ?? 0)
        let sys = mixer.outputMuted ? 0 : max(rawSys, system - 0.04)
        if abs(sys - system) > 0.003 { system = sys }
        let inp = mixer.inputMuted ? 0 : max(inPeak.map(Meters.normalise) ?? 0, input - 0.04)
        if abs(inp - input) > 0.003 { input = inp }
        let sh = hold("·system", system, systemHold), ih = hold("·input", input, inputHold)
        if sh != systemHold { systemHold = sh }
        if ih != inputHold { inputHold = ih }
    }
}
