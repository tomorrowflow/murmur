import XCTest
@testable import SharedModels

final class LLMClientErrorTests: XCTestCase {
    func testOpenAIStyleBodyGivesTheServersMessage() {
        let body = Data(#"{"error":{"message":"model 'old:cloud' not found","type":"not_found_error"}}"#.utf8)
        XCTAssertEqual(LLMClient.errorMessage(in: body), "model 'old:cloud' not found")
    }

    func testOllamaStyleAndPlainBodies() {
        XCTAssertEqual(LLMClient.errorMessage(in: Data(#"{"error":"server busy"}"#.utf8)), "server busy")
        XCTAssertEqual(LLMClient.errorMessage(in: Data("Bad Gateway\n".utf8)), "Bad Gateway")
        XCTAssertNil(LLMClient.errorMessage(in: Data()))
    }

    func testMissingModelNamesTheModel() {
        let error = LLMClientError.server(404, "model 'old:cloud' not found", model: "old:cloud")
        XCTAssertEqual(error.localizedDescription,
                       "The model old:cloud isn't on the LLM server anymore. Pick another one in Settings → Accounts.")
    }

    func testOtherErrorsKeepTheServersText() {
        XCTAssertEqual(LLMClientError.server(500, "out of memory", model: "m").localizedDescription,
                       "The LLM server answered HTTP 500: out of memory")
        // A 404 while listing models isn't about a chosen model.
        XCTAssertEqual(LLMClientError.server(404, nil, model: "").localizedDescription,
                       "The LLM server answered HTTP 404")
    }
}

/// Talks to the LLM server on this Mac. Run with MURMUR_NETWORK_TESTS=1.
final class LLMClientNetworkTests: XCTestCase {
    func testMissingModelFailsWithItsNameAndPostsDidFail() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MURMUR_NETWORK_TESTS"] == "1")
        UserDefaults.standard.set("http://localhost:11434", forKey: "readAloud.ollamaURL")
        UserDefaults.standard.set("no-such-model:1b", forKey: "readAloud.ollamaModel")
        let posted = expectation(forNotification: LLMClient.didFail, object: nil)
        do {
            _ = try await LLMClient().chat(system: "s", user: "u")
            XCTFail("chat should fail")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                           "The model no-such-model:1b isn't on the LLM server anymore. Pick another one in Settings → Accounts.")
        }
        await fulfillment(of: [posted], timeout: 5)
    }
}

/// Runs the cleanup prompt with context on the LLM server on this Mac. MURMUR_NETWORK_TESTS=1.
final class DictationContextNetworkTests: XCTestCase {
    func testContextHelpsSpellingButIsNotCopiedIntoTheReply() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MURMUR_NETWORK_TESTS"] == "1")
        UserDefaults.standard.set("http://localhost:11434", forKey: "readAloud.ollamaURL")
        UserDefaults.standard.set(ProcessInfo.processInfo.environment["MURMUR_LLM_MODEL"] ?? "deepseek-v4.1-flash:cloud",
                                  forKey: "readAloud.ollamaModel")
        var mode = DictationMode(name: "Email", instructions: "Email. Courteous, semi-formal tone.")
        mode.includeSelection = true
        let context = DictationContext(appName: "Mail", windowTitle: "Re: Budget for Q1 – Siobhan Ní Bhriain",
                                       selection: "Hi, can you send the Q1 numbers by Friday? Thanks, Siobhan")
        let system = DictationPrompt.system(mode: mode, userInstructions: "", aboutMe: "", context: context)
        let output = try await LLMClient().chat(
            system: system, user: DictationPrompt.user(transcript: "hi shivon um sure I'll send them on thursday"))
        print("LLM output: \(output)")
        XCTAssertTrue(output.contains("Siobhan"), "the selection should fix the name's spelling")
        XCTAssertFalse(output.localizedCaseInsensitiveContains("Friday"), "nothing from the selection is copied in")
        XCTAssertTrue(output.localizedCaseInsensitiveContains("Thursday"))
    }
}

/// A mode's own model replaces the one from Accounts for that client. MURMUR_NETWORK_TESTS=1.
final class LLMClientModelOverrideNetworkTests: XCTestCase {
    func testOverrideIsUsedInsteadOfTheAccountsModel() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MURMUR_NETWORK_TESTS"] == "1")
        UserDefaults.standard.set("http://localhost:11434", forKey: "readAloud.ollamaURL")
        UserDefaults.standard.set("deepseek-v4.1-flash:cloud", forKey: "readAloud.ollamaModel")
        do {
            _ = try await LLMClient(model: "mode-only-model:1b").chat(system: "s", user: "u")
            XCTFail("the override model doesn't exist, so the chat should fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("mode-only-model:1b"))
        }
        let answer = try await LLMClient(model: "  ").chat(system: "Answer with one word.", user: "Say OK.")
        XCTAssertFalse(answer.isEmpty, "a blank override falls back to the Accounts model")
    }
}
