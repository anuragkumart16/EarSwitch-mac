// EarSwitch - the Bluetooth LE link to the phone, with pairing and signed messages.
// The Mac is the BLE peripheral; the phone is the central. See PROTOCOL.md.

import Foundation
import CoreBluetooth
import CryptoKit

protocol LinkDelegate: AnyObject {
    func linkChanged()
    func received(_ command: String)
    func pairingEnded(success: Bool, message: String)
    func pairingStep(_ text: String)
    func log(_ text: String)
}

final class Link: NSObject, CBPeripheralManagerDelegate {
    static let serviceUUID = CBUUID(string: "8E3A1F00-5B2C-4D7A-9E61-2F4C0A7B1C01")
    static let msgUUID = CBUUID(string: "8E3A1F01-5B2C-4D7A-9E61-2F4C0A7B1C01")

    weak var delegate: LinkDelegate?

    private var pm: CBPeripheralManager!
    private var characteristic: CBMutableCharacteristic?
    private(set) var bluetoothOn = false

    /// One per connected phone (normally just one).
    private final class Session {
        let central: CBCentral
        let macNonce = Crypto.randomHex(16)
        var authed = false
        var key: Data?          // session key
        var seqIn = 0
        var seqOut = 0
        // pairing in progress
        var pendingKey: Data?
        var pendingPhoneId = ""
        var pendingPhoneName = ""
        init(_ c: CBCentral) { central = c }
    }

    private var sessions: [UUID: Session] = [:]
    private var outbox: [(Data, CBCentral)] = []

    private(set) var pairingCode: String?
    private var pairingTimer: Timer?
    private var pairingFailures = 0

    var phoneLinked: Bool { sessions.values.contains { $0.authed } }

    override init() {
        super.init()
        pm = CBPeripheralManager(delegate: self, queue: nil)
    }

    // MARK: pairing mode

    /// Opens a 2-minute pairing window and returns the 6-digit code to show.
    func startPairing() -> String {
        let code = String(format: "%06d", Int.random(in: 0...999_999))
        pairingCode = code
        pairingFailures = 0
        pairingTimer?.invalidate()
        pairingTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: false) { [weak self] _ in
            self?.stopPairing()
            self?.delegate?.pairingEnded(success: false, message: "The code expired. Try again.")
        }
        delegate?.log("Pairing window open")
        return code
    }

    func stopPairing() {
        pairingCode = nil
        pairingTimer?.invalidate()
        pairingTimer = nil
    }

    /// Drops the current phone link (after "Forget phone").
    func dropAuthed() {
        for s in sessions.values where s.authed {
            s.authed = false
            s.key = nil
        }
        delegate?.linkChanged()
    }

    // MARK: sending

    /// Sends a signed command to the linked phone. Returns false if no phone is linked.
    @discardableResult
    func send(_ command: String) -> Bool {
        guard let s = sessions.values.first(where: { $0.authed }), let key = s.key else { return false }
        s.seqOut += 1
        let tag = Crypto.tag(key, "m2p|\(s.seqOut)|\(command)")
        sendRaw("M \(s.seqOut) \(command) \(tag)", to: s)
        delegate?.log("Mac → Phone: \(command)")
        return true
    }

    private func sendRaw(_ text: String, to s: Session) {
        let data = Data(text.utf8)
        if data.count > s.central.maximumUpdateValueLength {
            delegate?.log("Message too long for this link (\(data.count) > \(s.central.maximumUpdateValueLength))")
        }
        outbox.append((data, s.central))
        pump()
    }

    private func pump() {
        guard let c = characteristic else { outbox.removeAll(); return }
        while let item = outbox.first {
            if pm.updateValue(item.0, for: c, onSubscribedCentrals: [item.1]) {
                outbox.removeFirst()
            } else {
                return   // queue full; peripheralManagerIsReady will call pump() again
            }
        }
    }

    // MARK: CBPeripheralManagerDelegate

    func peripheralManagerDidUpdateState(_ p: CBPeripheralManager) {
        if p.state == .poweredOn {
            bluetoothOn = true
            let c = CBMutableCharacteristic(
                type: Link.msgUUID, properties: [.write, .notify], value: nil, permissions: [.writeable])
            let service = CBMutableService(type: Link.serviceUUID, primary: true)
            service.characteristics = [c]
            characteristic = c
            p.removeAllServices()
            p.add(service)
        } else {
            bluetoothOn = false
            sessions.removeAll()
            outbox.removeAll()
            characteristic = nil
            delegate?.log(p.state == .unauthorized ? "Bluetooth permission denied" : "Bluetooth is off")
        }
        delegate?.linkChanged()
    }

    func peripheralManager(_ p: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error = error { delegate?.log("Couldn't add BLE service: \(error.localizedDescription)"); return }
        p.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Link.serviceUUID],
            CBAdvertisementDataLocalNameKey: "EarSwitch",
        ])
    }

    func peripheralManagerDidStartAdvertising(_ p: CBPeripheralManager, error: Error?) {
        if let error = error { delegate?.log("Advertising failed: \(error.localizedDescription)") }
        else { delegate?.log("Waiting for the phone") }
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didSubscribeTo c: CBCharacteristic) {
        // The phone says HELLO after subscribing and we answer with CHAL. (Several
        // apps on one phone share one link, so a subscribe alone isn't reliable.)
        if sessions[central.identifier] == nil { sessions[central.identifier] = Session(central) }
        delegate?.log("Phone connected")
    }

    func peripheralManager(_ p: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom c: CBCharacteristic) {
        let wasAuthed = sessions[central.identifier]?.authed ?? false
        sessions[central.identifier] = nil
        outbox.removeAll { $0.1.identifier == central.identifier }
        if wasAuthed { delegate?.log("Phone link lost") }
        delegate?.linkChanged()
    }

    func peripheralManagerIsReady(toUpdateSubscribers p: CBPeripheralManager) {
        pump()
    }

    func peripheralManager(_ p: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        var buffers: [UUID: Data] = [:]
        var centrals: [UUID: CBCentral] = [:]
        for r in requests where r.characteristic.uuid == Link.msgUUID {
            let id = r.central.identifier
            var b = buffers[id] ?? Data()
            if let v = r.value { b.append(v) }
            buffers[id] = b
            centrals[id] = r.central
        }
        if let first = requests.first { p.respond(to: first, withResult: .success) }
        for (id, data) in buffers {
            let s: Session
            if let existing = sessions[id] { s = existing } else {
                s = Session(centrals[id]!)
                sessions[id] = s
            }
            handle(String(decoding: data, as: UTF8.self), from: s)
        }
    }

    // MARK: protocol

    private func handle(_ text: String, from s: Session) {
        let parts = text.split(separator: " ").map(String.init)
        guard let verb = parts.first else { return }
        switch verb {
        case "HELLO": handleHello(s)
        case "PAIR": handlePair(parts, s)
        case "PAIRCONFIRM": handlePairConfirm(parts, s)
        case "AUTH": handleAuth(parts, s)
        case "M": handleSigned(parts, s)
        default:
            delegate?.log("Ignored unsigned message: \(verb)")
            sendRaw("ERR auth-required", to: s)
        }
    }

    private func handleHello(_ s: Session) {
        var session = s
        if s.authed {
            // The phone app restarted its link: start a fresh session.
            session = Session(s.central)
            sessions[s.central.identifier] = session
            delegate?.linkChanged()
        }
        // Otherwise repeat the same challenge, so a repeated HELLO doesn't break a pairing in progress.
        delegate?.log("Phone said hello")
        sendRaw("CHAL \(session.macNonce)", to: session)
    }

    private func handlePair(_ parts: [String], _ s: Session) {
        delegate?.log("Pairing request from \(parts.count > 3 ? parts[3] : "a phone")")
        guard let code = pairingCode else {
            delegate?.log("Not in pairing mode - refused")
            sendRaw("PAIRFAIL not-pairing", to: s)
            return
        }
        guard parts.count >= 3, let phonePub = Data(base64Encoded: parts[1]) else {
            sendRaw("PAIRFAIL bad-request", to: s)
            return
        }
        do {
            let (priv, macPub) = Crypto.newKeyPair()
            let z = try Crypto.ecdh(priv, phonePub)
            s.pendingKey = Crypto.pairKey(code: code, shared: z, phonePub: phonePub, macPub: macPub)
            s.pendingPhoneId = parts[2]
            s.pendingPhoneName = parts.count > 3 ? parts[3].replacingOccurrences(of: "_", with: " ") : "Android phone"
            let macName = String((Host.current().localizedName ?? "Mac")
                .replacingOccurrences(of: " ", with: "_").prefix(24))
            sendRaw("PAIRKEY \(macPub.base64EncodedString()) \(Store.shared.macId) \(macName)", to: s)
            delegate?.pairingStep("Phone found - checking the code…")
        } catch {
            sendRaw("PAIRFAIL bad-key", to: s)
        }
    }

    private func handlePairConfirm(_ parts: [String], _ s: Session) {
        guard let k = s.pendingKey, parts.count == 2 else {
            sendRaw("PAIRFAIL bad-request", to: s)
            return
        }
        s.pendingKey = nil
        let expected = Crypto.hmac(k, "phone-confirm").base64EncodedString()
        if Crypto.same(expected, parts[1]) {
            Store.shared.pairing = Pairing(phoneId: s.pendingPhoneId, phoneName: s.pendingPhoneName,
                                           key: k.base64EncodedString())
            stopPairing()
            // Any other phone that was linked is no longer paired.
            for other in sessions.values where other !== s { other.authed = false; other.key = nil }
            sendRaw("PAIROK \(Crypto.hmac(k, "mac-confirm").base64EncodedString())", to: s)
            delegate?.log("Paired with \(s.pendingPhoneName)")
            delegate?.pairingEnded(success: true, message: "Paired with \(s.pendingPhoneName).")
        } else {
            pairingFailures += 1
            sendRaw("PAIRFAIL wrong-code", to: s)
            delegate?.log("Wrong pairing code (\(pairingFailures))")
            delegate?.pairingStep("Wrong code typed on the phone (\(pairingFailures) of 3). Try again.")
            if pairingFailures >= 3 {
                stopPairing()
                delegate?.pairingEnded(success: false, message: "Too many wrong codes. Try again.")
            }
        }
    }

    private func handleAuth(_ parts: [String], _ s: Session) {
        guard let p = Store.shared.pairing, parts.count == 4, parts[1] == p.phoneId,
              let k = Data(base64Encoded: p.key) else {
            sendRaw("AUTHFAIL", to: s)
            delegate?.log("A phone that isn't paired tried to link")
            return
        }
        let phoneNonce = parts[2]
        guard phoneNonce.count >= 16,
              Crypto.same(Crypto.tag(k, "auth|\(s.macNonce)|\(phoneNonce)"), parts[3]) else {
            sendRaw("AUTHFAIL", to: s)
            delegate?.log("Phone failed the pairing check")
            return
        }
        s.key = Crypto.hmac(k, "session|\(s.macNonce)|\(phoneNonce)")
        s.seqIn = 0
        s.seqOut = 0
        s.authed = true
        sendRaw("AUTHOK \(Crypto.tag(k, "authok|\(s.macNonce)|\(phoneNonce)"))", to: s)
        delegate?.log("Phone linked ✓")
        delegate?.linkChanged()
    }

    private func handleSigned(_ parts: [String], _ s: Session) {
        guard s.authed, let key = s.key, parts.count >= 4, let seq = Int(parts[1]) else {
            delegate?.log("Dropped message from an unlinked phone")
            return
        }
        guard seq > s.seqIn else { delegate?.log("Dropped replayed message"); return }
        let command = parts[2..<(parts.count - 1)].joined(separator: " ")
        guard Crypto.same(Crypto.tag(key, "p2m|\(seq)|\(command)"), parts[parts.count - 1]) else {
            delegate?.log("Dropped message with a bad signature")
            return
        }
        s.seqIn = seq
        delegate?.log("Phone → Mac: \(command)")
        delegate?.received(command)
    }
}
