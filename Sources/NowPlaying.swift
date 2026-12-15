import AppKit
import Combine
import SwiftUI

// Notch "now playing" for Spotify. The track comes from Spotify's AppleScript dictionary (MediaRemote returns nothing to
// third-party apps on current macOS). Updated by Spotify's distributed notification (track change, play, pause); a 30 s
// poll while Spotify runs is only a fallback (one AppleScript query costs ~50 ms).

@MainActor
final class NowPlaying: ObservableObject {
    nonisolated static let spotifyID = "com.spotify.client"

    @Published var title = "" { didSet { cachedLine = nil } }
    @Published var artist = "" { didSet { cachedLine = nil } }
    @Published var artwork: NSImage? {
        didSet {
            guard let image = artwork, let data = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data:data), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else {
                accent = Self.fallback; return
            }
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            for x in 0..<6 {
                for y in 0..<6 {
                    guard let c = bitmap.colorAt(x:x*bitmap.pixelsWide/6,y:y*bitmap.pixelsHigh/6)?.usingColorSpace(.sRGB) else { continue }
                    red += c.redComponent; green += c.greenComponent; blue += c.blueComponent
                }
            }
            accent = Self.readableTint(NSColor(srgbRed:red/36,green:green/36,blue:blue/36,alpha:1))
        }
    }
    static let fallback = NSColor(srgbRed:0.63, green:0.66, blue:1, alpha:1)
    @Published private(set) var accent: NSColor = NowPlaying.fallback { didSet { cachedLine = nil } }
    static func readableTint(_ color: NSColor) -> NSColor {
        guard let c = color.usingColorSpace(.sRGB) else { return fallback }
        return NSColor(srgbRed: 1, green:1, blue:1, alpha:1).blended(
            withFraction: 0.92, of: NSColor(hue:c.hueComponent,
                saturation:min(0.5,c.saturationComponent*0.88), brightness:1, alpha:1)) ?? fallback
    }
    // Pointer tracking asks for the same width on every move.
    private var cachedLine: TrackLine?
    var trackLine: TrackLine {
        if let cachedLine { return cachedLine }
        let next = TrackLine(title, artist, tint: accent)
        cachedLine = next
        return next
    }

    @Published var volumeHint: Int?
    @Published var playing = false
    /// Spotify is running and has a track (playing or paused).
    @Published var hasTrack = false

    private var artURL = ""
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let spotifyQueue = DispatchQueue(label: "com.baris.tini.spotify", qos: .userInitiated)
    private var pending = false
    private var refreshAgain = false
    private var generation = 0
    private var lastUpdate: TimeInterval?
    private var retry: DispatchWorkItem?
    private var artworkTask: URLSessionDataTask?
    private var artworkGeneration = 0
    var allowArtwork: Bool {
        get { UserDefaults.standard.bool(forKey: "tini.downloadArtwork") }
        set {
            UserDefaults.standard.set(newValue, forKey: "tini.downloadArtwork")
            clearArtwork()
            if newValue && !observers.isEmpty { refresh() }
        }
    }

    private let query = """
        tell application "Spotify"
            set s to player state as string
            if s is "stopped" then return s
            set t to current track
            set cover to ""
            try
                set cover to artwork url of t
            end try
            return s & tab & (name of t) & tab & (artist of t) & tab & cover
        end tell
        """

    var spotifyRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.spotifyID).isEmpty }

    func start() {
        guard observers.isEmpty else { return }
        let dist = DistributedNotificationCenter.default()
        observers.append((dist, dist.addObserver(forName: .init("com.spotify.client.PlaybackStateChanged"), object: nil,
                                                 queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, !self.observers.isEmpty, self.spotifyRunning else { return }
                if !self.applyNotification(note.userInfo) || self.allowArtwork { self.refresh() }
            }
        }))
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append((ws, ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == NowPlaying.spotifyID else { return }
                MainActor.assumeIsolated { self?.syncTimer() }
            }))
        }
        syncTimer()
    }

    func stop() {
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        timer?.invalidate(); timer = nil
        clear()
    }

    /// Polls only while Spotify runs, so a script never launches it.
    private func syncTimer() {
        if spotifyRunning {
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
            refresh()
        } else {
            timer?.invalidate(); timer = nil
            clear()
        }
    }

    private func clear() {
        generation &+= 1
        refreshAgain = false
        retry?.cancel(); retry = nil
        lastUpdate = nil
        hasTrack = false; playing = false
        clearArtwork()
    }

    // Avoid running synchronous Apple events on the UI thread. Script text is static or
    // drawn solely from Command, never built from the track title or an artwork URL.
    nonisolated private static func run(_ script: String) -> String? {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: spotifyID).isEmpty else { return nil }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "with timeout of 3 seconds" + "\n" + script + "\nend timeout"]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    // Spotify broadcasts track data locally. Never accept commands or URLs from a notification.
    @discardableResult func applyNotification(_ info: [AnyHashable: Any]?) -> Bool {
        guard let state = (info?["Player State"] as? String)?.lowercased() else { return false }
        if state == "stopped" { clear(); return true }
        guard state == "playing" || state == "paused" else { return false }
        guard let name = info?["Name"] as? String, !name.isEmpty,
              let artist = info?["Artist"] as? String else { return false }
        generation &+= 1  // an older query must not overwrite this notification
        refreshAgain = false
        updateTrack(name, artist, playing: state == "playing")
        return true
    }

    private func updateTrack(_ name: String, _ performer: String, playing active: Bool) {
        retry?.cancel(); retry = nil
        lastUpdate = ProcessInfo.processInfo.systemUptime
        if title != name || artist != performer { clearArtwork() }
        if title != name { title = name }
        if artist != performer { artist = performer }
        if playing != active { playing = active }
        if !hasTrack { hasTrack = true }
    }

    func refresh() {
        guard !observers.isEmpty, spotifyRunning else { clear(); return }
        guard !pending else { refreshAgain = true; return }
        pending = true
        let ticket = generation, script = query
        spotifyQueue.async { [weak self] in
            let output = Self.run(script)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                if self.generation == ticket { self.receive(output) }
                if self.refreshAgain { self.refreshAgain = false; self.refresh() }
            }
        }
    }

    func receive(_ output: String?) {
        if output == "stopped" { clear(); return }
        let parts = (output ?? "").components(separatedBy: "\t")
        guard parts.count == 4, ["playing", "paused"].contains(parts[0]), !parts[1].isEmpty else {
            // A timeout is not a stop. Keep fresh metadata and retry at most once per query cycle.
            if let lastUpdate, ProcessInfo.processInfo.systemUptime - lastUpdate > 35 { clear() }
            guard !observers.isEmpty else { return }
            if retry != nil { retry = nil; return }
            let item = DispatchWorkItem { [weak self] in self?.refresh() }
            retry = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
            return
        }
        updateTrack(parts[1], parts[2], playing: parts[0] == "playing")
        loadArtwork(parts[3])
    }

    private func clearArtwork() {
        artworkGeneration &+= 1
        artworkTask?.cancel()
        artworkTask = nil; artwork = nil; artURL = ""
    }

    static func coverURL(_ url: String) -> URL? {
        guard let u = URL(string: url), u.scheme == "https", let h = u.host,
              h == "i.scdn.co" || h.hasSuffix(".scdn.co") || h.hasSuffix(".spotifycdn.com")
        else { return nil }
        return u
    }

    private func loadArtwork(_ url: String) {
        guard allowArtwork, url != artURL else { return }
        clearArtwork()
        guard let u = Self.coverURL(url) else { return }
        artURL = url
        let ticket = artworkGeneration
        artworkTask = URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
            DispatchQueue.main.async {
                guard let self, self.artworkGeneration == ticket, self.allowArtwork else { return }
                self.artwork = data.flatMap(NSImage.init(data:))
                if self.artwork == nil { self.artURL = "" }
            }
        }
        artworkTask?.resume()
    }

    enum Command: String { case playpause, previous = "previous track", next = "next track" }

    func send(_ c: Command) {
        guard spotifyRunning else { return }
        let command = "tell application \"Spotify\" to " + c.rawValue
        spotifyQueue.async { [weak self] in
            _ = Self.run(command)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.refresh() }
        }
    }
}

/// The label and its separator travel as one attributed line, including for short tracks.
struct TrackLine {
    static let hold = 1.65
    static let speed: CGFloat = 39.5
    static let gap: CGFloat = 22
    static let cap: CGFloat = 132
    static let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    let text: NSAttributedString
    let paired: Bool
    let width: CGFloat
    var viewport: CGFloat { min(Self.cap, width + (paired ? 10 : 0)) }
    var distance: CGFloat { width + Self.gap }
    var duration: Double { Self.hold + Double(distance / Self.speed) }
    var scrolls: Bool { paired || width > viewport }

    init(_ title: String, _ artist: String, tint: NSColor) {
        let line = NSMutableAttributedString(string: title, attributes: [.font:Self.font, .foregroundColor:NSColor.white])
        paired = !title.isEmpty && !artist.isEmpty
        if paired {
            line.append(NSAttributedString(string: "     •     ", attributes: [
                .font:NSFont.systemFont(ofSize:9, weight:.medium), .foregroundColor:tint]))
        }
        if !artist.isEmpty {
            line.append(NSAttributedString(string: artist, attributes: [
                .font:NSFont.systemFont(ofSize:11.5, weight:.medium), .foregroundColor:NSColor.white.withAlphaComponent(0.82)]))
        }
        text = line
        width = ceil(line.size().width)
    }
}

/// Coordinates shared by drawing and pointer tracking. The camera always stays at the panel centre.
struct NotchGeometry {
    var notchW: CGFloat
    var notchH: CGFloat
    var hasNotch: Bool
    static let gap: CGFloat = 7
    static let inner: CGFloat = 10
    static let barsW: CGFloat = 20
    var pad: CGFloat { hasNotch ? 9 : 7 }
    var art: CGFloat { hasNotch ? max(14, min(24, notchH - 10)) : 16 }
    var closedH: CGFloat { hasNotch ? notchH : 22 }
    var centre: CGFloat { hasNotch ? notchW : 0 }
    var fullWidth: CGFloat { max(414, centre + 164) }
    var maxWing: CGFloat { pad + art + Self.gap + TrackLine.cap + Self.inner }
    var open: CGSize {
        CGSize(width: max(centre + 2 * maxWing, fullWidth) + 16, height: notchH + 89)
    }
    func bounds(expanded: Bool, textWidth: CGFloat) -> CGRect {
        if expanded { return CGRect(x: (open.width - fullWidth)/2, y: 0, width: fullWidth, height: open.height) }
        let left = pad + art + (textWidth > 0 ? Self.gap + textWidth : 0) + Self.inner
        let right: CGFloat = hasNotch ? 42 : 28
        let width = left + centre + right
        return CGRect(x: hasNotch ? (open.width-centre)/2-left : (open.width-width)/2,
                      y: 0, width: width, height: closedH)
    }

    static func of(_ s: NSScreen) -> NotchGeometry {
        let top = s.safeAreaInsets.top
        if top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            return NotchGeometry(notchW: s.frame.width - l.width - r.width, notchH: top, hasNotch: true)
        }
        return NotchGeometry(notchW: 0, notchH: NSStatusBar.system.thickness, hasNotch: false)
    }
}

@MainActor
final class NotchUI: ObservableObject {
    @Published var expanded = false
    @Published var geo: NotchGeometry
    init(geo: NotchGeometry, expanded: Bool = false) { self.geo = geo; self.expanded = expanded }
}

private struct IslandShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }
    func path(in rect: CGRect) -> Path {
        let l: CGFloat = 7, r = rect.width - 7, h = rect.height, c = radius
        var p = Path()
        p.move(to: .zero)
        p.addCurve(to: CGPoint(x:l,y:7), control1:CGPoint(x:5,y:0), control2:CGPoint(x:l,y:2))
        p.addLine(to: CGPoint(x:l,y:h-c))
        p.addCurve(to: CGPoint(x:l+c,y:h), control1:CGPoint(x:l,y:h-0.23*c), control2:CGPoint(x:l+0.23*c,y:h))
        p.addLine(to: CGPoint(x:r-c,y:h))
        p.addCurve(to: CGPoint(x:r,y:h-c), control1:CGPoint(x:r-0.23*c,y:h), control2:CGPoint(x:r,y:h-0.23*c))
        p.addLine(to: CGPoint(x:r,y:7))
        p.addCurve(to: CGPoint(x:r+7,y:0), control1:CGPoint(x:r,y:2), control2:CGPoint(x:r+2,y:0))
        p.closeSubpath()
        return p
    }
}

struct NotchView: View {
    @ObservedObject var np: NowPlaying
    @ObservedObject var ui: NotchUI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let g = ui.geo, open = ui.expanded, line = np.trackLine
        let box = g.bounds(expanded: open, textWidth: line.viewport)
        let tint = Color(nsColor: np.accent)
        let size: CGFloat = open ? 62 : g.art
        let y = open ? g.notchH + 38 : g.closedH / 2
        let x = open ? 19 : g.pad
        ZStack(alignment: .topLeading) {
            Color.black
            HStack(spacing: 0) {
                LinearGradient(colors: [tint.opacity(0.18), tint.opacity(0.07), .clear],
                               startPoint: .leading, endPoint: .trailing)
                Color.clear.frame(width: g.centre)
                LinearGradient(colors: [.clear, tint.opacity(0.13)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: open ? (box.width - g.centre)/2 + 7 : (g.hasNotch ? 49 : 35))
            }
            Art(image: np.artwork, size: size, radius: open ? 12 : 5)
                .position(x: 7 + x + size/2, y: y)
            if open {
                Text("Spotify").font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint).frame(height: g.notchH).offset(x: 27)
                    .transition(.opacity)
                expandedContent
                    .frame(width: g.fullWidth-112, height: 62)
                    .offset(x: 102, y: g.notchH + 7)
                    .transition(.opacity)
            } else {
                Marquee(line: line)
                    .frame(width: line.viewport, height: 17)
                    .offset(x: 7 + g.pad + g.art + NotchGeometry.gap, y: (g.closedH-17)/2)
                    .accessibilityLabel([np.title,np.artist].filter { !$0.isEmpty }.joined(separator: ", "))
                    .transition(.opacity)
            }
            Bars(playing: np.playing && !reduceMotion, color: np.accent)
                .frame(width: NotchGeometry.barsW, height: g.hasNotch || open ? 16 : 12)
                .position(x: 7 + box.width - (open ? 32 : (g.hasNotch ? 21 : 17)),
                          y: (open ? g.notchH : g.closedH)/2)
                .accessibilityHidden(true)
        }
        .frame(width: box.width + 14, height: box.height)
        .clipShape(IslandShape(radius: open ? 23 : 11))
        .position(x: box.midX, y: box.midY)
        .frame(width: g.open.width, height: g.open.height)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeInOut(duration: open ? 0.38 : 0.32), value: open)
    }

    private var expandedContent: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(np.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .help(np.title)
                Text(np.volumeHint.map { "Spotify  " + Lpct($0) } ?? np.artist)
                    .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.74))
                    .help(np.artist)
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 1) {
                CtlButton(symbol: "backward.fill", help: L("Önceki şarkı")) { np.send(.previous) }
                CtlButton(symbol: np.playing ? "pause.fill" : "play.fill",
                          help: np.playing ? L("Duraklat") : L("Çal"), primary: true) { np.send(.playpause) }
                CtlButton(symbol: "forward.fill", help: L("Sonraki şarkı")) { np.send(.next) }
            }.fixedSize()
        }
    }

    struct Art: View {
        let image: NSImage?
        let size: CGFloat
        let radius: CGFloat
        var body: some View {
            let mask = RoundedRectangle(cornerRadius: radius, style: .continuous)
            Group {
                if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
                else {
                    Palette.accentFill.opacity(0.3)
                        .overlay(Image(systemName: "music.note").font(.system(size:size*0.52)).foregroundStyle(.white))
                }
            }
            .frame(width: size, height: size)
            .clipShape(mask)
            .overlay(mask.strokeBorder(.white.opacity(0.16),lineWidth:0.5))
        }
    }

    struct CtlButton: View {
        let symbol: String
        let help: String
        var primary = false
        let action: () -> Void
        @State private var hover = false
        var body: some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: primary ? 15 : 13, weight: .semibold))
                    .foregroundStyle(primary ? Color.black : .white)
                    .offset(x: symbol == "play.fill" ? 1 : 0)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(.white.opacity(primary ? (hover ? 1 : 0.96) : (hover ? 0.14 : 0))))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(help).accessibilityLabel(help)
            .onHover { hover = $0 }
        }
    }

    struct Bars: NSViewRepresentable {
        let playing: Bool
        let color: NSColor
        func makeNSView(context: Context) -> BarsView { BarsView() }
        func updateNSView(_ v: BarsView, context: Context) { v.set(playing, color: color) }
    }
}

struct Marquee: NSViewRepresentable {
    let line: TrackLine
    func makeNSView(context: Context) -> MarqueeView { MarqueeView() }
    func updateNSView(_ v: MarqueeView, context: Context) { v.set(line) }
}

final class MarqueeView: NSView {
    private let belt = CALayer()
    private let labels = [CATextLayer(), CATextLayer()]
    private let fade = CAGradientLayer()
    private var line: TrackLine?
    private var laidOut: CGSize = .zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        belt.anchorPoint = .zero
        layer?.addSublayer(belt)
        for label in labels { belt.addSublayer(label) }
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ next: TrackLine) {
        guard line?.text.isEqual(to: next.text) != true else { return }
        let changed = line?.text.string != next.text.string
        line = next
        for label in labels { label.string = next.text }
        // An artwork download can change the separator tint mid-song. Keep the current scroll position.
        if changed { laidOut = .zero; needsLayout = true }
    }

    override func layout() {
        super.layout()
        guard let line, bounds.width > 0, bounds.size != laidOut else { return }
        laidOut = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        belt.removeAllAnimations()
        fade.removeAllAnimations()
        belt.frame = CGRect(x:0,y:0,width:line.distance+line.width+2,height:bounds.height)
        let h = ceil(line.text.size().height)
        for (i, label) in labels.enumerated() {
            label.contentsScale = window?.backingScaleFactor ?? 2
            label.frame = CGRect(x: CGFloat(i)*line.distance, y: floor((bounds.height-h)/2),
                                 width: line.width + 2, height: h)
            label.isHidden = i == 1 && !line.scrolls
        }
        guard line.scrolls else { layer?.mask = nil; return }
        let hold = TrackLine.hold/line.duration
        let a = CAKeyframeAnimation(keyPath:"transform.translation.x")
        a.values = [0, 0, -line.distance]
        a.keyTimes = [0,NSNumber(value:hold),1]
        a.duration = line.duration
        a.repeatCount = .infinity
        belt.add(a, forKey:"marquee")

        fade.frame = bounds
        let edge = Double(min(10/bounds.width,0.2))
        fade.colors = [NSColor.clear.cgColor,NSColor.black.cgColor,NSColor.black.cgColor,NSColor.clear.cgColor]
        let right = NSNumber(value:1-edge)
        let still: [NSNumber] = [0,0,right,1], moving: [NSNumber] = [0,NSNumber(value:edge),right,1]
        fade.locations = still
        let f = CAKeyframeAnimation(keyPath:"locations")
        f.values = [still,still,moving,moving,still]
        f.keyTimes = [0,NSNumber(value:hold),NSNumber(value:hold+0.03),0.97,1]
        f.duration = line.duration
        f.repeatCount = .infinity
        fade.add(f, forKey:"edge")
        layer?.mask = fade
    }
}

final class BarsView: NSView {
    private let bars = (0..<5).map { _ in CALayer() }
    private var playing = false
    private var tint: NSColor?
    override init(frame: NSRect) {
        super.init(frame:frame)
        wantsLayer = true
        for bar in bars {
            bar.cornerRadius = 1.25
            layer?.addSublayer(bar)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let profile: [CGFloat] = [0.56,0.81,1,0.81,0.56]
        for (i, bar) in bars.enumerated() {
            bar.bounds = CGRect(x:0,y:0,width:2.5,height:bounds.height*profile[i])
            bar.position = CGPoint(x:bounds.midX+CGFloat(i-2)*4.25,y:bounds.midY)
        }
    }
    func set(_ active: Bool, color: NSColor) {
        guard active != playing || color != tint else { return }
        let restart = active != playing || tint == nil
        playing = active
        tint = color
        for (i,bar) in bars.enumerated() {
            bar.backgroundColor = color.cgColor
            guard restart else { continue }
            bar.removeAnimation(forKey:"bounce")
            bar.transform = CATransform3DMakeScale(1,active ? 1 : 0.28,1)
            if active {
                let a = CABasicAnimation(keyPath:"transform.scale.y")
                a.fromValue = 0.26
                a.toValue = 1
                a.duration = [0.35,0.29,0.45,0.31,0.39][i]
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
                a.timeOffset = Double(i)*0.17
                bar.add(a,forKey:"bounce")
            }
        }
    }
}

/// Borderless panel over the notch. Collapsed it lets clicks through; hovering the shape opens it.
@MainActor
final class NotchPlayer {
    static let shared = NotchPlayer()
    static let defaultsKey = "tini.notchPlayer"

    let np = NowPlaying()
    weak var mixer: Mixer?
    private var hintWork: DispatchWorkItem?
    private var panel: NSPanel?
    private var ui: NotchUI?
    private var monitors: [Any] = []
    private var screenObs: NSObjectProtocol?
    private var subs: [Any] = []
    private var collapseWork: DispatchWorkItem?

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.defaultsKey); newValue ? start() : stop() }
    }

    func startIfEnabled() { if enabled { start() } }

    private func start() {
        guard panel == nil, let screen = Self.screen else { return }
        let ui = NotchUI(geo: .of(screen))
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.isMovable = false
        p.ignoresMouseEvents = true
        p.contentView = FirstClickHost(rootView: NotchView(np: np, ui: ui))
        self.panel = p
        self.ui = ui
        place()
        screenObs = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        let onMove: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.track() } }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: onMove) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { onMove($0); return $0 }) { monitors.append(m) }
        if let scroll = NSEvent.addLocalMonitorForEvents(matching:.scrollWheel,handler:{ [weak self] event in
            let consumed: Bool = MainActor.assumeIsolated {
                guard let self, let mixer = self.mixer, self.ui?.expanded == true,
                      event.window === self.panel, event.hasPreciseScrollingDeltas,
                      event.momentumPhase.isEmpty, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY),
                      self.shapeRect()?.contains(NSEvent.mouseLocation) == true else { return false }
                let dx = event.scrollingDeltaX * (event.isDirectionInvertedFromDevice ? 1 : -1)
                self.np.volumeHint = mixer.spotifyScroll(max(-0.04,min(0.04,dx/450)))
                self.hintWork?.cancel()
                let hide = DispatchWorkItem { [weak self] in self?.np.volumeHint = nil }
                self.hintWork = hide
                DispatchQueue.main.asyncAfter(deadline:.now()+1,execute:hide)
                return true
            }
            return consumed ? nil : event
        }) { monitors.append(scroll) }
        subs = [np.$hasTrack.sink { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateVisibility() } } },
                np.$playing.sink { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateVisibility() } } }]
        np.start()
    }

    private func stop() {
        np.stop()
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        if let o = screenObs { NotificationCenter.default.removeObserver(o) }
        screenObs = nil
        subs = []
        panel?.orderOut(nil)
        panel = nil; ui = nil
    }

    static var screen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main }

    private func place() {
        guard let p = panel, let ui, let s = Self.screen else { return }
        ui.geo = .of(s)
        let size = ui.geo.open
        var midX = s.frame.midX
        if let l = s.auxiliaryTopLeftArea, ui.geo.hasNotch { midX = s.frame.minX + l.width + ui.geo.notchW / 2 }
        p.setFrame(NSRect(x: midX - size.width / 2, y: s.frame.maxY - size.height, width: size.width, height: size.height),
                   display: true)
    }

    /// The visible shape in screen coordinates (top-centre of the panel).
    private func shapeRect() -> NSRect? {
        guard let p = panel, let ui else { return nil }
        let g = ui.geo
        let box = g.bounds(expanded: ui.expanded, textWidth: np.trackLine.viewport)
        return NSRect(x:p.frame.minX+box.minX, y:p.frame.maxY-box.height, width:box.width, height:box.height)
    }

    private func track() {
        guard let ui, let p = panel, p.isVisible, let r = shapeRect() else { return }
        let pointer = NSEvent.mouseLocation
        let inside = r.insetBy(dx: -2, dy: -2).contains(pointer)
        // The left edge slides towards the camera on expansion. Keep the original
        // hover target alive without intercepting clicks outside the visible player.
        let closed = ui.geo.bounds(expanded:false, textWidth:np.trackLine.viewport)
        let original = NSRect(x:p.frame.minX+closed.minX, y:p.frame.maxY-closed.height,
                              width:closed.width, height:closed.height)
        let overWing = ui.expanded && original.contains(pointer)
        if ui.expanded && p.ignoresMouseEvents == inside { p.ignoresMouseEvents = !inside }
        if inside || overWing {
            collapseWork?.cancel(); collapseWork = nil
            if !ui.expanded { setExpanded(true) }
        } else if ui.expanded, collapseWork == nil {
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.setExpanded(false) } }
            collapseWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
        }
    }

    private func setExpanded(_ on: Bool) {
        collapseWork = nil
        ui?.expanded = on
        panel?.ignoresMouseEvents = !on
        updateVisibility()
    }

    /// Shown while Spotify plays. Paused keeps it only while the pointer is on it, so play can be pressed again.
    private func updateVisibility() {
        guard let p = panel, let ui else { return }
        let show = np.hasTrack && (np.playing || ui.expanded)
        if show, !p.isVisible { p.orderFrontRegardless() }
        if !show, p.isVisible { p.orderOut(nil); ui.expanded = false; p.ignoresMouseEvents = true }
    }
}

/// Buttons in a non-activating panel must react to the first click.
final class FirstClickHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
