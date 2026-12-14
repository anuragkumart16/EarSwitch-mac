// EarSwitch - the main window (SwiftUI).

import SwiftUI

struct MainView: View {
    @ObservedObject var model: AppModel

    private var linkColor: Color {
        if !model.bluetoothOn { return .red }
        if model.phoneLinked { return .green }
        return model.pairedName == nil ? .gray : .orange
    }

    private var linkText: String {
        if !model.bluetoothOn { return "Bluetooth is off" }
        guard let name = model.pairedName else { return "No phone paired" }
        return model.phoneLinked ? "\(name) linked" : "Looking for \(name)…"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                audioCard
                phoneCard
                earphonesCard
                settingsCard
            }
            .padding(20)
        }
        .frame(width: 460)
        .frame(minHeight: 560)
    }

    // MARK: sections

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("EarSwitch").font(.title2.bold())
                HStack(spacing: 6) {
                    Circle().fill(linkColor).frame(width: 8, height: 8)
                    Text(linkText).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private var audioCard: some View {
        Card(title: "Audio") {
            Text(model.status)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                model.take()
            } label: {
                Text(model.busy ? "Switching…" : "Take audio here")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.busy || !model.devices.contains { $0.shared })
            if !model.devices.contains(where: { $0.shared }) {
                Text("Tick your shared earphones below first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var phoneCard: some View {
        Card(title: "Phone") {
            if let code = model.pairingCode {
                Text("On your Android phone, open EarSwitch, tap “Pair with Mac” and type:")
                    .font(.callout)
                Text("\(String(code.prefix(3))) \(String(code.suffix(3)))")
                    .font(.system(size: 44, weight: .semibold, design: .monospaced))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                if !model.pairingNote.isEmpty {
                    note
                } else {
                    Text("Keep the phone near this Mac. The code works for 2 minutes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Cancel") { model.cancelPairing() }
            } else if let name = model.pairedName {
                HStack {
                    Image(systemName: "iphone.gen2")
                    Text(name).font(.body.weight(.medium))
                    Spacer()
                    Text(model.phoneLinked ? "Linked" : "Not in range")
                        .font(.caption)
                        .foregroundColor(model.phoneLinked ? Color.green : Color.secondary)
                }
                if !model.pairingNote.isEmpty { note }
                HStack {
                    Button("Pair a different phone…") { model.startPairing() }
                    Button("Forget phone", role: .destructive) { model.forgetPhone() }
                }
            } else {
                Text("Pair your Android phone once. Install EarSwitch on the phone first.")
                    .font(.callout)
                if !model.pairingNote.isEmpty { note }
                Button("Pair a phone…") { model.startPairing() }
                    .disabled(!model.bluetoothOn)
            }
        }
    }

    private var note: some View {
        Text(model.pairingNote)
            .font(.callout)
            .foregroundColor(model.pairingNoteIsError ? Color.red : Color.green)
    }

    private var earphonesCard: some View {
        Card(title: "Shared earphones") {
            Text("Tick the earphones that should move between this Mac and your phone. Tick the same ones on the phone.")
                .font(.caption).foregroundStyle(.secondary)
            if model.devices.isEmpty {
                Text("No Bluetooth audio devices are paired with this Mac. Pair your earphones in System Settings › Bluetooth.")
                    .font(.callout)
            }
            ForEach(model.devices) { d in
                Toggle(isOn: Binding(get: { d.shared }, set: { _ in model.toggleShared(d.id) })) {
                    HStack {
                        Text(d.name)
                        if d.connected {
                            Text("connected")
                                .font(.caption)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(Color.green.opacity(0.18)))
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private var settingsCard: some View {
        Card(title: "Settings") {
            Toggle("Open EarSwitch at login", isOn: Binding(get: { model.openAtLogin }, set: { _ in model.toggleLogin() }))
                .toggleStyle(.checkbox)
            Text("EarSwitch keeps running in the menu bar when you close this window.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Activity log", isExpanded: $model.showLog) {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(model.logLines.enumerated()), id: \.offset) { i, line in
                                Text(line).font(.system(size: 10.5, design: .monospaced))
                                    .textSelection(.enabled)
                                    .id(i)
                            }
                        }
                    }
                    .frame(height: 180)
                    .onAppear { proxy.scrollTo(model.logLines.count - 1, anchor: .bottom) }
                    .onChange(of: model.logLines.count) { n in proxy.scrollTo(n - 1, anchor: .bottom) }
                }
                Button("Open log file") { model.showLogFile() }
            }
        }
    }
}

/// A rounded section with a small title.
struct Card<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }
}
