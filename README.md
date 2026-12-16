# Shiftdeck

A native macOS dashboard and terminal app for rotating coding-agent subscriptions. Keep working in one agent until it reaches your cutoff, then start a fresh session with a handoff from the old one.

## Run on macOS

Requires macOS 14 or later, a Swift toolchain, and the provider apps or CLIs you want to use. Download the app and CLI from [Releases](https://github.com/nrylov/shiftdeck/releases) or build from source.

```sh
./scripts/package.sh
open dist/Shiftdeck.app
./dist/shiftdeck watch
```

The release is ad hoc signed. You can also build and sign locally with the packaging script. To explore without provider sign-ins, run `open -n dist/Shiftdeck.app --args --demo` or `./dist/shiftdeck watch --demo`.

## Continue work at a quota cutoff

1. In **Accounts**, set a stop percentage for each subscription. The initial cutoff is 85%. Sign in to each provider's CLI and refresh. You can enter usage manually if a CLI has no reading.
2. Ask the outgoing agent for a Markdown handoff. **Copy wrap-up request** produces a prompt that asks for the branch, work in progress, verification, and the first pending step.
3. From **Sessions**, pick **Continue…**, load the notes, and describe the next task. Shiftdeck recommends keeping the current account below its cutoff. Choose **Switch now** to ask for a different one or select an account yourself.
4. Open the next session and review the prompt. After the new session starts, save its link or ID in Shiftdeck so you can reopen it later.

Shiftdeck reads the available quota windows and tracks percentage points consumed per hour across observations of the same window. When choosing a new account, it weighs remaining quota, projected two-hour burn, reset proximity, and your preference order for the role. Accounts at or above their cutoff and accounts with expired or stale readings are omitted from automatic selection. An independent review can exclude the author's provider. Handoffs leave existing sessions and their history in their provider apps.

## Run agents on a headless Mac

Run the CLI on the Mac that owns the checkout and provider sign-ins. From the MacBook, open an SSH terminal on the Studio. The example uses an SSH host alias named `studio` and assumes `shiftdeck` is on the Studio’s PATH. Use a persistent terminal multiplexer for sessions that need to survive disconnects.

```sh
ssh -t studio
tmux new -As shiftdeck
shiftdeck watch
```

After quitting the dashboard with `q`, run a continuation from inside the same tmux session.

```sh
shiftdeck cutoff codex 85
shiftdeck run --from codex --switch \
  --workspace /absolute/path/to/repo \
  --title "Continue the work queue" \
  --task next-task.md --handoff handoff.md
```

The CLI opens the routed provider TUI in the current terminal. Task and handoff files are read on the Studio. Open the native app on the Studio through Screen Sharing if you want its local desktop handoffs. From the MacBook, a saved Codex Remote Control link opens the same remote thread as long as Codex can reach its registered host. Shiftdeck preserves the link's host query and leaves the host selection for new desktop sessions to the provider.

The app and TUI poll every two hours by default while they're open. For unattended polling after login, put the CLI at a durable path, then run:

```sh
./scripts/install-refresh.sh /absolute/path/to/shiftdeck
```

The launch agent checks whether a refresh is due every 15 minutes. It runs in the signed-in user's session by default and uses the provider sign-ins available there. Edit the interval in **Accounts**. To remove the job, run `launchctl bootout gui/$(id -u)/io.github.nrylov.shiftdeck.refresh` and remove `~/Library/LaunchAgents/io.github.nrylov.shiftdeck.refresh.plist`.

## Provider support

| Provider | Subscription readings | Session handoff |
| --- | --- | --- |
| Codex | ChatGPT usage via local app server | Opens a new draft in the desktop app or starts the terminal client. Reopens saved local and Remote Control thread links. |
| Claude Code | Subscription `/usage` via recent Claude Code, independently per CLI profile | Opens Claude Desktop with a prompt to paste, or starts the CLI in the selected profile. Desktop uses its own signed-in account. |
| Antigravity | `agy usage --json` with CLI v1.5.22+ | Prefills the prompt in Antigravity. Choose the workspace in the app. The CLI is available for SSH. |
| Muse Code | `muse usage --json` when the server returns an allowance | Interactive terminal |
| Grok Build | `grok usage --json` when the local client has plan data | Interactive terminal. Enable the account when you use it. |

If `~/Applications/Claude (Account 2).app` exists, Shiftdeck uses that launcher for the secondary Claude account. You can also select an app under **Accounts → Edit → Choose app…**. The launcher opens its own Code tab, where you select the workspace and paste the copied prompt.

For independent quota polling and SSH runs, use **Accounts → Claude · Secondary → Edit → Sign in via CLI** or set a separate configuration directory yourself. The built-in secondary directory is `~/.config/shiftdeck/claude-secondary`. From an SSH login:

```sh
CLAUDE_CONFIG_DIR="$HOME/.config/shiftdeck/claude-secondary" claude auth login
```

Shiftdeck delegates launch and inference to vendor clients. Check the client’s active account, plan and overage settings before running a task. It stores usage history, preferences, and the session links you save in `~/Library/Application Support/Shiftdeck`. Provider credentials and handoff documents stay with their respective clients and files. Each Mac has its own store.

- [Codex app server](https://learn.chatgpt.com/docs/app-server) and [desktop deep links](https://learn.chatgpt.com/docs/reference/commands#deep-links)
- [Claude Code command-line reference](https://code.claude.com/docs/en/cli-reference) and [configuration profiles](https://code.claude.com/docs/en/settings)
- [Antigravity quota command](https://antigravity.google/docs/cli/commands/usage/) and [desktop features](https://antigravity.google/docs/features/?app=antigravity)
- [Muse Code documentation](https://dev.meta.ai/docs/muse-code) and [Grok Build](https://x.ai/build)
