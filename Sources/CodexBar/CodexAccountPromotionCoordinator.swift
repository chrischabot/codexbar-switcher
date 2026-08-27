import Foundation
import Observation

struct CodexSystemAccountPromotionUserFacingError: Error, Equatable {
    let title: String
    let message: String
}

@MainActor
@Observable
final class CodexAccountPromotionCoordinator {
    let service: CodexAccountPromotionService
    private let desktopAppController: any CodexDesktopApplicationControlling
    weak var managedAccountCoordinator: ManagedCodexAccountCoordinator?
    private(set) var isAuthenticatingLiveAccount = false
    private(set) var isPromotingSystemAccount = false
    private(set) var userFacingError: CodexSystemAccountPromotionUserFacingError?

    init(
        service: CodexAccountPromotionService,
        desktopAppController: any CodexDesktopApplicationControlling = CodexDesktopApplicationController(),
        managedAccountCoordinator: ManagedCodexAccountCoordinator? = nil)
    {
        self.service = service
        self.desktopAppController = desktopAppController
        self.managedAccountCoordinator = managedAccountCoordinator
    }

    convenience init(
        settingsStore: SettingsStore,
        usageStore: UsageStore,
        managedAccountCoordinator: ManagedCodexAccountCoordinator? = nil)
    {
        self.init(
            service: CodexAccountPromotionService(settingsStore: settingsStore, usageStore: usageStore),
            managedAccountCoordinator: managedAccountCoordinator)
    }

    func promote(managedAccountID: UUID)
        async -> Result<CodexAccountPromotionResult, CodexSystemAccountPromotionUserFacingError>
    {
        self.userFacingError = nil

        guard !self.isInteractionBlocked() else {
            let error = Self.interactionBlockedError()
            self.userFacingError = error
            return .failure(error)
        }

        self.isPromotingSystemAccount = true
        defer { self.isPromotingSystemAccount = false }

        let shouldRelaunch: Bool
        do {
            shouldRelaunch = try await self.desktopAppController.quitIfRunning()
        } catch {
            let mapped = Self.desktopQuitError(error)
            self.userFacingError = mapped
            return .failure(mapped)
        }

        let promotionResult: CodexAccountPromotionResult
        do {
            promotionResult = try await self.service.promoteManagedAccount(id: managedAccountID)
        } catch {
            let mapped = Self.mapUserFacingError(error)
            let finalError = await self.relaunchAfterFailureIfNeeded(
                shouldRelaunch: shouldRelaunch,
                original: mapped)
            self.userFacingError = finalError
            return .failure(finalError)
        }

        if shouldRelaunch {
            do {
                try await self.desktopAppController.relaunch()
            } catch {
                let mapped = Self.desktopRelaunchErrorAfterSuccessfulPromotion(error)
                self.userFacingError = mapped
                return .failure(mapped)
            }
        }
        return .success(promotionResult)
    }

    func clearError() {
        self.userFacingError = nil
    }

    func setLiveReauthenticationInProgress(_ isInProgress: Bool) {
        self.isAuthenticatingLiveAccount = isInProgress
    }

    func isInteractionBlocked() -> Bool {
        self.isPromotingSystemAccount ||
            self.isAuthenticatingLiveAccount ||
            self.managedAccountCoordinator?.hasConflictingManagedAccountOperationInFlight == true
    }

    private static func interactionBlockedError() -> CodexSystemAccountPromotionUserFacingError {
        CodexSystemAccountPromotionUserFacingError(
            title: L("Could not switch system account"),
            message: L("Finish the current managed account change before switching the system account."))
    }

    private func relaunchAfterFailureIfNeeded(
        shouldRelaunch: Bool,
        original: CodexSystemAccountPromotionUserFacingError) async
        -> CodexSystemAccountPromotionUserFacingError
    {
        guard shouldRelaunch else { return original }
        do {
            try await self.desktopAppController.relaunch()
            return original
        } catch {
            return CodexSystemAccountPromotionUserFacingError(
                title: original.title,
                message: "\(original.message) " +
                    "The previous Codex account remains selected, but the desktop app could not be reopened: " +
                    error.localizedDescription)
        }
    }

    private static func desktopQuitError(_ error: Error) -> CodexSystemAccountPromotionUserFacingError {
        CodexSystemAccountPromotionUserFacingError(
            title: L("Could not switch system account"),
            message: error.localizedDescription)
    }

    private static func desktopRelaunchErrorAfterSuccessfulPromotion(_ error: Error)
        -> CodexSystemAccountPromotionUserFacingError
    {
        CodexSystemAccountPromotionUserFacingError(
            title: L("Account switched; Codex could not reopen"),
            message: L("The system account was switched successfully. Reopen the Codex desktop app manually. ") +
                error.localizedDescription)
    }

    static func mapUserFacingError(_ error: Error) -> CodexSystemAccountPromotionUserFacingError {
        let title = L("Could not switch system account")

        if let error = error as? CodexAccountPromotionError {
            let message = switch error {
            case .targetManagedAccountNotFound:
                L("That account is no longer available in CodexBar. Refresh the account list and try again.")
            case .targetManagedAccountAuthMissing:
                L("CodexBar could not find saved auth for that account. Re-authenticate it and try again.")
            case .targetManagedAccountAuthUnreadable:
                L("CodexBar could not read saved auth for that account. Re-authenticate it and try again.")
            case .liveAccountUnreadable:
                L("CodexBar could not read the current system account on this Mac.")
            case .liveAccountMissingIdentityForPreservation:
                L("CodexBar could not safely preserve the current system account before switching.")
            case .liveAccountAPIKeyOnlyUnsupported:
                L("CodexBar can't replace a system account that is signed in with an API key only setup.")
            case .displacedLiveManagedAccountConflict:
                L(
                    "CodexBar found another managed account that already uses the current system account. " +
                        "Resolve the duplicate account before switching.")
            case .displacedLiveImportFailed:
                L("CodexBar could not save the current system account before switching.")
            case .managedStoreCommitFailed:
                L("CodexBar could not update managed account storage.")
            case .liveAuthSwapFailed:
                L("CodexBar could not replace the live Codex auth on this Mac.")
            }

            return CodexSystemAccountPromotionUserFacingError(title: title, message: message)
        }

        return CodexSystemAccountPromotionUserFacingError(title: title, message: error.localizedDescription)
    }
}
