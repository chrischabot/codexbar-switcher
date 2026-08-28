import AppKit
import CodexBarCore

extension StatusItemController {
    @objc func addClaudeSwapAccountFromMenu(_ sender: NSMenuItem) {
        Task { @MainActor [weak self] in
            await self?.runClaudeSwapAddFlowFromSettings()
        }
    }

    func runClaudeSwapAddFlowFromSettings() async {
        guard self.loginTask == nil else {
            self.loginLogger.info("Claude account add ignored: login already in-flight")
            return
        }
        guard self.settings.claudeSwapEnabled,
              !self.settings.claudeSwapExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            self.presentLoginAlert(
                title: L("claude-swap is not configured"),
                message: L("Enable claude-swap and set its executable path in Claude settings first."))
            return
        }
        guard let alias = self.promptForClaudeSwapAccountAlias() else { return }

        let executablePath = self.settings.claudeSwapExecutablePath
        self.loginTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.activeLoginProvider = nil
                self.loginTask = nil
            }
            self.activeLoginProvider = .claude
            self.loginPhase = .requesting
            self.loginLogger.info("Starting managed Claude account login")

            guard await self.runClaudeLoginFlow() else { return }
            do {
                try await ClaudeSwapAccountReader.addCurrentAccount(
                    executablePath: executablePath,
                    alias: alias)
                await ProviderInteractionContext.$current.withValue(.userInitiated) {
                    await self.store.refreshProvider(.claude, allowDisabled: true)
                }
                self.loginLogger.info("Added Claude account to claude-swap", metadata: ["alias": alias])
            } catch {
                self.presentLoginAlert(
                    title: L("Could not save Claude account"),
                    message: String(
                        format: L("Claude Code signed in, but claude-swap could not save the account:\n\n%@"),
                        error.localizedDescription))
            }
        }
        await self.loginTask?.value
    }

    private func promptForClaudeSwapAccountAlias() -> String? {
        let suggestedAlias = self.store.claudeSwapAccountSnapshots.isEmpty ? L("Personal") : L("Work")
        let field = NSTextField(string: suggestedAlias)
        field.placeholderString = L("Personal or Work")
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)

        let alert = NSAlert()
        alert.messageText = L("Add Claude account")
        alert.informativeText = L(
            "Give this account a label. Next, Claude Code will open its browser login; after sign-in, " +
                "CodexBar will save the account in claude-swap.")
        alert.alertStyle = .informational
        alert.accessoryView = field
        alert.addButton(withTitle: L("Continue"))
        alert.addButton(withTitle: L("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let alias = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !alias.isEmpty else {
            self.presentLoginAlert(title: L("Label required"), message: L("Enter Personal, Work, or another label."))
            return nil
        }
        return alias
    }

    func addClaudeSwapMenuCards(
        to menu: NSMenu,
        captureMenu: NSMenu,
        context: MenuCardContext)
    {
        let accounts = self.store.claudeSwapAccountSnapshots
        let plan = self.compactAccountPlan(for: .claude, accounts: accounts)
        guard plan.usesCompactLayout else {
            self.addStackedClaudeSwapMenuCards(accounts: accounts, to: menu, captureMenu: captureMenu, context: context)
            return
        }
        self.addCompactAccountMenuRows(
            CompactAccountMenuRendering(
                plan: plan,
                accounts: accounts,
                idPrefix: "claudeSwap",
                cardModel: { [weak self] account in
                    self?.claudeSwapCardModel(for: account)
                },
                planAction: { [weak self] account in
                    self?.claudeSwapAccountSwitchAction(account, menu: captureMenu)
                }),
            to: menu,
            captureMenu: captureMenu,
            context: context)
    }

    private func addStackedClaudeSwapMenuCards(
        accounts: [ProviderAccountUsageSnapshot],
        to menu: NSMenu,
        captureMenu: NSMenu,
        context: MenuCardContext)
    {
        let cardRows = accounts.compactMap { account ->
            (account: ProviderAccountUsageSnapshot, model: UsageMenuCardView.Model)? in
            guard let model = self.claudeSwapCardModel(for: account) else { return nil }
            return (account, model)
        }
        self.addStackedMenuCards(
            cardRows.map(\.model),
            to: menu,
            context: context,
            planAction: { [weak self] index in
                guard cardRows.indices.contains(index) else { return nil }
                return self?.claudeSwapAccountSwitchAction(cardRows[index].account, menu: captureMenu)
            })
    }

    private func claudeSwapCardModel(for account: ProviderAccountUsageSnapshot) -> UsageMenuCardView.Model? {
        self.menuCardModel(
            for: .claude,
            snapshotOverride: account.snapshot,
            errorOverride: ClaudeSwapAccountProjection.displayError(
                accountError: account.error,
                adapterError: self.store.claudeSwapLastError,
                switchError: self.store.claudeSwapTransientState.lastErrorAccountID == account.id
                    ? self.store.claudeSwapTransientState.lastError
                    : nil),
            forceOverrideCard: account.snapshot == nil,
            accountOverride: AccountInfo(
                email: account.displayLabel,
                plan: nil),
            planOverride: self.claudeSwapAccountActionLabel(account),
            sourceLabelOverride: ClaudeSwapAccountProjection.sourceLabel)
    }

    private func claudeSwapAccountActionLabel(_ account: ProviderAccountUsageSnapshot) -> String? {
        if account.isActive {
            return L("Active")
        }
        if self.store.claudeSwapTransientState.switchingAccountID == account.id {
            return L("Loading…")
        }
        guard self.store.claudeSwapTransientState.task == nil, account.canActivate else { return nil }
        return L("Switch Account...")
    }

    private func claudeSwapAccountSwitchAction(
        _ account: ProviderAccountUsageSnapshot,
        menu: NSMenu)
        -> (() -> Void)?
    {
        guard self.store.claudeSwapTransientState.task == nil, account.canActivate else { return nil }
        let accountID = account.id
        return { [weak self, weak menu] in
            guard let self else { return }
            self.advanceMenuInteraction(for: menu)
            guard self.confirmClaudeDesktopAccountSwitchIfNeeded() else { return }
            self.store.switchClaudeSwapAccount(accountID)
        }
    }

    private func confirmClaudeDesktopAccountSwitchIfNeeded() -> Bool {
        guard self.settings.claudeDesktopSwitchEnabled else { return true }
        let alert = NSAlert()
        alert.messageText = L("Switch Claude Code and Claude Desktop?")
        alert.informativeText = L(
            "Claude Desktop will quit while its saved account state is switched, local history is merged, " +
                "and the app is reopened. If Claude Code cannot switch, CodexBar will restore the previous " +
                "Desktop account.")
        alert.alertStyle = .informational
        alert.addButton(withTitle: L("Switch Account"))
        alert.addButton(withTitle: L("Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
