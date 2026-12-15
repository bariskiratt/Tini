import SwiftUI

enum SettingsSection: String, CaseIterable {
    case audio, devices, appearance, general

    var name: String {
        switch self {
        case .audio: return Loc.shared.lang == .tr ? "Ses" : "Sound"
        case .devices: return L("Cihazlar")
        case .appearance: return L("Görünüm")
        case .general: return L("Genel")
        }
    }

    var icon: String {
        switch self {
        case .audio: return "waveform"
        case .devices: return "headphones"
        case .appearance: return "rectangle.3.group"
        case .general: return "gearshape"
        }
    }
}

/// One level of navigation inside the existing menu bar window.
struct SettingsPane: View {
    @EnvironmentObject private var mixer: Mixer
    let selected: SettingsSection
    let navigate: (SettingsSection?) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover: SettingsSection?
    @AppStorage(NotchPlayer.defaultsKey) private var notch = true
    @AppStorage("tini.downloadArtwork") private var artwork = false

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                HStack {
                    Button { navigate(nil) } label: {
                        Label(L("Miksere dön"), systemImage: "chevron.left")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.accentText)
                            .padding(.horizontal, 5)
                            .frame(height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    Spacer()
                    LangSwitch()
                }
                Text(L("Ayarlar")).font(.system(size: 14, weight: .semibold))
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 4) {
                    ForEach(SettingsSection.allCases, id: \.self) { tab in
                        let active = tab == selected
                        Button { navigate(tab) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: tab.icon)
                                    .frame(width: 18)
                                    .foregroundStyle(active ? Color.white : Palette.accentText)
                                Text(tab.name).fontWeight(active ? .semibold : .regular)
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 13))
                            .foregroundStyle(active ? Color.white : Color.primary)
                            .padding(.horizontal, 10)
                            .frame(height: 33)
                            .background(active ? Palette.accentFill : hover == tab ? Palette.controlHover : .clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .onHover { hover = $0 ? tab : nil }
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 6) {
                        Logo().scaleEffect(0.82)
                        Text("Tını " + Updates.version)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.leading, 6)
                    .padding(.bottom, 4)
                }
                .frame(width: 134, height: 228)
                VStack(spacing: 0) {
                    switch selected {
                    case .audio: audio
                    case .devices: devices
                    case .appearance: appearance
                    case .general: general
                    }
                }
                .padding(.horizontal, 15)
                .background(Palette.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Palette.cardStroke, lineWidth: 0.75))
            }
        }
        .padding(.horizontal, 5)
        .padding(.bottom, 5)
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
    }

    @ViewBuilder private var audio: some View {
        option("Temiz ses", "Bas ve tizleri artırdığında bozulmayı azaltır.", mixer.cleanAudio, mixer.setCleanAudio)
        option("Sesleri dengele", "Yüksek sesli uygulamaları yavaşça kısar.", mixer.leveling, mixer.setLeveling)
        option("Görüşmede sesi kıs", mixer.memory.onCall == nil
               ? "Diğer uygulamaların sesini dörtte bire indirir."
               : "Görüşme profili seçiliyken devre dışı.",
               mixer.duckingEnabled && mixer.memory.onCall == nil, mixer.setDucking)
            .disabled(mixer.memory.onCall != nil)
        profile(calls: true)
    }

    @ViewBuilder private var devices: some View {
        row(L("AirPods"), L("Hangi cihazda kalsın?")) {
            Picker(L("AirPods"), selection: Binding(get: { mixer.airPodsMode }, set: mixer.setAirPodsMode)) {
                Text(L("Otomatik")).tag(AirPodsGuard.Mode.off)
                Text("Mac").tag(AirPodsGuard.Mode.mac)
                Text("iPhone").tag(AirPodsGuard.Mode.phone)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 206)
        }
        option("Bağlantı kopunca sustur", "Seçtiğin çıkış geri gelene kadar uygulamayı susturur.",
               mixer.waitForDevice, mixer.setWaitForDevice)
        option("Cihaz ayarlarını hatırla", "Ses ve efektleri her çıkış için ayrı saklar.",
               mixer.memory.enabled, mixer.rememberDevices)
        profile(calls: false)
    }

    @ViewBuilder private var appearance: some View {
        option("Kompakt görünüm", "Sistem kontrollerini tek satıra toplar.", mixer.compactMode, mixer.setCompact)
        option("Frekans spektrumu", "Bas ve tizleri hareketli çubuklarla gösterir.", mixer.spectrumEnabled, mixer.setSpectrum)
        option("Çentikte Spotify", "Şarkıyı ve oynatma düğmelerini gösterir.", mixer.isPreview || notch) {
            NotchPlayer.shared.enabled = $0
        }
        option("Albüm kapakları", "Kapakları Spotify üzerinden indirir.", !mixer.isPreview && artwork, last: true) {
            NotchPlayer.shared.np.allowArtwork = $0
        }
    }

    @ViewBuilder private var general: some View {
        option("Açılışta başlat", "Mac’te oturum açtığında Tını’yı çalıştırır.", mixer.launchAtLogin, mixer.setLaunchAtLogin)
        option("Klavye kısayolları", "⌃⌥T panel   ·   ⌃⌥M sessiz   ·   ⌃⌥↑↓ ses", mixer.hotkeysEnabled, mixer.setHotkeysEnabled)
        row(L("Favoriler"), L("Seçtiğin uygulama listede üstte kalır.")) {
            menuButton(L("Favori ekle"), icon: "star", items: favoriteItems)
        }
        row(L("Güncellemeler"), L("Otomatik indirme ve sürüm notları."), last: true) {
            menuButton(L("Seçenekler"), icon: "arrow.triangle.2.circlepath", items: Updates.menuItems)
        }
    }

    private func profile(calls: Bool) -> some View {
        let uid = mixer.currentOutputUID
        let choice = calls ? mixer.memory.onCall : uid.flatMap { mixer.memory.bindings[$0] }
        let device = mixer.device(uid)?.name ?? L("Çıkış yok")
        let detail = calls ? L("Görüşme bitince önceki ayarlara döner.") : device
        return row(L(calls ? "Görüşme profili" : "Çıkış profili"),
                   mixer.profiles.isEmpty ? L("Önce bir profil kaydet.") : detail, last: true) {
            Picker(L(calls ? "Görüşme profili" : "Çıkış profili"),
                   selection: Binding<String?>(get: { choice }, set: { mixer.bindProfile($0, calls: calls) })) {
                Text(L("Yok")).tag(String?.none)
                ForEach(mixer.profiles) { profile in
                    Text(profile.name).tag(Optional(profile.name))
                }
            }
            .labelsHidden().frame(width: 134)
            .disabled((!calls && uid == nil) || (mixer.profiles.isEmpty && choice == nil))
            .help(detail)
        }
    }

    private func option(_ title: String, _ detail: String, _ value: Bool, last: Bool = false,
                        _ change: @escaping (Bool) -> Void) -> some View {
        Button { change(!value) } label: {
            row(L(title), L(detail), last: last) {
                Capsule()
                    .fill(value ? Palette.accentFill : Palette.track)
                    .frame(width: 36, height: 21)
                    .overlay(alignment: value ? .trailing : .leading) {
                        Circle().fill(.white)
                            .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                            .frame(width: 17, height: 17)
                            .padding(2)
                    }
                    .animation(.easeOut(duration: 0.13), value: value)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(L(title), isOn: Binding(get: { value }, set: change))
                .accessibilityHint(L(detail))
        }
    }

    private func row<Control: View>(_ title: String, _ detail: String, last: Bool = false,
                                    @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).help(detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .frame(height: 57)
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(Palette.separator).frame(height: 1) }
        }
    }

    private func menuButton(_ title: String, icon: String, items: @escaping () -> [PopupItem]) -> some View {
        DevicePopup(title: title, symbol: icon, highlighted: false, help: title, width: 134, items: items)
    }

    private func favoriteItems() -> [PopupItem] {
        let candidates = mixer.apps.filter { !mixer.favorites.contains($0.id) }
        if candidates.isEmpty { return [.item(title: L("Eklenebilecek uygulama yok"), disabled: true) {}] }
        return candidates.map { app in .item(title: app.name, symbol: "star") { mixer.toggleFavorite(app.id) } }
    }
}
