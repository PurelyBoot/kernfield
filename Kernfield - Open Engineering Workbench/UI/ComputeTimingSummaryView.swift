import SwiftUI

struct ComputeTimingSummaryView: View {
    let casePath: String

    var body: some View {
        let entries = ComputeTimingStore.load(casePath: casePath)
        GroupBox("Compute statistics") {
            VStack(alignment: .leading, spacing: 8) {
                if entries.isEmpty {
                    Text("No timing data for this case yet. Durations are recorded by new mesh and solver runs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    let total = entries.reduce(0) { $0 + $1.durationSeconds }
                    ForEach(entries) { entry in
                        HStack(spacing: 10) {
                            Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(entry.succeeded ? .green : .red)
                            Text(LocalizedStringKey(entry.stage))
                            Spacer()
                            Text(Self.duration(entry.durationSeconds))
                                .monospacedDigit()
                        }
                        .font(.caption)
                        if total > 0 {
                            ProgressView(value: entry.durationSeconds / total)
                                .tint(entry.succeeded ? .accentColor : .red)
                        }
                    }
                    Divider()
                    HStack {
                        Text("Recorded total").fontWeight(.semibold)
                        Spacer()
                        Text(Self.duration(total)).monospacedDigit().fontWeight(.semibold)
                    }
                    .font(.caption)
                    Text("Sum of recorded wall-clock stages. Toolchain checks, idle time and older runs without timing data are not inferred.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private static func duration(_ seconds: Double) -> String {
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        if seconds < 3_600 { return String(format: "%d min %.0f s", Int(seconds / 60), seconds.truncatingRemainder(dividingBy: 60)) }
        return String(format: "%d h %d min", Int(seconds / 3_600), Int(seconds.truncatingRemainder(dividingBy: 3_600) / 60))
    }
}

/// Warning above results that a later fix changes.
struct OutdatedResultNotes: View {
    var notes: [String]

    var body: some View {
        ForEach(notes, id: \.self) { note in
            Label(note, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
