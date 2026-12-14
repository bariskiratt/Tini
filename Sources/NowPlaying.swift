import AppKit
import Combine
import SwiftUI

// Notch "now playing" for Spotify. The track comes from Spotify's AppleScript dictionary (MediaRemote returns nothing to
// third-party apps on current macOS). Updated by Spotify's distributed notification (track change, play, pause); a 5 s
// poll while Spotify runs is only a fallback (one AppleScript query costs ~50 ms).

@MainActor
final class NowPlaying: ObservableObject {
    nonisolated static let spotifyID = "com.spotify.client"

    @Published var title = ""
    @Published var artist = ""
    @Published var artwork: NSImage?
    @Published var playing = false
    /// Spotify is running and has a track (playing or paused).
    @Published var hasTrack = false

    private var artURL = ""
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private lazy var query = NSAppleScript(source: """
        tell application "Spotify"
            set s to player state as string
            if s is "stopped" then return s
            set t to current track
            return s & tab & (name of t) & tab & (artist of t) & tab & (artwork url of t)
        end tell
        """)

    var spotifyRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.spotifyID).isEmpty }

    func start() {
        guard observers.isEmpty else { return }
        let dist = DistributedNotificationCenter.default()
        observers.append((dist, dist.addObserver(forName: .init("com.spotify.client.PlaybackStateChanged"), object: nil,
                                                 queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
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
                timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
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
        hasTrack = false; playing = false
    }

    func refresh() {
        guard spotifyRunning, let script = query else { clear(); return }
        var err: NSDictionary?
        let out = script.executeAndReturnError(&err).stringValue ?? ""
        let parts = out.components(separatedBy: "\t")
        guard err == nil, parts.count == 4 else { clear(); return }
        if title != parts[1] { title = parts[1] }
        if artist != parts[2] { artist = parts[2] }
        let isPlaying = parts[0] == "playing"
        if playing != isPlaying { playing = isPlaying }
        if !hasTrack { hasTrack = true }
        loadArtwork(parts[3])
    }

    private func loadArtwork(_ url: String) {
        guard url != artURL else { return }
        artURL = url
        guard let u = URL(string: url) else { artwork = nil; return }
        URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
            let img = data.flatMap(NSImage.init(data:))
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if self?.artURL == url { self?.artwork = img }
            } }
        }.resume()
    }

    enum Command: String { case playpause, previous = "previous track", next = "next track" }

    func send(_ c: Command) {
        guard spotifyRunning else { return }
        var err: NSDictionary?
        NSAppleScript(source: "tell application \"Spotify\" to \(c.rawValue)")?.executeAndReturnError(&err)
        if c == .playpause { playing.toggle() }   // instant feedback; the next refresh confirms
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { self.refresh() } }
    }
}

/// Where the panel sits: the notch of the built-in screen, or a thin pill at the top centre of a screen without one.
struct NotchGeometry {
    var notchW: CGFloat
    var notchH: CGFloat
    var hasNotch: Bool
    static let titleFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let maxText: CGFloat = 120
    var pad: CGFloat { hasNotch ? 10 : 7 }
    var art: CGFloat { hasNotch ? notchH - 12 : 16 }
    var closedH: CGFloat { hasNotch ? notchH : 22 }
    /// Centre gap: the notch itself, or a "|" between title and artist on a screen without one.
    var centre: CGFloat { hasNotch ? notchW : 14 }
    var maxWing: CGFloat { pad + art + 7 + Self.maxText + 10 }

    static func textW(_ s: String) -> CGFloat {
        min(ceil((s as NSString).size(withAttributes: [.font: titleFont]).width), maxText)
    }
    /// Closed shape, symmetric like an island: artwork + track on the left of the notch, artist + level bars on the
    /// right. Both wings take the wider side's width, so the notch stays in the middle.
    func wing(title: String, artist: String) -> CGFloat {
        let l = pad + art + (title.isEmpty ? 0 : 7 + Self.textW(title)) + 10
        let r = 10 + (artist.isEmpty ? 0 : Self.textW(artist) + 7) + 14 + pad
        return max(l, r)
    }
    func closed(title: String, artist: String) -> CGSize {
        CGSize(width: 2 * wing(title: title, artist: artist) + centre, height: closedH)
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
                .fill(.black)
            if open { expandedContent(g) } else { closedContent(g) }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .frame(width: g.open.width, height: g.open.height, alignment: .top)
        .environment(\.colorScheme, .dark)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: open)
    }

    private func closedContent(_ g: NotchGeometry) -> some View {
        let w = g.wing(title: np.title, artist: np.artist)
        let font = Font(NotchGeometry.titleFont)
        return HStack(spacing: 0) {
            HStack(spacing: 7) {
                Art(image: np.artwork, size: g.art, radius: 4)
                Text(np.title).font(font).foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth: NotchGeometry.maxText, alignment: .leading)
            }
            .padding(.leading, g.pad)
            .frame(width: w, alignment: .leading)
            Group {
                if g.hasNotch { Color.clear } else { Text("|").font(font).foregroundStyle(.white.opacity(0.3)) }
            }
            .frame(width: g.centre)
            HStack(spacing: 7) {
                Text(np.artist).font(font).foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth: NotchGeometry.maxText, alignment: .trailing)
                Bars(playing: np.playing).frame(width: 14, height: g.hasNotch ? 12 : 10)
            }
            .padding(.trailing, g.pad)
            .frame(width: w, alignment: .trailing)
        }
        .frame(height: g.closedH)
    }

    private func expandedContent(_ g: NotchGeometry) -> some View {
        HStack(spacing: 12) {
            Art(image: np.artwork, size: 56, radius: 9)
            VStack(alignment: .leading, spacing: 3) {
                Text(np.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text(np.artist).font(.system(size: 11)).foregroundStyle(.white.opacity(0.62))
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

final class BarsView: NSView {
    private var bars: [CALayer] = []
    var playing = false { didSet { if playing != oldValue { animate() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for _ in 0..<3 {
            let b = CALayer()
            b.cornerRadius = 1.5
            layer?.addSublayer(b)
            bars.append(b)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        for (i, b) in bars.enumerated() {
            b.bounds = CGRect(x: 0, y: 0, width: 3, height: h)
            b.position = CGPoint(x: 1.5 + CGFloat(i) * 5.5, y: h / 2)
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
        let sz = g.closed(title: np.title, artist: np.artist)
        return NSRect(x: p.frame.midX - sz.width / 2, y: p.frame.maxY - sz.height, width: sz.width, height: sz.height)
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
