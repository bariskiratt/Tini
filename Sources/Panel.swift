import AppKit
import AudioToolbox
import CoreAudio
import SwiftUI

struct TiniApp: App {
    @StateObject private var mixer: Mixer
    @StateObject private var meters: Meters

    init() {
        let m = Mixer()
        _mixer = StateObject(wrappedValue: m)
        _meters = StateObject(wrappedValue: Meters(mixer: m))
        DispatchQueue.main.async { MainActor.assumeIsolated { Updates.start(); NotchPlayer.shared.mixer = m; NotchPlayer.shared.startIfEnabled() } }
    }

    var body: some Scene {
        MenuBarExtra {
            Panel().environmentObject(mixer).environmentObject(meters)
        } label: {
            Image(nsImage: Glyph.menuBar)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Identity & restrained native tokens (ONE accent: Tını indigo-violet; amber = boost only; red = mute glyph only)

enum Palette {
    static func dyn(_ light: UInt32, _ dark: UInt32, _ a: CGFloat = 1, _ da: CGFloat? = nil) -> Color {
        func c(_ h: UInt32, _ al: CGFloat) -> NSColor {
            NSColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255,
                    blue: CGFloat(h & 0xFF) / 255, alpha: al)
        }
        return Color(nsColor: NSColor(name: nil) { ap in
            ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? c(dark, da ?? a) : c(light, a)
        })
    }

    // Single accent: Tını indigo-violet (value-tuned for light/dark contrast on fills vs text)
    static let accent = dyn(0x5046E5, 0x818CF8)
    static let accentFill = dyn(0x5046E5, 0x6366F1)              // solid fills with white foreground
    static let accentText = dyn(0x4338CA, 0xA5B4FC)              // small accent text/links on surfaces

    // Functional semantic colours (strictly scoped)
    static let amber = dyn(0xD97706, 0xFBBF24)                   // boost zone only
    static let amberText = dyn(0xB45309, 0xFCD34D)               // >100% readout only
    static let muteRed = dyn(0xDC2626, 0xF87171)                 // mute glyph only

    // Neutral macOS surfaces & hairlines
    /// `--snapshot` only: off-screen captures don't composite NSVisualEffectView, so the popover material is drawn as
    /// its translucent tint over the (blurred) desktop the harness puts behind the window.
    static let previewMaterial = dyn(0xF4F4F6, 0x28282C, 0.88, 0.84)
    static let cardFill = dyn(0xFFFFFF, 0xFFFFFF, 0.78, 0.055)
    static let cardStroke = dyn(0x000000, 0xFFFFFF, 0.10, 0.11)
    static let well = dyn(0x000000, 0x000000, 0.035, 0.16)       // recessed effects drawer
    static let controlFill = dyn(0x000000, 0xFFFFFF, 0.055, 0.08)
    static let controlHover = dyn(0x000000, 0xFFFFFF, 0.085, 0.12)
    static let controlStroke = dyn(0x000000, 0xFFFFFF, 0.10, 0.12)
    static let track = dyn(0x000000, 0xFFFFFF, 0.13, 0.16)
    static let idleFill = dyn(0x000000, 0xFFFFFF, 0.30, 0.34)    // slider fill on idle/closed/muted rows (one grey)
    static let separator = dyn(0x000000, 0xFFFFFF, 0.08, 0.09)
    static let gridLine = dyn(0x000000, 0xFFFFFF, 0.09, 0.10)
    static let gridZero = dyn(0x000000, 0xFFFFFF, 0.18, 0.20)
}

/// Type scale: three sizes only (13 names/titles, 11 secondary, 10 monospaced readouts) plus the empty-state glyph.
enum T {
    static let body: CGFloat = 13
    static let small: CGFloat = 11
    static let micro: CGFloat = 10
    static let hero: CGFloat = 20
}

/// Shared 8 pt column grid across Sistem and Uygulamalar.
enum Col {
    static let panelW: CGFloat = 616
    static let gap: CGFloat = 8
    static let rowH: CGFloat = 26
    static let ctlH: CGFloat = 20       // popups, segmented controls, buttons
    static let hit: CGFloat = 24        // minimum hit area around 20 pt icon buttons
    static let pad: CGFloat = 8         // panel and card insets
    static let lead: CGFloat = 16
    static let meter: CGFloat = 6
    static let icon: CGFloat = 20
    static let mute: CGFloat = 20
    static let slider: CGFloat = 96
    static let pct: CGFloat = 36
    static let device: CGFloat = 196
    static let fx: CGFloat = 24
    static var volume: CGFloat { mute + gap + slider + gap + pct }
    /// x where the name column starts (star, meter, icon in front of it).
    static var nameX: CGFloat { lead + gap + meter + gap + icon + gap }
}

/// Native macOS frosted popover/menu material.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        v.isEmphasized = false
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
    }
}

/// Menu bar glyph drawn in code: three faders with knobs at different heights, as a template.
enum Glyph {
    static let menuBar: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            NSColor.black.setFill()
            let xs: [CGFloat] = [3.5, 9, 14.5], knobs: [CGFloat] = [4.5, 11, 7.5]
            for (x, k) in zip(xs, knobs) {
                NSBezierPath(roundedRect: NSRect(x: x - 0.8, y: 1.5, width: 1.6, height: 13), xRadius: 0.8, yRadius: 0.8).fill()
                NSBezierPath(roundedRect: NSRect(x: x - 2.8, y: k - 1.6, width: 5.6, height: 3.2), xRadius: 1.6, yRadius: 1.6).fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }()
}

/// Panel header mark: the app icon itself (icon/icon-2.png → Tini.icns), so header and icon always match.
struct Logo: View {
    private static let image: NSImage = Bundle.main.image(forResource: "Tini") ?? NSApp.applicationIconImage
    var body: some View {
        Image(nsImage: Logo.image)
            .resizable()
            .interpolation(.high)
            .frame(width: 22, height: 22)
            .shadow(color: .black.opacity(0.22), radius: 1.2, y: 0.6)   // keeps the light frosted icon readable on light glass
    }
}

// MARK: - Main Panel

struct Panel: View {
    @EnvironmentObject var mixer: Mixer
    @EnvironmentObject var meters: Meters
    @ObservedObject private var loc = Loc.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Col.pad) {
            if mixer.compactMode {
                header.padding(.horizontal,Col.pad).padding(.vertical,2)
            } else {
                SystemCard(header: header)
            }
            if mixer.spectrumEnabled { SpectrumStrip(values:meters.spectrum) }
            AppsCard()
            if let err = mixer.lastError { errorBanner(err) }
        }
        .id(loc.lang)   // language switch: rebuild the whole tree so every L() string re-renders
        .padding(Col.pad)
        .frame(width: Col.panelW)
        .background {
            ZStack {
                if mixer.isPreview { Palette.previewMaterial }
                else { VisualEffectBackground(material: .popover, blendingMode: .behindWindow) }
            }
        }
        .background(WindowVisibility { visible in
            if visible { mixer.refresh(); meters.start() } else { meters.stop() }
        })
    }

    /// Tını's own header, the top line of the Sistem card: fold chevron, mark + name, the live output (only while the
    /// Sistem rows are folded: the strip expands into the Çıkış/Giriş/Ses efektleri rows), then profiles and tools.
    private var header: some View {
        let closed = mixer.compactMode || mixer.collapsed.contains(Fold.system)
        return HStack(spacing: Col.gap) {
            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    if mixer.compactMode { mixer.setCompact(false); mixer.collapsed.remove(Fold.system) }
                    else if closed { mixer.collapsed.remove(Fold.system) } else { mixer.collapsed.insert(Fold.system) }
                }
            } label: {
                HStack(spacing: Col.gap) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: T.micro, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(closed ? 0 : 90))
                        .frame(width: Col.lead)
                    Color.clear.frame(width: Col.meter, height: 1)
                    Logo().frame(width: Col.icon, height: Col.icon)
                    Text("Tını")
                        .font(.system(size: T.body, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .frame(height: Col.hit)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(closed ? L("Sistem satırlarını aç (Çıkış, Giriş, Ses efektleri)") : L("Sistem satırlarını daralt"))
            if closed || mixer.compactMode { OutputBadge() }
            if let toast = mixer.statusToast {
                Text(toast)
                    .font(.system(size: T.small))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if mixer.duckingActive {
                Image(systemName: "phone.down.waves.left.and.right")
                    .font(.system(size: T.small, weight: .medium))
                    .foregroundStyle(Palette.accent)
                    .help(L("Otomatik kısma etkin: görüşme sürerken medya %25'e kısıldı"))
            }
            Spacer(minLength: Col.gap)
            HStack(spacing: 4) {
            LangSwitch()
            ProfilesMenu()
            PlainIconButton(symbol: "arrow.counterclockwise", help: L("Tüm uygulama ayarlarını sıfırla")) {
                mixer.resetAll()
                EQWindowManager.shared.closeAll()
                AUWindowManager.shared.closeAll()
            }
            .disabled(mixer.settings.isEmpty && !mixer.currentSystemEQ.eqShaped)
            .opacity(mixer.settings.isEmpty && !mixer.currentSystemEQ.eqShaped ? 0.35 : 1)

            SettingsMenuButton()

            PlainIconButton(symbol: "power", help: L("Tını'dan çık")) {
                EQWindowManager.shared.closeAll()
                AUWindowManager.shared.closeAll()
                mixer.stopAll()
                NSApp.terminate(nil)
            }
            }
        }
        .frame(height: Col.rowH)
    }

    private func errorBanner(_ err: Problem) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: T.body, weight: .medium))
                .foregroundStyle(.secondary)
            Text(err.text)
                .font(.system(size: T.small))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .help(Lf("Ayrıntı: %@", err.code))
            Spacer(minLength: 0)
            if err.permission {
                Button(L("Tekrar dene")) { mixer.retryCapture() }
                    .controlSize(.small).fixedSize()
                Button { NSWorkspace.shared.open(Problem.privacyURL) } label: {
                    Text(L("Sistem Ayarları'nı aç"))
                        .font(.system(size: T.small, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: Col.ctlH)
                        .foregroundStyle(.white)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.accentFill))
                        .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(L("Gizlilik ve Güvenlik › Ses Kaydı bölümünü açar"))
            }
            if !mixer.captureBlocked {
                PlainIconButton(symbol: "xmark", size: T.small, help: L("Kapat")) { mixer.lastError = nil }
            }
        }
        .padding(.horizontal, Col.pad).padding(.vertical, Col.pad)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.cardStroke, lineWidth: 0.75))
    }
}

/// Header gear menu: Launch at Login, Auto-Ducking, Global Shortcuts.
struct SettingsMenuButton: View {
    @EnvironmentObject var mixer: Mixer
    @State private var hover = false

    var body: some View {
        Image(systemName: "gearshape")
            .font(.system(size: T.body, weight: .medium))
            .imageScale(.small)
            .foregroundStyle(hover ? Color.primary : Color.secondary)
            .frame(width: Col.ctlH, height: Col.ctlH)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hover ? Palette.controlHover : .clear))
            .frame(width: Col.hit, height: Col.hit)
            .overlay {
                NativeMenuTrigger(help: L("Ayarlar (Açılışta başlat, Otomatik kısma, AirPods kilidi, Global kısayollar, Çentik oynatıcı, Favori ekle)")) {
                    [
                        .item(title: L("Açılışta başlat"), symbol: "power.circle", checked: mixer.launchAtLogin) {
                            mixer.setLaunchAtLogin(!mixer.launchAtLogin)
                        },
                        .item(title: L("Temiz ses (EQ dengeleme ve sınırlayıcı)"), symbol: "waveform",
                              checked: mixer.cleanAudio) { mixer.setCleanAudio(!mixer.cleanAudio) },
                        .item(title: L("Seçili çıkış koparsa uygulamayı sustur"), symbol: "headphones",
                              checked: mixer.waitForDevice) { mixer.setWaitForDevice(!mixer.waitForDevice) },
                        .item(title:L("Yüksek uygulama seslerini dengele"),symbol:"waveform.badge.minus",checked:mixer.leveling) {
                            mixer.setLeveling(!mixer.leveling)
                        },
                        .submenu(title:L("Cihazlar ve profiller"),items:[
                            .item(title:L("Ses ve efektleri cihaza göre hatırla"),symbol:"speaker.wave.2",checked:mixer.memory.enabled) {
                                mixer.rememberDevices(!mixer.memory.enabled)
                            },
                            mixer.automationMenu(calls:false),mixer.automationMenu(calls:true)
                        ]),
                        .submenu(title:L("Görünüm"),items:[
                            .item(title:L("Frekans spektrumu"),symbol:"waveform",checked:mixer.spectrumEnabled) {
                                mixer.setSpectrum(!mixer.spectrumEnabled)
                            },
                            .item(title:L("Kompakt görünüm"),symbol:"rectangle.compress.vertical",checked:mixer.compactMode) {
                                mixer.setCompact(!mixer.compactMode)
                            }
                        ]),
                        .item(title: L("Görüşmede otomatik kıs (Ducking)"), symbol: "phone.down.waves.left.and.right",
                              checked: mixer.duckingEnabled) {
                            mixer.setDucking(!mixer.duckingEnabled)
                        },
                        .item(title: L("AirPods telefonda kalsın (Mac'e bağlanmasın)"), symbol: "iphone",
                              checked: mixer.airPodsMode == .phone) {
                            mixer.setAirPodsMode(mixer.airPodsMode == .phone ? .off : .phone)
                        },
                        .item(title: L("AirPods Mac'te kalsın (telefona kaymasın)"), symbol: "laptopcomputer",
                              checked: mixer.airPodsMode == .mac) {
                            mixer.setAirPodsMode(mixer.airPodsMode == .mac ? .off : .mac)
                        },
                        .item(title: L("Global kısayollar (⌃⌥T, ⌃⌥M, ⌃⌥↑↓)"), symbol: "keyboard",
                              checked: mixer.hotkeysEnabled) {
                            mixer.setHotkeysEnabled(!mixer.hotkeysEnabled)
                        },
                        .item(title: L("Çentikte Spotify şarkısını göster"), symbol: "music.note",
                              checked: NotchPlayer.shared.enabled) {
                            NotchPlayer.shared.enabled.toggle()
                        },
                        .item(title: L("Spotify kapaklarını internetten indir"), symbol: "photo",
                              checked: NotchPlayer.shared.np.allowArtwork) {
                            NotchPlayer.shared.np.allowArtwork.toggle()
                        },
                        .divider,
                        .submenu(title: L("Favori ekle"), items: favoriteItems),
                        .submenu(title: L("Dil"), items: [
                            .item(title: "Türkçe", checked: Loc.shared.lang == .tr) { Loc.shared.lang = .tr },
                            .item(title: "English", checked: Loc.shared.lang == .en) { Loc.shared.lang = .en },
                        ]),
                        .divider,
                        Updates.menu(),
                        .item(title: L("Tüm ayarları sıfırla"), symbol: "arrow.counterclockwise",
                              disabled: mixer.settings.isEmpty && !mixer.currentSystemEQ.eqShaped) {
                            mixer.resetAll()
                            EQWindowManager.shared.closeAll()
                            AUWindowManager.shared.closeAll()
                        },
                        .item(title: L("Tını'dan çık"), symbol: "power") {
                            EQWindowManager.shared.closeAll()
                            AUWindowManager.shared.closeAll()
                            mixer.stopAll()
                            NSApp.terminate(nil)
                        }
                    ]
                }
            }
            .onHover { hover = $0 }
    }

    /// Pin any listed audio app as a favorite (stays listed and on top even when closed).
    private var favoriteItems: [PopupItem] {
        let candidates = mixer.apps.filter { !mixer.favorites.contains($0.id) }
        if candidates.isEmpty { return [.item(title: L("Eklenebilecek uygulama yok"), disabled: true) {}] }
        return candidates.map { app in .item(title: app.name, symbol: "star") { mixer.toggleFavorite(app.id) } }
    }
}

/// Header: quick profiles (built-in + save/apply/delete user profiles). Icon only until a profile is active.
struct ProfilesMenu: View {
    @EnvironmentObject var mixer: Mixer
    @State private var saving = false
    @State private var name = ""
    @State private var hover = false
    @FocusState private var focused: Bool

    var body: some View {
        if saving {
            HStack(spacing: 4) {
                TextField(L("Profil adı"), text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: T.small, weight: .medium))
                    .focused($focused)
                    .onSubmit {
                        saving = false
                        mixer.saveCurrentProfile(name)
                    }
                    .onExitCommand { saving = false }
                    .onAppear {
                        name = Lf("Profil %d", mixer.profiles.count + 1)
                        DispatchQueue.main.async { focused = true }
                    }
                    .padding(.horizontal, 8)
                    .frame(width: 120, height: Col.ctlH)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.controlFill))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.accent, lineWidth: 1))
                PlainIconButton(symbol: "checkmark", size: T.small, tint: Palette.accent, help: L("Kaydet")) {
                    saving = false
                    mixer.saveCurrentProfile(name)
                }
                PlainIconButton(symbol: "xmark", size: T.micro, help: L("İptal")) { saving = false }
            }
        } else {
            let active = mixer.activeProfileName
            HStack(spacing: 4) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: T.body, weight: .medium))
                    .imageScale(.small)
                    .foregroundStyle(active != nil ? Palette.accent : hover ? Color.primary : Color.secondary)
                if let active {
                    Text(L(active))
                        .font(.system(size: T.small))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, active != nil ? 6 : 0)
            .frame(minWidth: Col.ctlH, minHeight: Col.ctlH)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hover ? Palette.controlHover : .clear))
            .frame(minWidth: Col.hit, minHeight: Col.hit)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .overlay {
                NativeMenuTrigger(help: L("Profiller: tek tıkla ses düzeni değiştir veya mevcut düzeni kaydet")) {
                    var list: [PopupItem] = BuiltInProfile.allCases.map { p in
                        .item(title: L(p.rawValue), symbol: p.symbol, checked: mixer.activeProfileName == p.rawValue) {
                            mixer.applyBuiltInProfile(p)
                        }
                    }
                    if !mixer.profiles.isEmpty {
                        list.append(.divider)
                        list += mixer.profiles.map { p in
                            .item(title: p.name, symbol: "bookmark", checked: mixer.activeProfileName == p.name) {
                                mixer.applyProfile(p)
                            }
                        }
                        list.append(.submenu(title: L("Kayıtlı profili sil"), items: mixer.profiles.map { p in
                            .item(title: p.name) { mixer.deleteProfile(p.name) }
                        }))
                    }
                    list.append(.divider)
                    list.append(.item(title: L("Mevcut düzeni kaydet…"), symbol: "plus") {
                        saving = true
                    })
                    return list
                }
            }
        }
    }
}

/// Header: the live output device as a quiet control (icon, name, mini meter). Click to switch the system output.
struct OutputBadge: View {
    @EnvironmentObject var mixer: Mixer
    @EnvironmentObject var meters: Meters
    @State private var hover = false

    var body: some View {
        let dev = mixer.outputs.first { $0.id == mixer.defaultOutput }
        HStack(spacing: 8) {
            Image(systemName: dev?.symbol() ?? "hifispeaker")
                .font(.system(size: T.small, weight: .medium))
                .foregroundStyle(.secondary)
            Text(dev?.name ?? L("Çıkış yok"))
                .font(.system(size: T.small))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            MiniMeter(level: mixer.outputMuted ? 0 : meters.system)
            Text(mixer.outputMuted ? L("sessizde") : mixer.outputVolume.map { Lpct(Int(($0 * 100).rounded())) } ?? "")
                .font(.system(size: T.small).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(height: Col.ctlH)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hover ? Palette.controlHover : .clear))
        .onHover { hover = $0 }
        .overlay {
            NativeMenuTrigger(help: Lf("Sistem çıkışı: %@. Tıkla: çıkış cihazını değiştir", dev?.name ?? L("yok"))) {
                mixer.outputs.map { d in
                    .item(title: d.name, symbol: d.symbol(), checked: d.id == mixer.defaultOutput) { mixer.setDefaultOutput(d.id) }
                }
            }
        }
    }
}

/// Horizontal 3 pt level line used in the header.
struct MiniMeter: View {
    let level: Float

    var body: some View {
        let w: CGFloat = 32
        ZStack(alignment: .leading) {
            Capsule().fill(Palette.track)
            Capsule().fill(Palette.accent).frame(width: max(0, w * CGFloat(min(max(level, 0), 1))))
        }
        .frame(width: w, height: 3)
        .animation(.linear(duration: 0.05), value: level)
    }
}

/// Reports when the menu bar window is shown or hidden so meters only run while visible.
struct WindowVisibility: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> NSView { Probe(onChange) }
    func updateNSView(_ v: NSView, context: Context) {}

    final class Probe: NSView {
        let onChange: (Bool) -> Void
        private var token: NSObjectProtocol?
        init(_ f: @escaping (Bool) -> Void) { onChange = f; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let t = token { NotificationCenter.default.removeObserver(t); token = nil }
            guard let w = window else { onChange(false); return }
            token = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                           object: w, queue: .main) { [weak self, weak w] _ in
                self?.onChange(w?.occlusionState.contains(.visible) ?? false)
            }
            onChange(w.occlusionState.contains(.visible))
        }
    }
}

// MARK: - Section Boxes

struct SectionBox<Content: View>: View {
    @EnvironmentObject var mixer: Mixer
    let title: String
    let columns: (volume: String, device: String, fx: String)
    var collapsedNote = ""
    var symbol: String? = nil
    /// Labels the slider's two zones (normal ≤ %100, boost %100–%200) above the volume column.
    var boostZone = false
    @ViewBuilder var content: Content

    var body: some View {
        let key = title.lowercased(with: Locale(identifier: "tr_TR"))
        let closed = mixer.collapsed.contains(key)
        VStack(spacing: 0) {
            HStack(spacing: Col.gap) {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        if closed { mixer.collapsed.remove(key) } else { mixer.collapsed.insert(key) }
                    }
                } label: {
                    HStack(spacing: Col.gap) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: T.micro, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(closed ? 0 : 90))
                            .frame(width: Col.lead)
                        if let symbol {   // title on the name column, glyph on the icon column (same grid as the rows)
                            Color.clear.frame(width: Col.meter, height: 1)
                            Image(systemName: symbol)
                                .font(.system(size: T.body, weight: .medium))
                                .imageScale(.small)
                                .foregroundStyle(.secondary)
                                .frame(width: Col.icon)
                        }
                        Text(L(title))
                            .font(.system(size: T.body, weight: .semibold))
                            .foregroundStyle(.primary)
                        if closed && !collapsedNote.isEmpty {
                            Text(collapsedNote)
                                .font(.system(size: T.small))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(closed ? Lf("%@ bölümünü aç", L(title)) : Lf("%@ bölümünü daralt", L(title)))
                .frame(maxWidth: .infinity, alignment: .leading)

                if !closed {
                    if boostZone && !columns.volume.isEmpty { volumeHead } else { colHead(columns.volume, Col.volume) }
                    colHead(columns.device, Col.device)
                    colHead(columns.fx, Col.fx)
                }
            }
            .padding(.horizontal, Col.pad)
            .padding(.vertical, 4)

            if !closed {
                Divider().overlay(Palette.separator).padding(.horizontal, Col.pad)
                content
                    .padding(.horizontal, Col.pad)
                    .padding(.vertical, 4)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.cardFill))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.cardStroke, lineWidth: 0.75))
    }

    /// "Ses" over the normal half of the slider and "Yükselt" over the boost half, split at the slider's own %100 tick.
    private var volumeHead: some View {
        let unity = LevelSlider.unityX(width: Col.slider, maxValue: 2)
        return HStack(spacing: 0) {
            Color.clear.frame(width: Col.mute + Col.gap, height: 1)
            HStack(spacing: 0) {
                Text(columns.volume)
                    .frame(width: unity)
                Text(L("Yükselt"))
                    .frame(width: Col.slider - unity)
                    .help(L("Kaydırıcının sağ yarısı yükseltme bölgesi: %100–%200 (yumuşak sınırlayıcı ile)"))
            }
            .frame(width: Col.slider)
            Color.clear.frame(width: Col.gap + Col.pct, height: 1)
        }
        .font(.system(size: T.small))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(width: Col.volume)
    }

    private func colHead(_ s: String, _ w: CGFloat) -> some View {
        Text(s)
            .font(.system(size: T.small))
            .foregroundStyle(.secondary)
            .frame(width: w)
    }
}

// MARK: - System Section (with per-device System Output 10-Band EQ + AutoEQ)

/// Fold keys in `Mixer.collapsed` (persisted).
enum Fold { static let system = "sistem" }

struct SystemCard<Header: View>: View {
    @EnvironmentObject var mixer: Mixer
    @EnvironmentObject var meters: Meters
    let header: Header

    var body: some View {
        let closed = mixer.collapsed.contains(Fold.system)
        VStack(spacing: 0) {
            header
                .padding(.horizontal, Col.pad)
                .padding(.vertical, 2)
            if !closed {
                Divider().overlay(Palette.separator).padding(.horizontal, Col.pad)
                rows
                    .padding(.horizontal, Col.pad)
                    .padding(.vertical, 4)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.cardFill))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.cardStroke, lineWidth: 0.75))
    }

    private var rows: some View {
        let sysOpen = mixer.expandedFX == Mixer.systemEQID
        let seq = mixer.currentSystemEQ
        let outDevName = mixer.outputs.first { $0.id == mixer.defaultOutput }?.name ?? L("Çıkış")

        return VStack(spacing: 0) {
                SystemRow(name: L("Çıkış"), symbol: "hifispeaker.fill", level: meters.system, hold: meters.systemHold,
                          value: mixer.outputVolume, muted: mixer.outputMuted, muteHelp: L("Çıkışı sessize al"),
                          onMute: mixer.toggleOutputMute, onSet: mixer.setOutputVolume,
                          devices: mixer.outputs, selected: mixer.defaultOutput, input: false,
                          onDevice: mixer.setDefaultOutput,
                          meterHelp: L("Sistem çıkışı: çalan tüm seslerin gerçek toplamı"),
                          fxState: (open: sysOpen, active: seq.eqActive, help: sysOpen ? L("Sistem EQ'yu gizle") : L("Sistem çıkışı EQ ve Kulaklık AutoEQ profilleri"), action: {
                              withAnimation(.easeOut(duration: 0.14)) {
                                  mixer.expandedFX = sysOpen ? nil : Mixer.systemEQID
                              }
                          }))
                if sysOpen {
                    SystemEQTray(deviceName: outDevName)
                }
                SystemRow(name: L("Giriş"), symbol: "mic.fill", level: mixer.micAuthorized ? meters.input : nil, hold: meters.inputHold,
                          value: mixer.inputVolume, muted: mixer.inputMuted, muteHelp: L("Mikrofonu sessize al"),
                          onMute: mixer.toggleInputMute, onSet: mixer.setInputVolume,
                          devices: mixer.inputs, selected: mixer.defaultInput, input: true,
                          onDevice: mixer.setDefaultInput,
                          meterHelp: L("Mikrofon seviyesi"),
                          askMic: askMic)
                SystemRow(name: L("Ses efektleri"), symbol: "bell.fill", level: nil,
                          value: mixer.alertVolume, muted: (mixer.alertVolume ?? 1) == 0, muteHelp: L("Uyarı seslerini kapat"),
                          onMute: mixer.toggleAlertMute, onSet: mixer.setAlertVolume,
                          devices: mixer.outputs, selected: mixer.effectsOutput, input: false,
                          onDevice: mixer.setEffectsOutput)
        }
    }

    private var askMic: (() -> Void)? {
        if mixer.micAuthorized { return nil }
        let m = mixer
        return { m.requestMicAccess() }
    }
}

/// Recessed, neutral drawer under an expanded row: full card width, hairline above and below.
struct Drawer<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.horizontal, Col.pad)
            .padding(.vertical, 4)
            .background(Palette.well)
            .overlay(alignment: .top) { Rectangle().fill(Palette.separator).frame(height: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.separator).frame(height: 1) }
            .padding(.horizontal, -Col.pad)
            .padding(.vertical, 2)
    }
}

/// One effect line on the panel grid: switch under the icon column, title in the name column,
/// `mid` right-aligned before the device column, `main` in the device column, `end` in the FX column.
struct DrawerRow<Title: View, Mid: View, Main: View, End: View>: View {
    let on: Bool
    let switchHelp: String
    let onToggle: () -> Void
    @ViewBuilder var title: Title
    @ViewBuilder var mid: Mid
    @ViewBuilder var main: Main
    @ViewBuilder var end: End

    var body: some View {
        HStack(spacing: Col.gap) {
            Color.clear.frame(width: Col.lead + Col.meter, height: 1)
            CompactSwitch(on: on, help: switchHelp, action: onToggle)
            title.frame(maxWidth: .infinity, alignment: .leading)
            mid
            main.frame(width: Col.device, alignment: .leading)
            end.frame(width: Col.fx)
        }
        .frame(height: Col.rowH)
    }
}

/// Small title used in drawer rows: name in 13 pt, optional technical term in 11 pt tertiary.
struct DrawerTitle: View {
    let text: String
    var detail: String? = nil
    let on: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: T.body))
                .foregroundStyle(on ? .primary : .secondary)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.system(size: T.small))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }
}

struct SystemEQTray: View {
    @EnvironmentObject var mixer: Mixer
    let deviceName: String
    @State private var showInline = true

    var body: some View {
        let seq = mixer.currentSystemEQ
        let on = seq.eqActive
        let current = seq.eqShaped ? mixer.systemPresetName(seq) : EQ.flatName

        Drawer {
            DrawerRow(on: on,
                      switchHelp: !seq.eqShaped ? L("Düz (Kapalı): kulaklık profili veya bant ayarla")
                          : on ? Lf("Sistem EQ açık (%@). Tıkla: kapat", deviceName) : L("Sistem EQ kapalı. Tıkla: aç"),
                      onToggle: {
                          if seq.eqShaped {
                              mixer.updateSystemEQ { $0.eqOff = $0.eqOn ? true : nil }
                          } else {
                              withAnimation(.easeOut(duration: 0.14)) { showInline.toggle() }
                          }
                      }) {
                InlineToggleTitle(text: L("Sistem EQ"), detail: "AutoEQ", on: on, open: showInline) {
                    withAnimation(.easeOut(duration: 0.14)) { showInline.toggle() }
                }
                .help(Lf("%@ cihazı için otomatik hatırlanan 10 bantlı sistem ekolayzırı", deviceName))
            } mid: {
                PlainIconButton(symbol: "arrow.up.forward.square",
                                tint: EQWindowManager.shared.isOpen(Mixer.systemEQID) ? Palette.accent : nil,
                                help: L("Sistem EQ'sunu ayrı yüzen pencerede aç")) {
                    EQWindowManager.shared.open(appID: Mixer.systemEQID, mixer: mixer)
                }
            } main: {
                EQPresetPopup(appID: Mixer.systemEQID, current: current, width: Col.device)
            } end: {
                Color.clear
            }
            if showInline {
                EQBankView(appID: Mixer.systemEQID, compact: true)
                    .padding(.leading, Col.lead + Col.gap)
                    .padding(.trailing, Col.fx + Col.gap)
                    .padding(.vertical, 8)
            }
        }
    }
}

/// Drawer title that also opens/closes the inline faders (chevron after the text).
struct InlineToggleTitle: View {
    let text: String
    var detail: String? = nil
    let on: Bool
    let open: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                DrawerTitle(text: text, detail: detail, on: on || open)
                Image(systemName: open ? "chevron.up" : "chevron.down")
                    .font(.system(size: T.micro, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SystemRow: View {
    let name: String, symbol: String
    let level: Float?
    var hold: Float = 0
    let value: Float?, muted: Bool, muteHelp: String
    let onMute: () -> Void, onSet: (Float) -> Void
    let devices: [AudioDevice], selected: AudioObjectID, input: Bool
    let onDevice: (AudioObjectID) -> Void
    var meterHelp = ""
    var askMic: (() -> Void)? = nil
    var fxState: (open: Bool, active: Bool, help: String, action: () -> Void)? = nil

    var body: some View {
        let dev = devices.first { $0.id == selected }
        HStack(spacing: Col.gap) {
            Color.clear.frame(width: Col.lead, height: 1)

            if let level {
                MeterBar(level: muted ? 0 : level, hold: muted ? 0 : hold, help: meterHelp)
            } else if askMic != nil {
                MeterBar(level: 0, placeholder: true, help: L("Giriş seviyesi için mikrofon izni gerekiyor"))
            } else {
                Color.clear.frame(width: Col.meter, height: 1)   // alert sounds have no own level; they show on Çıkış
            }

            Image(systemName: symbol)
                .font(.system(size: T.body, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: Col.icon, height: Col.icon)

            HStack(spacing: 8) {
                Text(name)
                    .font(.system(size: T.body))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let askMic {
                    Button(action: askMic) {
                        Text(L("İzin ver"))
                            .font(.system(size: T.small))
                            .foregroundStyle(Palette.accentText)
                            .underline()
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("Giriş seviye göstergesi için mikrofon izni ister. Ses kaydedilmez."))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let v = value {
                MuteButton(muted: muted, level: v, input: input, help: muteHelp, action: onMute)
                LevelSlider(value: Double(v), maxValue: 1, boost: false, muted: muted) { onSet(Float($0)) }
                    .frame(width: Col.slider)
                    .help(Lf("%@ ses seviyesi", name))
                PercentText(value: v, muted: muted)
            } else {
                Text(L("Yazılım ses ayarı yok"))
                    .font(.system(size: T.small))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: Col.volume, alignment: .center)
            }

            DevicePopup(title: dev?.name ?? L("Seçilmedi"),
                        symbol: dev?.symbol(input: input) ?? "questionmark",
                        highlighted: false,
                        help: dev?.name ?? L("Cihaz seçilmedi"),
                        width: Col.device,
                        items: {
                            devices.map { d in
                                .item(title: d.name, symbol: d.symbol(input: input), checked: d.id == selected) {
                                    onDevice(d.id)
                                }
                            }
                        })

            if let fx = fxState {
                FXChevronButton(open: fx.open, active: fx.active, help: fx.help, action: fx.action)
            } else {
                FXChevronButton(open: false, active: false, help: Lf("%@ satırında efekt yok", name), enabled: false) {}
            }
        }
        .frame(height: Col.rowH)
    }
}

// MARK: - Applications Section

struct AppsCard: View {
    @EnvironmentObject var mixer: Mixer

    var body: some View {
        SectionBox(title: "Uygulamalar",
                   columns: mixer.apps.isEmpty ? ("", "", "") : (L("Ses"), L("Çıkış"), "FX"),
                   collapsedNote: mixer.summary, symbol: "square.grid.2x2", boostZone: true) {
            if mixer.apps.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.system(size: T.hero, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(L("Ses kullanan uygulama yok"))
                        .font(.system(size: T.body, weight: .medium))
                    Text(L("Bir uygulama ses açınca burada belirir. ★ ile sabitlediğin uygulamalar hep listede kalır."))
                        .font(.system(size: T.small))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .padding(.horizontal, 32)
            } else if mixer.apps.count > 8 {
                ScrollView { rows }
                    .frame(height: 8 * Col.rowH + (mixer.expandedFX == nil || mixer.expandedFX == Mixer.systemEQID ? 0 : EffectsTray.scrollAllowance))
            } else {
                rows
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(mixer.apps) { app in
                AppBlock(app: app)
            }
        }
    }
}

/// One app row plus its optional effects drawer (neutral, recessed, on the same column grid).
struct AppBlock: View {
    @EnvironmentObject var mixer: Mixer
    let app: AudioApp

    var body: some View {
        let open = mixer.expandedFX == app.id
        VStack(spacing: 0) {
            AppRow(app: app, expanded: open)
            if open {
                EffectsTray(app: app)
            }
        }
    }
}

// MARK: - App Row: ★ | meter | icon | name | mute | slider | % | device | FX

struct AppRow: View {
    @EnvironmentObject var mixer: Mixer
    @EnvironmentObject var meters: Meters
    let app: AudioApp
    let expanded: Bool

    var body: some View {
        let s = mixer.setting(app.id)
        let fav = mixer.favorites.contains(app.id)
        let routed = mixer.device(s.deviceUID)
        let waiting = mixer.waiting(s)
        let limited = meters.limiting.contains(app.id) && !s.muted && !waiting
        let dim: Double = !app.isRunning ? 0.45 : app.isPlaying ? 1 : 0.72
        let sat: Double = !app.isRunning ? 0.25 : app.isPlaying ? 1 : 0.6
        let fxActive = s.hasActiveFX

        HStack(spacing: Col.gap) {
            Button { mixer.toggleFavorite(app.id) } label: {
                Image(systemName: fav ? "star.fill" : "star")
                    .font(.system(size: T.small, weight: .medium))
                    .foregroundStyle(fav ? Palette.accent : Color.secondary.opacity(0.4))
                    .frame(width: Col.lead, height: 24)
                    .padding(.horizontal, 4).contentShape(Rectangle()).padding(.horizontal, -4)   // 24×24 hit area, 16 pt column
            }
            .buttonStyle(.plain)
            .help(fav ? L("Sabitlemeyi kaldır") : L("Sabitle: hep listede ve en üstte kalsın"))

            MeterBar(level: s.muted ? 0 : (meters.levels[app.id] ?? 0),
                     hold: s.muted ? 0 : (meters.holds[app.id] ?? 0),
                     help: app.isPlaying ? L("Anlık ses seviyesi") : app.isRunning ? L("Boşta — şu an ses çalmıyor") : L("Kapalı"))

            Group {
                if let icon = app.icon { Image(nsImage: icon).resizable().interpolation(.high) }
                else { Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary) }
            }
            .frame(width: Col.icon, height: Col.icon)
            .opacity(app.isPlaying ? 1 : app.isRunning ? 0.65 : 0.45)
            .saturation(sat)

            Text(app.name)
                .font(.system(size: T.body))
                .foregroundStyle(app.isPlaying ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(rowTooltip(s, routed: routed))

            MuteButton(muted: s.muted, level: s.gain / 2, input: false,
                       help: muteHelp(s)) {
                mixer.update(app.id) { $0.muted.toggle() }
            }

            LevelSlider(value: Double(s.gain), maxValue: 2, boost: true, muted: s.muted, idle: !app.isPlaying) { v in
                let g = abs(v - 1) < 0.05 ? 1 : Float((v * 100).rounded() / 100)
                mixer.update(app.id) { $0.gain = g }
            }
            .frame(width: Col.slider)
            .help(app.isRunning ? L("Ses seviyesi (%0–%100 normal, %100–%200 yükseltme). %100'de yapışır.") : Lf("%@ kapalı. Ayar açılınca uygulanır.", app.name))
            .compositingGroup()
            .opacity(app.isRunning ? 1 : 0.6)

            PercentText(value: s.gain, muted: s.muted)
                .overlay(alignment: .bottom) {
                    if limited { Capsule().fill(Color.orange).frame(width: 18, height: 2) }
                }
                .opacity(dim)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { mixer.update(app.id) { $0.gain = 1 } }
                .help(limited ? L("Sınırlayıcı devrede. Sesi veya ön kazancı azaltabilirsin.") : L("Çift tıkla: %100'e döndür"))

            DevicePopup(title: waiting ? L("Çıkış bekleniyor") : routed?.name ?? L("Sistem çıkışı"),
                        symbol: waiting ? "speaker.slash" : routed?.symbol() ?? "arrow.uturn.up",
                        highlighted: waiting || routed != nil,
                        help: waiting ? L("Cihaz bağlı değil. Ses bu çıkış geri gelince açılacak.") :
                            routed.map { Lf("%@ cihazına yönlendirildi", $0.name) } ?? L("Sistem çıkışını izliyor"),
                        width: Col.device,
                        dimmed: !app.isPlaying,
                        items: {
                            var list: [PopupItem] = [
                                .item(title: L("Sistem çıkışı"), symbol: "arrow.uturn.up", checked: s.deviceUID == nil) {
                                    mixer.update(app.id) { $0.deviceUID = nil }
                                },
                                .divider
                            ]
                            list += mixer.outputs.map { d in
                                .item(title: d.name, symbol: d.symbol(), checked: s.deviceUID == d.uid) {
                                    mixer.update(app.id) { $0.deviceUID = d.uid }
                                }
                            }
                            return list
                        })

            FXChevronButton(open: expanded, active: fxActive, help: fxTooltip(s)) {
                withAnimation(.easeOut(duration: 0.14)) {
                    mixer.expandedFX = expanded ? nil : app.id
                }
            }
        }
        .frame(height: Col.rowH)
        .contentShape(Rectangle())
        .contextMenu { contextMenu(s, fav: fav) }
    }

    private func muteHelp(_ s: AppSetting) -> String {
        if let rem = mixer.timedMuteRemaining(app.id) { return Lf("Süreli sessizde (%@ kaldı). Tıkla: sesi aç", rem) }
        return s.muted ? L("Sesi aç") : L("Sessize al")
    }

    private func rowTooltip(_ s: AppSetting, routed: AudioDevice?) -> String {
        var parts = [app.name]
        if !app.isRunning { parts.append(L("kapalı")) }
        else if mixer.waiting(s) { parts.append(L("Çıkış bekleniyor")) }
        else if let rem = mixer.timedMuteRemaining(app.id) { parts.append(Lf("süreli sessiz (%@)", rem)) }
        else if s.muted { parts.append(L("sessizde")) }
        else if app.isPlaying { parts.append(L("çalıyor")) }
        else { parts.append(L("boşta")) }
        if s.driveActive { parts.append("Overdrive \(s.driveMultiplier)×") }
        if s.compActive { parts.append(L("Kompresör")) }
        if s.eqActive { parts.append("EQ: \(EQ.displayName(mixer.presetName(s)))") }
        else if s.eqShaped { parts.append(L("EQ kapalı")) }
        if let au = s.auEffect, s.auActive { parts.append(L(au.name)) }
        if abs(s.balanceValue) >= 0.05 { parts.append(s.balanceValue < 0 ? L("Sol") : L("Sağ")) }
        if let routed { parts.append(routed.name) }
        return parts.joined(separator: " · ")
    }

    private func fxTooltip(_ s: AppSetting) -> String {
        var active: [String] = []
        if s.driveActive { active.append("Overdrive \(s.driveMultiplier)×") }
        if s.compActive { active.append(L("Kompresör")) }
        if s.eqActive { active.append("EQ (\(EQ.displayName(mixer.presetName(s))))") }
        if let au = s.auEffect, s.auActive { active.append(L(au.name)) }
        if abs(s.balanceValue) >= 0.05 { active.append(L("Denge")) }
        if expanded { return L("Efektleri gizle") }
        return active.isEmpty ? L("Efektleri göster (Overdrive, Kompresör, 10 Bantlı EQ, AU, Denge)")
                              : Lf("Aktif efektler: %@", active.joined(separator: ", "))
    }

    @ViewBuilder private func contextMenu(_ s: AppSetting, fav: Bool) -> some View {
        Button(s.muted ? L("Sesi aç") : L("Sessize al")) { mixer.update(app.id) { $0.muted.toggle() } }
        Menu(L("Süreli sessize al")) {
            Button(L("5 dakika")) { mixer.muteFor(app.id, minutes: 5) }
            Button(L("15 dakika")) { mixer.muteFor(app.id, minutes: 15) }
            Button(L("30 dakika")) { mixer.muteFor(app.id, minutes: 30) }
            Button(L("1 saat")) { mixer.muteFor(app.id, minutes: 60) }
            if mixer.timedMutes[app.id] != nil {
                Divider()
                Button(L("İptal et ve sesi aç")) { mixer.cancelTimedMute(app.id) }
            }
        }
        Button(L("%100'e döndür")) { mixer.update(app.id) { $0.gain = 1 } }.disabled(s.gain == 1)
        Divider()
        Button(expanded ? L("Efektleri gizle") : L("Efektleri göster")) {
            mixer.expandedFX = expanded ? nil : app.id
        }
        Button(L("10 Bantlı EQ penceresini aç")) {
            EQWindowManager.shared.open(appID: app.id, mixer: mixer)
        }
        if s.eqShaped {
            Button(s.eqOn ? L("EQ'yu kapat") : L("EQ'yu aç")) {
                mixer.update(app.id) { $0.eqOff = $0.eqOn ? true : nil }
            }
        }
        Button(s.driveOn == true ? L("Overdrive'ı kapat") : L("Overdrive'ı aç")) {
            mixer.update(app.id) {
                $0.removedFX = $0.removedFX?.filter { $0 != .overdrive }
                $0.driveOn = $0.driveOn == true ? nil : true
            }
        }
        Divider()
        Button(fav ? L("Sabitlemeyi kaldır") : L("Sabitle")) { mixer.toggleFavorite(app.id) }
        Button(Lf("%@ ayarlarını sıfırla", app.name)) { mixer.update(app.id) { $0 = AppSetting() } }
            .disabled(s == AppSetting())
    }
}

// MARK: - Expandable Effects Tray (Overdrive + Compressor + 10-Band EQ + AU + L/R Balance + Timed Mute)

struct EffectsTray: View {
    @EnvironmentObject var mixer: Mixer
    let app: AudioApp
    @State private var showInlineEQ = true

    /// Extra height the apps ScrollView (> 8 apps) reserves for an open drawer with inline faders.
    static let scrollAllowance: CGFloat = 300

    var body: some View {
        let s = mixer.setting(app.id)
        let missing = Effect.allCases.filter { !s.has($0) }
        Drawer {
            if s.has(.overdrive) {
                OverdriveRow(app: app, setting: s)
            }
            if s.has(.compressor) {
                CompressorRow(app: app, setting: s)
            }
            if s.has(.eq) {
                EQEffectRow(app: app, setting: s, showInline: $showInlineEQ)
            }
            if let au = s.auEffect {
                AUEffectRow(app: app, descriptor: au, setting: s)
            }

            // Bottom line: + Efekt ekle (incl. AU) | Balance L/R | Süreli sessiz | Sıfırla
            HStack(spacing: Col.gap) {
                Color.clear.frame(width: Col.lead + Col.meter, height: 1)
                AddEffectMenu(appID: app.id, missing: missing, hasAU: s.auEffect != nil) { fx in
                    withAnimation(.easeOut(duration: 0.14)) { mixer.addEffect(fx, to: app.id) }
                } onAddAU: { desc in
                    withAnimation(.easeOut(duration: 0.14)) { mixer.attachAU(desc, to: app.id) }
                }

                BalanceControl(value: s.balanceValue) { b in
                    mixer.update(app.id) { $0.balance = b }
                }

                Spacer(minLength: 4)

                TimedMuteMenu(appID: app.id)

                if s != AppSetting() {
                    Button {
                        AUWindowManager.shared.close(appID: app.id)
                        mixer.update(app.id) { $0 = AppSetting() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: T.micro, weight: .semibold))
                            Text(L("Sıfırla"))
                                .font(.system(size: T.small))
                        }
                        .foregroundStyle(.secondary)
                        .quietChrome()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(Lf("%@ için tüm ses ve efekt ayarlarını sıfırla", app.name))
                }
                Color.clear.frame(width: Col.fx, height: 1)
            }
            .frame(height: Col.rowH + 4)
        }
    }
}

/// Equal-width segmented picker that fills the device column. Selected segment uses the accent only while `on`.
struct Segmented: View {
    let labels: [String]
    let selected: Int
    let on: Bool
    var helps: [String] = []
    var width: CGFloat = Col.device
    let onPick: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(labels.indices, id: \.self) { i in
                let sel = i == selected
                Button { onPick(i) } label: {
                    Text(labels[i])
                        .font(.system(size: T.small, weight: sel ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(sel && on ? Color.white : sel ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: Col.ctlH - 4)
                        .background {
                            if sel {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(on ? Palette.accentFill : Palette.controlHover)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(i < helps.count ? helps[i] : labels[i])
            }
        }
        .padding(2)
        .frame(width: width, height: Col.ctlH)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.controlFill))
    }
}

/// Header "TR | EN" switch: the shared Segmented control, one accent. Takes effect immediately (Panel rebuilds on `Loc.lang`).
struct LangSwitch: View {
    @ObservedObject private var loc = Loc.shared

    var body: some View {
        Segmented(labels: ["TR", "EN"], selected: loc.lang == .tr ? 0 : 1, on: true,
                  helps: ["Türkçe", "English"], width: 52) { i in
            loc.lang = i == 0 ? .tr : .en
        }
        .padding(.trailing, 4)
    }
}

struct OverdriveRow: View {
    @EnvironmentObject var mixer: Mixer
    let app: AudioApp
    let setting: AppSetting

    var body: some View {
        let on = setting.driveOn == true
        let mult = setting.driveMultiplier
        DrawerRow(on: on, switchHelp: on ? L("Ses yükseltici açık. Tıkla: kapat") : L("Ses yükseltici kapalı. Tıkla: aç"),
                  onToggle: { mixer.update(app.id) { $0.driveOn = on ? nil : true } }) {
            DrawerTitle(text: L("Ses Yükseltici"), detail: "Overdrive", on: on)
        } mid: {
            EmptyView()
        } main: {
            Segmented(labels: ["1×", "2×", "3×", "4×"], selected: mult - 1, on: on,
                      helps: (1...4).map { $0 == 1 ? L("1× (yükseltme yok)") : Lf("%d× ses yükseltme (yumuşak sınırlayıcı ile)", $0) }) { i in
                mixer.update(app.id) {
                    $0.drive = i + 1
                    if i > 0 { $0.driveOn = true }
                }
            }
        } end: {
            PlainIconButton(symbol: "xmark", size: T.micro, help: L("Ses Yükselticiyi kaldır")) {
                withAnimation(.easeOut(duration: 0.14)) { mixer.removeEffect(.overdrive, from: app.id) }
            }
        }
    }
}

struct CompressorRow: View {
    @EnvironmentObject var mixer: Mixer
    let app: AudioApp
    let setting: AppSetting

    var body: some View {
        let on = setting.compOn == true
        let lvl = setting.compStrength
        DrawerRow(on: on, switchHelp: on ? L("Akıllı yükseltme (kompresör) açık") : L("Akıllı yükseltme kapalı"),
                  onToggle: { mixer.update(app.id) { $0.compOn = on ? nil : true } }) {
            DrawerTitle(text: L("Akıllı Yükseltme"), detail: L("Kompresör"), on: on)
        } mid: {
            EmptyView()
        } main: {
            Segmented(labels: [L("Hafif"), L("Orta"), L("Güçlü")], selected: lvl - 1, on: on,
                      helps: [L("Hafif"), L("Orta"), L("Güçlü")].map { Lf("Kısık sesleri yükseltip ani tepeleri yumuşatır (%@)", $0) }) { i in
                mixer.update(app.id) { $0.compLevel = i + 1; $0.compOn = true }
            }
        } end: {
            PlainIconButton(symbol: "xmark", size: T.micro, help: L("Akıllı Yükseltmeyi kaldır")) {
                withAnimation(.easeOut(duration: 0.14)) { mixer.removeEffect(.compressor, from: app.id) }
            }
        }
    }
}

struct AUEffectRow: View {
    @EnvironmentObject var mixer: Mixer
    let app: AudioApp
    let descriptor: AUDescriptor
    let setting: AppSetting

    var body: some View {
        let on = setting.auEnabled != false
        DrawerRow(on: on, switchHelp: on ? L("Audio Unit açık. Tıkla: kapat") : L("Audio Unit kapalı. Tıkla: aç"),
                  onToggle: { mixer.update(app.id) { $0.auEnabled = !on } }) {
            DrawerTitle(text: L(descriptor.name), detail: "AU", on: on)
        } mid: {
            EmptyView()
        } main: {
            Button {
                AUWindowManager.shared.open(appID: app.id, descriptor: descriptor, mixer: mixer)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: T.small, weight: .medium))
                        .foregroundStyle(AUWindowManager.shared.isOpen(app.id) ? Palette.accent : Color.secondary)
                    Text(L("Parametreler…"))
                        .font(.system(size: T.small))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(width: Col.device, height: Col.ctlH)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.controlFill))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Audio Unit parametrelerini ayrı pencerede düzenle"))
        } end: {
            PlainIconButton(symbol: "xmark", size: T.micro, help: L("Audio Unit efektini kaldır")) {
                AUWindowManager.shared.close(appID: app.id)
                withAnimation(.easeOut(duration: 0.14)) { mixer.removeAU(from: app.id) }
            }
        }
    }
}

struct EQEffectRow: View {
    @EnvironmentObject var mixer: Mixer
    let app: AudioApp
    let setting: AppSetting
    @Binding var showInline: Bool

    var body: some View {
        let on = setting.eqActive
        let titleText = setting.eqShaped ? mixer.presetName(setting) : EQ.flatName

        DrawerRow(on: on,
                  switchHelp: !setting.eqShaped ? L("Düz (Kapalı): bir hazır ayar seç veya bant ayarla")
                      : on ? L("10 Bantlı EQ açık. Tıkla: kapat (bantlar saklanır)") : L("10 Bantlı EQ kapalı. Tıkla: aç"),
                  onToggle: {
                      if setting.eqShaped {
                          mixer.update(app.id) { $0.eqOff = $0.eqOn ? true : nil }
                      } else {
                          withAnimation(.easeOut(duration: 0.14)) { showInline = true }
                      }
                  }) {
            InlineToggleTitle(text: L("10 Bantlı EQ"), on: on, open: showInline) {
                withAnimation(.easeOut(duration: 0.14)) { showInline.toggle() }
            }
            .help(showInline ? L("Satır içi bantları gizle") : L("Bantları burada göster"))
        } mid: {
            PlainIconButton(symbol: "arrow.up.forward.square",
                            tint: EQWindowManager.shared.isOpen(app.id) ? Palette.accent : nil,
                            help: L("10 Bantlı EQ'yu ayrı yüzen pencerede aç")) {
                EQWindowManager.shared.open(appID: app.id, mixer: mixer)
            }
        } main: {
            EQPresetPopup(appID: app.id, current: titleText, width: Col.device)
        } end: {
            PlainIconButton(symbol: "xmark", size: T.micro, help: L("10 Bantlı EQ'yu kaldır")) {
                EQWindowManager.shared.close(appID: app.id)
                withAnimation(.easeOut(duration: 0.14)) { mixer.removeEffect(.eq, from: app.id) }
            }
        }
        if showInline {
            EQBankView(appID: app.id, compact: true)
                .padding(.leading, Col.lead + Col.gap)
                .padding(.trailing, Col.fx + Col.gap)
                .padding(.vertical, 8)
        }
    }
}

/// Compact inline L/R balance control inside the expanded effects tray (snaps to center, double-click resets).
struct BalanceControl: View {
    let value: Float
    let onChange: (Float) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(L("Sol"))
                .font(.system(size: T.small, weight: value < -0.05 ? .semibold : .regular))
                .foregroundStyle(value < -0.05 ? Palette.accentText : .secondary)
            GeometryReader { geo in
                let r: CGFloat = 5
                let mid = geo.size.height / 2
                let usable = max(geo.size.width - 2 * r, 1)
                let frac = CGFloat((value + 1) / 2)
                let x = r + usable * frac
                let center = geo.size.width / 2
                ZStack(alignment: .topLeading) {
                    Capsule().fill(Palette.track).frame(width: geo.size.width, height: 3).position(x: center, y: mid)
                    if abs(x - center) > 0.5 {
                        Capsule().fill(Palette.accent).frame(width: abs(x - center), height: 3)
                            .position(x: (x + center) / 2, y: mid)
                    }
                    Capsule().fill(Color.primary.opacity(0.25)).frame(width: 1, height: 7).position(x: center, y: mid)
                    Circle().fill(Color.white)
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.22), lineWidth: 0.5))
                        .frame(width: 2 * r, height: 2 * r)
                        .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                        .position(x: x, y: mid)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let f = Float(min(max((g.location.x - r) / usable, 0), 1))
                    let raw = f * 2 - 1
                    onChange(abs(raw) < 0.08 ? 0 : (raw * 20).rounded() / 20)
                })
                .onTapGesture(count: 2) { onChange(0) }
            }
            .frame(width: 64, height: 18)
            Text(L("Sağ"))
                .font(.system(size: T.small, weight: value > 0.05 ? .semibold : .regular))
                .foregroundStyle(value > 0.05 ? Palette.accentText : .secondary)
        }
        .quietChrome()
        .help(L("Stereo denge (Sol / Sağ). Ortada yapışır; çift tıkla sıfırla."))
    }
}

struct TimedMuteMenu: View {
    @EnvironmentObject var mixer: Mixer
    let appID: String

    var body: some View {
        let rem = mixer.timedMuteRemaining(appID)
        HStack(spacing: 4) {
            Image(systemName: "clock")
                .font(.system(size: T.micro, weight: .medium))
            Text(rem.map { Lf("Sessiz %@", $0) } ?? L("Süreli sessiz"))
                .font(.system(size: T.small, weight: rem != nil ? .semibold : .regular).monospacedDigit())
            Image(systemName: "chevron.down")
                .font(.system(size: T.micro, weight: .semibold))
                .opacity(0.65)
        }
        .foregroundStyle(rem != nil ? Palette.accentText : Color.secondary)
        .quietChrome()
        .overlay {
            NativeMenuTrigger(help: L("Belirli bir süre sessize al, süre bitince otomatik açılır")) {
                var list: [PopupItem] = [
                    .item(title: L("5 dakika sustur"), symbol: "clock") { mixer.muteFor(appID, minutes: 5) },
                    .item(title: L("15 dakika sustur"), symbol: "clock") { mixer.muteFor(appID, minutes: 15) },
                    .item(title: L("30 dakika sustur"), symbol: "clock") { mixer.muteFor(appID, minutes: 30) },
                    .item(title: L("1 saat sustur"), symbol: "clock") { mixer.muteFor(appID, minutes: 60) },
                ]
                if mixer.timedMutes[appID] != nil {
                    list.append(.divider)
                    list.append(.item(title: L("Süreli sessizi iptal et"), symbol: "speaker.wave.2") {
                        mixer.cancelTimedMute(appID)
                    })
                }
                return list
            }
        }
    }
}

struct AddEffectMenu: View {
    let appID: String
    let missing: [Effect]
    let hasAU: Bool
    let onAdd: (Effect) -> Void
    let onAddAU: (AUDescriptor) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "plus")
                .font(.system(size: T.micro, weight: .semibold))
            Text(L("Efekt ekle"))
                .font(.system(size: T.small))
            Image(systemName: "chevron.down")
                .font(.system(size: T.micro, weight: .semibold))
                .opacity(0.65)
        }
        .foregroundStyle(.secondary)
        .quietChrome()
        .overlay {
            NativeMenuTrigger(help: L("Efekt ekle: Kompresör, Overdrive, EQ veya macOS Audio Unit (AU)")) {
                var list: [PopupItem] = missing.map { fx in
                    .item(title: L(fx.title), symbol: fx == .compressor ? "waveform.badge.plus" : "plus.circle") {
                        onAdd(fx)
                    }
                }
                if !AUCatalog.available.isEmpty {
                    if !list.isEmpty { list.append(.divider) }
                    let auItems: [PopupItem] = AUCatalog.available.map { desc in
                        .item(title: L(desc.name), symbol: "fx") { onAddAU(desc) }
                    }
                    list.append(.submenu(title: hasAU ? L("Audio Unit (AU) değiştir") : L("Audio Unit (AU) Eklentisi"), items: auItems))
                }
                if list.isEmpty {
                    list.append(.item(title: L("Tüm efektler zaten eklendi"), disabled: true) {})
                }
                return list
            }
        }
    }
}

// MARK: - Floating Audio Unit Parameter Window

@MainActor
final class AUWindowManager {
    static let shared = AUWindowManager()
    private var panels: [String: FloatingAUPanel] = [:]

    func isOpen(_ appID: String) -> Bool { panels[appID]?.isVisible == true }

    func open(appID: String, descriptor: AUDescriptor, mixer: Mixer) {
        if let existing = panels[appID] {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let panel = FloatingAUPanel(appID: appID, descriptor: descriptor, mixer: mixer) { [weak self] in
            self?.panels.removeValue(forKey: appID)
        }
        panels[appID] = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close(appID: String) { panels.removeValue(forKey: appID)?.close() }
    func closeAll() { for p in panels.values { p.close() }; panels.removeAll() }
}

@MainActor
final class FloatingAUPanel: NSPanel {
    private var onClose: (() -> Void)?

    init(appID: String, descriptor: AUDescriptor, mixer: Mixer, onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(contentRect: NSRect(x: 0, y: 0, width: 340, height: 260),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = AUParamWindowView(appID: appID, descriptor: descriptor, onClose: { [weak self] in self?.close() })
            .environmentObject(mixer)
        let host = NSHostingView(rootView: root)
        contentView = host
        host.layoutSubtreeIfNeeded()
        setContentSize(host.fittingSize)
        center()
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
    override func close() { super.close(); let cb = onClose; onClose = nil; cb?() }
}

struct AUParamWindowView: View {
    @EnvironmentObject var mixer: Mixer
    @ObservedObject private var loc = Loc.shared
    let appID: String
    let descriptor: AUDescriptor
    let onClose: () -> Void
    @State private var params: [AUParamInfo] = []
    @State private var values: [UInt32: Float] = [:]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: T.body, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                Text(L(descriptor.name))
                    .font(.system(size: T.body, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                PlainIconButton(symbol: "xmark", size: T.small, help: L("Kapat"), action: onClose)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)

            Divider().overlay(Palette.separator)

            if params.isEmpty {
                Text(L("Bu Audio Unit'in ayarlanabilir parametresi yok veya uygulama henüz ses çalmıyor."))
                    .font(.system(size: T.small))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(16)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(params) { p in
                            let val = values[p.id] ?? p.defaultValue
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(p.name).font(.system(size: T.small, weight: .medium)).lineLimit(1)
                                    Spacer()
                                    Text(String(format: "%.1f %@", val, p.unitName))
                                        .font(.system(size: T.small).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: Binding(
                                    get: { Double(values[p.id] ?? p.defaultValue) },
                                    set: { newV in
                                        let fv = Float(newV)
                                        values[p.id] = fv
                                        mixer.setAUParam(p.id, value: fv, for: appID)
                                    }
                                ), in: Double(p.min)...Double(p.max))
                                .tint(Palette.accent)
                            }
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 280)
            }
        }
        .id(loc.lang)
        .frame(width: 340)
        .background {
            ZStack {
                if mixer.isPreview { Palette.previewMaterial }
                else { VisualEffectBackground(material: .popover, blendingMode: .behindWindow) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Palette.cardStroke, lineWidth: 1))
        .onAppear { loadParams() }
    }

    private func loadParams() {
        let proc = mixer.auProcessor(for: appID) ?? AUProcessor(descriptor: descriptor, sampleRate: 48000)
        guard let proc else { return }
        params = proc.parameters()
        let saved = mixer.setting(appID).auParams ?? [:]
        var next: [UInt32: Float] = [:]
        for p in params {
            next[p.id] = saved[p.id] ?? proc.getParameter(p.id)
        }
        values = next
    }
}

// MARK: - 10-Band EQ View + Floating Always-on-Top NSPanel (supports both App EQ & System Output EQ)

@MainActor
final class EQWindowManager {
    static let shared = EQWindowManager()
    private var panels: [String: FloatingEQPanel] = [:]

    func isOpen(_ appID: String) -> Bool { panels[appID]?.isVisible == true }

    func open(appID: String, mixer: Mixer) {
        if let existing = panels[appID] {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let panel = FloatingEQPanel(appID: appID, mixer: mixer) { [weak self] in
            self?.panels.removeValue(forKey: appID)
        }
        panels[appID] = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close(appID: String) { panels.removeValue(forKey: appID)?.close() }
    func closeAll() { for p in panels.values { p.close() }; panels.removeAll() }
}

@MainActor
final class FloatingEQPanel: NSPanel {
    private var onClose: (() -> Void)?
    private var pinned = true { didSet { level = pinned ? .floating : .normal } }

    init(appID: String, mixer: Mixer, onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(contentRect: NSRect(x: 0, y: 0, width: 452, height: 238),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = EQWindowView(appID: appID,
                                initialPinned: true,
                                onTogglePin: { [weak self] p in self?.pinned = p },
                                onClose: { [weak self] in self?.close() })
            .environmentObject(mixer)
        let host = NSHostingView(rootView: root)
        contentView = host
        host.layoutSubtreeIfNeeded()
        setContentSize(host.fittingSize)
        center()
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
    override func close() { super.close(); let cb = onClose; onClose = nil; cb?() }
}

struct EQWindowView: View {
    @EnvironmentObject var mixer: Mixer
    @ObservedObject private var loc = Loc.shared
    let appID: String
    var initialPinned: Bool = true
    var onTogglePin: ((Bool) -> Void)? = nil
    var onClose: (() -> Void)? = nil
    @State private var pinned: Bool

    init(appID: String, initialPinned: Bool = true, onTogglePin: ((Bool) -> Void)? = nil, onClose: (() -> Void)? = nil) {
        self.appID = appID
        self.initialPinned = initialPinned
        self.onTogglePin = onTogglePin
        self.onClose = onClose
        _pinned = State(initialValue: initialPinned)
    }

    var body: some View {
        let isSystem = appID == Mixer.systemEQID
        let app = isSystem ? nil : mixer.apps.first { $0.id == appID }
        let outDev = mixer.outputs.first { $0.id == mixer.defaultOutput }
        let eqActive = isSystem ? mixer.currentSystemEQ.eqActive : mixer.setting(appID).eqActive
        let eqShaped = isSystem ? mixer.currentSystemEQ.eqShaped : mixer.setting(appID).eqShaped
        let current = isSystem
            ? (eqShaped ? mixer.systemPresetName(mixer.currentSystemEQ) : EQ.flatName)
            : (eqShaped ? mixer.presetName(mixer.setting(appID)) : EQ.flatName)

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    pinned.toggle()
                    onTogglePin?(pinned)
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: T.body, weight: .medium))
                        .foregroundStyle(pinned ? Palette.accent : Color.secondary)
                        .rotationEffect(.degrees(pinned ? 0 : 45))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(pinned ? L("Her zaman üstte (sabitlemeyi kaldırmak için tıkla)") : L("Pencereyi her zaman üstte tut"))

                if isSystem {
                    Image(systemName: outDev?.symbol() ?? "hifispeaker.fill")
                        .font(.system(size: T.body, weight: .medium))
                        .foregroundStyle(Palette.accent)
                    Text("\(outDev?.name ?? L("Sistem Çıkışı")) · \(L("10 Bantlı EQ"))")
                        .font(.system(size: T.body, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    if let icon = app?.icon {
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
                    }
                    Text(app.map { "\($0.name) · \(L("10 Bantlı EQ"))" } ?? L("10 Bantlı EQ"))
                        .font(.system(size: T.body, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                if eqShaped {
                    Button { mixer.toggleEQComparison(appID) } label: {
                        HStack(spacing:0) {
                            ForEach(["A","B"],id:\.self) { label in
                                let selected = (label == "B") == eqActive
                                Text(label).font(.system(size:10,weight:.semibold))
                                    .foregroundStyle(selected ? Color.white : Color.secondary)
                                    .frame(width:21,height:18)
                                    .background(RoundedRectangle(cornerRadius:4).fill(selected ? Palette.accentFill : .clear))
                            }
                        }.padding(2).background(RoundedRectangle(cornerRadius:6).fill(Palette.controlFill))
                    }
                    .buttonStyle(.plain).help(L("A düz ses, B ayarlı EQ. Karşılaştırmak için tıkla."))
                } else {
                    CompactSwitch(on: eqActive,
                              help: !eqShaped ? L("Düz (Kapalı): bir bant kaydır veya hazır ayar seç")
                                  : eqActive ? L("EQ açık. Tıkla: kapat") : L("EQ kapalı. Tıkla: aç")) {
                        mixer.toggleEQComparison(appID)
                    }
                }

                if let onClose {
                    PlainIconButton(symbol: "xmark", size: T.small, help: L("EQ penceresini kapat")) { onClose() }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)

            Divider().overlay(Palette.separator)

            EQBankView(appID: appID, compact: false)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 8)

            Divider().overlay(Palette.separator)

            HStack(spacing: 8) {
                Button {
                    if isSystem { mixer.updateSystemEQ { $0 = SystemEQSetting() } }
                    else { mixer.update(appID) { $0.eq = nil; $0.q = nil; $0.preamp = nil; $0.eqOff = nil } }
                } label: {
                    Text(L("Düzleştir"))
                        .font(.system(size: T.small, weight: .medium))
                        .foregroundStyle(eqShaped ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.5))
                        .padding(.horizontal, 8)
                        .frame(height: Col.ctlH)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.controlFill))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.controlStroke, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .disabled(!eqShaped)
                .help(L("Tüm bantları ve preamp'ı 0 dB'ye döndür"))

                if eqShaped && current == "Özel" {
                    PresetSaver(suggested: nextPresetName) { name in
                        mixer.savePreset(name, from: appID)
                    }
                }

                Spacer(minLength: 8)

                Text(L("Ayar:"))
                    .font(.system(size: T.small))
                    .foregroundStyle(.secondary)

                EQPresetPopup(appID: appID, current: current, width: 164)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .id(loc.lang)
        .frame(width: 452)
        .background {
            ZStack {
                if mixer.isPreview { Palette.previewMaterial }
                else { VisualEffectBackground(material: .popover, blendingMode: .behindWindow) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Palette.cardStroke, lineWidth: 1))
    }

    private var nextPresetName: String {
        var n = mixer.userPresets.count + 1
        while mixer.userPresets.contains(where: { $0.name == Lf("Ayarım %d", n) }) { n += 1 }
        return Lf("Ayarım %d", n)
    }
}

/// The 10-band + Preamp fader grid with dB axis labels, horizontal grid lines, subtle response curve and editable dB values.
struct EQBankView: View {
    @EnvironmentObject var mixer: Mixer
    let appID: String
    var compact: Bool = false

    private var faderH: CGFloat { compact ? 92 : 112 }
    private let preampW: CGFloat = 40
    /// Left gutter for the dB scale, outside every grid line.
    private let scaleW: CGFloat = 24
    private let gutterGap: CGFloat = 4
    /// Gap between the preamp fader and the band grid (no grid lines inside it).
    private let preampGap: CGFloat = 8

    var body: some View {
        let isSystem = appID == Mixer.systemEQID
        let gains = isSystem ? mixer.currentSystemEQ.eqGains : mixer.setting(appID).eqGains
        let qs = isSystem ? mixer.currentSystemEQ.eqQs : mixer.setting(appID).eqQs
        let preamp = isSystem ? mixer.currentSystemEQ.preampDB : mixer.setting(appID).preampDB
        let active = isSystem ? mixer.currentSystemEQ.eqOn : mixer.setting(appID).eqOn

        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Text("dB")
                    .font(.system(size: T.micro, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .frame(width: scaleW, height: 16, alignment: .trailing)
                Color.clear.frame(width: gutterGap, height: 16)
                Button { setPreamp(nil) } label: {
                    Text("Preamp")
                        .font(.system(size: T.micro, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: preampW, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Ön yükseltme (±12 dB). Tıkla: 0 dB'ye sıfırla"))

                Color.clear.frame(width: preampGap, height: 16)

                HStack(spacing: 0) {
                    ForEach(0..<EQ.bands, id: \.self) { b in
                        let label = b == 0 ? "32Hz" : b == EQ.bands - 1 ? "16kHz" : EQ.labels[b]
                        Button {
                            var g = gains; g[b] = 0
                            setBands(g, qs)
                        } label: {
                            Text(label)
                                .font(.system(size: T.micro, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(gains[b] == 0 ? Lf("%@ Hz bandı", EQ.labels[b]) : Lf("Tıkla: %@ Hz bandını 0 dB'ye sıfırla", EQ.labels[b]))
                    }
                }
            }

            HStack(spacing: 0) {
                let inset: CGFloat = 4.5
                let span = faderH - 2 * inset
                ZStack {
                    ForEach([(0.0, "+12"), (0.25, "+6"), (0.5, "0"), (0.75, "−6"), (1.0, "−12")], id: \.0) { frac, txt in
                        Text(txt)
                            .font(.system(size: T.micro, weight: frac == 0.5 ? .semibold : .regular).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: scaleW, alignment: .trailing)
                            .position(x: scaleW / 2, y: inset + span * CGFloat(frac))
                    }
                }
                .frame(width: scaleW, height: faderH)

                Color.clear.frame(width: gutterGap, height: faderH)

                ZStack {
                    EQGridLines().stroke(Palette.gridLine, lineWidth: 0.75)
                    EQZeroLine().stroke(Palette.gridZero, lineWidth: 1)
                    VerticalFader(value: preamp, active: active, accent: Palette.accent) { v in
                        setPreamp(v)
                    }
                }
                .frame(width: preampW, height: faderH)

                Color.clear.frame(width: preampGap, height: faderH)

                ZStack {
                    EQGridLines().stroke(Palette.gridLine, lineWidth: 0.75)
                    EQZeroLine().stroke(Palette.gridZero, lineWidth: 1)
                    if !EQ.isFlat(gains) {
                        EQCurve(gains: gains, qs: qs)
                            .fill(Palette.accent.opacity(0.10))
                        EQCurve(gains: gains, qs: qs, closed: false)
                            .stroke(Palette.accent.opacity(0.55), lineWidth: 1.5)
                    }
                    HStack(spacing: 0) {
                        ForEach(0..<EQ.bands, id: \.self) { b in
                            VerticalFader(value: gains[b], active: active, accent: Palette.accent) { v in
                                var g = gains; g[b] = v
                                setBands(g, qs)
                            }
                            .frame(maxWidth: .infinity)
                            .contextMenu {
                                Button(L("0 dB'ye sıfırla")) { var g = gains; g[b] = 0; setBands(g, qs) }
                                if !EQ.isShelf(b) {
                                    Divider()
                                    ForEach(EQ.qChoices, id: \.q) { c in
                                        Button {
                                            var q = qs; q[b] = c.q; setBands(gains, q)
                                        } label: {
                                            Label(Lf("Bant genişliği: %@ (Q %.1f)", L(c.name), c.q),
                                                  systemImage: abs(c.q - qs[b]) < 0.01 ? "checkmark" : "circle")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(height: faderH)
            }

            HStack(spacing: 0) {
                Color.clear.frame(width: scaleW + gutterGap, height: 18)

                DBValueField(value: preamp, active: active) { v in setPreamp(v) }
                    .frame(width: preampW)

                Color.clear.frame(width: preampGap, height: 18)

                HStack(spacing: 0) {
                    ForEach(0..<EQ.bands, id: \.self) { b in
                        DBValueField(value: gains[b], active: active) { v in
                            var g = gains; g[b] = v
                            setBands(g, qs)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .saturation(active ? 1 : 0.25)
        .opacity(active ? 1 : 0.65)
    }

    private func setPreamp(_ v: Float?) {
        if appID == Mixer.systemEQID { mixer.updateSystemEQ { $0.preamp = v } }
        else { mixer.update(appID) { $0.preamp = v } }
    }

    private func setBands(_ g: [Float], _ q: [Float]) {
        if appID == Mixer.systemEQID {
            mixer.updateSystemEQ { $0.eq = g; $0.q = q.elementsEqual(EQ.flatQ) ? nil : q }
        } else {
            mixer.update(appID) { $0.eq = g; $0.q = q.elementsEqual(EQ.flatQ) ? nil : q }
        }
    }
}

/// Thin native-like vertical fader (±12 dB, snaps to 0 dB).
struct VerticalFader: View {
    let value: Float
    let active: Bool
    let accent: Color
    let onChange: (Float) -> Void

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let thumbH: CGFloat = 9
            let usable = max(h - thumbH, 1)
            let frac = CGFloat((value + EQ.maxDB) / (2 * EQ.maxDB))
            let y = thumbH / 2 + usable * (1 - frac)
            let mid = h / 2

            ZStack(alignment: .top) {
                Capsule().fill(Palette.track).frame(width: 3, height: h).position(x: geo.size.width / 2, y: mid)
                if abs(y - mid) > 0.5 {
                    Capsule().fill(active ? accent : Color.secondary.opacity(0.4))
                        .frame(width: 3, height: abs(y - mid))
                        .position(x: geo.size.width / 2, y: (y + mid) / 2)
                }
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.20), lineWidth: 0.5))
                    .frame(width: 18, height: thumbH)
                    .shadow(color: .black.opacity(0.20), radius: 1.5, y: 0.75)
                    .position(x: geo.size.width / 2, y: y)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let f = 1 - Float(min(max((g.location.y - thumbH / 2) / usable, 0), 1))
                var v = (f * 2 - 1) * EQ.maxDB
                v = abs(v) < 0.6 ? 0 : (v * 2).rounded() / 2
                onChange(v)
            })
        }
        .help(L("Sürükle: −12…+12 dB (0 dB'de yapışır)"))
    }
}

struct DBValueField: View {
    let value: Float
    let active: Bool
    let onSet: (Float) -> Void
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, f in if !f { commit() } }
                    .onAppear {
                        text = format(value)
                        DispatchQueue.main.async { focused = true }
                    }
                    .frame(width: 32, height: 18)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Palette.controlFill))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Palette.accent, lineWidth: 1))
            } else {
                Button { editing = true } label: {
                    Text(format(value))
                        .foregroundStyle(abs(value) < 0.05 ? Color.secondary : active ? Palette.accentText : Color.secondary)
                        .frame(minWidth: 26, minHeight: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .font(.system(size: T.micro, weight: abs(value) >= 0.05 ? .semibold : .regular).monospacedDigit())
        .help(L("Tıkla ve dB yaz (−12…+12)"))
    }

    private func format(_ v: Float) -> String {
        if abs(v) < 0.05 { return "0" }
        let rounded = (v * 2).rounded() / 2
        if rounded == rounded.rounded() {
            return rounded > 0 ? "+\(Int(rounded))" : "−\(Int(abs(rounded)))"
        }
        return rounded > 0 ? String(format: "+%.1f", rounded) : String(format: "−%.1f", abs(rounded))
    }

    private func commit() {
        guard editing else { return }
        editing = false
        let t = text.replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "dB", with: "")
            .replacingOccurrences(of: "−", with: "-")
            .trimmingCharacters(in: .whitespaces)
        guard let v = Float(t) else { return }
        onSet(max(-EQ.maxDB, min(EQ.maxDB, (v * 2).rounded() / 2)))
    }
}

extension EQ {
    /// Saved preset names are user text, even when they match another UI string.
    static func displayName(_ name: String) -> String {
        if name == "Özel" || allBuiltInPresets.contains(where: { $0.name == name }) { return L(name) }
        return name
    }
}

/// EQ preset popup: built-in presets + Headphone AutoEQ submenu + user-saved presets.
struct EQPresetPopup: View {
    @EnvironmentObject var mixer: Mixer
    let appID: String
    let current: String
    var width: CGFloat = 148

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "slider.vertical.3")
                .font(.system(size: T.small, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(EQ.displayName(current))
                .font(.system(size: T.small))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 2)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: T.micro, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(width: width, height: Col.ctlH)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.controlFill))
        .overlay {
            NativeMenuTrigger(help: Lf("Hazır EQ ayarı: %@", EQ.displayName(current))) {
                var list: [PopupItem] = EQ.presets.map { p in
                    .item(title: L(p.name), symbol: "slider.vertical.3", checked: p.name == current) {
                        mixer.applyPreset(p, to: appID)
                    }
                }
                list.append(.divider)
                list.append(.submenu(title: L("Kulaklık profilleri"), items: EQ.headphonePresets.map { p in
                    .item(title: L(p.name), symbol: "headphones", checked: p.name == current) {
                        mixer.applyPreset(p, to: appID)
                    }
                }))
                if !mixer.userPresets.isEmpty {
                    list.append(.divider)
                    list += mixer.userPresets.map { p in
                        .item(title: p.name, symbol: "bookmark", checked: p.name == current) {
                            if appID == Mixer.systemEQID {
                                mixer.updateSystemEQ { $0.eq = p.gains; $0.q = p.q; $0.eqOff = nil }
                            } else {
                                mixer.update(appID) { $0.eq = p.gains; $0.q = p.q; $0.eqOff = nil }
                            }
                        }
                    }
                    list.append(.submenu(title: L("Kayıtlı ayarı sil"), items: mixer.userPresets.map { p in
                        .item(title: p.name) { mixer.deletePreset(p.name) }
                    }))
                }
                return list
            }
        }
    }
}

struct PresetSaver: View {
    let suggested: String
    let onSave: (String) -> Void
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        if editing {
            TextField(L("Ayar adı"), text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: T.small, weight: .medium))
                .focused($focused)
                .onSubmit { editing = false; onSave(text) }
                .onExitCommand { editing = false }
                .onAppear { text = suggested; DispatchQueue.main.async { focused = true } }
                .padding(.horizontal, 8)
                .frame(width: 96, height: Col.ctlH)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.controlFill))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.accent, lineWidth: 1))
        } else {
            Button { editing = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: T.micro, weight: .semibold))
                    Text(L("Kaydet")).font(.system(size: T.small, weight: .medium))
                }
                .foregroundStyle(Palette.accentText)
                .padding(.horizontal, 8)
                .frame(height: Col.ctlH)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.controlFill))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(L("Özel eğriyi yeni hazır ayar olarak kaydet"))
        }
    }
}

struct EQGridLines: Shape {
    var inset: CGFloat = 4.5
    func path(in r: CGRect) -> Path {
        var p = Path()
        let span = max(r.height - 2 * inset, 1)
        for f in [0.0, 0.25, 0.75, 1.0] {
            let y = inset + span * f
            p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: r.width, y: y))
        }
        return p
    }
}

struct EQZeroLine: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: r.height / 2)); p.addLine(to: CGPoint(x: r.width, y: r.height / 2))
        return p
    }
}

struct EQCurve: Shape {
    let gains: [Float]
    var qs: [Float] = EQ.flatQ
    var closed = true

    func path(in r: CGRect) -> Path {
        var p = Path()
        let n = 100
        let fMin = EQ.freqs.first ?? 32
        let fMax = EQ.freqs.last ?? 16000
        let padX = r.width / CGFloat(EQ.bands * 2)
        let spanW = max(r.width - 2 * padX, 1)
        for i in 0...n {
            let t = Double(i) / Double(n)
            let hz = fMin * pow(fMax / fMin, t)
            let db = 20 * log10(max(EQ.magnitude(gains, q: qs, at: hz), 1e-6))
            let y = r.height / 2 - CGFloat(max(-12.5, min(12.5, db)) / 12) * (r.height - 9) / 2
            let pt = CGPoint(x: padX + spanW * CGFloat(t), y: y)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        if closed {
            p.addLine(to: CGPoint(x: padX + spanW, y: r.height / 2))
            p.addLine(to: CGPoint(x: padX, y: r.height / 2))
            p.closeSubpath()
        }
        return p
    }
}

// MARK: - Restrained Native-Like Controls

/// One borderless control style for the drawer footer: no fill at rest, a soft hover fill, 20 pt tall.
struct QuietChrome: ViewModifier {
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 6)
            .frame(height: Col.ctlH)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hover ? Palette.controlHover : .clear))
            .onHover { hover = $0 }
    }
}

extension View {
    func quietChrome() -> some View { modifier(QuietChrome()) }
}

struct PlainIconButton: View {
    let symbol: String
    var size: CGFloat = T.body
    var tint: Color? = nil
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .imageScale(.small)
                .foregroundStyle(tint ?? (hover ? Color.primary : Color.secondary))
                .frame(width: Col.ctlH, height: Col.ctlH)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hover ? Palette.controlHover : .clear))
                .frame(width: Col.hit, height: Col.hit)   // 20 pt visual box, 24 pt hit area
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

struct MuteButton: View {
    let muted: Bool
    let level: Float
    let input: Bool
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let sym: String = {
            if input { return muted ? "mic.slash.fill" : "mic.fill" }
            if muted { return "speaker.slash.fill" }
            return level < 0.01 ? "speaker.fill" : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        }()
        Button(action: action) {
            Image(systemName: sym)
                .font(.system(size: T.body, weight: .medium))
                .foregroundStyle(muted ? Palette.muteRed : hover ? Color.primary : Color.secondary)
                .frame(width: Col.mute, height: 24)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hover ? Palette.controlHover : .clear))
                .padding(.horizontal, 2).contentShape(Rectangle()).padding(.horizontal, -2)   // 24×24 hit area
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

struct PercentText: View {
    let value: Float
    let muted: Bool

    var body: some View {
        let p = Int((value * 100).rounded())
        Text(Lpct(p))
            .font(.system(size: T.small, weight: value > 1 && !muted ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(muted ? Color.secondary.opacity(0.45) : value > 1 ? Palette.amberText : .secondary)
            .frame(width: Col.pct, alignment: .trailing)
    }
}

struct LevelSlider: View {
    @GestureState private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let knobR: CGFloat = 7
    /// x of the %100 tick inside a slider of `width` (the knob radius is inset on both ends).
    static func unityX(width: CGFloat, maxValue: Double) -> CGFloat {
        knobR + (width - 2 * knobR) * CGFloat(1 / maxValue)
    }

    let value: Double
    let maxValue: Double
    let boost: Bool
    let muted: Bool
    var idle = false
    let onChange: (Double) -> Void

    var body: some View {
        let grey = muted || idle
        GeometryReader { geo in
            let r = LevelSlider.knobR
            let h = geo.size.height
            let mid = h / 2
            let usable = max(geo.size.width - 2 * r, 1)
            let x = r + usable * CGFloat(min(max(value / maxValue, 0), 1))
            let unity = r + usable * CGFloat(boost ? 1 / maxValue : 1)

            ZStack(alignment: .topLeading) {
                let th: CGFloat = 4
                Capsule().fill(Palette.track).frame(width: geo.size.width, height: th).position(x: geo.size.width / 2, y: mid)

                let fillEnd = min(x, unity)
                Capsule()
                    .fill(grey ? Palette.idleFill : Palette.accent)
                    .frame(width: max(fillEnd, th), height: th)
                    .position(x: max(fillEnd, th) / 2, y: mid)

                if boost && x > unity {
                    Rectangle()
                        .fill(grey ? Palette.idleFill : Palette.amber)
                        .frame(width: x - unity, height: th)
                        .position(x: (unity + x) / 2, y: mid)
                }

                if boost {
                    Capsule()
                        .fill(Color.primary.opacity(0.25))
                        .frame(width: 1, height: 8)
                        .position(x: unity, y: mid)
                }

                Circle()
                    .fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.20), lineWidth: 0.5))
                    .frame(width: 2 * r, height: 2 * r)
                    .shadow(color: .black.opacity(0.22), radius: 1.5, y: 0.75)
                    .scaleEffect(dragging && !reduceMotion ? 1.12 : 1)
                    .position(x: x, y: mid)
            }
            .animation(dragging || reduceMotion ? nil : .easeOut(duration:0.14), value:value)
            .frame(width: geo.size.width, height: h)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _,state,_ in state = true }
                .onChanged { g in
                let f = Double((g.location.x - r) / usable)
                onChange(min(max(f, 0), 1) * maxValue)
            })
        }
        .frame(height: 16)
    }
}

/// Thin vertical level meter: one accent colour, brighter toward the top, with a 1 pt peak-hold line.
struct MeterBar: View {
    let level: Float
    var hold: Float = 0
    var placeholder = false
    var help = L("Anlık ses seviyesi")

    static let height: CGFloat = 16

    var body: some View {
        let h = MeterBar.height
        let l = placeholder ? 0 : CGFloat(min(max(level, 0), 1))
        let pk = placeholder ? 0 : CGFloat(min(max(hold, 0), 1))
        ZStack(alignment: .bottom) {
            Capsule().fill(Palette.track)
            if l > 0.01 {
                LinearGradient(colors: [Palette.accent.opacity(0.55), Palette.accent], startPoint: .bottom, endPoint: .top)
                    .frame(height: h)
                    .mask(alignment: .bottom) { Capsule().frame(height: max(Col.meter, h * l)) }
            }
            if pk > 0.02 && pk > l + 0.04 {
                Rectangle().fill(Palette.accent.opacity(0.8))
                    .frame(height: 1)
                    .offset(y: -(h - 1) * pk)
            }
        }
        .frame(width: Col.meter, height: h)
        .opacity(placeholder ? 0.5 : 1)
        .animation(.linear(duration: 0.05), value: l)
        .help(help)
    }
}

/// Native AppKit NSMenu entry for reliable first-click popups inside MenuBarExtra and floating NSPanels.
enum PopupItem {
    case item(title: String, symbol: String? = nil, checked: Bool = false, disabled: Bool = false, action: () -> Void)
    case divider
    case submenu(title: String, items: [PopupItem])
}

struct NativeMenuTrigger: NSViewRepresentable {
    var help: String = ""
    let items: () -> [PopupItem]

    func makeNSView(context: Context) -> ClickView {
        let v = ClickView(items: items)
        v.toolTip = help
        return v
    }

    func updateNSView(_ v: ClickView, context: Context) {
        v.items = items
        v.toolTip = help
    }

    final class ActionTarget: NSObject {
        let fn: () -> Void
        init(_ fn: @escaping () -> Void) { self.fn = fn }
        @objc func fire() { fn() }
    }

    final class ClickView: NSView {
        var items: () -> [PopupItem]
        private var targets: [ActionTarget] = []
        init(items: @escaping () -> [PopupItem]) {
            self.items = items
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            targets.removeAll()
            let menu = build(items())
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
        }

        private func build(_ list: [PopupItem]) -> NSMenu {
            let m = NSMenu()
            m.autoenablesItems = false
            for entry in list {
                switch entry {
                case .divider:
                    m.addItem(.separator())
                case let .item(title, symbol, checked, disabled, action):
                    let t = ActionTarget(action)
                    targets.append(t)
                    let mi = NSMenuItem(title: title, action: disabled ? nil : #selector(ActionTarget.fire), keyEquivalent: "")
                    mi.target = disabled ? nil : t
                    mi.isEnabled = !disabled
                    mi.state = checked ? .on : .off
                    if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                        img.isTemplate = true
                        mi.image = img
                    }
                    m.addItem(mi)
                case let .submenu(title, sub):
                    let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    mi.submenu = build(sub)
                    m.addItem(mi)
                }
            }
            return m
        }
    }
}

struct DevicePopup: View {
    let title: String, symbol: String
    let highlighted: Bool
    let help: String
    var width: CGFloat = Col.device
    var dimmed = false
    let items: () -> [PopupItem]

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: T.small, weight: .medium))
                .foregroundStyle(highlighted ? Palette.accent : Color.secondary)
                .frame(width: 16)
            Text(title)
                .font(.system(size: T.small))
                .foregroundStyle(Color.primary.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: T.micro, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(width: width, height: Col.ctlH)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.controlFill))
        .overlay {
            NativeMenuTrigger(help: help, items: items)
        }
        .opacity(dimmed ? 0.55 : 1)
    }
}

/// FX column chevron. Active effects tint the chevron with the accent (tooltip lists them); `enabled: false` keeps a
/// faint, inert chevron so the FX column edge stays continuous on rows without effects.
struct FXChevronButton: View {
    let open: Bool
    let active: Bool
    let help: String
    var enabled = true
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right")
                .font(.system(size: T.small, weight: .semibold))
                .foregroundStyle(!enabled ? Color.secondary.opacity(0.45)
                                 : active && !open ? Palette.accent
                                 : open || hover ? Color.primary : Color.secondary)
                .rotationEffect(.degrees(open ? 90 : 0))
                .frame(width: Col.fx, height: Col.ctlH)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hover && enabled ? Palette.controlHover : .clear))
                .frame(height: Col.hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hover = $0 }
        .help(help)
    }
}

struct CompactSwitch: View {
    let on: Bool
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule()
                    .fill(on ? Palette.accentFill : Palette.track)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                    .padding(1.5)
            }
            .frame(width: 28, height: 16)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
