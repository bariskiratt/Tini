import AppKit
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor
enum Updates {
    #if canImport(Sparkle)
    private static let controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    static func validateConfiguration() throws {
        try controller.updater.start()
    }
    #endif

    static func start() {
        #if canImport(Sparkle)
        controller.startUpdater()
        #endif
    }

    static func menu() -> PopupItem {
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
        var items: [PopupItem] = []
        #if canImport(Sparkle)
        let updater = controller.updater
        items += [
            .item(title:L("Güncellemeleri denetle…"), symbol:"arrow.clockwise", disabled:!updater.canCheckForUpdates) {
                controller.checkForUpdates(nil)
            },
            .item(title:L("Otomatik denetle"),checked:updater.automaticallyChecksForUpdates) {
                if updater.automaticallyChecksForUpdates { updater.automaticallyDownloadsUpdates = false }
                updater.automaticallyChecksForUpdates.toggle()
            },
            .item(title:L("Otomatik indir ve kur"),checked:updater.automaticallyDownloadsUpdates,
                  disabled:!updater.automaticallyChecksForUpdates || !updater.allowsAutomaticUpdates) {
                updater.automaticallyDownloadsUpdates.toggle()
            },
            .divider
        ]
        #endif
        items.append(.item(title:L("Sürüm notları"),symbol:"arrow.up.right") {
            NSWorkspace.shared.open(URL(string:"https://github.com/bariskiratt/Tini/releases")!)
        })
        return .submenu(title:"Tını " + version,items:items)
    }
}
