// EarSwitch - state shown in the main window. Updated by AppDelegate.

import Foundation
import Combine

struct DeviceRow: Identifiable, Equatable {
    let id: String          // address
    let name: String
    let connected: Bool
    let shared: Bool
}

final class AppModel: ObservableObject {
    @Published var status = "Starting…"
    @Published var bluetoothOn = false
    @Published var phoneLinked = false
    @Published var pairedName: String?
    @Published var pairingCode: String?
    @Published var pairingNote = ""
    @Published var pairingNoteIsError = false
    @Published var busy = false
    @Published var devices: [DeviceRow] = []
    @Published var logLines: [String] = []
    @Published var openAtLogin = false
    @Published var showLog = false

    // Actions, wired up by AppDelegate.
    var take: () -> Void = {}
    var toggleShared: (String) -> Void = { _ in }
    var startPairing: () -> Void = {}
    var cancelPairing: () -> Void = {}
    var forgetPhone: () -> Void = {}
    var toggleLogin: () -> Void = {}
    var showLogFile: () -> Void = {}

    func appendLog(_ line: String) {
        logLines.append(line)
        if logLines.count > 300 { logLines.removeFirst(logLines.count - 300) }
    }
}
