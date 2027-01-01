import XCTest
@testable import PocketCore

/// Port of Android `CodingAgents.kt`: other agents, their modes, and whose a runtime or conversation is.
final class CodingAgentsTests: XCTestCase {
    private func key(_ thread: String = "t") -> ThreadKey { ThreadKey(computer: "c", store: "s", thread: thread) }

    func testDisplayNamePrefersTheComputersNameThenTheKnownOneThenTheID() {
        XCTAssertEqual(CodingAgents.displayName("claude"), "Claude Code")
        XCTAssertEqual(CodingAgents.displayName("claude", given: "  My Claude "), "My Claude")
        XCTAssertEqual(CodingAgents.displayName("claude", given: "   "), "Claude Code")
        XCTAssertEqual(CodingAgents.displayName("mystery"), "mystery")
        XCTAssertEqual(CodingAgents.displayName(" "), "Codex")
        XCTAssertEqual(CodingAgents.displayName(""), "Codex")
    }

    func testModesThatSkipConfirmationSaySoInTheirIDOrName() {
        XCTAssertTrue(CodingAgents.modeSkipsConfirmation(id: "bypassPermissions"))
        XCTAssertTrue(CodingAgents.modeSkipsConfirmation(id: "x", name: "YOLO mode"))
        XCTAssertFalse(CodingAgents.modeSkipsConfirmation(id: "default", name: "Ask first"))
        XCTAssertFalse(CodingAgents.modeSkipsConfirmation(id: nil, name: nil))
    }

    func testAgentListSkipsCodexAndUnnamedRowsAndFillsInNames() {
        let list = AgentInfo.list([
            ["id": "codex", "name": "Codex", "installed": true, "online": true],
            ["id": " claude ", "installed": true, "online": false, "runtimeId": "r-claude", "configStoreId": "claude-store"],
            ["id": "mystery", "name": "Mystery Agent", "installed": false, "reason": "not_installed", "detail": "npm i -g mystery"],
            ["id": "", "installed": true],
            "nope",
        ])
        XCTAssertEqual(list.map(\.id), ["claude", "mystery"])
        XCTAssertEqual(list[0].name, "Claude Code")
        XCTAssertEqual(list[0].runtimeId, "r-claude")
        XCTAssertEqual(list[0].configStoreId, "claude-store")
        XCTAssertEqual(list[1].name, "Mystery Agent")
        XCTAssertFalse(list[1].installed)
        XCTAssertEqual(list[1].reason, "not_installed")
        XCTAssertEqual(list[1].detail, "npm i -g mystery")
    }

    func testAgentModesReadAvailableModesAndOnlyACurrentOneThatExists() {
        let modes = AgentModes(raw: ["current": "acceptEdits", "available": [
            ["id": "default", "name": "Default", "description": " Ask first "],
            ["id": "acceptEdits", "name": ""],
            ["id": "acceptEdits", "name": "Again"],
            ["name": "no id"],
        ]])
        XCTAssertEqual(modes?.current, "acceptEdits")
        XCTAssertEqual(modes?.available.map(\.id), ["default", "acceptEdits"])
        XCTAssertEqual(modes?.available.first?.description, "Ask first")
        XCTAssertEqual(modes?.available.last?.name, "acceptEdits")
        XCTAssertEqual(modes?.currentMode?.id, "acceptEdits")
        XCTAssertTrue(modes?.currentMode?.skipsConfirmation == false)
        XCTAssertNil(AgentModes(raw: ["current": "default", "available": []])?.current)
        XCTAssertNil(AgentModes(raw: ["current": "default"]))
        XCTAssertNil(AgentModes(raw: ["current": "default", "available": [["name": "no id"]]]))
        XCTAssertNil(AgentModes(raw: .string("none")))
        XCTAssertEqual(AgentModes(raw: ["current": "missing", "available": [["id": "default", "name": "Default"]]])?.current, nil)
        XCTAssertEqual(AgentModes(raw: ["current": "missing", "available": [["id": "default", "name": "Default"]]])?.available.map(\.id), ["default"])
    }

    func testARuntimeOrConversationWithoutAnAgentIsCodexs() {
        let plain = Runtime(["id": "r", "online": true])
        XCTAssertEqual(plain.agent, "codex")
        XCTAssertTrue(plain.isCodex)
        XCTAssertNil(plain.agentName)
        XCTAssertFalse(plain.supportsAgentMode)
        let claude = Runtime(["id": "r2", "agent": " claude ", "agentName": " Claude Code ", "capabilityFields": ["thread/settings/update": ["agentMode", "serviceTier"]]])
        XCTAssertEqual(claude.agent, "claude")
        XCTAssertFalse(claude.isCodex)
        XCTAssertEqual(claude.agentName, "Claude Code")
        XCTAssertTrue(claude.supportsAgentMode)
        XCTAssertFalse(Runtime(["id": "r3", "agent": "claude"]).supportsAgentMode)
        let chat = Chat(key: key(), runtimeID: "r", raw: ["id": "t"])
        XCTAssertEqual(chat.agent, "codex")
        XCTAssertTrue(chat.isCodex)
        let other = Chat(key: key(), runtimeID: "r2", raw: ["id": "t", "agent": " claude "])
        XCTAssertEqual(other.agent, "claude")
        XCTAssertFalse(other.isCodex)
    }

    func testHoldingModesKeepsThemOnlyForAnotherAgentsConversationThatOffersAny() {
        let modes = AgentModes(raw: ["current": "default", "available": [["id": "default", "name": "Default"]]])!
        let codex = Chat(key: key("codex"), runtimeID: "r", raw: ["id": "codex"])
        let claude = Chat(key: key("claude"), runtimeID: "r2", raw: ["id": "claude", "agent": "claude"])
        var held: [ThreadKey: AgentModes] = [:]
        held = held.holding(codex, modes)
        XCTAssertTrue(held.isEmpty)
        held = held.holding(claude, modes)
        XCTAssertEqual(held[claude.key], modes)
        held = held.holding(claude, nil)
        XCTAssertNil(held[claude.key])
    }
}
