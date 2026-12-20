#if os(macOS)
import SwiftUI
import AppKit
import CM170Server

struct SettingsView: View {
    @ObservedObject var model: MeterModel
    @State private var portText = ""
    @State private var portError: String?
    @State private var copied: String?

    private var status: LocalServerStatus { model.serverStatus }

    var body: some View {
        Form {
            Section("Local Server") {
                Toggle("Enable local server", isOn: Binding(get: { model.serverConfig.enabled },
                                                            set: { model.setServerEnabled($0) }))

                LabeledContent("Status") { statusView }

                LabeledContent("Port") {
                    HStack {
                        TextField("Port", text: $portText)
                            .frame(width: 80)
                            .multilineTextAlignment(.trailing)
                            .onSubmit(applyPort)
                        Button("Apply", action: applyPort)
                            .disabled(portText == String(model.serverConfig.port))
                    }
                }
                if let portError = portError {
                    Text(portError).font(.caption).foregroundStyle(.orange)
                }

                if let display = status.displayURL, let api = status.apiURL {
                    urlRow("Display URL", display)
                    urlRow("API endpoint", api)
                }

                Toggle("Allow other devices on my network", isOn: Binding(get: { model.serverConfig.allowNetwork },
                                                                         set: { model.setServerAllowsNetwork($0) }))
                Text(model.serverConfig.allowNetwork
                     ? "Anyone on your network can read the live level. Needed only if a stage display runs on another device (for example the ProPresenter Stage app on an iPad)."
                     : "Only this Mac can reach the server.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(status.networkDisplayURLs, id: \.self) { urlRow("Network display URL", $0) }
            }

            Section("ProPresenter") {
                Text("""
                    In the Stage Layout editor, add a shape and set its fill to Web Page, then paste the Display URL. \
                    Resize it however you like; the number scales to fit. Only the Stage Layout is touched: \
                    nothing is sent to audience slides.
                    """)
                    .font(.callout)
                Text("Optional: add ?bg=transparent, ?color=ffcc00 or ?label=0 to the end of the URL.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 540)
        .onAppear { portText = String(model.serverConfig.port) }
        .onChange(of: model.serverConfig.port) { portText = String($0) }
    }

    @ViewBuilder
    private var statusView: some View {
        switch status.state {
        case .running:
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text("Running on port \(String(status.port ?? 0))")
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let n = model.server.connectedDisplays
                    Text(n == 0 ? "No displays connected" : "\(n) display\(n == 1 ? "" : "s") connected")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        case .disabled:
            HStack(spacing: 5) {
                Circle().fill(Color.gray).frame(width: 7, height: 7)
                Text("Off")
            }
        case .failed(let message):
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 5) {
                    Circle().fill(Color.orange).frame(width: 7, height: 7)
                    Text("Not running")
                }
                Text(message).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.trailing)
                Button("Try Again") { model.restartServer() }
            }
        }
    }

    private func urlRow(_ title: String, _ url: String) -> some View {
        LabeledContent(title) {
            HStack {
                Text(url)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle)
                Button(copied == url ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url, forType: .string)
                    copied = url
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if copied == url { copied = nil } }
                }
            }
        }
    }

    private func applyPort() {
        let text = portText.trimmingCharacters(in: .whitespaces)
        guard let port = UInt16(text), port >= 1024 else {
            portError = "Enter a port number from 1024 to 65535."
            return
        }
        portError = nil
        model.setServerPort(port)
    }
}
#endif
