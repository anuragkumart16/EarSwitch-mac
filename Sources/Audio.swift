// EarSwitch - connect and release Bluetooth earphones on the Mac (IOBluetooth).

import Foundation
import IOBluetooth

enum Audio {
    static func norm(_ address: String?) -> String {
        (address ?? "").replacingOccurrences(of: "-", with: ":").uppercased()
    }

    static func paired() -> [IOBluetoothDevice] {
        (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
    }

    /// Paired audio devices (headphones, earbuds, speakers). Falls back to all paired devices.
    static func audioDevices() -> [IOBluetoothDevice] {
        let all = paired()
        let audio = all.filter { Int($0.deviceClassMajor) == 0x04 }   // Major class: Audio/Video
        return (audio.isEmpty ? all : audio).sorted { ($0.name ?? "") < ($1.name ?? "") }
    }

    static func device(_ address: String) -> IOBluetoothDevice? {
        paired().first { norm($0.addressString) == address }
    }

    static func name(_ address: String) -> String {
        device(address)?.name ?? address
    }

    static func isConnected(_ address: String) -> Bool {
        device(address)?.isConnected() ?? false
    }

    /// Shared devices currently connected to this Mac.
    static func held(_ shared: [String]) -> [String] {
        shared.filter { isConnected($0) }
    }

    /// Polls every 0.1 s on the main queue until `test` is true or `timeout` passes.
    static func waitUntil(_ timeout: TimeInterval, _ test: @escaping () -> Bool, done: @escaping (Bool) -> Void) {
        let start = Date()
        func check() {
            if test() { done(true); return }
            if Date().timeIntervalSince(start) > timeout { done(false); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { check() }
        }
        check()
    }

    /// Disconnects the given devices; calls back with the ones that were released.
    static func release(_ addresses: [String], done: @escaping ([String]) -> Void) {
        let devices = addresses.compactMap { device($0) }.filter { $0.isConnected() }
        if devices.isEmpty { done([]); return }
        devices.forEach { $0.closeConnection() }
        waitUntil(6, { devices.allSatisfy { !$0.isConnected() } }) { _ in
            done(devices.map { norm($0.addressString) })
        }
    }

    /// Releases synchronously (used just before the Mac sleeps).
    static func releaseNow(_ addresses: [String]) {
        addresses.compactMap { device($0) }.filter { $0.isConnected() }.forEach { $0.closeConnection() }
    }

    private static var ops = Set<ConnectOp>()

    /// Connects one device. A device that is off or busy times out after `timeout` seconds.
    static func connect(_ address: String, timeout: TimeInterval = 5, done: @escaping (Bool) -> Void) {
        guard let d = device(address) else { done(false); return }
        if d.isConnected() { done(true); return }
        let op = ConnectOp()
        ops.insert(op)
        // Page timeout is in 0.625 ms slots.
        let slots = BluetoothHCIPageTimeout(min(65000, timeout * 1600))
        let r = d.openConnection(op, withPageTimeout: slots, authenticationRequired: false)
        if r != kIOReturnSuccess {
            // Fall back to the blocking call on a background queue.
            DispatchQueue.global().async { _ = d.openConnection() }
        }
        waitUntil(timeout + 1, { d.isConnected() }) { ok in
            ops.remove(op)
            if !ok { d.closeConnection() }   // cancel the pending attempt
            done(ok)
        }
    }
}

/// Target for IOBluetooth's asynchronous openConnection.
final class ConnectOp: NSObject {
    @objc func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {}
}
