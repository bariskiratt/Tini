// Standalone production-DSP tests. Never starts TiniApp, Core Audio, AppleScript or a microphone.
import AppKit
import CoreAudio
import Foundation

var failures = 0, checks = 0
func check(_ ok: Bool, _ label: String) {
    checks += 1
    print(ok ? "PASS" : "FAIL", label)
    if !ok { failures += 1 }
}

func process(_ engine: StereoEngine, _ input: [Float], right: Float = 1) -> ([Float],[Float]) {
    var l = input, r = input.map { $0*right }
    l.withUnsafeMutableBufferPointer { a in
        r.withUnsafeMutableBufferPointer { b in
            for start in stride(from: 0, to: a.count, by: 512) {
                engine.process(a.baseAddress!+start, b.baseAddress!+start, frames: min(512,a.count-start))
            }
        }
    }
    return (l,r)
}

var gate = CaptureGate()
gate.failed("music", error: AppTap.Failure(step:"tap",status:OSStatus(kAudioDevicePermissionsError)), now:0)
check((0..<1000).allSatisfy { !gate.allows("meter",now:Double($0)) } && !gate.allows("music",now:4000),
      "permission denial stops all automatic capture attempts")
for step in ["aggregate", "ioproc", "start"] {
    var later = CaptureGate()
    later.failed("music", error: AppTap.Failure(step:step, status:OSStatus(kAudioDevicePermissionsError)), now:0)
    check(!later.allows("meter", now:4000) && !later.allows("music", now:4000), "permission denial during " + step + " stops retries")
}
gate.reset()
check(gate.allows("music",now:1), "manual retry reopens capture")
gate.failed("music",error:AppTap.Failure(step:"start",status:OSStatus(kAudioHardwareBadDeviceError)),now:2)
check(!gate.allows("music",now:3) && gate.allows("other",now:3) && gate.allows("music",now:6),
      "disconnected devices back off independently")
let lockFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
if let fd = InstanceLock.acquire(at:lockFile) {
    check(InstanceLock.acquire(at:lockFile) == nil, "duplicate app refused")
    close(fd)
    let again = InstanceLock.acquire(at:lockFile)
    check(again != nil, "instance lock released on close")
    if let again { close(again) }
    try? FileManager.default.removeItem(at:lockFile)
} else { check(false, "instance lock unavailable") }
let bass = EQ.presets.first { $0.name == "Bas+" }!.gains
func tone(_ rate: Int, _ hz: Double, _ amplitude: Double) -> [Float] {
    (0..<(rate*2)).map { Float(amplitude * sin(2 * Double.pi * hz * Double($0) / Double(rate))) }
}
func stats(_ samples: [Float], _ rate: Int, _ hz: Double) -> (Float,Float) {
    var x = 0.0, y = 0.0, e = 0.0
    for (i,v) in samples.suffix(rate).enumerated() {
        let phase = 2 * Double.pi * hz * Double(i) / Double(rate)
        x += Double(v)*cos(phase); y += Double(v)*sin(phase); e += Double(v)*Double(v)
    }
    let fundamental = 2*(x*x+y*y)/Double(rate)
    return (Float(sqrt(2*fundamental/Double(rate))), Float(100*sqrt(max(0,(e-fundamental)/fundamental))))
}
for rate in [44100,48000,96000] {
    let dsp = StereoEngine(rate: Double(rate))
    let tone64 = tone(rate,64,pow(10,-6.0/20))
    var config = RenderSettings(gain: 1.5, chain: EQChain(app: bass))
    dsp.publish(config)
    let old = stats(process(dsp,tone64).0, rate, 64)
    check(dsp.takeLimited() && !dsp.takeLimited() && old.1 > 15, "legacy limiter activity, reset and baseline at \(rate)")
    config.chain.clean = true
    dsp.publish(config)
    let clean = stats(process(dsp,tone64).0,rate,64)
    print("64 Hz / -6 dBFS / 150% / Bas+ @", rate, "THD %", old.1, "->", clean.1, "fundamental peak", old.0, "->", clean.0)
    check(clean.1 < 0.01 && clean.0 > 0.74 && clean.0 < 0.76, "auto headroom at \(rate)")
    config.chain.device = bass
    config.chain.deviceQ[1] = 4
    config.chain.clean = false
    config.gain = 1
    dsp.publish(config)
    let expected = EQ.magnitude(bass, at: 64, fs: Double(rate)) * EQ.magnitude(bass,q:config.chain.deviceQ,at:64,fs:Double(rate))
    let combined = stats(process(dsp,tone(rate,64,0.01)).0,rate,64)
    check(abs(Double(combined.0) - expected*0.01) < 0.00001, "two independent Q curves at \(rate)")
    config.chain.clean = true
    dsp.publish(config)
    let compensated = stats(process(dsp,tone64).0,rate,64)
    check(compensated.0 > 0.49 && compensated.0 < 0.51 && compensated.1 < 0.01, "combined compensation at \(rate)")
}
// Independent 1 Hz grid checks the adaptive trim against the plotted transfer function.
for rate in [44100.0, 48000, 96000, 192000] {
    var worst = 0.0
    for preset in EQ.allBuiltInPresets {
        let chain = EQChain(app: preset.gains, clean: true)
        let trim = Double(EQChain.correction(chain.sections(rate: rate)))
        var peak = 0.0
        for f in 20...20000 {
            let level = EQ.magnitude(preset.gains, at: Double(f), fs: rate) * trim
            if !level.isFinite { peak = .infinity; break }
            peak = max(peak, level)
        }
        worst = max(worst, peak)
    }
    print("20 Hz – 20 kHz, \(EQ.allBuiltInPresets.count) presets, \(Int(rate)) Hz: worst overshoot \(20 * log10(worst)) dB")
    check(abs(20 * log10(worst)) < 0.01, "preset sweep at \(Int(rate))")
}
let dsp = StereoEngine(rate: 48000)
dsp.publish(RenderSettings(gain: 1, compressor: 2))
let (l,r) = process(dsp,Array(repeating:0.55,count:4800),right:0.1)
check(abs(r.last!/l.last! - 0.1) < 1e-5 && l.last! < 0.55, "stereo compressor keeps channel ratio")
dsp.publish(RenderSettings(gain: 8,chain: EQChain(clean:true)))
let (loud,quiet) = process(dsp,Array(repeating:0.8,count:1024),right:0.25)
check(loud.max()! <= 0.990001 && abs(quiet.last!/loud.last! - 0.25) < 1e-5 && dsp.takeLimited(), "stereo ceiling")
check(dsp.takePeak() > 0.98 && dsp.takePeak() == 0, "peak meter and reset")
let dry = StereoEngine(rate:48000)
dry.publish(RenderSettings(gain:1))
let noise: [Float] = [-1,0,0.1,0.98,1]
check(process(dry,noise).0 == noise, "flat at unity is transparent")
dry.publish(RenderSettings(gain:1,chain:EQChain(app:bass)))
let transition = process(dry,Array(repeating:0.25,count:1024)).0
check(transition.first == 0.25 && transition.last! > 0.45, "EQ change starts dry and fades in")
dry.publish(RenderSettings(gain:0))
_ = process(dry,noise)
check(process(dry,noise).0.allSatisfy { $0 == 0 }, "mute after gain ramp")
let stress = StereoEngine(rate:48000)
let done = DispatchGroup()
done.enter()
DispatchQueue.global().async {
    for i in 0..<5000 {
        stress.publish(RenderSettings(gain: Float(i%9)*0.25,chain: EQChain(app:i%2 == 0 ? bass : EQ.flat)))
    }
    stress.publish(RenderSettings(gain:0.5))
    done.leave()
}
var stable = true
for _ in 0..<3000 {
    let pair = process(stress,Array(repeating:0.25,count:64))
    stable = stable && pair.0 == pair.1 && pair.0.allSatisfy { $0.isFinite && abs($0) <= 1 }
}
done.wait()
for _ in 0..<3 { _ = process(stress,Array(repeating:0.25,count:1024)) }
check(stable && process(stress,[0.25]).0 == [0.125], "5000 publications against stereo callbacks, latest wins")

// Exercise the production input/output adapter with buffers larger than one AU chunk.
func adapter(planar: Bool, mono: Bool, meter: Bool, missingInput: Int? = nil, missingOutput: Int? = nil) {
    let n = 5197
    let input = AudioBufferList.allocate(maximumBuffers: planar && !mono ? 2 : 1)
    let output = AudioBufferList.allocate(maximumBuffers: planar ? 2 : 1)
    let src = UnsafeMutablePointer<Float>.allocate(capacity: 2*n)
    let dst = UnsafeMutablePointer<Float>.allocate(capacity: 2*n)
    let sl = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
    let sr = UnsafeMutablePointer<Float>.allocate(capacity: 4096)
    let counters = UnsafeMutablePointer<Float>.allocate(capacity: 13)
    defer {
        input.unsafeMutablePointer.deallocate(); output.unsafeMutablePointer.deallocate()
        src.deallocate(); dst.deallocate(); sl.deallocate(); sr.deallocate(); counters.deallocate()
    }
    counters.initialize(repeating: 0, count: 13)
    src.initialize(repeating: 0.6, count: 2*n)
    dst.initialize(repeating: 1, count: 2*n)
    func populate(_ list: UnsafeMutableAudioBufferListPointer, _ data: UnsafeMutablePointer<Float>, _ channels: Int) {
        let planes = planar ? channels : 1
        list.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(planes)
        for i in 0..<planes {
            list[i] = AudioBuffer(mNumberChannels: UInt32(channels/planes), mDataByteSize: UInt32(4*n*channels/planes), mData: UnsafeMutableRawPointer(data+i*n))
        }
    }
    populate(input,src,mono ? 1 : 2)
    populate(output,dst,2)
    if let i = missingInput { input[i].mData = nil }
    if let i = missingOutput { output[i].mData = nil }
    if !mono { for i in 0..<n { src[planar ? n+i : 2*i+1] = -0.4 } }
    let engine = StereoEngine(rate:48000)
    engine.publish(RenderSettings(gain:0.5))
    AppTap.render(UnsafePointer(input.unsafeMutablePointer),output.unsafeMutablePointer,mono ? 1 : 2,counters,engine,meter,nil,sl,sr)
    if let i = missingInput {
        check((0..<(2*n)).allSatisfy { dst[$0] == 0 }, "silence for missing input plane \(i)")
        return
    }
    if let i = missingOutput {
        check((0..<n).allSatisfy { dst[i*n+$0] == 1 && dst[(1-i)*n+$0] == (i == 0 ? 0 : 0.3) },
              "no cross-plane writes for missing output \(i)")
        return
    }
    let ok = (0..<n).allSatisfy { i in
        dst[planar ? i : 2*i] == (meter ? 0 : 0.3) &&
        dst[planar ? n+i : 2*i+1] == (meter ? 0 : (mono ? 0.3 : -0.2))
    }
    check(ok && engine.takePeak() == (meter ? 0.6 : 0.3), "IOProc 5197 frames, planar=\(planar) mono=\(mono) meter=\(meter)")
}
for planar in [true,false] {
    for mono in [true,false] { adapter(planar:planar, mono:mono, meter:false) }
    adapter(planar:planar,mono:false,meter:true)
}
for i in 0...1 {
    adapter(planar:true, mono:false, meter:false, missingInput:i)
    adapter(planar:true, mono:false, meter:false, missingOutput:i)
}
let rampDSP = StereoEngine(rate:48000)
rampDSP.publish(RenderSettings(gain:1))
_ = process(rampDSP,[0.2])
rampDSP.publish(RenderSettings(gain:0))
let rampOut = process(rampDSP,Array(repeating:0.2,count:512)).0
check(rampOut[0] == 0.2 && rampOut[239] > 0 && rampOut[240] == 0, "5 ms max gain ramp")
let damaged = StereoEngine(rate:48000)
damaged.publish(RenderSettings(gain:1,chain:EQChain(app:bass)))
let repaired = process(damaged,[.nan,.infinity,0.25]).0
check(repaired.allSatisfy { $0.isFinite } && repaired.last! > 0.2,"non-finite input cannot poison EQ history")

MainActor.assumeIsolated {
    Loc.shared.persist = false
    Loc.shared.lang = .en
    check(EQ.displayName("Toplantı") == "Toplantı" && EQ.displayName("Bas+") == "Bass Boost",
          "localize built-in EQ names only")
    let mixer = Mixer.preview()
    let id = "com.spotify.client", chrome = "com.google.Chrome"
    mixer.update(id) { $0 = AppSetting(gain:0.8) }
    mixer.applyBuiltInProfile(.meeting)
    check(mixer.setting(chrome).muted, "meeting preserves mute")
    let plan = Mixer.plan(mixer.setting(id),device:SystemEQSetting(),clean:false,ducked:true,waiting:false)
    check(abs(plan.gain-0.2) < 1e-6 && mixer.setting(id).gain == 0.8, "duck once, retain media gain")
    mixer.applyBuiltInProfile(.media)
    check(mixer.setting(chrome).muted, "media preserves mute")
    mixer.setWaitForDevice(true)
    let missing = AppSetting(deviceUID:"gone")
    check(mixer.waiting(missing) && !mixer.waiting(AppSetting(deviceUID:"spk")) && !mixer.waiting(AppSetting()), "missing vs present and default outputs")
    check(Mixer.plan(missing,device:SystemEQSetting(),clean:false,ducked:false,waiting:true).gain == 0, "disconnected route muted")
    mixer.setWaitForDevice(false)
    check(!mixer.waiting(missing), "fallback remains available")
    let owner = AppSetting(eq:bass,preamp:6)
    let sys = SystemEQSetting(eq:bass,preamp:-6)
    let both = Mixer.plan(owner,device:sys,clean:true,ducked:false,waiting:false)
    check(abs(both.gain-1)<1e-5 && both.chain.app == bass && both.chain.device == bass, "preamp and EQ applied once each")
    let bypass = Mixer.plan(owner,device:SystemEQSetting(eq:bass,preamp:-6,eqOff:true),clean:false,ducked:false,waiting:false)
    check(abs(bypass.gain-EQ.linear(6))<1e-5 && bypass.chain.device == EQ.flat, "system bypass independent")
    let np = NowPlaying()
    check(np.applyNotification(["Player State":"Playing", "Name":"A", "Artist":"B"]) &&
          np.hasTrack && np.playing && np.title == "A" && np.artist == "B", "local Spotify notification")
    np.receive(nil)
    check(np.hasTrack && np.playing && np.title == "A", "timeout keeps fresh track")
    check(!np.applyNotification(["Player State":"Unknown"]) && np.title == "A", "ignore incomplete metadata")
    np.receive("paused\tC\tD\t")
    check(np.hasTrack && !np.playing && np.title == "C" && np.artwork == nil, "paused track without cover")
    check(np.applyNotification(["Player State":"Stopped"]) && !np.hasTrack && !np.playing, "notification clears playback")
    np.receive("playing\tE\tF\t")
    np.receive("stopped")
    check(!np.hasTrack && !np.playing, "explicit stop clears playback")
    check(NowPlaying.coverURL("http://i.scdn.co/a") == nil && NowPlaying.coverURL("https://i.scdn.co.example.org/a") == nil && NowPlaying.coverURL("https://i.scdn.co/a") != nil,"Spotify URL filtering")
}
let analyzer = SpectrumProbe()
let sine = tone(48000, 1500, 0.45)
sine.withUnsafeBufferPointer { input in
    analyzer.push(input.baseAddress!,frames:512,stride:1)
    check(analyzer.read(rate:48000) == nil, "spectrum waits for a full window")
    analyzer.push(input.baseAddress!+512,frames:1536,stride:1)
}
let bins = analyzer.read(rate:48000) ?? []
let bin = Int(log(1500.0/32)/log(20000.0/32)*Double(SpectrumProbe.bands))
check(bins.count == SpectrumProbe.bands && bins[bin] == bins.max() && bins[bin] > 0.7,
      "1500 Hz FFT lands in its frequency band")
check(analyzer.read(rate:48000) == nil, "spectrum consumes each buffer once")
let normal = StereoEngine(rate:48000)
normal.publish(RenderSettings(gain:1,level:true))
let normalized = process(normal,Array(repeating:0.6,count:144000),right:0.5)
check(abs(normalized.0.last! - 0.1594)<0.01 && normalized.0.last! == normalized.1.last!*2,
      "loud source leveled with stereo image intact")
let quietEngine = StereoEngine(rate:48000)
quietEngine.publish(RenderSettings(gain:0.6,level:true))
check(abs(process(quietEngine,Array(repeating:0.03,count:96000)).0.last!-0.018)<1e-6,
      "quiet source never boosted")
let changes = StereoEngine(rate:48000)
changes.publish(RenderSettings(gain:0.8))
var last: Float = 0, maxJump: Float = 0, holes = 0
let t0 = ProcessInfo.processInfo.systemUptime
for block in 0..<500 {
    if block%10 == 0 {
        changes.publish(RenderSettings(gain:0.8,chain:EQChain(app:block%20 == 0 ? bass : EQ.flat, clean:true)))
    }
    let pcm = process(changes,Array(repeating:0.12,count:256)).0
    if pcm.allSatisfy({ abs($0)<1e-6 }) { holes += 1 }
    for sample in pcm { maxJump = max(maxJump,abs(sample-last)); last=sample }
}
print("500 changing EQ buffers, elapsed ms",(ProcessInfo.processInfo.systemUptime-t0)*1000,"max step",maxJump)
check(holes == 0 && maxJump < 0.1, "no silent blocks or large EQ switching steps")
MainActor.assumeIsolated {
    let id = "music.test", d = Mixer.preview()
    d.transition(to:"spk",calling:false)
    d.update(id) { $0.gain = 0.6; $0.eq = bass }
    d.rememberDevices(true)
    d.transition(to:"buds",calling:false)
    d.update(id) { $0.gain = 0.3; $0.eq = nil; $0.muted = true }
    d.transition(to:"spk",calling:false)
    check(d.setting(id).muted && d.setting(id).gain == 0.6 && d.setting(id).eq == bass, "output restores EQ and levels without unmuting")
    d.transition(to:"buds",calling:false)
    check(d.setting(id).gain == 0.3 && d.setting(id).eq == nil,"headphone settings recalled")
    let pinned = AppSetting(gain:0.5,deviceUID:"dedicated")
    check(DeviceMemory.merge([id:AppSetting()],into:[id:pinned])[id] == pinned,"explicit routes survive automation")
    let m = Mixer.preview()
    m.update(id) { $0.gain = 0.25; $0.eq = bass }
    m.saveCurrentProfile("Calls")
    m.bindProfile("Calls",calls:true)
    m.update(id) { $0.gain = 0.75 }
    m.transition(to:"spk",calling:true)
    check(m.setting(id).gain == 0.25, "automatic profile during calls")
    m.update(id) { $0.muted = true }
    m.transition(to:"spk",calling:false)
    check(m.setting(id).gain == 0.75 && m.setting(id).muted, "call restores previous layout and keeps mute")
    m.bindProfile("Calls",calls:false)
    m.transition(to:"other",calling:false)
    m.transition(to:"spk",calling:false)
    check(m.setting(id).gain == 0.25, "bound profile on output change")
    m.toggleEQComparison(id)
    check(!m.setting(id).eqActive && m.setting(id).eq == bass,"A retains the EQ curve")
    m.toggleEQComparison(id)
    check(m.setting(id).eqActive,"B restores active EQ")
    m.update(NowPlaying.spotifyID) { $0.gain = 0.99 }
    check(m.spotifyScroll(0.04) == 100 && m.spotifyScroll(-0.04) == 96, "notch gesture cannot enter boost")
    check(EQ.headphonePresets.contains { $0.name.hasPrefix("AirPods Pro 3") && $0.gains.count == EQ.bands }, "AirPods Pro 3 listening preset")
}
MainActor.assumeIsolated {
    let player = NowPlaying()
    player.title = "Hi"
    player.artist = "Sia"
    let short = player.trackLine
    check(short.scrolls && short.width < TrackLine.cap, "short song and artist still scroll together")
    check(short.text.string == "Hi     •     Sia" && short.distance > short.viewport,
          "one title and artist line with space before the next copy")
    player.title = "Leave The Door Open"
    player.artist = "Bruno Mars, Anderson .Paak"
    let long = player.trackLine
    check(long.viewport == 132 && long.width > long.viewport && long.scrolls, "bounded long track")
    check(long.duration > 9 && long.duration < 11 && TrackLine.hold == 1.65, "title hold and scrolling speed")
    player.artist = ""
    check(!player.trackLine.scrolls && !player.trackLine.text.string.contains("•"), "no dangling separator")
    player.title = String(repeating: "Müzik 🎵 ", count: 8)
    check(player.trackLine.scrolls, "long unpaired Unicode title scrolls")
    let g = NotchGeometry(notchW:185, notchH:32, hasNotch:true)
    let c = g.bounds(expanded:false,textWidth:long.viewport)
    let o = g.bounds(expanded:true,textWidth:long.viewport)
    check(c.width == 407 && c.height == 32 && c.minX >= 7 && c.maxX < g.open.width, "closed island fits 14 inch display")
    check(c.maxX - (g.open.width + g.centre)/2 == 42 && g.art == 22, "right wing and cover respect camera cutout")
    check(o.width == 414 && o.height == 121 && o.midX == g.open.width/2, "expanded controls centred")
    let flat = NotchGeometry(notchW:0, notchH:24, hasNotch:false)
    check(flat.bounds(expanded:false,textWidth:short.viewport).midX == flat.open.width/2, "external display centred")
    check(NowPlaying.readableTint(.black).brightnessComponent > 0.9, "dark cover keeps bars visible")
    check(NowPlaying.readableTint(.red) != NowPlaying.readableTint(.blue), "different covers produce different tints")
}
print(checks, "checks,", failures, "failures")
exit(failures == 0 ? 0 : 1)
