#if os(macOS)
import SwiftUI
import AppKit
import CM170Core

struct PopoverView: View {
    static let size = CGSize(width: 260, height: 210)

    @ObservedObject var model: MeterModel

    var body: some View {
        VStack(spacing: 10) {
            Text("Galaxy Audio CM170")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)
            content
            Spacer(minLength: 0)

            Divider()
            HStack {
                statusLabel
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .font(.caption)
        }
        .padding(16)
        .frame(width: Self.size.width, height: Self.size.height)
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .live(let reading):
            VStack(spacing: 2) {
                Text(String(format: "%.1f", reading.decibels))
                    .font(.system(size: 58, weight: .semibold, design: .rounded).monospacedDigit())
                Text(reading.unit)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text(detail(for: reading))
                    .font(.caption)
                    .foregroundStyle(reading.isOverRange || reading.isUnderRange ? Color.orange : Color.secondary)
            }
        case .connecting:
            message(symbol: "cable.connector", title: "Connecting…", detail: nil)
        case .disconnected:
            message(symbol: "cable.connector", title: "Meter not connected",
                    detail: "Connect the CM170 with a USB cable.")
        case .notResponding:
            message(symbol: "exclamationmark.triangle", title: "Meter not responding",
                    detail: "Make sure the CM170 is switched on.")
        case .accessDenied:
            message(symbol: "lock", title: "Access denied",
                    detail: "Allow CM170Meter under System Settings › Privacy & Security › Input Monitoring, then re-plug the meter.")
        case .failed(let reason):
            message(symbol: "exclamationmark.triangle", title: "Can't open the meter", detail: reason)
        }
    }

    private func message(symbol: String, title: String, detail: String?) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            if let detail = detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func detail(for r: MeterReading) -> String {
        if r.isOverRange { return "OVER RANGE" }
        if r.isUnderRange { return "UNDER RANGE" }
        return r.timeWeighting.rawValue
    }

    private var statusLabel: some View {
        HStack(spacing: 5) {
            Circle().fill(statusColor).frame(width: 7, height: 7)
            Text(statusText).foregroundStyle(.secondary)
        }
    }

    private var statusColor: Color {
        switch model.state {
        case .live: return .green
        case .connecting: return .yellow
        case .disconnected: return .gray
        default: return .orange
        }
    }

    private var statusText: String {
        switch model.state {
        case .live: return "Live"
        case .connecting: return "Connecting"
        case .disconnected: return "Disconnected"
        case .notResponding: return "No response"
        case .accessDenied: return "Access denied"
        case .failed: return "Error"
        }
    }
}
#endif
