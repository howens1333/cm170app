import Foundation

/// Builds the CSV for one recording. Layout (one sheet, opens in Excel, Numbers and Google Sheets):
///
///     A: Timestamp      B: dB Reading      C: (blank)      D: Summary      E: Value
///
/// Columns A-B hold every stored sample with its real timestamp (a clean, contiguous table you can
/// chart or sort). Columns D-E hold the summary beside it.
/// Timestamps are local time as `yyyy-MM-dd HH:mm:ss`, which spreadsheets parse as date-times in any locale.
public enum CSVExport {
    public static func csv(recording: Recording, samples: [Sample], timeZone: TimeZone,
                           now: Date = Date()) -> String {
        let stats = RecordingStatistics(samples: samples, duration: recording.duration(at: now))

        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = timeZone
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = timeZone
        day.dateFormat = "yyyy-MM-dd"

        func num(_ v: Double?, _ digits: Int) -> String { v.map { String(format: "%.\(digits)f", $0) } ?? "" }

        let weightings = Set(samples.map { $0.weighting.rawValue })
        let weightingText: String
        switch weightings.count {
        case 0: weightingText = ""
        case 1: weightingText = "dB" + weightings.first!
        default: weightingText = "Mixed"
        }

        let summary: [(String, String)] = [
            ("Recording date", day.string(from: recording.start)),
            ("Recording type", recording.kind.displayName),
            ("Start", stamp.string(from: recording.start)),
            ("End", recording.end.map { stamp.string(from: $0) } ?? "In progress"),
            ("Duration (h:mm:ss)", Formatting.duration(stats.duration)),
            ("Sample count", String(stats.count)),
            ("Mean dB (arithmetic)", num(stats.mean, 2)),
            ("Median dB", num(stats.median, 1)),
            ("Maximum dB", num(stats.maximum, 1)),
            ("Minimum dB", num(stats.minimum, 1)),
            ("Leq dB (energy average of samples)", num(stats.leq, 2)),
            ("Frequency weighting", weightingText),
            ("Time zone", timeZone.identifier),
        ]

        var lines = ["Timestamp,dB Reading,,Summary,Value"]
        for i in 0..<max(samples.count, summary.count) {
            var f = ["", "", "", "", ""]
            if i < samples.count {
                f[0] = stamp.string(from: samples[i].timestamp)
                f[1] = String(format: "%.1f", samples[i].decibels)
            }
            if i < summary.count { f[3] = summary[i].0; f[4] = summary[i].1 }
            lines.append(f.map(escape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    static func escape(_ field: String) -> String {
        guard field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    public static func suggestedFileName(for r: Recording, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return "CM170 \(f.string(from: r.start)) \(r.kind.displayName).csv"
    }
}
