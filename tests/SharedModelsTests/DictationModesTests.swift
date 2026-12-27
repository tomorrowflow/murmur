import XCTest
@testable import SharedModels

final class DictationModesTests: XCTestCase {
    private let chat = DictationMode(name: "ChatGPT", instructions: "prompt style", domains: ["chatgpt.com"])
    private let browser = DictationMode(name: "Browser", instructions: "plain", bundleIDs: ["com.apple.Safari"])
    private let off = DictationMode(name: "Off", instructions: "x", bundleIDs: ["com.apple.Safari"], enabled: false)

    func testWebsiteBeatsApp() {
        let m = DictationModeMatcher.match([browser, chat], bundleID: "com.apple.Safari", host: "chatgpt.com")
        XCTAssertEqual(m?.name, "ChatGPT")
    }

    func testSubdomainMatchesButLookalikeDoesNot() {
        XCTAssertEqual(DictationModeMatcher.match([chat], bundleID: nil, host: "www.chatgpt.com")?.name, "ChatGPT")
        XCTAssertNil(DictationModeMatcher.match([chat], bundleID: nil, host: "notchatgpt.com"))
    }

    func testFallsBackToAppAndSkipsDisabled() {
        XCTAssertEqual(DictationModeMatcher.match([off, browser], bundleID: "com.apple.Safari", host: "example.com")?.name, "Browser")
        XCTAssertNil(DictationModeMatcher.match([off], bundleID: "com.apple.Safari", host: nil))
    }

    func testNormalizeDomain() {
        XCTAssertEqual(DictationModeMatcher.normalizeDomain(" https://www.ChatGPT.com/c/123 "), "chatgpt.com")
        XCTAssertEqual(DictationModeMatcher.normalizeDomain("mail.google.com"), "mail.google.com")
    }

    func testPromptComposition() {
        let base = DictationPrompt.system(mode: nil, userInstructions: "", aboutMe: "")
        XCTAssertTrue(base.contains("Remove filler words"))

        let override = DictationMode(name: "Raw", instructions: "Only fix punctuation.", overrideDefault: true)
        let p = DictationPrompt.system(mode: override, userInstructions: "British English", aboutMe: "I'm Flo")
        XCTAssertFalse(p.contains("Remove filler words"))
        XCTAssertTrue(p.contains("RAW DATA"), "the injection guard is always kept")
        XCTAssertTrue(p.contains("Only fix punctuation."))
        XCTAssertTrue(p.contains("British English"))
        XCTAssertTrue(p.contains("I'm Flo"))
    }

    func testAutoEnterResolve() {
        XCTAssertTrue(AutoEnter.inherit.resolve(global: true))
        XCTAssertFalse(AutoEnter.off.resolve(global: true))
        XCTAssertTrue(AutoEnter.on.resolve(global: false))
    }

    func testModesRoundTripThroughJSON() throws {
        let data = try JSONEncoder().encode(DictationMode.defaults)
        XCTAssertEqual(try JSONDecoder().decode([DictationMode].self, from: data), DictationMode.defaults)
    }
}

final class DictationStatsTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private let now = ISO8601DateFormatter().date(from: "2026-12-26T12:00:00Z")!
    private func daysAgo(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: now)! }

    func testTotalsWpmAndTimeSaved() {
        let s = DictationStats.compute([
            DictationSample(date: now, words: 120, durationSeconds: 60, appName: "Ghostty"),
            DictationSample(date: now, words: 30, durationSeconds: nil, appName: "Mail"),
        ], now: now, calendar: cal)
        XCTAssertEqual(s.totalWords, 150)
        XCTAssertEqual(s.dictations, 2)
        XCTAssertEqual(s.wordsPerMinute, 120, "untimed entries are left out of WPM")
        XCTAssertEqual(s.minutesSaved, 2, accuracy: 0.001) // 120 words / 40 wpm = 3 min typing, minus 1 min speaking
        XCTAssertEqual(s.topApps.first?.name, "Ghostty")
    }

    func testStreakAndDaily() {
        let s = DictationStats.compute([
            DictationSample(date: daysAgo(1), words: 5, durationSeconds: 2, appName: nil),
            DictationSample(date: daysAgo(2), words: 5, durationSeconds: 2, appName: nil),
            DictationSample(date: daysAgo(4), words: 5, durationSeconds: 2, appName: nil),
            DictationSample(date: daysAgo(20), words: 7, durationSeconds: 2, appName: nil),
        ], now: now, calendar: cal)
        XCTAssertEqual(s.streakDays, 2, "a streak may end yesterday")
        XCTAssertEqual(s.daily.count, 14)
        XCTAssertEqual(s.daily.last?.words, 0)
        XCTAssertEqual(s.wordsThisWeek, 15)
    }

    func testEmpty() {
        let s = DictationStats.compute([], now: now, calendar: cal)
        XCTAssertNil(s.wordsPerMinute)
        XCTAssertEqual(s.streakDays, 0)
        XCTAssertEqual(s.minutesSaved, 0)
    }

    func testWordCount() {
        XCTAssertEqual(DictationStats.wordCount("  hello   world\nagain "), 3)
    }

    func testTranslationTargetModeWinsOverGlobal() {
        var mode = DictationMode(name: "Chat", instructions: "")
        XCTAssertNil(DictationPrompt.translationTarget(mode: nil, global: ""))
        XCTAssertEqual(DictationPrompt.translationTarget(mode: nil, global: "English"), "English")
        XCTAssertEqual(DictationPrompt.translationTarget(mode: mode, global: "English"), "English")   // follows global
        mode.translateTo = ""
        XCTAssertNil(DictationPrompt.translationTarget(mode: mode, global: "English"))               // never in this mode
        mode.translateTo = "German"
        XCTAssertEqual(DictationPrompt.translationTarget(mode: mode, global: ""), "German")
    }

    func testOldSavedModesDecodeWithoutTranslation() throws {
        let old = #"[{"id":"6F1C1E0B-2C38-4C2E-9D5E-4C8D2C9F0A11","name":"Notes","instructions":"x","overrideDefault":false,"bundleIDs":[],"domains":[],"autoEnter":"inherit","enabled":true}]"#
        let modes = try JSONDecoder().decode([DictationMode].self, from: Data(old.utf8))
        XCTAssertNil(modes[0].translateTo)
    }

    func testTranslationInstructionIsInThePrompt() {
        XCTAssertTrue(DictationPrompt.system(mode: nil, userInstructions: "", aboutMe: "", translateTo: "English").contains("translate the cleaned text into English"))
        XCTAssertFalse(DictationPrompt.system(mode: nil, userInstructions: "", aboutMe: "").contains("translate"))
    }

    func testCommandPromptWrapsSelectionAndInstruction() {
        let u = CommandPrompt.user(instruction: "make it shorter", selection: "A long sentence.")
        XCTAssertTrue(u.contains("<instruction>\nmake it shorter\n</instruction>"))
        XCTAssertTrue(u.contains("<selected_text>\nA long sentence.\n</selected_text>"))
        XCTAssertTrue(CommandPrompt.user(instruction: "write a haiku", selection: nil).contains("no selected text"))
    }
}

final class ModeOverrideTests: XCTestCase {
    func testStepsThroughModesThenNoModeThenRoundAgain() {
        let a = UUID(), b = UUID()
        XCTAssertEqual(ModeOverride.next(after: nil, in: [a, b]), .mode(a))
        XCTAssertEqual(ModeOverride.next(after: a, in: [a, b]), .mode(b))
        XCTAssertEqual(ModeOverride.next(after: b, in: [a, b]), .noMode)
    }

    func testUnknownCurrentStartsAtTheFirstMode() {
        let a = UUID()
        XCTAssertEqual(ModeOverride.next(after: UUID(), in: [a]), .mode(a))
    }

    func testWithoutModesThereIsOnlyNoMode() {
        XCTAssertEqual(ModeOverride.next(after: nil, in: []), .noMode)
    }
}

final class DictationContextTests: XCTestCase {
    private let context = DictationContext(appName: "Mail", windowTitle: "Re: Budget for Q1",
                                           selection: "Can you send the numbers by Friday?", clipboard: "IBAN DE00 1234")

    func testAppAndWindowGoAlongWithAnyMode() {
        let prompt = DictationPrompt.system(mode: nil, userInstructions: "", aboutMe: "", context: context)
        XCTAssertTrue(prompt.contains("App: Mail"))
        XCTAssertTrue(prompt.contains("Window: Re: Budget for Q1"))
        XCTAssertFalse(prompt.contains("send the numbers"))
        XCTAssertFalse(prompt.contains("IBAN"))
    }

    func testSelectionAndClipboardOnlyWhenTheModeAsks() {
        var mode = DictationMode(name: "Email", instructions: "")
        mode.includeSelection = true
        let prompt = DictationPrompt.system(mode: mode, userInstructions: "", aboutMe: "", context: context)
        XCTAssertTrue(prompt.contains("<selected>\nCan you send the numbers by Friday?\n</selected>"))
        XCTAssertFalse(prompt.contains("IBAN"))
        mode.includeClipboard = true
        XCTAssertTrue(DictationPrompt.system(mode: mode, userInstructions: "", aboutMe: "", context: context).contains("IBAN"))
    }

    func testLongTextIsCut() {
        var mode = DictationMode(name: "M", instructions: "")
        mode.includeSelection = true
        let long = DictationContext(selection: String(repeating: "a", count: 5000))
        let prompt = DictationPrompt.system(mode: mode, userInstructions: "", aboutMe: "", context: long)
        XCTAssertFalse(prompt.contains(String(repeating: "a", count: 2001)))
        XCTAssertTrue(prompt.contains(String(repeating: "a", count: 2000) + " …"))
    }

    func testNothingToSayAddsNothing() {
        let empty = DictationPrompt.system(mode: nil, userInstructions: "", aboutMe: "", context: DictationContext(windowTitle: "  "))
        XCTAssertEqual(empty, DictationPrompt.system(mode: nil, userInstructions: "", aboutMe: ""))
    }

    func testOldSavedModesDecodeWithContextOff() throws {
        let json = #"[{"id":"\#(UUID().uuidString)","name":"Old","instructions":"","overrideDefault":false,"bundleIDs":[],"domains":[],"autoEnter":"inherit","enabled":true}]"#
        let modes = try JSONDecoder().decode([DictationMode].self, from: Data(json.utf8))
        XCTAssertNil(modes.first?.includeSelection)
        XCTAssertNil(modes.first?.includeClipboard)
    }
}
