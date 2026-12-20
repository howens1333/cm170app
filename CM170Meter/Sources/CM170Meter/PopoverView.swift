#if os(macOS)
import SwiftUI
import AppKit
import CM170Core

struct PopoverView: View {
    static let size = CGSize(width: 280, height: 360)

    @ObservedObject var model: MeterModel
    let openHistory: () -> Void
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text("Galaxy Audio CM170")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)
            content
            Spacer(minLength: 0)

            Divider()
            recordingSection
            Divider()

            HStack {
                statusLabel
                Spacer()
                Button("History…") { openHistory() }
                Button(action: openSettings) { Image(systemName: "gearshape") }
                    .help("Settings")
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .font(.caption)
        }
        .padding(16)
        .frame(width: Self.size.width, height: Self.size.height)
    }

    // MARK: Live reading (unchanged behaviour)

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

    // MARK: Recording

    @ViewBuilder
    private var recordingSection: some View {
        VStack(spacing: 8) {
            if let status = model.recording, let active = status.active {
                HStack(spacing: 6) {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
                    Text("Recording").font(.caption.weight(.semibold))
                    Text("· \(active.kind.displayName)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(Formatting.duration(context.date.timeIntervalSince(active.start)))
                            .font(.caption.monospacedDigit())
                    }
                }
                Text(status.meterLive
                     ? "\(status.sampleCount) measurements saved"
                     : "Waiting for the meter… (no data is invented)")
                    .font(.caption)
                    .foregroundStyle(status.meterLive ? Color.secondary : Color.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(idleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if model.engine != nil {
                if model.recording?.active != nil {
                    Button(action: { model.toggleRecording() }) {
                        Label("Stop Recording", systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                } else {
                    Button(action: { model.toggleRecording() }) {
                        Label("Start Recording", systemImage: "record.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if let error = model.recording?.errorMessage ?? model.storageError {
                Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var idleText: String {
        guard let status = model.recording else { return "Not recording" }
        if let next = status.nextScheduledStart {
            return "Not recording · next scheduled \(next.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))"
        }
        return "Not recording · schedule is off"
    }

    // MARK: Connection status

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
