import Foundation

/// Summary statistics computed directly from a recording's stored samples.
///
/// * `mean` is the plain **arithmetic** mean of the dB readings. Because dB is logarithmic this is
///   NOT an energy average and is not the same as Leq.
/// * `leq` is the energy-based equivalent continuous level of the samples:
///   `10 * log10( (1/N) * sum( 10^(L_i / 10) ) )`.
///   Assumptions: each stored reading is treated as equally representative of the time between
///   readings (equal weights), so it is a sampled estimate of Leq, not an integral over the full
///   audio signal. It inherits the meter's weighting (dBA/dBC) and FAST/SLOW time weighting.
public struct RecordingStatistics: Equatable {
    public let count: Int
    public let mean: Double?
    public let median: Double?
    public let maximum: Double?
    public let minimum: Double?
    public let leq: Double?
    public let duration: TimeInterval

    public init(samples: [Sample], duration: TimeInterval) {
        self.duration = duration
        count = samples.count
        guard !samples.isEmpty else {
            mean = nil; median = nil; maximum = nil; minimum = nil; leq = nil
            return
        }
        let tenths = samples.map { $0.tenths }.sorted()
        let n = tenths.count

        // Integer sums keep the mean exact to the meter's resolution before the final divide.
        mean = Double(tenths.reduce(0, +)) / Double(n) / 10.0
        median = n % 2 == 1
            ? Double(tenths[n / 2]) / 10.0
            : Double(tenths[n / 2 - 1] + tenths[n / 2]) / 20.0
        minimum = Double(tenths[0]) / 10.0
        maximum = Double(tenths[n - 1]) / 10.0

        let energy = tenths.reduce(0.0) { $0 + pow(10.0, Double($1) / 100.0) }   // 10^(L/10), L = tenths/10
        leq = 10.0 * log10(energy / Double(n))
    }
}

public enum Formatting {
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}
