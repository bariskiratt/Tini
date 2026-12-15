// Opt-in integration probe. The only source tapped is this test's own afplay child.
// No global capture, microphone, Bluetooth commands or system setting changes.
import AVFoundation
import CoreAudio
import Foundation

func spin(_ seconds: Double) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}
func trace(_ message: String) { print(message); fflush(stdout) }

@MainActor func probe(_ watch: Bool) throws -> Int32 {
    let rate = 48000.0
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
    defer { try? FileManager.default.removeItem(at: url) }
    do {
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        buffer.frameLength = 48000
        for i in 0..<48000 {
            let x = Float(0.00001 * sin(2 * Double.pi * 440 * Double(i) / rate))
            for ch in 0..<2 { buffer.floatChannelData![ch][i] = x }
        }
        for _ in 0..<(watch ? 100 : 15) { try file.write(from: buffer) }
    }
    let player = Process()
    player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    player.arguments = [url.path]
    try player.run()
    defer { if player.isRunning { player.terminate() } }
    let mixer = Mixer(alwaysShow: player.processIdentifier)
    defer { mixer.stopAll() }
    let id = "pid:\(player.processIdentifier)"
    mixer.setWaitForDevice(true)
    mixer.setCleanAudio(true)
    for _ in 0..<30 where !mixer.apps.contains(where: { $0.id == id }) { spin(0.1); mixer.refresh() }
    guard let app = mixer.apps.first(where: { $0.id == id }), !app.objects.isEmpty,
          app.objects.allSatisfy({ $0.get(kAudioProcessPropertyPID, default: pid_t(-1)) == player.processIdentifier }),
          let current = mixer.currentOutputUID else { trace("FAIL test source or output unavailable"); return 1 }
    let pods = mixer.outputs.first { $0.kind == .bluetooth && $0.name.localizedCaseInsensitiveContains("AirPods") }
    if watch && pods == nil { trace("SKIP no AirPods output"); return 2 }
    let uid = pods?.uid ?? current
    trace("source isolated, target \(pods == nil ? "default" : "AirPods")")
    func assign(_ output: String) { mixer.update(id) { $0.deviceUID = output; $0.gain = 0.5 } }
    assign(uid)
    func peak() -> Float {
        spin(0.7)
        _ = mixer.taps[id]?.takePeak()
        _ = mixer.taps[id]?.takeInputPeak()
        spin(0.4)
        return mixer.taps[id]?.takePeak() ?? -1
    }
    let first = peak()
    trace("start peak \(first), rate \(mixer.taps[id]?.sampleRate ?? 0), error \(mixer.lastError?.code ?? "none")")
    guard let input = mixer.taps[id]?.takeInputPeak(), input > 0,
          abs(first / input - 0.5) < 0.01, mixer.taps[id]?.deviceUID == uid else { return 1 }
    if !watch {
        assign("tini.test.unavailable")
        let muted = peak()
        guard muted == 0, let live = mixer.taps[id]?.takeInputPeak(), live > 0, mixer.waiting(mixer.setting(id)), player.isRunning else { trace("FAIL missing route \(muted)"); return 1 }
        assign(uid)
        let restored = peak()
        trace("missing UID input \(live), peak \(muted), restored \(restored)")
        return restored > 0 && !mixer.waiting(mixer.setting(id)) ? 0 : 1
    }
    trace("READY for AirPods disconnect and reconnect")
    let start = Date()
    var last = "", silent = false, absent = false
    while player.isRunning && Date().timeIntervalSince(start) < 85 {
        spin(0.05)
        let wait = mixer.waiting(mixer.setting(id))
        let tap = mixer.taps[id]
        let value = tap?.takePeak() ?? -1
        let state = wait ? "missing" : tap?.deviceUID == uid ? "assigned" : "transition"
        if state != last {
            trace(String(format:"%.3f s %@ peak %.8f",Date().timeIntervalSince(start),state,value))
            last = state
        }
        if wait {
            absent = true
            if let tap, tap.deviceUID != uid, tap.takeInputPeak() > 0 {
                if value > 0 { trace("FAIL nonzero output while waiting"); return 1 }
                if value == 0 && !silent { silent = true; trace("waiting tap active, peak zero") }
            }
        } else if absent && tap?.deviceUID == uid && value > 0 {
            trace("AirPods signal restored, waiting tap verified \(silent)")
            return silent ? 0 : 2
        }
    }
    trace("INCOMPLETE physical cycle")
    return 2
}
MainActor.assumeIsolated {
    do {
        if CommandLine.arguments.contains("--spotify") {
            let np = NowPlaying()
            guard np.spotifyRunning else { trace("SKIP Spotify is closed"); exit(2) }
            let t = Date()
            np.start()
            while !np.hasTrack && Date().timeIntervalSince(t) < 8 { spin(0.02) }
            let result = np.hasTrack && !np.title.isEmpty && !np.artist.isEmpty
            trace("Spotify metadata \(result), playing \(np.playing), elapsed \(Int(Date().timeIntervalSince(t)*1000)) ms")
            np.stop()
            exit(result ? 0 : 2)
        }
        let result = try probe(CommandLine.arguments.contains("--watch"))
        trace("route test exit \(result)")
        exit(result)
    } catch { trace("FAIL \(error)"); exit(1) }
}
