import CodexBarCore
import Foundation
import Testing

struct ClaudeDesktopAccountHelperTests {
    @Test
    func `status parser allow lists desktop profile metadata`() throws {
        let status = try ClaudeDesktopAccountStatusParser.parse(Data(#"""
        {
          "desktop": {
            "available": true,
            "active_label": "personal",
            "profiles": [
              {
                "label": "personal",
                "email": "me@example.com",
                "has_credentials": true,
                "has_desktop_state": true,
                "account_uuid": "not-imported",
                "token": "not-imported"
              },
              {
                "label": "work",
                "email": "me@work.example",
                "has_credentials": true,
                "has_desktop_state": true
              }
            ]
          }
        }
        """#.utf8))

        #expect(status.activeLabel == "personal")
        #expect(status.profiles == [
            ClaudeDesktopAccountProfile(
                label: "personal",
                email: "me@example.com",
                hasCredentials: true,
                hasDesktopState: true),
            ClaudeDesktopAccountProfile(
                label: "work",
                email: "me@work.example",
                hasCredentials: true,
                hasDesktopState: true),
        ])
    }

    @Test
    func `target matching prefers alias then unique email`() throws {
        let status = ClaudeDesktopAccountStatus(
            activeLabel: "personal",
            profiles: [
                ClaudeDesktopAccountProfile(
                    label: "personal",
                    email: "same@example.com",
                    hasCredentials: true,
                    hasDesktopState: true),
                ClaudeDesktopAccountProfile(
                    label: "work",
                    email: "work@example.com",
                    hasCredentials: true,
                    hasDesktopState: true),
            ])

        #expect(try status.targetProfile(displayLabel: " WORK ", email: nil).label == "work")
        #expect(try status.targetProfile(displayLabel: "Account 2", email: "WORK@example.com").label == "work")
    }

    @Test
    func `ambiguous and incomplete profiles fail closed`() {
        let duplicateEmail = ClaudeDesktopAccountStatus(
            activeLabel: "personal",
            profiles: [
                ClaudeDesktopAccountProfile(
                    label: "first",
                    email: "same@example.com",
                    hasCredentials: true,
                    hasDesktopState: true),
                ClaudeDesktopAccountProfile(
                    label: "second",
                    email: "same@example.com",
                    hasCredentials: true,
                    hasDesktopState: true),
            ])
        #expect(throws: ClaudeDesktopAccountHelperError.ambiguousProfile(email: "same@example.com")) {
            try duplicateEmail.targetProfile(displayLabel: "Account 2", email: "same@example.com")
        }

        let incomplete = ClaudeDesktopAccountStatus(
            activeLabel: "personal",
            profiles: [
                ClaudeDesktopAccountProfile(
                    label: "work",
                    email: "work@example.com",
                    hasCredentials: true,
                    hasDesktopState: false),
            ])
        #expect(throws: ClaudeDesktopAccountHelperError.incompleteProfile(label: "work")) {
            try incomplete.targetProfile(displayLabel: "work", email: "work@example.com")
        }
    }

    @Test
    func `missing desktop status is unavailable`() {
        #expect(throws: ClaudeDesktopAccountHelperError.desktopUnavailable) {
            try ClaudeDesktopAccountStatusParser.parse(Data(#"{"desktop":null}"#.utf8))
        }
    }

    @Test
    func `helper uses exact non shell command contract`() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-desktop-helper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let executable = directory.appendingPathComponent("ai-usagebar")
        let marker = directory.appendingPathComponent("arguments.txt")
        let script = """
        #!/bin/sh
        printf '%s\n' "$@" >> '\(marker.path)'
        if [ "$1" = "account" ] && [ "$2" = "status" ]; then
          printf '%s\n' '{"desktop":{"active_label":"personal","profiles":[]}}'
        fi
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        _ = try await ClaudeDesktopAccountHelper.readStatus(executablePath: executable.path)
        try await ClaudeDesktopAccountHelper.switchDesktopAccount(
            executablePath: executable.path,
            label: "work profile")

        #expect(try String(contentsOf: marker, encoding: .utf8) == [
            "account", "status", "--json",
            "account", "switch", "work profile", "--desktop", "-y", "",
        ].joined(separator: "\n"))
    }
}
