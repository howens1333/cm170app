#if os(macOS)
import SwiftUI
import CM170Core

struct HistoryView: View {
    @ObservedObject var model: MeterModel
    @ObservedObject var history: HistoryModel

    var body: some View {
        NavigationSplitView {
            List(history.recordings, selection: $history.selection) { recording in
                RecordingRow(recording: recording)
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 360)
            .overlay {
                if history.recordings.isEmpty {
                    Text("No recordings yet").foregroundStyle(.secondary)
                }
            }
            .safeAreaInset(edge: .bottom) { SettingsPanel(model: model) }
        } detail: {
            RecordingDetail(history: history)
        }
        .frame(minWidth: 760, minHeight: 480)
        // Refresh when a session starts/finishes (and the live count while one is running).
        .onChange(of: model.recording?.active?.id) { _ in history.reload() }
        .onChange(of: model.recording?.sampleCount) { _ in history.reload() }
    }
}

private struct RecordingRow: View {
    let recording: Recording

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(recording.start.formatted(date: .abbreviated, time: .shortened))
                .font(.body)
            HStack(spacing: 6) {
                KindBadge(kind: recording.kind)
                if recording.isActive {
                    Label("Recording", systemImage: "record.circle.fill")
                        .font(.caption).foregroundStyle(.red)
                } else {
                    Text(Formatting.duration(recording.duration()))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .tag(recording.id)
    }
}

private struct KindBadge: View {
    let kind: RecordingKind
    var body: some View {
        Text(kind.displayName)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background((kind == .scheduled ? Color.blue : Color.gray).opacity(0.18))
            .foregroundStyle(kind == .scheduled ? Color.blue : Color.secondary)
            .clipShape(Capsule())
    }
}

private struct RecordingDetail: View {
    @ObservedObject var history: HistoryModel

    var body: some View {
        if let d = history.detail {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header(d)
                    statistics(d)
                    Text("""
                        Mean is the plain arithmetic average of the dB readings. dB is logarithmic, so it is not an \
                        energy average. Leq is the energy-based average, 10·log10 of the mean of 10^(L/10), treating \
                        each stored reading as equally representative. It carries the meter's weighting (dBA/dBC) and FAST/SLOW setting.
                        """)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        history.export(d.recording)
                    } label: {
                        Label("Export CSV…", systemImage: "square.and.arrow.up")
                    }
                    .controlSize(.large)

                    if let error = history.errorMessage {
                        Text(error).foregroundStyle(.orange)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text(history.recordings.isEmpty ? "Recordings will appear here." : "Select a recording")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ d: HistoryModel.Detail) -> some View {
        let r = d.recording
        return VStack(alignment: .leading, spacing: 6) {
            Text(r.start.formatted(date: .complete, time: .omitted)).font(.title2.bold())
            HStack(spacing: 8) {
                KindBadge(kind: r.kind)
                if r.isActive {
                    Label("In progress", systemImage: "record.circle.fill").foregroundStyle(.red)
                } else if let end = r.end {
                    Text("\(r.start.formatted(date: .omitted, time: .standard)) to \(end.formatted(date: .omitted, time: .standard))")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
        }
    }

    private func statistics(_ d: HistoryModel.Detail) -> some View {
        let s = d.stats
        func db(_ v: Double?, _ digits: Int = 1) -> String { v.map { String(format: "%.\(digits)f dB", $0) } ?? "–" }
        return Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 9) {
            row("Duration", Formatting.duration(s.duration))
            row("Measurements", String(s.count))
            Divider()
            row("Mean (arithmetic)", db(s.mean, 2))
            row("Median", db(s.median))
            row("Highest", db(s.maximum))
            row("Lowest", db(s.minimum))
            row("Leq (energy average)", db(s.leq, 2))
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.body.monospacedDigit())
        }
    }
}

/// Schedule and login settings, kept in the History window so the popover stays small.
private struct SettingsPanel: View {
    @ObservedObject var model: MeterModel
    @State private var opensAtLogin = LoginItem.isEnabled
    @State private var loginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Toggle(isOn: Binding(get: { model.recording?.schedule.enabled ?? true },
                                 set: { model.engine?.setScheduleEnabled($0) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Scheduled recording")
                    Text((model.recording?.schedule ?? .sundayMorning).summary)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(model.engine == nil)

            if let next = model.recording?.nextScheduledStart {
                Text("Next: \(next.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: setLogin))
            if let loginError = loginError {
                Text(loginError).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func setLogin(_ on: Bool) {
        do { try LoginItem.setEnabled(on); loginError = nil }
        catch { loginError = "Couldn't change login item: \(error.localizedDescription)" }
        opensAtLogin = LoginItem.isEnabled
    }
}
#endif
