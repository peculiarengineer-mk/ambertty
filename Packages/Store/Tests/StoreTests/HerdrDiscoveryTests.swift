import XCTest
@testable import Store

final class HerdrDiscoveryTests: XCTestCase {
    // MARK: - Discovery Command Safety

    func testDiscoveryCommandIncludesStandardPATHAndNoOpGuards() {
        let cmd = HerdrDiscoveryHelper.discoveryCommand()

        XCTAssertTrue(cmd.contains("$HOME/.local/bin"))
        XCTAssertTrue(cmd.contains("$HOME/.cargo/bin"))
        XCTAssertTrue(cmd.contains("/opt/homebrew/bin"))
        XCTAssertTrue(cmd.contains("/usr/local/bin"))
        XCTAssertTrue(cmd.contains("command -v herdr >/dev/null 2>&1 || exit 0"))
        XCTAssertTrue(cmd.contains("herdr status --json 2>/dev/null || herdr list --json 2>/dev/null || true"))
    }

    // MARK: - Empty, Non-JSON & Malformed Output

    func testParseEmptyAndWhitespaceOutputReturnsEmpty() {
        XCTAssertEqual(HerdrDiscoveryHelper.parseDiscoveryOutput(""), [])
        XCTAssertEqual(HerdrDiscoveryHelper.parseDiscoveryOutput("   \n\t\r\n  "), [])
    }

    func testParseNonJSONAndMalformedJSONGracefullyReturnsEmpty() {
        let invalidInputs = [
            "herdr: command not found",
            "plain text output\nline 2",
            "{",
            "[",
            #"{"sessions": [broken"#,
            #"[{"id": "1", "name": "demo""#,
            #"{"unrelated": [{"id": "1", "name": "demo"}]}"#,
            "42",
            #""just a string""#,
        ]

        for input in invalidInputs {
            XCTAssertEqual(
                HerdrDiscoveryHelper.parseDiscoveryOutput(input),
                [],
                "Expected empty array for invalid input: \(input)"
            )
        }
    }

    // MARK: - Top-Level Array & Wrapped JSON Shapes

    func testParseTopLevelArray() {
        let json = """
        [
          {
            "id": "ws-1",
            "name": "ambertty-ios",
            "agent": "claude",
            "cwd": "/Users/dev/ambertty",
            "status": "working",
            "preview": "Running Store unit tests..."
          },
          {
            "id": "ws-2",
            "workspace": "backend-api",
            "command": "codex",
            "path": "/srv/api",
            "state": "approval",
            "prompt": "Apply migration 0042? [y/N]"
          }
        ]
        """

        let sessions = HerdrDiscoveryHelper.parseDiscoveryOutput(json)
        XCTAssertEqual(sessions.count, 2)

        XCTAssertEqual(
            sessions[0],
            HerdrDiscoveredSession(
                id: "ws-1",
                workspaceName: "ambertty-ios",
                agentName: "claude",
                currentPath: "/Users/dev/ambertty",
                state: .working,
                previewLine: "Running Store unit tests..."
            )
        )

        XCTAssertEqual(
            sessions[1],
            HerdrDiscoveredSession(
                id: "ws-2",
                workspaceName: "backend-api",
                agentName: "codex",
                currentPath: "/srv/api",
                state: .blocked,
                previewLine: "Apply migration 0042? [y/N]"
            )
        )
    }

    func testParseWrappedSessionsObject() {
        let json = """
        {
          "sessions": [
            {
              "id": "s-10",
              "title": "infra-deploy",
              "agent": "aider",
              "cwd": "~/infra",
              "state": "done",
              "summary": "Terraform plan succeeded"
            }
          ]
        }
        """

        let sessions = HerdrDiscoveryHelper.parseDiscoveryOutput(json)
        XCTAssertEqual(sessions, [
            HerdrDiscoveredSession(
                id: "s-10",
                workspaceName: "infra-deploy",
                agentName: "aider",
                currentPath: "~/infra",
                state: .done,
                previewLine: "Terraform plan succeeded"
            )
        ])
    }

    func testParseWrappedWorkspacesObject() {
        let json = """
        {
          "workspaces": [
            {
              "id": 1,
              "name": "payments",
              "command": "opencode",
              "path": "/workspace/payments",
              "status": "idle"
            }
          ]
        }
        """

        let sessions = HerdrDiscoveryHelper.parseDiscoveryOutput(json)
        XCTAssertEqual(sessions, [
            HerdrDiscoveredSession(
                id: "1",
                workspaceName: "payments",
                agentName: "opencode",
                currentPath: "/workspace/payments",
                state: .idle,
                previewLine: nil
            )
        ])
    }

    func testParseWrappedPanesObjectAndFallbacks() {
        let json = """
        {
          "panes": [
            {
              "pane_id": "%4",
              "workspace": "docs-site",
              "agent": "claude",
              "status": "needs_input",
              "preview": "Confirm file overwrite?"
            },
            {
              "name": "name-only-workspace",
              "status": "running"
            },
            {
              "id": "id-only-pane",
              "agent": "codex",
              "preview": true
            },
            {
              "agent": "orphan-without-id-or-name"
            }
          ]
        }
        """

        let sessions = HerdrDiscoveryHelper.parseDiscoveryOutput(json)
        XCTAssertEqual(sessions.count, 3)

        XCTAssertEqual(sessions[0].id, "%4")
        XCTAssertEqual(sessions[0].workspaceName, "docs-site")
        XCTAssertEqual(sessions[0].state, .blocked)
        XCTAssertEqual(sessions[0].previewLine, "Confirm file overwrite?")

        XCTAssertEqual(sessions[1].id, "name-only-workspace")
        XCTAssertEqual(sessions[1].workspaceName, "name-only-workspace")
        XCTAssertEqual(sessions[1].agentName, "")
        XCTAssertEqual(sessions[1].state, .working)

        XCTAssertEqual(sessions[2].id, "id-only-pane")
        XCTAssertEqual(sessions[2].workspaceName, "id-only-pane")
        XCTAssertEqual(sessions[2].agentName, "codex")
        XCTAssertEqual(sessions[2].state, .idle)
        XCTAssertNil(sessions[2].previewLine)
    }

    // MARK: - State Mappings

    func testAllFourStateMappings() {
        // Blocked
        for raw in ["blocked", "BLOCKED", "waiting", "Waiting", "needs_input", "needs-input", "needs input", "approval"] {
            XCTAssertEqual(HerdrDiscoveryHelper.mapState(raw), .blocked, "Expected .blocked for \(raw)")
        }

        // Working
        for raw in ["working", "WORKING", "running", "Running", "busy", "  busy  "] {
            XCTAssertEqual(HerdrDiscoveryHelper.mapState(raw), .working, "Expected .working for \(raw)")
        }

        // Done
        for raw in ["done", "DONE", "completed", "Completed", "finished", "FINISHED"] {
            XCTAssertEqual(HerdrDiscoveryHelper.mapState(raw), .done, "Expected .done for \(raw)")
        }

        // Idle / fallback
        for raw in [nil, "", "   ", "idle", "paused", "unknown_status"] as [String?] {
            XCTAssertEqual(HerdrDiscoveryHelper.mapState(raw), .idle, "Expected .idle for \(String(describing: raw))")
        }
    }

    // MARK: - Codable & Value Semantics

    func testDiscoveredSessionCodableRoundTrip() throws {
        let original = HerdrDiscoveredSession(
            id: "pane-7",
            workspaceName: "mobile-client",
            agentName: "claude",
            currentPath: "/Users/dev/mobile",
            state: .blocked,
            previewLine: "Approve command?"
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(HerdrDiscoveredSession.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(Set([original, decoded]).count, 1)
    }
}
