import AVFoundation
import AppKit
import CoreAudio
import Foundation
import SwiftUI

// Self-test: `open -W Tini.app --args --selftest <pid> <out-file>` (the target plays a 440 Hz tone)
// Taps the given process and checks volume, Overdrive, two EQ bands, preamp, Q, bypass and the meters against the
// computed values. Offline lines check the settings migration and the soft limiter without playing anything loud.
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--selftest"), args.count > i + 2, let pid = Int32(args[i + 1]) {
    let outPath = args[i + 2]
    var lines: [String] = []
    let started = Date()
    MainActor.assumeIsolated {
        // Offline 1: old 5-band settings and presets decode and migrate to 10 bands (no crash, curve kept).
        let oldJSON = #"{"com.x":{"gain":0.8,"muted":false,"eq":[6,3,0,0,0],"q":[0.9,0.9,1.6,0.9,0.9]},"com.y":{"gain":1,"muted":false,"eq":[0,0,0,0,0]}}"#
        let oldPresets = #"[{"name":"Eski","gains":[-4,-1,3,4,1],"q":[0.9,0.9,1.6,0.9,0.9]}]"#
        if let saved = try? JSONDecoder().decode([String: AppSetting].self, from: Data(oldJSON.utf8)),
           var presets = try? JSONDecoder().decode([SavedPreset].self, from: Data(oldPresets.utf8)) {
            let (m, changed) = Mixer.migrate(saved)
            let x = m["com.x"]
            _ = presets[0].migrate()
            let ok = changed && x?.eq?.count == 10 && x?.q == nil && x?.eq?.first == 6 && x?.eq?.last == 0
                && x?.gain == 0.8 && m["com.y"] == nil && presets[0].gains.count == 10 && presets[0].q.count == 10
            lines.append("migrate 5→10 bands: x.eq=\(x?.eq ?? []) preset=\(presets[0].gains) \(ok ? "PASS" : "FAIL")")
        } else {
            lines.append("migrate FAIL: old-format JSON did not decode")
        }
        // Offline 2: the render's soft limiter. Exact below the knee, never reaches full scale, monotonic.
        var maxOut: Float = 0, exact = true, monotonic = true, prev: Float = -2
        for k in -800...800 {
            let x = Float(k) / 100            // −8…+8 (gain 2 × Overdrive 4 on a full-scale signal)
            let y = Limiter.soft(x)
            if abs(x) <= Limiter.knee && y != x { exact = false }
            if y < prev { monotonic = false }
            prev = y; maxOut = max(maxOut, abs(y))
        }
        lines.append(String(format: "limiter offline: max|out|=%.4f (<1) exact below %.2f=%@ monotonic=%@ %@", maxOut, Limiter.knee,
                            exact ? "yes" : "no", monotonic ? "yes" : "no", maxOut < 1 && exact && monotonic ? "PASS" : "FAIL"))

        // Offline 3: smart compressor boosts quiet signals and compresses loud ones without exceeding 1.
        var envQ: Float = 0, envL: Float = 0, outQ: Float = 0, outL: Float = 0
        for _ in 0..<4800 {
            outQ = Compressor.process(0.03, env: &envQ, level: 2, fs: 48000)
            outL = Compressor.process(0.60, env: &envL, level: 2, fs: 48000)
        }
        let compOK = outQ > 0.05 && (outL / 0.60) < (outQ / 0.03) && Limiter.soft(outL) < 1
        lines.append(String(format: "compressor offline: quietRatio=%.2fx loudRatio=%.2fx %@",
                            outQ / 0.03, outL / 0.60, compOK ? "PASS" : "FAIL"))

        // Offline 4: Audio Unit discovery & real Apple AU instantiation.
        let auCount = AUCatalog.available.count
        let auProc = AUCatalog.available.first.flatMap { AUProcessor(descriptor: $0, sampleRate: 48000) }
        let auParamsCount = auProc?.parameters().count ?? 0
        lines.append("audio units offline: found=\(auCount) init=\(auProc != nil) params=\(auParamsCount) \(auCount >= 5 && auProc != nil && auParamsCount > 0 ? "PASS" : "FAIL")")

        let mixer = Mixer(alwaysShow: pid)
        var probeOtherInput = false
        guard let app = mixer.apps.first(where: { a in
            a.objects.contains { $0.get(kAudioProcessPropertyPID, default: pid_t(-1)) == pid }
        }) else {
            lines.append("FAIL: pid \(pid) not in audio process list; apps=\(mixer.apps.map(\.id))")
            return
        }
        lines.append("app=\(app.id) objects=\(app.objects.count) playing=\(app.isPlaying)")
        func measure(_ tap: AppTap) -> (Float, Float, Float, Float) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))   // let the ramp / filters settle
            tap.state[2] = 0; tap.state[3] = 0; tap.state[4] = 0
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))   // whole test must fit inside the 30 s tone
            let n = max(tap.state[4], 1)
            let inRMS = (tap.state[2] / n).squareRoot(), outRMS = (tap.state[3] / n).squareRoot()
            return (tap.state[4], inRMS, outRMS, inRMS > 0 ? outRMS / inRMS : 0)
        }
        /// Applies a setting from scratch, measures the tone and compares the ratio with `expect`.
        func check(_ label: String, tol: Float = 0.05, expect: (AppTap) -> Float, _ change: (inout AppSetting) -> Void) {
            MainActor.assumeIsolated {
                mixer.update(app.id) { $0 = AppSetting(); change(&$0) }
                guard let tap = mixer.taps[app.id] else {
                    lines.append("\(label) FAIL: no tap: \(mixer.lastError?.code ?? "?") setting=\(mixer.setting(app.id))")
                    return
                }
                let e = expect(tap)
                let (frames, inRMS, _, ratio) = measure(tap)
                lines.append(String(format: "%@ frames=%.0f inRMS=%.4f ratio=%.3f expected=%.3f %@", label, frames, inRMS, ratio, e,
                                    inRMS > 0.001 && abs(ratio - e) < tol ? "PASS" : "FAIL"))
            }
        }
        check("gain=0.30", expect: { _ in 0.3 }) { $0.gain = 0.3 }
        check("gain=1.50", expect: { _ in 1.5 }) { $0.gain = 1.5 }
        // Overdrive: the multiplier is applied in the render on top of the volume.
        check("overdrive 0.30×2", expect: { _ in 0.6 }) { $0.gain = 0.3; $0.driveOn = true; $0.drive = 2 }
        check("overdrive 0.30×4", expect: { _ in 1.2 }) { $0.gain = 0.3; $0.driveOn = true; $0.drive = 4 }
        // Two EQ bands near the 440 Hz tone, each against the cascade's computed response; the second adds the preamp.
        var g500 = EQ.flat; g500[4] = -12
        var g250 = EQ.flat; g250[3] = -12
        check("eq 500Hz-12dB", tol: 0.03, expect: { Float(EQ.magnitude(g500, at: 440, fs: $0.sampleRate)) }) { $0.eq = g500 }
        check("eq 250Hz-12dB preamp+6dB", tol: 0.03,
              expect: { Float(EQ.magnitude(g250, preamp: 6, at: 440, fs: $0.sampleRate)) }) { $0.eq = g250; $0.preamp = 6 }
        // Panel open (metering + global system tap) must not change the per-app gain, and the system meter must see audio.
        mixer.update(app.id) { $0 = AppSetting(); $0.gain = 0.3 }
        mixer.setMetering(true)
        if let tap = mixer.taps[app.id] {
            _ = mixer.takeSystemPeaks()
            let (frames, inRMS, _, ratio) = measure(tap)
            let sysPeak = mixer.takeSystemPeaks().output ?? 0
            let inPeak = inRMS * Float(2).squareRoot()
            lines.append(String(format: "panel-open gain=0.30 frames=%.0f ratio=%.3f %@", frames, ratio,
                                inRMS > 0.001 && abs(ratio - 0.3) < 0.05 ? "PASS" : "FAIL"))
            lines.append(String(format: "system meter tap=%@ peak=%.4f (tone in-peak %.4f → %.2fx) %@",
                                mixer.systemTap != nil ? "yes" : "no", sysPeak, inPeak, inPeak > 0 ? sysPeak / inPeak : 0,
                                mixer.systemTap != nil && sysPeak > 0.001 ? "PASS" : "FAIL"))
            // Isolated check of the same exclusion rule: other processes are excluded too, so only Tını's own
            // processed output remains. Expect ≈0.30× the tone (1.30× would mean double counting).
            let own = ProcessInfo.processInfo.processIdentifier
            let rest = AudioObjectID.system.ids(kAudioHardwarePropertyProcessObjectList)
                .filter { $0.get(kAudioProcessPropertyPID, default: pid_t(-1)) != own }
            if let iso = try? AppTap(objects: [], deviceUID: nil, gain: 1, global: true, excluding: rest) {
                RunLoop.main.run(until: Date().addingTimeInterval(0.4)); _ = iso.takePeak()
                RunLoop.main.run(until: Date().addingTimeInterval(1.5))
                let r = inPeak > 0 ? iso.takePeak() / inPeak : 0
                iso.stop()
                lines.append(String(format: "system meter isolated: %.2fx of tone (expect 0.30, no double count) %@", r,
                                    abs(r - 0.3) < 0.06 ? "PASS" : "FAIL"))
            } else {
                lines.append("system meter isolated FAIL: no global tap")
            }
            let others = mixer.apps.filter { $0.isPlaying && $0.id != app.id }.map(\.name)
            lines.append("other apps playing during test: \(others.isEmpty ? "none" : others.joined(separator: ", "))")
        } else {
            lines.append("panel-open FAIL: no tap")
        }
        if !mixer.micAuthorized {
            let st = ["notDetermined", "restricted", "denied", "authorized"][min(3, AVCaptureDevice.authorizationStatus(for: .audio).rawValue)]
            lines.append("input meter: SKIP (microphone permission \(st); the self-test never prompts. In the app the Giriş row shows \"İzin ver\"\(st == "denied" ? ", which opens Privacy › Microphone" : ""))")
        } else if mixer.inputs.first(where: { $0.id == mixer.defaultInput })?.kind == .bluetooth {
            // The app never opens a Bluetooth input (AirPods would drop to HFP). The same InputMeter is verified on a
            // non-Bluetooth input after the tone checks (it needs no tone), without changing the default input.
            probeOtherInput = true
        } else if let im = mixer.inputMeter {
            // PASS needs a real level. Callbacks with digital silence are reported as SKIP with the cause, no callbacks as FAIL.
            _ = mixer.takeSystemPeaks()
            let s0 = im.samples[0]
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            let ip = mixer.takeSystemPeaks().input ?? 0
            let n = im.samples[0] - s0
            let vol = mixer.inputVolume.map { String(format: "%.2f", $0) } ?? "n/a"
            if ip > 0.00001 {
                lines.append(String(format: "input meter samples=%.0f peak=%.5f (%.1f dBFS) PASS", n, ip, 20 * log10(ip)))
            } else if n > 0 {
                lines.append(String(format: "input meter: SKIP (IOProc delivered %.0f samples of exact digital silence; input muted=%@ volume=%@. macOS is withholding the microphone signal, so the level can't be verified)",
                                    n, mixer.inputMuted ? "yes" : "no", vol))
            } else {
                lines.append("input meter FAIL: IOProc started but delivered no samples in 1 s")
            }
        } else {
            lines.append("input meter FAIL: microphone authorized but the input IOProc did not start")
        }
        mixer.setMetering(false)
        // Q: the 500 Hz band at -12 dB with a narrow Q 4.0; the tone must follow the cascade with that Q.
        var narrow = EQ.flatQ; narrow[4] = 4.0
        check("eq 500Hz Q=4.0", tol: 0.03, expect: { Float(EQ.magnitude(g500, q: narrow, at: 440, fs: $0.sampleRate)) }) {
            $0.eq = g500; $0.q = narrow
        }
        // Bypass: same band and a preamp, EQ switched off, gain 0.30 keeps the tap; the tone must pass flat (gain only).
        check("eq bypass (preamp ignored)", expect: { _ in 0.3 }) { $0.gain = 0.3; $0.eq = g500; $0.preamp = 6; $0.eqOff = true }
        // L/R balance: full left (-1.0) keeps ch0 at 1.00 and silences ch1.
        mixer.update(app.id) { $0 = AppSetting(); $0.balance = -1.0 }
        if let tap = mixer.taps[app.id] {
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            tap.state[2] = 0; tap.state[3] = 0; tap.state[4] = 0; tap.state[12] = 0
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            let n = max(tap.state[4], 1)
            let inRMS = (tap.state[2] / n).squareRoot()
            let rL = inRMS > 0 ? (tap.state[3] / n).squareRoot() / inRMS : 0
            let rR = inRMS > 0 ? (tap.state[12] / n).squareRoot() / inRMS : 0
            lines.append(String(format: "balance left=-1.0 ch0=%.3f ch1=%.3f %@", rL, rR,
                                inRMS > 0.001 && abs(rL - 1.0) < 0.05 && rR < 0.01 ? "PASS" : "FAIL"))
        } else {
            lines.append("balance left=-1.0 FAIL: no tap")
        }
        mixer.update(app.id) { $0 = AppSetting() }
        let cleared = mixer.taps[app.id] == nil && mixer.systemTap == nil
        lines.append("tap removed after reset: \(mixer.taps[app.id] == nil) system tap removed: \(mixer.systemTap == nil) \(cleared ? "PASS" : "FAIL")")
        // Meter: an untouched app gets an unmuted meter-only tap while the panel is open.
        mixer.setMetering(true)
        _ = mixer.takePeaks()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let peak = mixer.takePeaks()[app.id] ?? 0
        let meterTap = mixer.meterTaps[app.id] != nil
        lines.append(String(format: "meter tap=%@ peak=%.4f %@", meterTap ? "yes" : "no", peak,
                            meterTap && peak > 0.001 ? "PASS" : "FAIL"))
        mixer.setMetering(false)
        lines.append("meter tap removed after close: \(mixer.meterTaps.isEmpty) \(mixer.meterTaps.isEmpty ? "PASS" : "FAIL")")
        // Built-in mic first; only if it delivers exact silence (e.g. lid closed) try the next non-Bluetooth input.
        if probeOtherInput {
            let candidates = mixer.inputs.filter { $0.kind == .builtIn } + mixer.inputs.filter { $0.kind != .builtIn && $0.kind != .bluetooth }
            var silent: [String] = []
            var done = false
            for dev in candidates {
                guard let im = InputMeter(device: dev.id) else { continue }
                _ = im.takePeak()
                let s0 = im.samples[0]
                RunLoop.main.run(until: Date().addingTimeInterval(1))
                let ip = im.takePeak(), n = im.samples[0] - s0
                im.stop()
                if ip > 0.00001 {
                    lines.append(String(format: "input meter (%@; default input is Bluetooth, left unchanged%@) samples=%.0f peak=%.5f (%.1f dBFS) PASS",
                                        dev.name, silent.isEmpty ? "" : "; silent first: \(silent.joined(separator: ", "))",
                                        n, ip, 20 * log10(ip)))
                    done = true
                    break
                } else if n > 0 {
                    silent.append(dev.name)
                } else {
                    lines.append("input meter FAIL: \(dev.name) IOProc started but delivered no samples in 1 s")
                    done = true
                    break
                }
            }
            if !done {
                lines.append(silent.isEmpty ? "input meter: SKIP (Bluetooth input and no other input device to verify on)"
                    : "input meter: SKIP (exact digital silence from \(silent.joined(separator: ", ")); macOS is withholding the signal)")
            }
        }
    }
    lines.append(String(format: "elapsed %.1f s (tone is 30 s, started ~1.5 s earlier)", Date().timeIntervalSince(started)))
    try? lines.joined(separator: "\n").write(toFile: outPath, atomically: true, encoding: .utf8)
    exit(0)
}

#if canImport(Sparkle)
// Validate the installed bundle before publishing. No mixer or audio permissions.
if args.contains("--verify-updater") {
    do {
        try MainActor.assumeIsolated {
            _ = NSApplication.shared
            try Updates.validateConfiguration()
        }
        print("PASS Sparkle updater initialization")
        exit(0)
    } catch {
        print("Updater initialization failed: ", error)
        exit(1)
    }
}
#endif

// Snapshot: `Tini --snapshot <dir> [--lang en|tr]` renders the real Panel and floating EQ window with fake data to PNGs (light + dark).
if let i = args.firstIndex(of: "--snapshot"), args.count > i + 1 {
    let dir = args[i + 1]
    Loc.shared.persist = false   // a render must never change the saved language
    if let j = args.firstIndex(of: "--lang"), args.count > j + 1, let l = AppLang(rawValue: args[j + 1]) { Loc.shared.lang = l }
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let levels: [String: Float] = ["com.spotify.client": 0.82, "com.apple.FaceTime": 0.55,
                                       "com.apple.Safari": 0.38, "com.google.Chrome": 0.7]
        // The panel is shown the way the menu bar window floats over the desktop: a real macOS wallpaper (blurred, as the
        // popover material blurs it), the window's rounded corners, hairline and shadow. The panel itself is the real view.
        func wallpaper(_ dark: Bool) -> NSImage? {
            NSImage(contentsOfFile: "/System/Library/Desktop Pictures/.thumbnails/Sonoma \(dark ? "Dark" : "Light").heic")
        }
        func floating<V: View>(_ view: V, dark: Bool, radius: CGFloat = 10) -> some View {
            view
                .background {
                    if let img = wallpaper(dark) {   // what the material blurs: the desktop right behind the window
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill).blur(radius: 40, opaque: true)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(dark ? 0.22 : 0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
                .padding(20)
                .background {
                    if let img = wallpaper(dark) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill).blur(radius: 2)
                    }
                }
                .clipped()
        }
        func snap<V: View>(_ view: V, name: String, look: NSAppearance.Name) {
            let host = NSHostingView(rootView: floating(view, dark: look == .darkAqua))
            let win = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 600, height: 400),
                               styleMask: [.borderless], backing: .buffered, defer: false)
            win.isOpaque = false
            win.backgroundColor = .clear
            win.appearance = NSAppearance(named: look)
            win.contentView = host
            host.layoutSubtreeIfNeeded()
            win.setContentSize(host.fittingSize)
            win.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.45))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { win.orderOut(nil); return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
            win.orderOut(nil)
        }
        for (suffix, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let mPanel = Mixer.preview()
            let meters = Meters.preview(levels, system: 0.8, input: 0.46)
            snap(Panel().environmentObject(mPanel).environmentObject(meters), name: "panel-\(suffix)", look: look)

            let quality = Mixer.preview()
            quality.setCleanAudio(true)
            quality.setSpectrum(true)
            quality.setWaitForDevice(true)
            quality.update("com.apple.Safari") { $0.deviceUID = "disconnected" }
            let qualityMeters = Meters.preview(levels.filter { $0.key != "com.apple.Safari" },
                                                system: 0.8, input: 0.46, limiting: ["com.spotify.client"])
            snap(Panel().environmentObject(quality).environmentObject(qualityMeters), name: "quality-\(suffix)", look: look)

            for section in SettingsSection.allCases {
                snap(Panel(section: section).environmentObject(quality).environmentObject(qualityMeters),
                     name: "settings-\(section.rawValue)-\(suffix)", look: look)
            }

            quality.setCompact(true)
            quality.setSpectrum(false)
            snap(Panel().environmentObject(quality).environmentObject(qualityMeters), name: "compact-\(suffix)", look: look)

            let mExpanded = Mixer.preview(expanded: "com.spotify.client")
            snap(Panel().environmentObject(mExpanded).environmentObject(meters), name: "expanded-\(suffix)", look: look)

            // Safari's curve cuts the lows (−6…−1 dB): shows the fill bars below 0 dB in the inline EQ.
            let mCut = Mixer.preview(expanded: "com.apple.Safari")
            snap(Panel().environmentObject(mCut).environmentObject(meters), name: "fx-cut-\(suffix)", look: look)

            // Sistem rows folded: the header shows the live output strip instead.
            let mFolded = Mixer.preview()
            mFolded.collapsed = ["sistem"]
            snap(Panel().environmentObject(mFolded).environmentObject(meters), name: "folded-\(suffix)", look: look)

            let mSysEQ = Mixer.preview(expanded: Mixer.systemEQID, sysEQ: true)
            snap(Panel().environmentObject(mSysEQ).environmentObject(meters), name: "syseq-\(suffix)", look: look)

            // Same state as the expanded row, so the row's preset popup and the window show the same name.
            snap(EQWindowView(appID: "com.spotify.client", initialPinned: true, onClose: {}).environmentObject(mExpanded),
                 name: "eq-\(suffix)", look: look)
            // Unsaved custom curve: window shows "Özel" with "+ Kaydet".
            let mEQ = Mixer.preview(custom: true)
            snap(EQWindowView(appID: "com.spotify.client", initialPinned: true, onClose: {}).environmentObject(mEQ),
                 name: "eq-custom-\(suffix)", look: look)

            let mEmpty = Mixer.preview(empty: true)
            snap(Panel().environmentObject(mEmpty).environmentObject(Meters.preview([:])), name: "empty-\(suffix)", look: look)

            let mNoMic = Mixer.preview(mic: false)
            snap(Panel().environmentObject(mNoMic).environmentObject(meters), name: "nomic-\(suffix)", look: look)
        }
        // Notch player, closed and open, on a 14" MacBook Pro notch (fake track) over the top of a dark wallpaper.
        let np = NowPlaying()
        np.title = "Karma Police"; np.artist = "Radiohead"; np.playing = true; np.hasTrack = true
        np.artwork = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in
            NSGradient(colors: [NSColor(srgbRed: 0.85, green: 0.45, blue: 0.2, alpha: 1),
                                NSColor(srgbRed: 0.25, green: 0.2, blue: 0.5, alpha: 1)])?.draw(in: r, angle: -60)
            return true
        }
        var geo = NotchGeometry(notchW: 185, notchH: 32, hasNotch: true)
        for (name, open) in [("notch-closed", false), ("notch-open", true), ("notch-long", false),
                             ("notch-short", false), ("notch-external", false), ("notch-paused", true)] {
            if name == "notch-short" { np.title = "Hi"; np.artist = "Sia"; np.artwork = nil }
            if name == "notch-external" { geo = NotchGeometry(notchW: 0, notchH: 24, hasNotch: false) }
            if name == "notch-paused" { np.playing = false }
            if name == "notch-long" { np.title = "The Adults Are Talking"; np.artist = "The Strokes" }
            let view = ZStack(alignment: .top) {
                if let img = wallpaper(true) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill).blur(radius: 2) }
                Rectangle().fill(.black.opacity(0.35)).frame(height: geo.notchH)
                NotchView(np: np, ui: NotchUI(geo: geo, expanded: open))
            }
            .frame(width: 640, height: geo.open.height + 40, alignment: .top)
            .clipped()
            let host = NSHostingView(rootView: view)
            let win = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 640, height: geo.open.height + 40),
                               styleMask: [.borderless], backing: .buffered, defer: false)
            win.contentView = host
            win.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(0.45))
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
            }
            win.orderOut(nil)
        }
        if !Loc.missing.isEmpty { FileHandle.standardError.write(Data(("untranslated keys: " + Loc.missing.sorted().joined(separator: " | ") + "\n").utf8)) }
    }
    exit(0)
}

guard InstanceLock.enter() else { exit(0) }
TiniApp.main()
