import Charts
import SwiftUI
import SharedModels

struct DictationStatsView: View {
    @State private var stats = DictationStats.compute([])

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                    tile("Words dictated", stats.totalWords.formatted())
                    tile("Words this week", stats.wordsThisWeek.formatted())
                    tile("Dictations", stats.dictations.formatted())
                    tile("Speaking pace", stats.wordsPerMinute.map { "\(Int($0.rounded())) wpm" } ?? "–")
                    tile("Time saved", Self.duration(minutes: stats.minutesSaved),
                         note: "vs typing at \(Int(DictationStats.typingWordsPerMinute)) wpm")
                    tile("Streak", stats.streakDays == 1 ? "1 day" : "\(stats.streakDays) days")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Last 14 days").font(.headline)
                    Chart(stats.daily, id: \.date) { day in
                        BarMark(x: .value("Day", day.date, unit: .day), y: .value("Words", day.words))
                            .foregroundStyle(Color.accentColor)
                    }
                    .chartXAxis { AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                        AxisGridLine(); AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                    } }
                    .frame(height: 180)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Top apps").font(.headline)
                    if stats.topApps.isEmpty {
                        Text("Apps appear here for dictations made from now on.")
                            .foregroundColor(.secondary)
                    }
                    ForEach(stats.topApps, id: \.name) { app in
                        HStack {
                            Text(app.name)
                            Spacer()
                            Text("\(app.words.formatted()) words").foregroundColor(.secondary).monospacedDigit()
                        }
                    }
                }

                Text("Counts every transcript in History. Speaking pace and time saved only use dictations recorded with this version, because older entries have no duration. Everything stays on this Mac.")
                    .font(.caption).foregroundColor(.secondary)
            }
            .padding(20)
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        let samples = TranscriptionHistory.shared.getEntries()
            .filter { $0.kind == .transcript }
            .map { DictationSample(date: $0.timestamp, text: $0.text, durationSeconds: $0.durationSeconds, appName: $0.sourceAppName) }
        stats = DictationStats.compute(samples)
    }

    private func tile(_ title: String, _ value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            if let note { Text(note).font(.caption2).foregroundColor(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    static func duration(minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }
}
