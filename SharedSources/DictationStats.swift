import Foundation

/// One finished dictation, as the stats see it.
public struct DictationSample: Sendable {
    public let date: Date
    public let words: Int
    /// nil for entries saved before durations were recorded.
    public let durationSeconds: Double?
    public let appName: String?

    public init(date: Date, words: Int, durationSeconds: Double?, appName: String?) {
        self.date = date
        self.words = words
        self.durationSeconds = durationSeconds
        self.appName = appName
    }

    public init(date: Date, text: String, durationSeconds: Double?, appName: String?) {
        self.init(date: date, words: DictationStats.wordCount(text), durationSeconds: durationSeconds, appName: appName)
    }
}

public struct DictationStats: Equatable, Sendable {
    public struct Day: Equatable, Sendable {
        public let date: Date
        public let words: Int
    }

    public let totalWords: Int
    public let dictations: Int
    public let speakingSeconds: Double
    /// Words per minute over the entries that have a duration. nil when none do.
    public let wordsPerMinute: Double?
    /// Typing time the dictated words would have cost, minus the time spent speaking.
    public let minutesSaved: Double
    public let wordsThisWeek: Int
    /// The last 14 days, oldest first, including days with no words.
    public let daily: [Day]
    public let topApps: [(name: String, words: Int)]
    /// Consecutive days with at least one dictation, ending today or yesterday.
    public let streakDays: Int

    public static let typingWordsPerMinute = 40.0

    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    public static func compute(_ samples: [DictationSample], now: Date = Date(), calendar: Calendar = .current) -> DictationStats {
        let totalWords = samples.reduce(0) { $0 + $1.words }
        let timed = samples.filter { ($0.durationSeconds ?? 0) > 0 }
        let speaking = timed.reduce(0.0) { $0 + ($1.durationSeconds ?? 0) }
        let timedWords = timed.reduce(0) { $0 + $1.words }
        let wpm = speaking > 0 ? Double(timedWords) / (speaking / 60) : nil
        let typingMinutes = Double(timedWords) / typingWordsPerMinute
        let saved = max(0, typingMinutes - speaking / 60)

        let today = calendar.startOfDay(for: now)
        var byDay: [Date: Int] = [:]
        for s in samples { byDay[calendar.startOfDay(for: s.date), default: 0] += s.words }
        let daily: [Day] = (0..<14).reversed().compactMap { back in
            guard let d = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            return Day(date: d, words: byDay[d] ?? 0)
        }
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let week = samples.filter { $0.date >= weekStart }.reduce(0) { $0 + $1.words }

        var byApp: [String: Int] = [:]
        for s in samples { if let a = s.appName, !a.isEmpty { byApp[a, default: 0] += s.words } }
        let top = byApp.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(5).map { (name: $0.key, words: $0.value) }

        var streak = 0
        var cursor = byDay[today] != nil ? today : (calendar.date(byAdding: .day, value: -1, to: today) ?? today)
        while byDay[cursor] != nil {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }

        return DictationStats(
            totalWords: totalWords, dictations: samples.count, speakingSeconds: speaking,
            wordsPerMinute: wpm, minutesSaved: saved, wordsThisWeek: week, daily: daily,
            topApps: top, streakDays: streak
        )
    }

    public static func == (a: DictationStats, b: DictationStats) -> Bool {
        a.totalWords == b.totalWords && a.dictations == b.dictations && a.speakingSeconds == b.speakingSeconds
            && a.wordsPerMinute == b.wordsPerMinute && a.minutesSaved == b.minutesSaved
            && a.wordsThisWeek == b.wordsThisWeek && a.daily == b.daily && a.streakDays == b.streakDays
            && a.topApps.map(\.name) == b.topApps.map(\.name) && a.topApps.map(\.words) == b.topApps.map(\.words)
    }
}
