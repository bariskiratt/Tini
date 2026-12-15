import AppKit
import Combine
import SwiftUI

// Notch "now playing" for Spotify. The track comes from Spotify's AppleScript dictionary (MediaRemote returns nothing to
// third-party apps on current macOS). Updated by Spotify's distributed notification (track change, play, pause); a 30 s
// poll while Spotify runs is only a fallback (one AppleScript query costs ~50 ms).

@MainActor
final class NowPlaying: ObservableObject {
    nonisolated static let spotifyID = "com.spotify.client"

    @Published var title = ""
    @Published var artist = ""
    @Published var artwork: NSImage? {
        didSet {
            guard let image = artwork, let data = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data:data), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else {
                accent = .clear; return
            }
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            for x in 0..<6 {
                for y in 0..<6 {
                    guard let c = bitmap.colorAt(x:x*bitmap.pixelsWide/6,y:y*bitmap.pixelsHigh/6)?.usingColorSpace(.sRGB) else { continue }
                    red += c.redComponent; green += c.greenComponent; blue += c.blueComponent
                }
            }
            accent = Color(red:Double(red/36),green:Double(green/36),blue:Double(blue/36))
        }
    }
    @Published var accent: Color = .clear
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

/// Where the panel sits: the notch of the built-in screen, or a thin pill at the top centre of a screen without one.
struct NotchGeometry {
    var notchW: CGFloat
    var notchH: CGFloat
    var hasNotch: Bool
    static let titleFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let labelCap: CGFloat = 100   // "Track · Artist"; longer scrolls
    static let gap: CGFloat = 6          // artwork ↔ text
    static let inner: CGFloat = 6        // text / bars ↔ notch
    static let barsW: CGFloat = 12
    var pad: CGFloat { hasNotch ? 8 : 6 }
    var art: CGFloat { hasNotch ? notchH - 14 : 16 }
    var closedH: CGFloat { hasNotch ? notchH : 22 }
    var centre: CGFloat { hasNotch ? notchW : 0 }
    var maxWing: CGFloat { pad + art + Self.gap + Self.labelCap + Self.inner }

    static func label(_ title: String, _ artist: String) -> String {
        artist.isEmpty ? title : "\(title) · \(artist)"
    }
    static func textW(_ s: String) -> CGFloat {
        min(ceil((s as NSString).size(withAttributes: [.font: titleFont]).width), labelCap)
    }
    /// Closed shape, kept small: artwork and one "Track · Artist" line left of the notch (the app menus rarely reach
    /// it), only the level bars right of it, so the status icons there stay visible.
    func wings(title: String, artist: String) -> (l: CGFloat, r: CGFloat) {
        let t = Self.label(title, artist)
        return (pad + art + (t.isEmpty ? 0 : Self.gap + Self.textW(t)) + Self.inner, Self.inner + Self.barsW + pad)
    }
    func closed(title: String, artist: String) -> CGSize {
        let w = wings(title: title, artist: artist)
        return CGSize(width: w.l + centre + w.r, height: closedH)
    }
    /// The window is centred on the notch and wide enough for the longest closed shape and the open one.
    var open: CGSize {
        CGSize(width: max(centre + 2 * maxWing, 400), height: notchH + 80)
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

struct NotchView: View {
    @ObservedObject var np: NowPlaying
    @ObservedObject var ui: NotchUI

    var body: some View {
        let g = ui.geo, open = ui.expanded
        let size = open ? CGSize(width: 400, height: g.open.height) : g.closed(title: np.title, artist: np.artist)
        let radius: CGFloat = open ? 20 : (g.hasNotch ? 10 : 11)
        ZStack(alignment: .top) {
            UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous)
                .fill(LinearGradient(colors:[np.accent.opacity(0.32),.clear],startPoint:.leading,endPoint:.trailing))
                .background(.black,in:UnevenRoundedRectangle(bottomLeadingRadius:radius,bottomTrailingRadius:radius))
            if open { expandedContent(g) } else { closedContent(g) }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .offset(x: open ? 0 : { let w = g.wings(title: np.title, artist: np.artist); return (w.r - w.l) / 2 }())
        .frame(width: g.open.width, height: g.open.height, alignment: .top)
        .environment(\.colorScheme, .dark)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: open)
    }

    private func closedContent(_ g: NotchGeometry) -> some View {
        let w = g.wings(title: np.title, artist: np.artist)
        return HStack(spacing: 0) {
            HStack(spacing: NotchGeometry.gap) {
                Art(image: np.artwork, size: g.art, radius: 4)
                Marquee(title: np.title, artist: np.artist)
                    .frame(width: NotchGeometry.textW(NotchGeometry.label(np.title, np.artist)), height: 16)
            }
            .padding(.leading, g.pad)
            .frame(width: w.l, alignment: .leading)
            Color.clear.frame(width: g.centre)
            Bars(playing: np.playing).frame(width: NotchGeometry.barsW, height: g.hasNotch ? 11 : 9)
                .padding(.leading, NotchGeometry.inner).padding(.trailing, g.pad)
                .frame(width: w.r)
        }
        .frame(height: g.closedH)
    }

    private func expandedContent(_ g: NotchGeometry) -> some View {
        HStack(spacing: 12) {
            Art(image: np.artwork, size: 56, radius: 9)
            VStack(alignment: .leading, spacing: 3) {
                Text(np.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text(np.volumeHint.map { "Spotify  " + Lpct($0) } ?? np.artist)
                    .font(.system(size:11)).foregroundStyle(.white.opacity(0.72))
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                CtlButton(symbol: "backward.fill", size: 13, help: L("Önceki şarkı")) { np.send(.previous) }
                CtlButton(symbol: np.playing ? "pause.fill" : "play.fill", size: 20,
                          help: np.playing ? L("Duraklat") : L("Çal")) { np.send(.playpause) }
                CtlButton(symbol: "forward.fill", size: 13, help: L("Sonraki şarkı")) { np.send(.next) }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, g.notchH + 4)
        .transition(.opacity)
    }

    struct Art: View {
        let image: NSImage?
        let size: CGFloat
        let radius: CGFloat
        var body: some View {
            Group {
                if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
                else { Color.white.opacity(0.12).overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.5))) }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    struct CtlButton: View {
        let symbol: String
        let size: CGFloat
        let help: String
        let action: () -> Void
        @State private var hover = false
        var body: some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: size))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(.white.opacity(hover ? 0.14 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(help)
            .onHover { hover = $0 }
        }
    }

    /// Three small level bars in the Tını accent. Core Animation runs them in the render server, so they cost the app
    /// no CPU; paused, they rest low.
    struct Bars: NSViewRepresentable {
        let playing: Bool
        func makeNSView(context: Context) -> BarsView { BarsView() }
        func updateNSView(_ v: BarsView, context: Context) { v.playing = playing }
    }
}

/// One line of text. Fits: drawn still. Too long for its width: waits 1.5 s, then scrolls left in a loop with faded
/// edges. Core Animation moves it in the render server, so scrolling costs the app no CPU.
struct Marquee: NSViewRepresentable {
    let title: String
    let artist: String
    func makeNSView(context: Context) -> MarqueeView { MarqueeView() }
    func updateNSView(_ v: MarqueeView, context: Context) { v.set(title, artist) }
}

final class MarqueeView: NSView {
    private let label = CATextLayer()
    private let fade = CAGradientLayer()
    private var title = ""
    private var artist = ""
    private var text: String { NotchGeometry.label(title, artist) }
    private static let gap: CGFloat = 28
    private static let speed: CGFloat = 28   // pt/s

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        label.font = NotchGeometry.titleFont
        label.fontSize = NotchGeometry.titleFont.pointSize
        label.contentsScale = 2
        label.anchorPoint = .zero
        layer?.addSublayer(label)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ t: String, _ a: String) {
        guard t != title || a != artist else { return }
        title = t; artist = a
        needsLayout = true
    }

    /// Track bright, artist dimmed.
    private func styled(_ font: NSFont) -> NSAttributedString {
        let out = NSMutableAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(0.92)])
        if !artist.isEmpty {
            out.append(NSAttributedString(string: " · \(artist)",
                                          attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(0.5)]))
        }
        return out
    }

    override func layout() {
        super.layout()
        window.map { label.contentsScale = $0.backingScaleFactor }
        let font = NotchGeometry.titleFont
        let w = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let lineH = ceil(font.ascender - font.descender)
        let scroll = w > bounds.width + 1
        label.removeAllAnimations()
        let one = styled(font)
        if scroll {
            let two = NSMutableAttributedString(attributedString: one)
            two.append(NSAttributedString(string: String(repeating: " ", count: 6), attributes: [.font: font]))
            two.append(one)
            label.string = two
        } else {
            label.string = one
        }
        let fullW = scroll ? 2 * w + Self.gap + 4 : w
        CATransaction.begin(); CATransaction.setDisableActions(true)
        label.frame = CGRect(x: 0, y: floor((bounds.height - lineH) / 2), width: fullW, height: lineH)
        CATransaction.commit()
        if scroll {
            // The doubled string's second copy starts at the width of "text + 6 spaces".
            let shift = ceil(((text + String(repeating: " ", count: 6)) as NSString).size(withAttributes: [.font: font]).width)
            let travel = Double(shift / Self.speed), hold = 1.5
            let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
            a.values = [0, 0, -shift]
            a.keyTimes = [0, NSNumber(value: hold / (hold + travel)), 1]
            a.duration = hold + travel
            a.repeatCount = .infinity
            label.add(a, forKey: "marquee")
            fade.frame = bounds
            let edge = NSNumber(value: Double(min(10 / max(bounds.width, 1), 0.2)))
            fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
            let right = NSNumber(value: 1 - edge.doubleValue)
            let still: [NSNumber] = [0, 0, right, 1], moving: [NSNumber] = [0, edge, right, 1]
            fade.locations = still
            // The left edge fades only while the text moves, so the first letter is crisp while it waits.
            let f = CAKeyframeAnimation(keyPath: "locations")
            let h = hold / (hold + travel)
            f.values = [still, still, moving, moving, still]
            f.keyTimes = [0, NSNumber(value: h), NSNumber(value: h + 0.03), 0.97, 1]
            f.duration = a.duration
            f.repeatCount = .infinity
            fade.removeAllAnimations()
            fade.add(f, forKey: "edge")
            layer?.mask = fade
        } else {
            layer?.mask = nil
        }
    }
}

final class BarsView: NSView {
    private var bars: [CALayer] = []
    var playing = false { didSet { if playing != oldValue { animate() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for _ in 0..<3 {
            let b = CALayer()
            b.cornerRadius = 1.25
            layer?.addSublayer(b)
            bars.append(b)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        for (i, b) in bars.enumerated() {
            b.bounds = CGRect(x: 0, y: 0, width: 2.5, height: h)
            b.position = CGPoint(x: 1.25 + CGFloat(i) * 4.75, y: h / 2)
        }
        animate()
    }

    private func animate() {
        let color = NSColor(srgbRed: 0x81 / 255, green: 0x8C / 255, blue: 0xF8 / 255, alpha: 1)   // Palette.accent, dark
        for (i, b) in bars.enumerated() {
            b.backgroundColor = color.cgColor
            b.removeAllAnimations()
            if playing {
                let a = CABasicAnimation(keyPath: "transform.scale.y")
                a.fromValue = 0.3; a.toValue = 1.0
                a.duration = [0.42, 0.31, 0.55][i]
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                a.timeOffset = Double(i) * 0.17
                b.add(a, forKey: "bounce")
            }
            b.transform = playing ? CATransform3DIdentity : CATransform3DMakeScale(1, 0.3, 1)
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
        if ui.expanded {
            return NSRect(x: p.frame.midX - 200, y: p.frame.maxY - g.open.height, width: 400, height: g.open.height)
        }
        let w = g.wings(title: np.title, artist: np.artist)
        return NSRect(x: p.frame.midX - g.centre / 2 - w.l, y: p.frame.maxY - g.closedH,
                      width: w.l + g.centre + w.r, height: g.closedH)
    }

    private func track() {
        guard let ui, let p = panel, p.isVisible, let r = shapeRect() else { return }
        let inside = r.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
        if inside {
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
