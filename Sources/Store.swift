// EarSwitch - settings and the pairing record.

import Foundation

struct Pairing: Codable {
    var phoneId: String
    var phoneName: String
    var key: String      // base64 pairing key K
}

final class Store {
    static let shared = Store()

    private let defaults = UserDefaults.standard
    private let dir: URL
    let macId: String

    private init() {
        if let id = defaults.string(forKey: "macId") {
            macId = id
        } else {
            macId = Crypto.randomHex(8)
            defaults.set(macId, forKey: "macId")
        }
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EarSwitch", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// Shared earphone addresses (AA:BB:CC:DD:EE:FF), in the order they are tried.
    var sharedDevices: [String] {
        get { defaults.stringArray(forKey: "shared") ?? [] }
        set { defaults.set(newValue, forKey: "shared") }
    }

    var firstRunDone: Bool {
        get { defaults.bool(forKey: "firstRunDone") }
        set { defaults.set(newValue, forKey: "firstRunDone") }
    }

    private var pairingFile: URL { dir.appendingPathComponent("pairing.json") }

    /// Stored in a file only this user can read (0600).
    var pairing: Pairing? {
        get {
            guard let d = try? Data(contentsOf: pairingFile) else { return nil }
            return try? JSONDecoder().decode(Pairing.self, from: d)
        }
        set {
            if let p = newValue, let d = try? JSONEncoder().encode(p) {
                try? d.write(to: pairingFile, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pairingFile.path)
            } else {
                try? FileManager.default.removeItem(at: pairingFile)
            }
        }
    }
}
