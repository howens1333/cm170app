#if os(macOS)
import AppKit
import UniformTypeIdentifiers
import CM170Core

/// Loads recordings and their statistics straight from the database, and exports CSV.
final class HistoryModel: ObservableObject {
    struct Detail {
        let recording: Recording
        let samples: [Sample]
        let stats: RecordingStatistics
    }

    @Published private(set) var recordings: [Recording] = []
    @Published private(set) var detail: Detail?
    @Published private(set) var errorMessage: String?
    @Published var selection: UUID? {
        didSet { if selection != oldValue { loadDetail() } }
    }

    private let store: RecordingStore?

    init(store: RecordingStore?) { self.store = store }

    func reload() {
        guard let store = store else { return }
        do {
            recordings = try store.recordings()
            errorMessage = nil
            if selection == nil || !recordings.contains(where: { $0.id == selection }) {
                selection = (recordings.first(where: { !$0.isActive }) ?? recordings.first)?.id
            }
            loadDetail()
        } catch {
            errorMessage = "Could not read recordings: \(error.localizedDescription)"
        }
    }

    private func loadDetail() {
        guard let store = store, let id = selection,
              let recording = recordings.first(where: { $0.id == id }) else { detail = nil; return }
        do {
            let samples = try store.samples(for: id)
            // Statistics are computed here from the stored rows, never from cached or separate values.
            detail = Detail(recording: recording, samples: samples,
                            stats: RecordingStatistics(samples: samples, duration: recording.duration()))
        } catch {
            errorMessage = "Could not read measurements: \(error.localizedDescription)"
        }
    }

    func export(_ recording: Recording) {
        guard let store = store else { return }
        let samples: [Sample]
        do { samples = try store.samples(for: recording.id) }
        catch { NSAlert(error: error).runModal(); return }

        let zone = Calendar.autoupdatingCurrent.timeZone
        let csv = CSVExport.csv(recording: recording, samples: samples, timeZone: zone)

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = CSVExport.suggestedFileName(for: recording, timeZone: zone)
        panel.canCreateDirectories = true
        panel.title = "Export Recording"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try csv.write(to: url, atomically: true, encoding: .utf8) }
            catch { NSAlert(error: error).runModal() }
        }
    }
}
#endif
