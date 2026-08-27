import AppKit
import Foundation

@MainActor
protocol CodexDesktopApplicationControlling {
    /// Stops the Codex desktop app when it is running and returns whether it
    /// should be reopened after the credential transaction.
    func quitIfRunning() async throws -> Bool
    func relaunch() async throws
}

enum CodexDesktopApplicationLifecycleError: LocalizedError, Equatable {
    case applicationNotFound
    case quitRequestRejected
    case quitTimedOut
    case relaunchFailed(String)

    var errorDescription: String? {
        switch self {
        case .applicationNotFound:
            "The Codex desktop app could not be found on this Mac."
        case .quitRequestRejected:
            "The Codex desktop app rejected the quit request."
        case .quitTimedOut:
            "The Codex desktop app did not quit, so no account data was changed."
        case let .relaunchFailed(message):
            "The Codex desktop app could not be reopened: \(message)"
        }
    }
}

@MainActor
final class CodexDesktopApplicationController: CodexDesktopApplicationControlling {
    static let bundleIdentifier = "com.openai.codex"

    private let bundleIdentifier: String
    private let pollInterval: Duration
    private let quitPolls: Int

    init(
        bundleIdentifier: String = CodexDesktopApplicationController.bundleIdentifier,
        pollInterval: Duration = .milliseconds(100),
        quitPolls: Int = 50)
    {
        self.bundleIdentifier = bundleIdentifier
        self.pollInterval = pollInterval
        self.quitPolls = quitPolls
    }

    func quitIfRunning() async throws -> Bool {
        let applications = self.runningApplications()
        guard !applications.isEmpty else { return false }
        guard applications.allSatisfy({ $0.terminate() }) else {
            throw CodexDesktopApplicationLifecycleError.quitRequestRejected
        }

        for _ in 0..<self.quitPolls {
            if self.runningApplications().isEmpty {
                return true
            }
            try await Task.sleep(for: self.pollInterval)
        }
        guard self.runningApplications().isEmpty else {
            throw CodexDesktopApplicationLifecycleError.quitTimedOut
        }
        return true
    }

    func relaunch() async throws {
        guard let applicationURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: self.bundleIdentifier)
        else {
            throw CodexDesktopApplicationLifecycleError.applicationNotFound
        }

        do {
            _ = try await NSWorkspace.shared.openApplication(
                at: applicationURL,
                configuration: NSWorkspace.OpenConfiguration())
        } catch {
            throw CodexDesktopApplicationLifecycleError.relaunchFailed(error.localizedDescription)
        }
    }

    private func runningApplications() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: self.bundleIdentifier)
            .filter { !$0.isTerminated }
    }
}
