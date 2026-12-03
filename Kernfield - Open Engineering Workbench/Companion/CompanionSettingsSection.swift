//
//  CompanionSettingsSection.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

struct CompanionSettingsSection: View {
    @Bindable var controller: CompanionController
    @Bindable var settings: CompanionSettings
    @State private var showsToken = false
    @State private var portText = ""

    @MainActor
    init(controller: CompanionController? = nil) {
        let controller = controller ?? .shared
        self.controller = controller
        self.settings = controller.settings
    }

    var body: some View {
        Section("Home Hub") {
            Toggle("Über Home Hub verbinden", isOn: Binding(
                get: { settings.homeHubEnabled },
                set: { settings.homeHubEnabled = $0; HomeHubAdapter.shared.apply(companion: controller) }
            ))
            Text("Optionaler, nur lesender Zugang zu Projektstatus, Ergebnissen, Journal und aktueller Ansicht. Der Adapter lauscht ausschließlich auf 127.0.0.1:8892. Die bisherige Telefonverbindung bleibt separat.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Adapter") {
                if let error = HomeHubAdapter.shared.error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(HomeHubAdapter.shared.isListening ? "Bereit" : "Aus")
                }
            }
            Button("Home-Hub-Manifest exportieren…", systemImage: "square.and.arrow.up") {
                exportHomeHubManifest()
            }
            .disabled(!settings.homeHubEnabled)
            Text("Das exportierte Manifest enthält den geheimen Connector-Schlüssel. In Home Hub unter Dienste importieren und den Dienst anschließend freigeben. Für die App-Oberfläche wird Home Hub mit app-ui-Erweiterung benötigt.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Phone companion") {
            Toggle("Serve the companion page in my tailnet", isOn: Binding(
                get: { settings.isEnabled },
                set: { settings.isEnabled = $0; controller.apply() }
            ))
            Text("Follow runs, start the next step, view results and create a report from your phone over Tailscale. Off by default; the page is only bound to the Mac's Tailscale address (and localhost) and needs the access token.")
                .font(.caption).foregroundStyle(.secondary)

            LabeledContent("Status") {
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(statusText).multilineTextAlignment(.trailing)
                }
            }
            if settings.isEnabled {
                if let url = controller.pageURL {
                    phoneAddressBlock(url)
                }
                if !controller.binding.hasTailscale {
                    Text("No Tailscale address found. Start Tailscale on this Mac; until then the page is only reachable on this Mac (localhost).")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let client = controller.lastClient, let date = controller.lastRequestAt {
                    LabeledContent("Last access", value: "\(client) · \(date.formatted(date: .omitted, time: .standard))")
                }
                if let pairing = controller.pairingURL ?? (controller.status == .running ? controller.localPairingURL : nil) {
                    HStack(alignment: .top, spacing: 16) {
                        if let image = Self.qrImage(pairing) {
                            Image(nsImage: image)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 168, height: 168)
                                .accessibilityLabel(Text("QR code with the companion address and access token"))
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Scan with the phone camera (Tailscale must be connected on the phone). The page stores the token as a cookie; add it to the home screen for quick access.")
                                .font(.caption).foregroundStyle(.secondary)
                            HStack {
                                Button("Copy link", systemImage: "doc.on.doc") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(pairing, forType: .string)
                                }
                                Button("Open on this Mac", systemImage: "desktopcomputer") {
                                    if let url = URL(string: controller.localPairingURL) { NSWorkspace.shared.open(url) }
                                }
                            }
                            Button("Regenerate token…", systemImage: "key") { showsToken = true }
                                .help("Revokes access for every phone that opened the page.")
                        }
                    }
                }
            }
            LabeledContent("Port") {
                TextField("Port", text: $portText)
                    .labelsHidden()
                    .frame(width: 80)
                    .onSubmit(applyPort)
            }
            .onAppear { portText = String(settings.port) }

            LabeledContent {
                TextField("https://ntfy.sh/your-random-topic", text: $settings.ntfyTopicURL)
                    .labelsHidden()
            } label: {
                FieldInfoLabel(
                    title: L("ntfy topic URL"),
                    info: L("Optional push notifications via ntfy (ntfy.sh or self-hosted). Install the ntfy app on the phone and subscribe to the same topic. Anyone who knows a public topic name can read it, so use a long random name; messages contain project name, status and Cd/Cl.")
                )
            }
            Toggle("Notify when a run finishes", isOn: $settings.notifyOnFinished)
            Toggle("Notify when a run fails or diverges", isOn: $settings.notifyOnFailure)
            Toggle("Attach a preview image of the current view", isOn: $settings.attachPreviewImage)
            Text("Pushes also cover reached convergence (CFD residuals, rocket jet) and finished queue jobs; a tap opens the matching tab of the companion page. The preview image is uploaded to the ntfy server.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Send test notification", systemImage: "bell.badge") { controller.sendTestNotification() }
                    .disabled(settings.ntfyURL == nil)
                if !controller.notificationStatus.isEmpty {
                    Text(controller.notificationStatus).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .confirmationDialog("Regenerate the access token?", isPresented: $showsToken) {
            Button("Regenerate", role: .destructive) { controller.regenerateToken() }
        } message: {
            Text("Phones that opened the page lose access and must scan the new QR code.")
        }
    }

    private func exportHomeHubManifest() {
        guard let data = HomeHubAdapter.shared.manifestData(token: settings.homeHubToken) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "kernfield-homehub.manifest.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    /// The address the phone must use, large and copyable, plus the live check.
    @ViewBuilder
    private func phoneAddressBlock(_ url: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(controller.isListeningOnTailscale ? L("Address for the phone (Tailscale)") : L("Address (this Mac only)"))
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(url)
                    .font(.title3.monospaced().weight(.semibold))
                    .textSelection(.enabled)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url, forType: .string)
                } label: { Image(systemName: "doc.on.doc").accessibilityLabel(L("Copy address")) }
                .buttonStyle(.borderless)
                .help(L("Copy address"))
            }
            if let magic = controller.magicDNSURL {
                HStack(spacing: 6) {
                    Text(L("Also: \(magic)"))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(magic, forType: .string)
                    } label: { Image(systemName: "doc.on.doc").accessibilityLabel(L("Copy address")) }
                    .buttonStyle(.borderless)
                    .help(L("Copy address"))
                }
                Text("The MagicDNS name only resolves while the phone uses Tailscale DNS (Tailscale app → Use Tailscale DNS).")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if controller.isListeningOnTailscale {
                HStack(spacing: 6) {
                    Image(systemName: tailnetCheckSymbol.name).foregroundStyle(tailnetCheckSymbol.color)
                    Text(tailnetCheckText).font(.caption)
                    Button("Check again", systemImage: "arrow.clockwise") { controller.checkTailnetReachability() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            Text("Use this address, not the Mac's home network address (192.168.…): on the road the phone reaches the Mac only through Tailscale.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var tailnetCheckSymbol: (name: String, color: Color) {
        switch controller.tailnetCheck {
        case .notChecked, .checking: return ("clock", .secondary)
        case .reachable: return ("checkmark.circle.fill", .green)
        case .unreachable: return ("exclamationmark.triangle.fill", .red)
        }
    }

    private var tailnetCheckText: String {
        switch controller.tailnetCheck {
        case .notChecked: return L("Tailscale address not checked yet.")
        case .checking: return L("Checking the Tailscale address…")
        case .reachable(let date):
            return L("Tailscale address answers (checked \(date.formatted(date: .omitted, time: .shortened))).")
        case .unreachable(let reason):
            return L("Tailscale address does not answer: \(reason)")
        }
    }

    private func applyPort() {
        guard let value = UInt16(portText.trimmingCharacters(in: .whitespaces)), value >= 1024 else {
            portText = String(settings.port)
            return
        }
        guard value != settings.port else { return }
        settings.port = value
        if settings.isEnabled { controller.restart() }
    }

    private var statusColor: Color {
        switch controller.status {
        case .off: return .secondary
        case .starting: return .yellow
        case .running: return controller.isListeningOnTailscale ? .green : .orange
        case .failed: return .red
        }
    }

    private var statusText: String {
        switch controller.status {
        case .off: return L("Off")
        case .starting: return L("Starting…")
        case .running:
            return controller.isListeningOnTailscale
                ? L("Listening on Tailscale and localhost")
                : L("Listening on localhost only")
        case .failed(let message): return L("Failed: \(message)")
        }
    }

    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let context = CIContext()
        guard let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width / 2, height: output.extent.height / 2))
    }
}
