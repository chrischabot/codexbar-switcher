---
summary: "Switch Codex and Claude subscription accounts without separating local history."
read_when:
  - Setting up multiple Codex or Claude subscription accounts
  - Switching Claude Code and Claude Desktop together
  - Resuming CLI sessions after an account switch
---

# Desktop account switching

CodexBar can display usage for multiple Codex and Claude subscription accounts. Account switching changes the
credential that the provider uses for inference. Local configuration and session history remain shared.

## Switch Codex accounts

Add each Codex subscription as a managed account in **Settings > Providers > Codex**. The Codex menu displays usage
for the live system account and each managed account.

To change the inference account, select an inactive account from the **System account** menu. CodexBar performs the
following transaction:

1. Quit Codex Desktop if the app is running.
2. Preserve the displaced live account as a managed account.
3. Replace only `~/.codex/auth.json` with the selected account's authentication data.
4. Refresh account-scoped usage.
5. Reopen Codex Desktop if CodexBar quit it in step 1.

If the authentication change fails, CodexBar reopens Codex Desktop with the previous live account. If the app does
not exit within 5 seconds, CodexBar cancels the account change.

## Switch Claude accounts

Claude account switching uses two external tools:

- [`claude-swap`](https://github.com/realiti4/claude-swap) owns Claude Code credentials and provides subscription
  usage.
- [`ai-usagebar`](https://github.com/akitaonrails/ai-usagebar) owns the Claude Desktop profile transaction. It
  preserves the credential cache, browser storage, cookies, and local session history for each account.

CodexBar passes fixed argument arrays to both tools. It does not read their credential stores or invoke a shell.

### Configure Claude switching

Configure the same accounts in both tools:

1. Add each Claude Code account to `claude-swap` according to the
   [`claude-swap` documentation](https://github.com/realiti4/claude-swap#readme).
2. Sign in to the first account in Claude Desktop.
3. Capture the account with `ai-usagebar`:

   ```sh
   ai-usagebar account add personal --desktop
   ```

4. Sign in to the second account in Claude Desktop, and capture it:

   ```sh
   ai-usagebar account add work --desktop
   ```

5. Use the same `personal` and `work` labels in `claude-swap`. If the labels differ, CodexBar matches a profile only
   when its email address is unique.
6. In **Settings > Providers > Claude**, select **Read accounts from claude-swap**.
7. In the **claude-swap executable** field, enter the path to `cswap`.
8. Select **Switch Claude Desktop with Claude Code**.
9. In the **ai-usagebar executable** field, enter the path to `ai-usagebar`.

When you select **Switch account** from an inactive Claude account card, CodexBar asks for confirmation. The account
change then runs as one transaction:

1. Verify that the target Desktop profile contains credentials and browser state.
2. Record the active Desktop profile for rollback.
3. Ask `ai-usagebar` to quit Claude Desktop, merge history, switch the complete Desktop state, and reopen the app.
4. Ask `cswap` to switch Claude Code.
5. If step 4 fails, ask `ai-usagebar` to restore the previous Desktop profile.
6. Refresh Claude usage and the active-account marker.

CodexBar refuses the change if the target profile is missing, incomplete, or ambiguous. If both the Claude Code
change and Desktop rollback fail, the account card displays both errors.

## Resume CLI sessions

Codex and Claude Code support exact session resumption:

```sh
codex resume CODEX_SESSION_ID
claude --resume CLAUDE_SESSION_ID
```

Replace `CODEX_SESSION_ID` with a Codex session UUID or session name. Replace `CLAUDE_SESSION_ID` with a Claude Code
session ID.

CodexBar doesn't stop arbitrary running CLI processes during an account change. A process ID and working directory do
not identify one session reliably: a provider backend can hold several session files, and an idle CLI can hold none.
To perform a clean CLI account change, exit the CLI and record its session ID before you switch accounts. Resume the
session with the corresponding command after the menu reports the selected account as active.

Don't infer a live session ID from the most recently modified history file when several agents can use the same
working directory. An automatic CLI continuity feature must launch or register the session itself so that it can
retain an exact process-to-session mapping.
