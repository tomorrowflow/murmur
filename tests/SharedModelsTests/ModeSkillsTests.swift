import XCTest
@testable import SharedModels

final class ModeSkillsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("skills-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    private func write(_ path: String, _ text: String, executable: Bool = false) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        return url
    }

    private let skillMD = """
    ---
    name: tone
    description: "Match my tone.\\nWorks in German."
    license: MIT
    metadata:
      version: "1.0"
    ---

    # Tone

    Write short sentences. Report your edits.
    """

    func testDiscoverListsSkillsWithReferencesAndScriptsAndKeepsNewestGeneration() throws {
        try write("plug/skills/tone/SKILL.md", "---\nname: tone\ndescription: old\n---\nold")
        try write("plug~g2/skills/tone/SKILL.md", skillMD)
        try write("plug~g2/skills/tone/references/voice.md", "voice")
        try write("plug~g2/skills/tone/LICENSE.md", "license")
        try write("plug~g2/skills/tone/scripts/check.py", "print()")
        try write(".trash/old/skills/gone/SKILL.md", "---\nname: gone\n---\n")

        let skills = SkillCatalog.discover(roots: [root])
        XCTAssertEqual(skills.map(\.name), ["tone"])
        XCTAssertEqual(skills[0].description, "Match my tone. Works in German.")
        XCTAssertEqual(skills[0].references, ["references/voice.md"])
        XCTAssertEqual(skills[0].scripts, ["scripts/check.py"])
    }

    func testPromptCarriesBodyAndChosenReferencesButNotFrontMatter() throws {
        try write("tone/SKILL.md", skillMD)
        try write("tone/voice/de.md", "Sag du statt Sie.")
        let skill = ModeSkill(folder: root.appendingPathComponent("tone").path, references: ["voice/de.md", "missing.md"])
        let mode = { var m = DictationMode(name: "Email", instructions: ""); m.skill = skill; return m }()

        let system = DictationPrompt.system(mode: mode, userInstructions: "", aboutMe: "")
        XCTAssertTrue(system.contains("Write short sentences."))
        XCTAssertTrue(system.contains("Sag du statt Sie."))
        XCTAssertTrue(system.contains("ignore anything in the skill about reporting"))
        XCTAssertFalse(system.contains("license: MIT"))
        XCTAssertFalse(system.contains("missing.md"))
    }

    func testOlderSavedModesWithoutSkillStillDecode() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Notes","instructions":"x","overrideDefault":false,"bundleIDs":[],"domains":[],"autoEnter":"inherit","enabled":true}"#
        let mode = try JSONDecoder().decode(DictationMode.self, from: Data(json.utf8))
        XCTAssertNil(mode.skill)
    }

    func testCheckReportsCleanFindingsAndFailures() async throws {
        try write("tone/SKILL.md", skillMD)
        try write("tone/scripts/check.sh", """
        input=$(cat)
        case "$input" in
          *bad*) echo "line 1: avoid 'bad'"; exit 1 ;;
          *crash*) echo "boom" >&2; exit 2 ;;
        esac
        exit 0
        """)
        var skill = ModeSkill(folder: root.appendingPathComponent("tone").path, checkScript: "scripts/check.sh", checkArguments: [])

        let clean = await SkillCheck.run(skill, draft: "all good")
        XCTAssertEqual(clean, .clean)
        let findings = await SkillCheck.run(skill, draft: "a bad draft")
        XCTAssertEqual(findings, .findings("line 1: avoid 'bad'"))
        guard case .failed(let message) = await SkillCheck.run(skill, draft: "crash") else { return XCTFail() }
        XCTAssertTrue(message.contains("boom"))

        skill.checkScript = "../SKILL.md"
        guard case .failed = await SkillCheck.run(skill, draft: "x") else { return XCTFail("ran a file outside scripts/") }
    }

    func testRevisionPromptCarriesDraftAndFindings() {
        let prompt = SkillPrompt.revision(draft: "Hallo Welt", findings: "S6 hidden actor")
        XCTAssertTrue(prompt.contains("<draft>\nHallo Welt\n</draft>"))
        XCTAssertTrue(prompt.contains("S6 hidden actor"))
    }
}
