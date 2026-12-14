// EarSwitch - app controller: main window, menu bar menu, and handoff logic.

import AppKit
import SwiftUI
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, LinkDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var link: Link!
    let model = AppModel()

    private var window: NSWindow?
    private var refreshTimer: Timer?

    private var busy = false { didSet { model.busy = busy } }
    private var pendingTake = false
    private var takeStart = Date()
    private var takeTimeout: DispatchWorkItem?

    private var logHandle: FileHandle?
    private let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
    private let shortTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    // MARK: lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        openLog()
        log("EarSwitch \(AppDelegate.version) started")

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let image = NSImage(systemSymbolName: "earbuds", accessibilityDescription: "EarSwitch")
            ?? NSImage(systemSymbolName: "headphones", accessibilityDescription: "EarSwitch")
        image?.isTemplate = true
        statusItem.button?.image = image
        menu.delegate = self
        statusItem.menu = menu

        buildMainMenu()
        wireModel()
        link = Link()
        link.delegate = self

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)

        if !Store.shared.firstRunDone {
            Store.shared.firstRunDone = true
            if #available(macOS 13.0, *) { try? SMAppService.mainApp.register() }
        }
        syncModel()

        // Open the window when there's setup left to do; otherwise stay quietly in the menu bar.
        if Store.shared.pairing == nil || Store.shared.sharedDevices.isEmpty {
            showWindow()
        }
    }

    /// Opening the app again from Applications, Spotlight or the Dock shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc private func willSleep() {
        // Leave the earphones free for the phone while the Mac sleeps.
        let held = Audio.held(Store.shared.sharedDevices)
        if !held.isEmpty {
            log("Mac going to sleep - releasing \(held.map(Audio.name).joined(separator: ", "))")
            Audio.releaseNow(held)
        }
    }

    // MARK: window

    /// The app menu shown while the window is open (Quit, Close, Copy…).
    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About EarSwitch", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide EarSwitch", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit EarSwitch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        let winItem = NSMenuItem()
        main.addItem(winItem)
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winItem.submenu = winMenu
        NSApp.mainMenu = main
    }

    private func wireModel() {
        model.take = { [weak self] in self?.take() }
        model.toggleShared = { [weak self] addr in self?.toggleShared(addr) }
        model.startPairing = { [weak self] in self?.startPairing() }
        model.cancelPairing = { [weak self] in self?.cancelPairing() }
        model.forgetPhone = { [weak self] in self?.forgetPhone() }
        model.toggleLogin = { [weak self] in self?.toggleLogin() }
        model.showLogFile = { [weak self] in self?.showLog() }
    }

    @objc func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 680),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "EarSwitch"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: MainView(model: model))
            w.setContentSize(NSSize(width: 460, height: 680))
            w.minSize = NSSize(width: 460, height: 420)
            w.delegate = self
            w.center()
            window = w
        }
        // Show a Dock icon while the window is open.
        NSApp.setActivationPolicy(.regular)
        syncModel()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.syncModel() }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
        // Back to menu-bar only.
        NSApp.setActivationPolicy(.accessory)
    }

    /// Copies the current state into the window's model.
    private func syncModel() {
        model.bluetoothOn = link?.bluetoothOn ?? false
        model.phoneLinked = link?.phoneLinked ?? false
        model.pairedName = Store.shared.pairing?.phoneName
        model.pairingCode = link?.pairingCode
        if #available(macOS 13.0, *) { model.openAtLogin = SMAppService.mainApp.status == .enabled }
        let shared = Store.shared.sharedDevices
        let rows = Audio.audioDevices().map { d -> DeviceRow in
            let addr = Audio.norm(d.addressString)
            return DeviceRow(id: addr, name: d.name ?? addr, connected: d.isConnected(), shared: shared.contains(addr))
        }
        if rows != model.devices { model.devices = rows }
        statusItem?.button?.appearsDisabled = !(link?.phoneLinked ?? false)
    }

    // MARK: menu bar menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let phoneLine: String
        if !link.bluetoothOn { phoneLine = "Bluetooth is off" }
        else if let p = Store.shared.pairing { phoneLine = link.phoneLinked ? "\(p.phoneName): linked" : "\(p.phoneName): not in range" }
        else { phoneLine = "No phone paired yet" }
        menu.addItem(disabled(phoneLine))
        menu.addItem(disabled(model.status, small: true))
        menu.addItem(.separator())

        let take = NSMenuItem(title: busy ? "Switching…" : "Take audio here",
                              action: busy ? nil : #selector(takeClicked), keyEquivalent: "t")
        take.target = self
        menu.addItem(take)
        menu.addItem(.separator())

        let open = NSMenuItem(title: "Open EarSwitch…", action: #selector(showWindow), keyEquivalent: ",")
        open.target = self
        menu.addItem(open)
        if Store.shared.pairing == nil {
            let pair = NSMenuItem(title: "Pair a phone…", action: #selector(pairFromMenu), keyEquivalent: "")
            pair.target = self
            menu.addItem(pair)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit EarSwitch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func disabled(_ title: String, small: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if small {
            item.attributedTitle = NSAttributedString(string: title, attributes: [
                .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
        }
        return item
    }

    @objc private func takeClicked() { take() }
    @objc private func pairFromMenu() { startPairing() }

    // MARK: actions

    private func toggleShared(_ addr: String) {
        var shared = Store.shared.sharedDevices
        if let i = shared.firstIndex(of: addr) { shared.remove(at: i) } else { shared.append(addr) }
        Store.shared.sharedDevices = shared
        log("Shared earphones: \(shared.map(Audio.name).joined(separator: ", "))")
        syncModel()
    }

    private func toggleLogin() {
        guard #available(macOS 13.0, *) else { return }
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            log("Open at login: \(error.localizedDescription)")
        }
        syncModel()
    }

    private func forgetPhone() {
        let a = NSAlert()
        a.messageText = "Forget \(Store.shared.pairing?.phoneName ?? "this phone")?"
        a.informativeText = "The phone won't be able to switch your earphones until you pair it again."
        a.addButton(withTitle: "Forget")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            Store.shared.pairing = nil
            link.dropAuthed()
            model.pairingNote = ""
            setStatus("Phone forgotten")
            syncModel()
        }
    }

    private func startPairing() {
        showWindow()
        guard link.bluetoothOn else {
            model.pairingNote = "Turn Bluetooth on, and allow EarSwitch in System Settings › Privacy & Security › Bluetooth."
            model.pairingNoteIsError = true
            return
        }
        model.pairingNote = ""
        model.pairingNoteIsError = false
        model.pairingCode = link.startPairing()
    }

    private func cancelPairing() {
        if link.pairingCode != nil {
            link.stopPairing()
            log("Pairing cancelled")
        }
        model.pairingCode = nil
        model.pairingNote = ""
    }

    // MARK: handoff

    private func take() {
        guard !busy else { log("Already switching - ignored"); return }
        let shared = Store.shared.sharedDevices
        guard !shared.isEmpty else {
            setStatus("Choose your shared earphones first")
            showWindow()
            return
        }
        busy = true
        takeStart = Date()
        log("=== Take audio here ===")
        if link.phoneLinked {
            pendingTake = true
            setStatus("Asking the phone to let go…")
            link.send("RELEASE")
            let timeout = DispatchWorkItem { [weak self] in
                guard let self = self, self.pendingTake else { return }
                self.pendingTake = false
                self.setStatus("Phone didn't answer - trying earphones directly")
                self.connectSequence(Store.shared.sharedDevices, stopAtFirst: true)
            }
            takeTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: timeout)
        } else {
            setStatus("Phone not linked - trying earphones directly")
            connectSequence(shared, stopAtFirst: true)
        }
    }

    /// Connects devices one by one. stopAtFirst stops at the first one that answers.
    private func connectSequence(_ addresses: [String], stopAtFirst: Bool, index: Int = 0, got: [String] = []) {
        let candidates = addresses.filter { Audio.device($0) != nil }
        if index >= candidates.count || (stopAtFirst && !got.isEmpty) {
            let secs = String(format: "%.1f", Date().timeIntervalSince(takeStart))
            setStatus(got.isEmpty ? "No shared earphones are on"
                                  : "Audio on Mac: \(got.map(Audio.name).joined(separator: ", ")) (\(secs) s)")
            busy = false
            syncModel()
            return
        }
        let addr = candidates[index]
        log("Connecting \(Audio.name(addr))…")
        Audio.connect(addr) { [weak self] ok in
            if !ok { self?.log("\(Audio.name(addr)): not reachable") }
            self?.connectSequence(candidates, stopAtFirst: stopAtFirst, index: index + 1, got: ok ? got + [addr] : got)
        }
    }

    // MARK: LinkDelegate

    func received(_ command: String) {
        if command == "RELEASE" {
            let held = Audio.held(Store.shared.sharedDevices)
            if !held.isEmpty { log("Releasing \(held.map(Audio.name).joined(separator: ", "))") }
            Audio.release(held) { [weak self] released in
                self?.link.send("RELEASED " + (released.isEmpty ? "-" : released.joined(separator: ",")))
                if !released.isEmpty {
                    self?.setStatus("Handed \(released.map(Audio.name).joined(separator: ", ")) to the phone")
                }
                self?.syncModel()
            }
        } else if command.hasPrefix("RELEASED") {
            guard pendingTake else { return }
            pendingTake = false
            takeTimeout?.cancel()
            let list = command.dropFirst("RELEASED".count).trimmingCharacters(in: .whitespaces)
            let addrs: [String] = (list == "-" || list.isEmpty) ? [] : list.split(separator: ",").map { Audio.norm(String($0)) }
            let shared = Store.shared.sharedDevices
            let mine = addrs.filter { shared.contains($0) }
            if mine.isEmpty {
                log("Phone had nothing to release - trying shared earphones")
                connectSequence(shared, stopAtFirst: true)
            } else {
                setStatus("Connecting…")
                connectSequence(mine, stopAtFirst: false)
            }
        } else if command == "PING" {
            link.send("PONG")
        }
    }

    func linkChanged() {
        if !link.phoneLinked && pendingTake {
            pendingTake = false
            takeTimeout?.cancel()
            connectSequence(Store.shared.sharedDevices, stopAtFirst: true)
        }
        syncModel()
    }

    func pairingStep(_ text: String) {
        model.pairingNote = text
        model.pairingNoteIsError = text.lowercased().contains("wrong")
    }

    func pairingEnded(success: Bool, message: String) {
        model.pairingCode = nil
        model.pairingNote = success
            ? "✓ " + message + " Now tick the same shared earphones on both devices."
            : message
        model.pairingNoteIsError = !success
        setStatus(success ? message : "Pairing failed")
        syncModel()
        if window?.isVisible != true { showWindow() }
    }

    // MARK: status and log

    private func setStatus(_ text: String) {
        model.status = text
        log(text)
    }

    private var logURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/EarSwitch.log")
    }

    private func openLog() {
        let url = logURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 2_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        logHandle = try? FileHandle(forWritingTo: url)
        logHandle?.seekToEndOfFile()
    }

    func log(_ text: String) {
        let now = Date()
        logHandle?.write(Data("\(timeFmt.string(from: now))  \(text)\n".utf8))
        model.appendLog("\(shortTime.string(from: now))  \(text)")
    }

    private func showLog() {
        NSWorkspace.shared.open(logURL)
    }
}
