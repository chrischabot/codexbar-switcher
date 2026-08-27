import Foundation

public struct ClaudeDesktopAccountProfile: Equatable, Sendable {
    public let label: String
    public let email: String?
    public let hasCredentials: Bool
    public let hasDesktopState: Bool

    public init(label: String, email: String?, hasCredentials: Bool, hasDesktopState: Bool) {
        self.label = label
        self.email = email
        self.hasCredentials = hasCredentials
        self.hasDesktopState = hasDesktopState
    }
}

public struct ClaudeDesktopAccountStatus: Equatable, Sendable {
    public let activeLabel: String?
    public let profiles: [ClaudeDesktopAccountProfile]

    public init(activeLabel: String?, profiles: [ClaudeDesktopAccountProfile]) {
        self.activeLabel = activeLabel
        self.profiles = profiles
    }

    public func targetProfile(displayLabel: String, email: String?) throws -> ClaudeDesktopAccountProfile {
        let normalizedLabel = Self.normalize(displayLabel)
        let labelMatches = self.profiles.filter { Self.normalize($0.label) == normalizedLabel }
        if labelMatches.count == 1 {
            return try Self.requireComplete(labelMatches[0])
        }

        if let normalizedEmail = email.map(Self.normalize), !normalizedEmail.isEmpty {
            let emailMatches = self.profiles.filter { profile in
                profile.email.map(Self.normalize) == normalizedEmail
            }
            if emailMatches.count == 1 {
                return try Self.requireComplete(emailMatches[0])
            }
            if emailMatches.count > 1 {
                throw ClaudeDesktopAccountHelperError.ambiguousProfile(email: email ?? "")
            }
        }

        throw ClaudeDesktopAccountHelperError.profileNotFound(
            displayLabel: displayLabel,
            email: email)
    }

    private static func requireComplete(_ profile: ClaudeDesktopAccountProfile) throws
        -> ClaudeDesktopAccountProfile
    {
        guard profile.hasCredentials, profile.hasDesktopState else {
            throw ClaudeDesktopAccountHelperError.incompleteProfile(label: profile.label)
        }
        return profile
    }

    private static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public enum ClaudeDesktopAccountHelperError: LocalizedError, Equatable, Sendable {
    case executablePathNotConfigured
    case desktopUnavailable
    case malformedStatus(String)
    case profileNotFound(displayLabel: String, email: String?)
    case ambiguousProfile(email: String)
    case incompleteProfile(label: String)
    case noActiveProfile
    case outputTooLarge(byteCount: Int)
    case cliSwitchFailedAndDesktopRollbackFailed(switchMessage: String, rollbackMessage: String)

    public var errorDescription: String? {
        switch self {
        case .executablePathNotConfigured:
            "No ai-usagebar executable path is configured for Claude Desktop switching."
        case .desktopUnavailable:
            "ai-usagebar could not find the Claude Desktop app or its account store."
        case let .malformedStatus(details):
            "ai-usagebar returned malformed account status: \(details)"
        case let .profileNotFound(displayLabel, email):
            if let email, !email.isEmpty {
                "No saved Claude Desktop profile matches \(displayLabel) (\(email)). " +
                    "Capture it with `ai-usagebar account add <label> --desktop`."
            } else {
                "No saved Claude Desktop profile matches \(displayLabel). " +
                    "Capture it with `ai-usagebar account add <label> --desktop`."
            }
        case let .ambiguousProfile(email):
            "More than one Claude Desktop profile uses \(email). Give the claude-swap slot and Desktop profile " +
                "the same unique alias."
        case let .incompleteProfile(label):
            "Claude Desktop profile \(label) is missing credentials or browser state. " +
                "Capture it again before switching."
        case .noActiveProfile:
            "Claude Desktop's active account is not one of the saved profiles, so CodexBar cannot guarantee rollback."
        case let .outputTooLarge(byteCount):
            "ai-usagebar produced \(byteCount) bytes of output; refusing to parse more than " +
                "\(ClaudeDesktopAccountHelper.maxOutputBytes)."
        case let .cliSwitchFailedAndDesktopRollbackFailed(switchMessage, rollbackMessage):
            "Claude Code switching failed: \(switchMessage) Desktop rollback also failed: \(rollbackMessage)"
        }
    }
}

public enum ClaudeDesktopAccountStatusParser {
    public static func parse(_ data: Data) throws -> ClaudeDesktopAccountStatus {
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ClaudeDesktopAccountHelperError.malformedStatus("output is not JSON")
        }
        guard let root = raw as? [String: Any] else {
            throw ClaudeDesktopAccountHelperError.malformedStatus("top level is not an object")
        }
        guard let desktop = root["desktop"] as? [String: Any] else {
            throw ClaudeDesktopAccountHelperError.desktopUnavailable
        }
        guard let rawProfiles = desktop["profiles"] as? [Any] else {
            throw ClaudeDesktopAccountHelperError.malformedStatus("desktop.profiles is missing")
        }
        let activeLabel = Self.nonEmptyString(desktop["active_label"])
        let profiles = try rawProfiles.map { rawProfile -> ClaudeDesktopAccountProfile in
            guard let profile = rawProfile as? [String: Any] else {
                throw ClaudeDesktopAccountHelperError.malformedStatus("profile is not an object")
            }
            guard let label = Self.nonEmptyString(profile["label"]) else {
                throw ClaudeDesktopAccountHelperError.malformedStatus("profile label is missing")
            }
            guard let hasCredentials = profile["has_credentials"] as? Bool,
                  let hasDesktopState = profile["has_desktop_state"] as? Bool
            else {
                throw ClaudeDesktopAccountHelperError.malformedStatus(
                    "profile \(label) has no completeness flags")
            }
            return ClaudeDesktopAccountProfile(
                label: label,
                email: Self.nonEmptyString(profile["email"]),
                hasCredentials: hasCredentials,
                hasDesktopState: hasDesktopState)
        }
        let normalizedLabels = profiles.map { $0.label.lowercased() }
        guard Set(normalizedLabels).count == normalizedLabels.count else {
            throw ClaudeDesktopAccountHelperError.malformedStatus("profile labels are not unique")
        }
        return ClaudeDesktopAccountStatus(activeLabel: activeLabel, profiles: profiles)
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let value = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty
        else {
            return nil
        }
        return value
    }
}

/// Bounded adapter over ai-usagebar's tested Claude Desktop account transaction.
/// CodexBar receives labels and status only; credentials and browser state never
/// cross this process boundary.
public enum ClaudeDesktopAccountHelper {
    public static let maxOutputBytes = 262_144
    public static let defaultTimeout: TimeInterval = 30

    public static func readStatus(
        executablePath: String,
        timeout: TimeInterval = Self.defaultTimeout) async throws -> ClaudeDesktopAccountStatus
    {
        let binary = try self.resolvedExecutablePath(executablePath)
        let result = try await SubprocessRunner.run(
            binary: binary,
            arguments: ["account", "status", "--json"],
            environment: ProcessInfo.processInfo.environment,
            timeout: timeout,
            label: "ai-usagebar account status")
        try self.requireBounded(result.stdout)
        return try ClaudeDesktopAccountStatusParser.parse(Data(result.stdout.utf8))
    }

    public static func switchDesktopAccount(executablePath: String, label: String) async throws {
        let binary = try self.resolvedExecutablePath(executablePath)
        let result = try await SubprocessRunner.runToCompletion(
            binary: binary,
            arguments: ["account", "switch", label, "--desktop", "-y"],
            environment: ProcessInfo.processInfo.environment,
            label: "ai-usagebar Claude Desktop switch")
        try self.requireBounded(result.stdout)
    }

    public static func resolvedExecutablePath(_ configuredPath: String) throws -> String {
        let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ClaudeDesktopAccountHelperError.executablePathNotConfigured
        }
        return (trimmed as NSString).expandingTildeInPath
    }

    private static func requireBounded(_ output: String) throws {
        let byteCount = output.utf8.count
        guard byteCount <= self.maxOutputBytes else {
            throw ClaudeDesktopAccountHelperError.outputTooLarge(byteCount: byteCount)
        }
    }
}
