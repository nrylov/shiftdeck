# Turnspan

<img src="Assets/AppIcon.png" alt="Turnspan app icon" width="80" height="80">

A native macOS dashboard and terminal app for rotating coding-agent subscriptions. Keep working in one agent until it reaches your cutoff, then start a fresh session with a handoff from the old one.

## Run on macOS

Requires macOS 14 or later, a Swift toolchain, and the provider apps or CLIs you want to use. Download the Apple Silicon disk image from [Releases](https://github.com/nrylov/turnspan/releases), open it, and drag Turnspan onto **Applications**. For a per-user install, open `~/Applications` in Finder (create the folder in your home directory if needed) and drag Turnspan there. The ZIP download also includes a standalone CLI.

```sh
./scripts/package.sh
open dist/Turnspan.app
./dist/turnspan watch
```

To make the drag-to-install disk image from a local build, install [uv](https://docs.astral.sh/uv/) and run `./scripts/package-dmg.sh` after `./scripts/package.sh`.

The release is ad hoc signed. You can also build and sign locally with the packaging script. To explore without provider sign-ins, run `open -n dist/Turnspan.app --args --demo` or `./dist/turnspan watch --demo`.

## Connect to a Mac Studio

Use the same Turnspan release on both Macs. Install `Turnspan.app` in Applications on the Studio, or put the release's `turnspan` executable in `~/.local/bin` there. The host helper is included in the app bundle. For a custom location, enter the absolute path to the executable under **Advanced**.

1. On the Studio, use [macOS Remote Login](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac) for the user who is already signed into the provider apps.
2. On the MacBook, confirm you can SSH into that account with a key. Verify the Studio’s host key when you first connect in Terminal. Turnspan uses the MacBook’s SSH configuration and known hosts.
3. Open Turnspan on the MacBook. Click **This Mac** in the toolbar, enter your SSH alias or `user@macstudio.local`, then click **Connect**. The same screens now show the Studio’s accounts, workspace folders, sessions, and queue. Select **Use This Mac** to switch back.

Prompts, provider commands, and updates to the dashboard run on the selected host. The Studio keeps its provider sign-ins and planner keys. Native provider windows and Terminal open on the host. In-app controls work for the same provider types as local mode. A turn running in a provider process attached to the SSH connection may end if the MacBook disconnects. An independently hosted provider session can be reopened when the connection returns.

## Compare subscriptions with Analytics

Open **Analytics** on either Mac and choose 7, 30, or 90 days. **Plan costs** stores the monthly USD amount you enter for each account. **Work per $100** divides each selected activity count by the current monthly cost prorated across the period. Cost is approximate when a plan changes mid-period.

Use **Log outcome** to credit finished implementation, review, planning, or coordination work. Tasks you mark complete in Coordinator also count. View quota windows, provider-reported token totals and cache reads, or observed additions and removals under **Trends**. Tool activity, successful checks, and detected commits give additional context. Session commits are counted when a provider tool records the commit hash or its command output confirms the commit. The separate Claude Git table reads local repositories for Claude co-author trailers and uses authored dates. Git trailers supply provider credit without identifying a subscription account. A turn or edit may represent very different effort across providers.

Turnspan reads dated local logs, including separate Claude profiles and identifiable desktop sessions. Cloud-only and missing metrics stay unavailable. Large and still-importing logs are marked **Partial**. Individual files above 128 MiB are read from the tail. Analytics stores daily aggregates in the selected host’s data directory and uses the same SSH connection in remote mode. Run `turnspan analytics --days 30` for the terminal summary or add `--json` for the report.

## Work in a project

**Workspace** is the starting view. Select a project from the sidebar to filter the session list and scope new drafts to that folder. **New session** and **Handoff** open in the main window. Go back to return to the conversation or project list, or choose **Coordinate** to open the task queue for the selected project.

Open a conversation to see messages, commands, and edits in one timeline. Expand an activity row for details. Muse sessions use their meaningful title or the first prompt when Muse only provides a generated name. Use **Rotate** on an opened queue task to start a handoff with another account and preserve its dependencies.

## Start a development session

Choose **New session** for a coding task in any project. Pick a recent project or add a folder, choose a subscription manually or use the recommended account, and enter a prompt. The account-specific **Model** dropdown includes the provider default, known or discovered models, and **Custom model…** for exact IDs. Model and effort selections apply directly when Turnspan starts the provider CLI. A desktop draft opens in the provider composer, where you can choose model and effort before sending. **Preferred** opens the conversation in Turnspan for Codex, Muse, and Antigravity CLI. The Desktop and Terminal choices still use the provider client.

The Studio CLI takes the same settings over SSH:

```sh
turnspan run --workspace /absolute/path/to/repo --account claude-a \
  --model sonnet --effort high --title "Add tests" --task task.md
```

## Delegate with the coordinator

Enter a goal and pick a project in **Coordinator**.

- **Lead agent** opens the session setup, where you choose the account, model, and effort. The lead gets the full goal along with instructions to split it into subtasks, keep a checklist, verify milestones, and maintain a checkpoint for handoff.
- **Turnspan** uses the configured planning API to propose tasks, roles, and dependencies. Edit the draft and choose **Approve & delegate** to start ready work automatically, or **Queue only** to review individual assignments. Turnspan selects subscription accounts using quota, role preferences, and current assignments. An independent review excludes the known implementation provider.

Turnspan dispatches one queued task per project while the app is running. Open the launched session from the queue and choose **Mark complete** after verifying its work. That releases any dependencies. Codex, Muse, and Antigravity CLI open in Turnspan. Claude and Grok launch in Terminal on the host.

Use **Planner settings** to select OpenAI, Anthropic, or OpenRouter and save its key in the host’s macOS Keychain. **Draft plan** sends the goal to that API and incurs API usage. The lead session and dispatched coding sessions use their selected subscription accounts.

- [OpenAI Responses API](https://platform.openai.com/docs/api-reference/responses/create)
- [Anthropic Messages API](https://platform.claude.com/docs/en/api/messages/create)
- [OpenRouter Chat Completions](https://openrouter.ai/docs/api/reference/overview)

## Continue work at a quota cutoff

1. In **Accounts**, set a stop percentage for each subscription. The initial cutoff is 85%. Sign in to each provider's CLI and refresh. You can enter usage manually if a CLI has no reading.
2. Ask the outgoing agent for a Markdown handoff. **Copy wrap-up request** produces a prompt that asks for the branch, work in progress, verification, and the first pending step.
3. From **Workspace**, pick **Handoff…** and describe the next task. Turnspan loads `.turnspan/handoff.md`, `.shiftdeck/handoff.md`, or `HANDOFF.md` from the workspace when available, and you can also load or paste notes yourself. Turnspan recommends keeping the current account below its cutoff. Choose **Switch now** to ask for a different one or select an account yourself.
4. Open the next session and review the prompt. After the new session starts, save its link or ID in Turnspan so you can reopen it later.

The subscription card and **Accounts** show the plan reported by the signed-in Codex, Claude, or Muse CLI. Use **Refresh** to check it again. When the CLI doesn’t report a plan, you can set a fallback label under **Accounts → Edit**. **Analytics → Plan costs** tracks what you pay independently.

Turnspan reads the available quota windows and tracks percentage points consumed per hour across observations of the same window. When choosing a new account, it weighs remaining quota, projected two-hour burn, reset proximity, and your preference order for the role. Accounts at or above their cutoff and accounts with expired or stale readings are omitted from automatic selection. An independent review can exclude the author's provider. Handoffs leave existing sessions and their history in their provider apps.

## Discover existing sessions

Open **Workspace** in live mode to find existing sessions and search by title, workspace or account. The regular refresh updates the local inventory alongside usage. **Scan now** refreshes the inventory by itself, as does `turnspan sessions --scan`.

- Codex lists recent threads scoped to the machine running Turnspan. On the Studio, this includes threads opened from a MacBook through Remote Control. Save a full desktop link when you want to preserve the remote-host address. Turnspan matches that bookmark to the local thread by ID.
- Claude reads session records from each account’s CLI profile and any linked desktop data directory. **Open profile** activates the linked launcher, where you can select the session by title.
- Antigravity reads the desktop and CLI conversation indexes. Desktop conversations open Antigravity, where you select the matching title. Muse lists saved sessions through its session protocol and uses the running registry to offer terminal attach. Grok uses its local session list when enabled.

Imported session metadata stays in the same local store as your bookmarks. Discovery reads IDs, titles, workspace paths and timestamps from provider listings or indexes.

## Work in the session view

Choose **Workspace → Open in Turnspan** to open a conversation in the main window. **Back** returns to your previous view with the same search and filters. The expandable **Plan** panel follows the agent’s checklist and active work above the message composer. The **Activity** button shows additional tool and subagent records. Codex, Muse, Antigravity CLI, and Grok stream live updates when connected. Local Claude and desktop session views refresh from available provider records. Use the search menu in the conversation to find messages and tool activity in the loaded history or copy the loaded conversation. Active in-app connections and drafts survive navigation while Turnspan is running.

- **Codex.** Choose **Turnspan** under **Open in** for a new session, or **Control here** on an existing thread. Send, steer, interrupt, and decide supported command and file approvals from the conversation. Turnspan connects to the local Codex daemon when available. A thread owned by a separate app-server process may require releasing it in that client first. **Queue follow-up** remains available where Codex accepts it.
- **Antigravity CLI.** Choose **Turnspan** to start an ACP session, or **Control here** to resume a saved CLI conversation after exiting it in the original terminal. Stream replies, stop the turn, and decide tool permissions. Desktop conversations link back to Antigravity.
- **Claude.** Send follow-ups to a Cloud or Remote Control session when Turnspan can identify its provider session ID. The CLI profile must match the account. Local desktop sessions and approvals use the native app.
- **Grok.** Open or resume a CLI conversation using **Turnspan** or **Control here**. Use the in-app composer, tool approvals and stop control. Image attachments are available when the server advertises them.

Use `turnspan inspect ID` in an SSH shell to see activity, or add `--messages` for recent transcript text.

- [Codex App Server](https://learn.chatgpt.com/docs/app-server)
- [Antigravity Agent Client Protocol](https://antigravity.google/docs/ide/extensions/acp/)

## Work with Muse inside Turnspan

Choose Muse under **New session** and leave **Open in** on **Preferred**, or choose **Turnspan**. Review the draft and send it from the in-app chat. It streams replies, formats Markdown, displays tool activity and subagents, and offers one-time approval, input, image attachments, queue, steer, and stop controls. Open the session menu to rename the session, configure a goal, or compact context. Expand the queue to reclaim a pending message or remove it. The Activity sidebar shows context usage, subagents, and background task controls. Replies can include headings, lists, tables, links, and code blocks with a copy button. The original Muse sandbox and approval policy still apply.

For a previous Muse session, choose **Workspace → Open in Turnspan**. You can read the transcript immediately and use **Resume here** to connect to the same session. If Muse was started in a terminal-only mode, exit that terminal session first so the saved session becomes available to resume. An attachable native session can remain open in another client. Going back to the session list keeps its connection open while Turnspan is running.

- [Muse Code session protocol](https://dev.meta.ai/docs/muse-code)
- [Muse session hosting and attachment](https://dev.meta.ai/docs/muse-code/changelog)

## Run agents on a headless Mac

Run the CLI on the Mac that owns the checkout and provider sign-ins. From the MacBook, open an SSH terminal on the Studio. The example uses an SSH host alias named `studio` and assumes `turnspan` is on the Studio’s PATH. Use a persistent terminal multiplexer for sessions that need to survive disconnects.

```sh
ssh -t studio
tmux new -As turnspan
turnspan watch
```

After quitting the dashboard with `q`, run a continuation from inside the same tmux session.

```sh
turnspan cutoff codex 85
turnspan run --from codex --switch \
  --workspace /absolute/path/to/repo \
  --title "Continue the work queue" \
  --task next-task.md --handoff handoff.md
```

The CLI opens the routed provider TUI in the current terminal. Task and handoff files are read on the Studio. Open the native app on the Studio through Screen Sharing if you want its local desktop handoffs. From the MacBook, a saved Codex Remote Control link opens the same remote thread as long as Codex can reach its registered host. Turnspan preserves the link's host query and leaves the host selection for new desktop sessions to the provider.

The app and TUI refresh quota and recent sessions every two hours by default while they're open. For unattended polling after login, put the CLI at a durable path, then run:

```sh
./scripts/install-refresh.sh /absolute/path/to/turnspan
```

The launch agent checks whether a refresh is due every 15 minutes. It runs in the signed-in user's session by default and uses the provider sign-ins available there. Edit the interval in **Accounts**. To remove the job, run `launchctl bootout gui/$(id -u)/io.github.nrylov.shiftdeck.refresh` and remove `~/Library/LaunchAgents/io.github.nrylov.shiftdeck.refresh.plist`.

## Provider support

| Provider | Subscription readings | Session handoff |
| --- | --- | --- |
| Codex | ChatGPT usage via local app server | Opens a new draft in the desktop app or starts the terminal client. Reopens saved local and Remote Control thread links. |
| Claude Code | Subscription `/usage` via recent Claude Code, independently per CLI profile | Prefills a draft in Claude Desktop, or starts the CLI in the selected profile. Separate desktop launchers open their own profile with the prompt on the clipboard. |
| Antigravity | `agy usage --json` with CLI v1.5.22+ | Prefills the prompt in Antigravity. Choose the workspace in the app. The CLI is available for SSH. |
| Muse Code | `muse usage --json` when the server returns an allowance | Interactive terminal |
| Grok Build | `grok usage --json` when the local client has plan data | Interactive terminal. Enable the account when you use it. |

### Add or connect an account

Open **Accounts → Discover installed** to pick up clients already on the selected Mac. Open **Add account** to set up any supported provider. Use **Setup guide** to install a missing client, then **Open provider sign-in** to launch that provider’s official CLI sign-in. Use **Check setup** after you finish in the browser or Terminal.

Choose **Another Codex account** or **Another Claude Code account** when you need multiple subscriptions for the same provider. Turnspan suggests a separate CLI profile directory. You can also select a directory you already use. Codex uses `CODEX_HOME` and Claude Code uses `CLAUDE_CONFIG_DIR`. Sign into the account that belongs to that profile. Turnspan routes the extra Codex profile through its CLI or the in-app session view. Antigravity, Muse, and Grok use the local provider’s active sign-in.

To pair a separate Claude Desktop launcher with a profile, open **Provider settings** while editing that account. Choose the launcher and set its desktop data folder, typically an Application Support directory containing `claude-code-sessions`. For a discovered profile without a matching launcher, you can choose one manually. The CLI profile can be signed in separately for quota monitoring and CLI sessions.

- [Claude Code command-line reference](https://code.claude.com/docs/en/cli-reference), [configuration profiles](https://code.claude.com/docs/en/settings), and [desktop deep links](https://support.claude.com/en/articles/14729294-open-claude-desktop-with-a-link), and [sending Cloud and Remote Control follow-ups](https://code.claude.com/docs/en/claude-code-on-the-web#send-follow-ups-from-the-cli)
- [Antigravity quota command](https://antigravity.google/docs/cli/commands/usage/) and [desktop features](https://antigravity.google/docs/features/?app=antigravity)
- [Muse Code documentation](https://dev.meta.ai/docs/muse-code) and [Grok Build](https://x.ai/build)
