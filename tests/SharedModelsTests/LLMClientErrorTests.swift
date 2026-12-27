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
