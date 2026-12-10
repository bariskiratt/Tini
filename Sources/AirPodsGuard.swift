import Foundation
import IOBluetooth

/// Stops Apple's automatic AirPods switching in one direction.
/// - phone: every AirPods connection to this Mac is closed right away, so they stay on the iPhone.
/// - mac:   when AirPods drop off this Mac (e.g. the iPhone grabbed them), Tını reconnects them.
///          It gives up after a few tries, so putting them in the case doesn't loop forever.
final class AirPodsGuard: NSObject {
    enum Mode: String { case off, phone, mac }

    static let shared = AirPodsGuard()
    var onEvent: ((String) -> Void)?
    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNotes: [String: IOBluetoothUserNotification] = [:]   // by address

    var mode: Mode = .off {
        didSet {
            guard mode != oldValue else { return }
            connectNote?.unregister(); connectNote = nil
            disconnectNotes.values.forEach { $0.unregister() }; disconnectNotes = [:]
            guard mode != .off else { return }
            // Fires for new connections (and, on registration, for ones already up).
            connectNote = IOBluetoothDevice.register(forConnectNotifications: self,
                                                     selector: #selector(connected(_:device:)))
            for case let d as IOBluetoothDevice in IOBluetoothDevice.pairedDevices() ?? []
            where Self.isAirPods(d) && d.isConnected() { watchDisconnect(d) }
        }
    }

    private static func isAirPods(_ d: IOBluetoothDevice) -> Bool {
        (d.name ?? "").localizedCaseInsensitiveContains("AirPods")
    }

    @objc private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard Self.isAirPods(device) else { return }
        switch mode {
        case .off: return
        case .mac: watchDisconnect(device)
        case .phone:
            // Short delay: closing during the handshake is sometimes ignored.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, self.mode == .phone, device.isConnected() else { return }
                device.closeConnection()
                self.onEvent?(Lf("%@ Mac'e bağlanmadı, telefonda kaldı", device.name ?? "AirPods"))
            }
        }
    }

    private func watchDisconnect(_ d: IOBluetoothDevice) {
        guard let addr = d.addressString, disconnectNotes[addr] == nil else { return }
        disconnectNotes[addr] = d.register(forDisconnectNotification: self,
                                           selector: #selector(disconnected(_:device:)))
    }

    @objc private func disconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        note.unregister()
        if let addr = device.addressString { disconnectNotes[addr] = nil }
        guard mode == .mac, Self.isAirPods(device) else { return }
        reconnect(device, attempt: 1)
    }

    /// Tries at 1, 3 and 6 s; stops once connected or after the last try (e.g. AirPods in the case).
    /// Uses the async openConnection so the menu bar UI never blocks on Bluetooth.
    private var attempts: [String: Int] = [:]
    private let delays: [Double] = [1, 2, 3]

    private func reconnect(_ d: IOBluetoothDevice, attempt: Int) {
        guard let addr = d.addressString, attempt <= delays.count else { return }
        attempts[addr] = attempt
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt - 1]) { [weak self] in
            guard let self, self.mode == .mac else { return }
            if d.isConnected() { self.connectionComplete(d, status: kIOReturnSuccess); return }
            if d.openConnection(self) != kIOReturnSuccess { self.reconnect(d, attempt: attempt + 1) }
        }
    }

    @objc func connectionComplete(_ device: IOBluetoothDevice, status: IOReturn) {
        guard let addr = device.addressString, let attempt = attempts[addr] else { return }
        if status == kIOReturnSuccess {
            attempts[addr] = nil
            watchDisconnect(device)
            onEvent?(Lf("%@ Mac'e geri alındı", device.name ?? "AirPods"))
        } else {
            reconnect(device, attempt: attempt + 1)
        }
    }
}
