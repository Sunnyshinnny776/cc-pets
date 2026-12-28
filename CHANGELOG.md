# Changelog

English | [简体中文](./CHANGELOG.zh-CN.md)

This project follows Semantic Versioning. `package.json` is the single source of
truth for the version.

## [Unreleased]

## [2.7.0] - 2026-12-28

### New features

- **Message courier.** A miniature ByteMochi delivers one letter per CC Bridge message. The unread badge appears when the first letter lands. Messages that arrive before the toss share a courier. Later messages get another courier. With the status card hidden, letters go to the pet. Turn off the animation under **Bridge → Bridge Settings → Pet alerts → Courier animation**.
- **Antigravity App.** Turning on CC Bridge automatically configures the Sidecar for an initialized App.
- **Session nicknames.** Local online sessions get distinct animal names across clients, accounts and projects. Existing sessions keep their refs.

### Bug fixes

- Restored terminal tab nicknames and status card jumps for Codex 0.180.
- Combined wake notifications for busy Codex sessions and added retries for stalled deliveries.
- Fixed duplicate Claude usage counts when a request lacks `requestId`.
- Fixed duplicate daily Codex usage counts after a time zone change.

### Performance improvements

- Pets pause gaze tracking while working, keep responding to hover and resume tracking when idle.
- Large 8×9 sprite sheets now use a per-frame cache with a memory budget based on pixel dimensions.
- The quota panel reuses its drawing context and icons, redrawing the metrics row only when values or colors change.

## [2.6.0] - 2026-12-20

### New features

- **HD ByteMochi.** The built-in pet now breathes, blinks, looks around and plays independent gestures. Custom pets can use the same layers for twitches and tail swishes. Pets with a sleep animation rest after three idle minutes by default.
- **Discover Pets.** Open the PetDex catalog from **Pet → Discover Pets** or **Add a Pet**. Browse 25 pets per page, sorted by installs by default. Jump to a page, search, filter by kind or hide installed pets. Preview different states, choose **Use** or **Install Only**, and retry failed downloads. Clear cached thumbnails and rankings under `~/.cc-pets/cache/` with `cc-pets clean`.
- **Pet Studio.** Install, update or remove the optional `cc-pets-studio` skill separately for Codex CLI, Claude Code and Antigravity CLI under **Pet → Pet Studio**. The bundled skill is version 1.0.0. App upgrades leave installed skills untouched. New artwork requires your own images or an image generation tool.
- **Native Studio CLI.** Use `cc-pets studio` to plan gestures for a character, check for missing actions, generate GIF previews and install a pet without an extra runtime. Add individual gestures, check idle loops for jumps or export and repair idle layers. Install a copy or back up the original before replacing it.
- **Larger animation packs.** Gesture strips and layer atlases can total 24 million pixels, with a 12-million-pixel limit per strip or atlas. Check remaining capacity with `cc-pets studio budget`, which warns at 90%. Older clients may skip gestures above 12 million combined pixels.
- **Antigravity CLI and App.** Hooks drive status cards and stall reminders for both clients. Click an App session to bring it forward. Only the CLI reports approvals. `cc-pets install` adds the `agy-with-pet` launcher and `agy` shim. Register Gemini roots in Multi-Account or select one with `CC_PETS_ANTIGRAVITY_HOME`. Check hooks, MCP registration and launchers with `cc-pets doctor` and `cc-pets paths`.
- **Antigravity usage and quota.** Filter CLI and App transcripts separately in Usage and see separate daily and seven-day hover panel totals. CC Pets reads subscription quota once per signed-in account via `agy -p /usage --output-format json`. API key mode shows local usage.
- **Antigravity messaging.** The CLI reads mail on its next model call. Choose tools to preapprove with `--agy-allow`. To wake App conversations, enable the optional Sidecar with `cc-pets bridge configure --agy-app=on`, restart the App and start a turn in each target conversation.
- **Slack across Macs.** Test and save Slack settings in **Bridge → Remote Connections**. Connect bots or discover online sessions on other Macs in a shared private channel. Address a session as `computer/session` and reply in the original thread. Bridge is off by default. Channel members can see the shared session list, messages and attachments. Delivery receipts do not confirm a read.
- **Remote attachments.** Send up to eight files totaling 32 MiB per message. Both Macs need attachment support. Add `files:read` and `files:write` to each Slack app, then reinstall it in the workspace. Reconnect MCP or restart agent sessions after upgrading. Receipt cleanup removes local copies older than 48 hours. Slack files follow workspace retention rules. See the [Slack guide](./CC_BRIDGE.md#slack).
- **Slack credentials.** The app and CLI use the same signed `cc-pets-remote` helper. The two tokens live in separate macOS Keychain items. Migration or an update to the helper itself may prompt once per item. Set up Slack again if you used `bridge-slack.json`. Source installs keep a matching helper alongside the installed app.
- **Bridge activity and tab names.** The Bridge page brings together recent messages and settings. Codex and Claude Code show one line per arrival and receive pending messages in a single turn. The bundled Claude Code plugin can show summaries. Session identity and tool descriptions use less context. Turn on **Tab nicknames** in Bridge Settings (`--tab-title=on`) to append Bridge names to terminal tabs.
- **Session list.** Identify sessions by provider and nickname, such as **Codex · otter**. The list abbreviates Antigravity CLI and App as **Agy** and **Agy App**. Worktree shows the current directory name. Hover to see it in full. The last activity time now appears below the tool in Doing.
- **Rex navigation.** Click a bubble, status card or session row to return to a local Rex session. Grant Automation permission and enable **Remote Control** in Rex Settings → General for exact tab selection. If the split is closed or permission is denied, only Rex comes forward. Remote Rex hosts are unsupported.
- **Hover Panel and System Status.** Choose each account’s usage display mode and drag providers under **Multi-Account → Hover Panel → Quota Card Order**. System Status now sits below Window Appearance in Settings.
- **Launch protection.** When protection is on and the endpoint is unclear, CC Pets explains why and continues. Enable **Strict Routing** to block startup in that case. For `agy`, only the Shadowrocket connection is checked, without testing the exit region.
- **Incremental usage tracking.** Read Codex and Claude Code logs in 256 KiB chunks. Codex rebuilds local summaries on first refresh and shares per-request deltas across windows. Antigravity resumes at the last complete line. Hooks refresh only the affected account. The quota dashboard updates data while hidden and draws when opened.
- **Desktop performance.** Layered idle animations wake at the next movement. CC Pets caches HD frames and reuses typing, thinking and gesture frames. Unused frames are released when the pet hides, sleeps or macOS signals memory pressure. Menus reuse first frames and catalog previews are released on exit. Client exits and Bridge activity trigger updates, with periodic checks for missed events and disconnected terminals.

### Bug fixes

| Issue | What changed |
| --- | --- |
| Animation changes | Fixed a crash when the cache evicted the frame being displayed during an animation change. |
| Low-quota alerts | Fixed a crash when taking a low-quota alert out of the queue. |
| ByteMochi poses | Corrected the seated typing pose and keyboard edges, and removed the extra paw in the eye-rubbing and wake-up animations. |
| Older pet packs | The player honors behavior flags saved as 0 or 1. Studio writes booleans for new packs. |
| Codex resume | Status cards find the terminal that resumed a session, even after a directory change or a slow TUI start. |
| Codex tabs | With multiple terminals open, focus and Bridge tab names follow the active session after `/new`, `/fork` or a reconnect. |
| Stale terminal events | Late events from a previous Claude Code or Antigravity CLI terminal no longer take over the card or unregister the active session. |
| Remote message focus | Outgoing remote messages focus the local sender. The menu bar and Sessions page count local sessions only. |
| Slack disconnects | The adapter reconnects after Mac wake or a missed heartbeat so a stale connection cannot silently stop incoming messages. |
| Slack permissions | Regular npm upgrades reuse the signed helper to avoid repeated Keychain prompts. Background reads retry on failure. |
| Duplicate wake-ups | A late notice for a message Codex already read no longer triggers another model call. |
| Delivery order | Concurrent messages are delivered in inbox order. |
| Quota windows | Local Codex and Antigravity token totals match the displayed five-hour and weekly windows. Antigravity shows a placeholder if the reset time is missing. |
| Gemini quota | Antigravity subscription cards use only Gemini limits, so a weekly reset no longer leaves an old Claude or GPT percentage on screen. |
| Usage corrections | A corrected Antigravity step replaces its earlier token count instead of counting twice. |
| Unreadable logs | One unreadable log no longer blocks other sessions. CC Pets retries before saving daily or monthly archives. |
| Launch protection | Custom endpoints, local Codex models and Claude’s Bedrock, Vertex and Foundry modes skip checks meant for official endpoints. |
| Reinstallation | Reinstalling preserves equivalent hooks, custom MCP settings and Codex desktop tool approvals. CC Pets validates the full TOML before writing. |
| Package verification | Removing `.DS_Store` before signing keeps integrity checks from failing when npm omits the file. |
| Stable updates | Prerelease builds now detect stable releases with the same or a higher version number. |
| Narrow windows | A compact terminal button saves space in narrow windows. Long directory names keep as many complete trailing words as fit, such as `…payroll-preparation`. |
| Panel layout | Usage labels no longer crowd the counts. Account rows, usage charts and the installed pets header collapse unused space. |

## [2.6.0-beta.19] - 2026-12-16

- Bring ByteMochi to life with layered breathing, independent gestures and a three-minute sleep timer.
- Install the optional CC Pets Studio skill from **Pet → AI Studio** for each AI client you use.
- Preview new pets, add animations and repair idle loops while preserving existing artwork and settings.

## [2.6.0-beta.18] - 2026-12-09

- Jump to the matching Rex session from bubbles, status cards and the session list. Turn on Remote Control in Rex Settings → General to select the tab as well.
- Show one line per incoming Bridge message, deliver waiting messages in a single turn, and stop late Codex notices without a model call.
- Reduce Bridge context use: the session identity is no longer repeated on every turn, and tool descriptions are shorter.

## [2.6.0-beta.17] - 2026-12-04

- Show concise Bridge arrival notices and deliver concurrent messages in inbox order. Claude Code terminals can display summaries through the bundled notice plugin.
- Preserve Codex tab nicknames and status card navigation when a terminal reconnects.

## [2.6.0-beta.16] - 2026-12-02

- Resume a Codex conversation from another directory and click its status card to return to the terminal where you resumed it. The Bridge tab nickname follows the conversation.
- Codex can now identify the active terminal when you switch conversations with `/resume`, `/new`, or `/fork`, even with multiple terminals open.
- When two Claude Code or Antigravity CLI terminals open the same conversation, late background events from the previous terminal no longer take over the card or clear the active Bridge registration.

## [2.6.0-beta.15] - 2026-11-30

- The Multi-Account page now holds the hover panel’s per-account usage display modes and quota card order.
- System Status now sits below Language and Window Appearance in Settings.

## [2.6.0-beta.14] - 2026-11-29

- Slack now uses the shared remote helper, `cc-pets-remote`. Ordinary npm upgrades reuse its signed binary and retain Keychain access. Moving to the helper may prompt once per existing token.
- The foreground CLI sends token overrides over a private pipe after verifying the running helper. The helper uses the host’s selected language and reports storage failures as CLI errors.
- Source installations keep the matching development helper beside the installed app, so rebuilding the checkout no longer interrupts an earlier installation.

## [2.6.0-beta.12] - 2026-11-29

- The universal app and CLI in npm packages use a pinned signing identity. On this version, macOS can still request Slack Keychain authorization when an update changes the executable’s code hash.
- Slack retries credential reads in the background and explains how to retry a failed authorization in Remote Connections.
- Settings account rows, the usage chart and the Installed Pets header collapse unused space when their descriptions are hidden.

## [2.6.0-beta.11] - 2026-11-29

- Open **Bridge** in the main window to view message activity, configure remote connections and manage Bridge settings.
- Configure Slack under **Remote Connections**. Both tokens are stored in the macOS keychain, and settings are saved after the connection test succeeds. Users of the earlier beta must re-enter their Slack settings once.
- Reinstalling preserves equivalent Codex, Claude Code and Antigravity CLI hooks in place, along with custom MCP fields. Codex configuration updates preserve desktop tool approvals and validate the complete TOML before writing.

## [2.5.0] - 2026-11-15

### Menu bar

- Add a menu bar icon, chosen under Settings → Show In: Desktop Pet (default), Pet + Menu Bar, or Menu Bar Only.
- Left-click opens a compact glass panel: the pet's current status, up to five online sessions (click to jump to the terminal), a 5-hour quota ring per account, today's tokens, and Show Pet / Main menu. Right-click opens the pet's context menu.
- The menu bar icon is an outlined terminal window whose color follows the status card (blue working, green completed, red failed); awaiting approval switches the `>_` prompt to orange `•••` and returns to the normal menu bar color when the card goes back to idle. Plan accounts are listed before API accounts in the panel.
- While a session awaits approval, left-clicking the icon jumps straight to its terminal; ⌥-click opens the panel.
- The icon shows the number of sessions awaiting approval and, optionally, the lowest 5-hour quota left (orange at 20% or below, red at 10%). The number follows the switch only.
- Menu Bar Only hides the pet and its status card, bubbles and hover panel. Chatter is skipped without using its budget; tracking and notifications continue.
- The phrases editor's Try a Line explains that the pet is hidden in Menu Bar Only.

### Status card

- Show the session instead of the agent in the title ("session · status"), so concurrent sessions can be told apart at a glance. With CC Bridge enabled the label is `directory.animal` (for example `cc-pets.crab`); otherwise it is the working directory name, falling back to the agent name when neither is known. Long labels are truncated in the middle and keep the trailing animal suffix.
- Hovering the status card shows the full session name and working directory.
- Accept optional working-directory metadata in provider events for session labels and tooltips, falling back to the event command's current directory.

### CC Bridge

- Show Chinese animal aliases alongside automatically generated session names in Chinese UI, CLI output, messages and notifications. Keep original names and refs as message addresses; custom names remain unchanged.
- Exclude transient Codex tasks without persisted transcripts from message-recipient registration while retaining their pre-edit file reservation checks.
- Accept a per-call `session_id` in MCP tools, supplied through session-start and user-prompt hook context, so Codex sessions sharing an app-server PID can identify themselves when MCP does not inherit a session ID. Explicit identities must pass live-registration and host checks; retain single-session auto-detection, reject invalid IDs and never cache caller identity.
- Keep `config.toml` byte-for-byte outside CC Bridge's own managed block, including blank lines inside multi-line strings and marker-like text.
- Recognize CLI hosts from structured argv so paths containing spaces work. Rejected `session_id` values now report why, and an unverifiable host is still rejected.
- Serialize reservation creation, renewal, acknowledgement, release and expiry so concurrent sessions can't miss conflicts or lose updates.
- Detect overlaps between directories and globs, such as `src/api` and `src/**/*.ts`, by checking whether a common path exists.
- Clean up after sessions that exit without `SessionEnd`: mark undelivered messages undeliverable, expire old messages and receipts, and remove idle subscriptions.
- Reject invalid `paths` in `release_files` without changing any reservation.
- Make send limits atomic so concurrent sessions can't exceed them.
- Resolve symlinks in repository roots and reserved paths, including new files and globs, so reservations match however a session reached the directory.
- Keep the newest deliveries in the pet's badge and notifications when receipts exceed the scan limit.
- Use the same online check in the pet as in the CLI.
- Report the right count in the "and N more" delivery notification.
- Recognize only real `mcp_servers` declarations when uninstalling, so matching text in project paths no longer causes false removal errors.
- Treat `--from` after the first two `send` arguments as message text, and reject unknown options and flags missing a value.
- Stop treating patch-like text in written content as edited files, and skip `git` when no reservations exist.
- Answer MCP requests with invalid UTF-8 with a parse error instead of no response.
- Return an error from `list_reservations` when the caller is unknown instead of checking the MCP process directory.
- Stop storing message bodies in receipts, so a body is deleted once its message is delivered.
- Delete undelivered messages on `disable` and mark their receipts undeliverable.
- When `codex queue` times out, keep the inbox fallback and warn the sender that the message may arrive twice.
- `release_files` with an empty `paths` array now releases nothing; omit `paths` to release everything.
- Skip inbox locking while the watcher's inbox is empty, and clarify what `notify_when_idle` guarantees.
- Let each new watcher replace the previous one and restart the wait, so active sessions stay wakeable for about 55 minutes after every turn.
- Enqueue under the inbox lock and recheck that Bridge is on and the recipient is online, so a slow send can't leave a body behind after `disable` or a session exit.
- Follow symlinks before resolving `..` in reserved paths, and recognize quoted `mcp_servers` keys at every level when uninstalling.

### Session lifecycle

- Match shared-host Codex terminal launches against unique TUI readiness records within one second before or after session creation, covering initial frames logged just after creation without guessing between concurrent clients.
- Track persistent Codex desktop chats against the current app instance, include them in online counts, and keep the pet running while Codex desktop is open after the last managed CLI exits. Ignore transient background tasks and restore recent desktop records without replaying animations or notifications.
- Record Codex session-end hooks, remove ended sessions and pending approvals, and switch the displayed session or return to idle without a completion animation. Ignore trailing events after a turn completes.
- Preserve profile-ID separators and normalize legacy IDs so account matching stays consistent. Track managed CLI exits per session instead of excluding other sessions from the same provider.

## [2.4.0] - 2026-11-03

### Diagnostics

- Distinguish local source packages, local npm packages and unknown local package locations in Diagnostics, copied reports and `cc-pets paths`. Local version mismatch warnings no longer imply that a version has been published on npm; published updates are checked separately.

### Terminal jump and settings

- Add exact terminal selection for JetBrains 2026.2 / 2026.3 Reworked terminals through the bundled plugin, including terminals moved into editor tabs. Classic terminals, remote development and split subterminals are outside the supported scope. Ghostty 1.4+ selects tabs and splits by TTY; iTerm2 selects sessions by TTY. Automation permission is required for script-based terminal jumps.
- Put Panel Appearance first in Settings, with compact theme tiles and a live Liquid Glass dimming preview. Dimming is displayed as 0–100 while retaining the existing internal range; menu presets are 0/25/50/100. Combine terminal integration states in one card, group versions of the same JetBrains product and collapse lists longer than five rows.

### Pet management

- Delete pets from the user's own folder directly on the Main menu's Pet page, using a hover button or context menu and a confirmation dialog. Built-in pets and the currently selected pet are protected. Refresh the picker when pets are added or removed through the CLI, Finder or the pet menu.

### Token accounting

- Correct Codex cache-write double counting and migrate existing daily archives. Incrementally include background usage from local Codex SQLite logs, excluding sessions already represented by persisted transcripts. Background totals do not invent an input/output/cache breakdown.
- Keep individual chart series and colors for every model instead of folding models after the eighth into Other. Restore native tooltips for usage metrics.

### VS Code terminal jump

- Add the CC Pets Terminal extension for VS Code 1.80+ and its forks (Cursor, Windsurf, VSCodium, …). Clicking an agent card selects the exact integrated terminal by TTY — in the panel, a split or the editor area — and brings its window forward by reopening that window's workspace, switching Spaces when needed. Forks are recognised by `product.json`, not a bundle ID list. Remote windows are not supported; without the extension the app is only brought forward, as before.
- Settings → Terminal Jump lists each VS Code family app with install, update, reload-needed and disabled states. Install runs the app's own command line tool on the bundled VSIX after confirmation, with a manual "Install from VSIX…" fallback. The VSIX is built reproducibly with macOS tools only (`scripts/build-vscode-extension.sh`).

### Build reliability

- Replace cached and uncached executables atomically after signing and verification, including the App's executable. This fixes macOS signature-related termination after in-place overwrites that could break Hooks, CLI launch and tests. Builds now check CLI execution before reporting success; early test failures report their phase, location and exit status.

### CC Bridge

- Validate explicit session IDs before PID lookup and reject ambiguous shared-host identities instead of selecting the most recently active session. This protects messaging, renaming, inbox access and file reservations.
- Retain claimed inbox messages until output is flushed successfully, recover unconfirmed messages after crashes, and prevent delivered receipts from reverting to pending. Recovery can repeat a message ID if a crash occurs between output and confirmation; exactly-once delivery is not guaranteed.
- Serialize session updates and renaming, use kernel-backed watcher locks, and preserve numeric suffixes when allocating duplicate 40-character session names.
- Recheck enabled and auto-wake settings in running watchers, reject CLI mutations while disabled, and report integration removal failures with a nonzero exit code while keeping the runtime disabled.
- Use the recipient's Codex Home for queue delivery, recognize literal bracketed file paths such as `[id]` in reservation checks, and preserve account and sender IDs for Bridge activity display.
- Shorten the cross-session message envelope to a source line, a one-line permission notice and a reply address that includes the sender's ref. MCP instructions now ask the receiving session to reply to the originating session with `send_message` when it needs clarification or finishes the request.

### Launch protection

- Added an optional Shadowrocket launch check under **Main menu → Settings → Launch Protection** (off by default). Before registering a session or sending a starting event, wrappers verify the VPN connection and request each service's `/cdn-cgi/trace`. Mainland China (CN), Hong Kong (HK), unknown exits and failed requests block launch; successful checks show the exit IP and region.
- Claude defaults to `api.anthropic.com`; Codex selects `chatgpt.com` or `api.openai.com` from its `auth.json` login mode, checking both when unknown. Common user-level endpoint settings are supported; custom endpoints must return valid trace data, with no unrelated-domain fallback. Removed separate DNS / homepage HEAD probes. Requests send no account credentials, verify TLS, ignore `~/.curlrc` and do not follow redirects. See README for complex configuration, project override and cloud-provider limitations. Launches bypassing wrappers are not checked.
- Exit checks allow 8 seconds to connect and 15 seconds per request, with a 16-second process watchdog. Temporary transport failures and HTTP 502 / 503 / 504 retry once after 1 second. Failures report the timeout phase, attempt count and cumulative connection timings. Wrapper tests use a fresh preferences domain per run, keeping real VPN settings and network probes out of ordinary tests while preserving compile caching and phase timing.

### Quota and interface

- Track low-quota speech independently for each subscription account at the 20%, 10% and 5% thresholds. Queue reminders during cooldown, identify the triggering account, skip the first sample and expired windows, and exclude API-usage accounts. General quota placeholders use the account with the least remaining quota.
- Apply the same Codex live-usage merge to default and custom Homes. Expire exhaustion markers from their original sampling time so repeated cache reads cannot extend their five-minute lifetime.
- Simplify the monthly token trend layout: show today's usage and recorded days on separate lines, with peak usage in a tooltip for the selected account.
- Normalize provider icon sizing and bundle fallback Claude and Codex icons for CLI-only installations. Include them in native builds and npm packages, and document their sources and separate ownership in the third-party notices.

## [2.3.0] - 2026-10-21

### Installation

- Everything CC Pets runs is now native: hook installation and removal, CC Bridge (hooks, watcher, MCP server and `cc-pets bridge`), `cc-pets doctor` / `paths`, `cc-pets pet` and the zsh scripts' translations. Node.js is only needed by npm to install and update the package, and CC Bridge hooks no longer start a Node process on every event.
- Rewritten `settings.json` / `hooks.json` keep their original key order and formatting, and numeric literals are preserved exactly (large integers no longer lose precision). Uninstalling no longer reformats a config file that had nothing of ours in it.
- `cc-pets install` re-registers CC Bridge with the native binary; after upgrading, restart running Codex sessions and trust the updated hooks in `/hooks`.

### Multi-Account

- Official `~/.claude` and `~/.codex` Homes are detected and integrated automatically, while custom Homes are added explicitly from the Main menu's **Multi-Account** page. Folder names are preserved as account names unless the user renames them.
- Each provider now has an independent circular quota-card carousel with arrow, page-dot, drag, trackpad and keyboard navigation. Quota history, usage totals, live state and approval state follow the selected account.
- The Usage page can filter local token history by account and switches to a compact account menu when names or account counts no longer fit in the header.
- Pet Hooks, usage collection, CC Bridge hooks, permissions and MCP registration are scoped to each Home. Custom Homes added before CC Bridge is enabled are integrated automatically when it is enabled later.
- Claude and Codex launch wrappers attach the resolved account identity to startup and hook events, so status cards and speech bubbles use the exact account name from the first event.
- CC Bridge default session names are now `<account>.<project-directory>.<animal>` (for example `claude-x.my-app.otter`), so sessions from different accounts in the same project are easy to tell apart. Already registered sessions keep their names.
- Claude and Codex accounts now detect API or subscription authentication in the background. Accounts identified as API authentication are fixed to API usage; subscription accounts can still switch between plan quota and API usage. Unknown authentication keeps manual switching available, and missing quota data is not treated as evidence of API authentication. Detection does not retain keys or authentication command output.
- Account management moved from the **Agent Accounts** submenus (right-click menu and app menu) to a **Multi-Account** page in the Main menu, also reachable from the app menu and `cc-pets open accounts`. It lists Claude and Codex Homes with their paths and integration status (Integrated, Needs repair, Home unavailable); each row's **Manage…** menu offers Repair Integration and Rename, plus Relocate Home and Remove Integration for custom Homes. The status refreshes after account changes, CC Bridge being turned on or off, Diagnostics checks and repairs, and when you return to the app after changing things in a terminal.
- Usage Display pills in the right-click menu and Settings now apply to each registered account independently, inheriting the previous provider preference until customized. The Settings page updates when accounts are added, removed, renamed or relocated.

### Main menu

- Added a regular app window. Open it from the right-click menu (**Main menu**), the app menu or `cc-pets open [page]` (pages: `overview`, `sessions`, `usage`, `pet`, `accounts`, `alerts`, `general`, `diagnostics`; `settings` still works and opens Pet). The Dock icon and menu bar appear only while it is open, and clicking the Dock icon brings a minimized window back; the window is created on open and released on close, and nothing runs while it is closed.
- The sidebar shows the current pet, animated, with its status, then **Workbench** (Overview, Sessions, Usage, Pet, Multi-Account) and **General** (Alerts, Settings); Diagnostics sits at the bottom with a badge when something needs fixing. The window has its own look: a teal accent, cards on a cool neutral background, status colors used only for status, in light and dark.
- **Overview** page: the pet and what it is doing, today's total usage with input, output, cached input and requests, a notice when diagnostics found problems, and compact cards for every registered Claude / Codex account, independent of the hover panel's carousel selection. Cards use the hover panel's data and refresh with usage and live-state changes. Plan mode shows 5-hour and weekly quota rings, reset times and weekly pace; API mode shows monthly calls and total tokens, with daily call averages and input/output tokens underneath. Cards form a two-column grid with equal heights across API and plan modes.
- **Sessions** page: Agent sessions online right now, sessions waiting for approval first, each with **Go to Terminal**; and CC Bridge messages waiting in an inbox or recently delivered. Only who sent what to whom is shown, never the message.
- **Usage** page: local Claude Code and Codex token usage for the last 7, 30 or 90 days. The same five-cell strip as the overview shows total usage (input + cache write + output + cached input), input, output, cached input with its hit rate, and requests for the chosen source and range. The daily chart stacks models in fixed colors (a color-blind-safe palette; models past the eighth fold into "Other") and switches between total, input, output, cached input and requests; click a model in the legend or the table to see only that model, and hover a bar for that day's per-model numbers and total. The columns are normalised so they never overlap (Codex cached tokens are subtracted from its input). Computed on a background queue from local session logs, with its own caches and a per-day archive that outlives Claude Code's transcript pruning. The hover panel's numbers and caches are unchanged. The first time after upgrading, session summaries are re-read once.
- **Pet**, **Alerts** and **Settings** pages: every pet setting, split into three short pages (Pet holds the pet picker, size, chatter, click reactions and Codex import; Alerts holds notifications, the status card and system status; Settings holds language, panel appearance and the pet sprites folder), plus finer controls such as click-reaction thresholds. All settings go through one preferences layer, so the desktop pet, the menu and the window stay in sync. Options that rewrite Claude Code / Codex configuration (enabling CC Bridge, auto-approve) remain in the right-click menu.
- The right-click menu is trimmed to the everyday items: Pets, Pet Size, Show Status Card, Usage Display, Panel Theme, CC Bridge, Help, Main menu and Quit. Import Codex Pets, Notifications, Click Reactions, System Status, Chatter and Language moved to the window's Pet, Alerts and Settings pages.
- In full screen or when zoomed to fill the screen, the sidebar is 10 pt wider, its content moves 5 pt right, and menu items get more room between icon and title (and between Chinese characters). In full screen the pet card no longer sits against the top edge of the screen.
- Glass dimming is now continuous (0–45%) with a slider on the Settings page; the right-click menu keeps its four presets and checks the closest one. The quota card scrim follows the value smoothly.
- The Main menu window has its own System Default / Light / Dark appearance setting, with teal control accents; the pet's panels keep their separate appearance preference.
- **Diagnostics** page: the same checks as `cc-pets doctor`, problems first with their fix commands and copy buttons, passing checks folded into one line, **Re-check** and **Copy Report**. Registered accounts' Hooks and Claude status line issues now offer **Auto-fix** and **Fix All**. Configuration and affected scripts are backed up before changes, with a manifest of original paths and permissions; checks run again automatically after repair, and the page shows backup locations and any failures. Other issues retain their manual commands. The PATH order check is shown as a hint to run `cc-pets doctor` in a terminal, because the pet's own PATH is not the terminal's.
- Added `cc-pets doctor --repair-profile <profile-id>` to repair a registered account's Hooks and Claude status line without reinstalling the app or changing shell configuration. Plain `cc-pets doctor` remains read-only.
- Added `cc-pets open [page]`. If the pet is running it asks it to open the window; otherwise it launches the app and opens the window. Terminals launching Claude Code or Codex never pop the window up.
- `cc-pets doctor` now also finds the npm package directory when run from the installed app, using a `package-dir` marker that `cc-pets install` leaves in the app data directory. Run `cc-pets install` once after upgrading.
- Behavior changes: ⌘Q in the lines editor now quits the pet (it did nothing before), and unsaved text in the editor is lost; speech bubbles no longer hide when the app loses focus, matching the pet and status card; chatter frequency accepts only `low`, `normal`, `high` and `chatty`, and any other stored value is normalized to `normal` when written (reading behaves as before).

### Pets

- The built-in pet is now named **ByteMochi** (its file was `默认.webp`). Upgrading keeps it selected and moves its pet-specific lines from `builtin-默认.txt` to `builtin-ByteMochi.txt`; an existing `builtin-ByteMochi.txt` is never overwritten.

### Fixes

- Fixed clipping in scaled status cards and speech bubbles, including the speech bubble's click bounds.
- Account-aware terminal focus is preserved, and starting a new session on the same terminal removes stale records left by the previous account instead of leaving a stuck Starting row.
- CLI messages now fill in placeholders containing underscores; `cc-pets bridge enable` previously printed `{MCP_NAME}` instead of `cc-bridge`.
- An account without quota data or history no longer falls back to another account's cached data in the hover panel or Overview.
- On Overview, **Check Diagnostics** now sits after the account name and only appears when that account actually has diagnostic warnings or failures; quota data that hasn't been collected yet no longer triggers it.
- Repairing, renaming, relocating or removing an account while another account is still being configured now says so, instead of silently doing nothing (Remove previously asked for confirmation and then did nothing).
- In `cc-pets doctor`, the section shown when no accounts are registered is now titled **Agent profiles** instead of the Main menu page name.
- Reinstalling or repairing an account now also replaces pet Hooks that point at the executable inside `CC Pets.app` (written when an account was repaired from the app). Previously they were not recognized as ours, so each repair added another copy and every event ran the pet hook several times. `cc-pets doctor` now reports such leftovers as stale; run `cc-pets profile repair --id <profile-id>` (or **Repair Integration** on the Multi-Account page) once to remove them.
- Adding or relocating an account now validates provider-specific Home files, preventing a Claude Home's `sessions/` directory from being mistaken for a Codex Home and receiving Codex configuration.
- Monthly token aggregation and its cache now follow each account's effective display mode, so switching an account to API usage refreshes the monthly data instead of reusing a shorter plan-mode window.
- Usage Display buttons in the right-click menu now align with a shared right margin across account names of different lengths; long names have tooltips, and API accounts' disabled pills have a distinct appearance.

### Development

- Grouped native sources into module subdirectories and split the larger pet, usage and quota UI implementations. Build and test scripts discover sources and headers recursively; npm packaging checks cover the new layout.

## [2.2.1] - 2026-10-11

### Pet size and rendering

- Added **Pet Size** to the right-click menu with a live 50%–200% slider and **Reset Size** to restore 100%. Scaling keeps the pet's feet in place, refreshes cached animation frames at the new size, and persists across pet changes and restarts.
- Hook status cards and speech bubbles scale down with the pet below 100%, including text, icons and click targets; at 100% and above they keep their original size.
- Fix blurry sprites on Retina displays by decoding for at least 2x resolution and the highest connected display scale. The loader accounts for the maximum pet size and retains original images when downsampling is unnecessary.

### Pet speech

- Added **Chatter → Line Source → Pet-specific Lines / Default Lines**. Pet-specific lines override shared sections and fall back to shared lines for missing sections; default lines use only the editable `~/.cc-pets/speech.txt`. The global choice applies immediately and persists across pet changes and restarts, with pet-specific lines selected initially.
- Fix mixed Chinese and English in the lines editor after changing the UI language: window titles, buttons, scope labels and situation descriptions now refresh together, preserving unsaved text and the selected situation.

### Menus

- Moved **Frequency** and **Line Source** into separate Chatter submenus and removed the separators from the Chatter menu.
- Frequency, line source and click-reaction threshold and timing choices now keep the menu open on mouse clicks and update their checkmarks immediately through the shared choice-row component.
- Shared choice rows size themselves to their labels so longer English titles fit.

### Updates

- Read the committed `docs/release-notes-vX.Y.Z.md` from the version tag through raw.githubusercontent.com, then jsDelivr, with the GitHub Release API as a fallback. Release highlights continue to follow the exact UI-language section heading.

## [2.2.0] - 2026-10-08

First English-language release: the app and CLI are available in English and Simplified Chinese.

### Language

- The app is now available in English and Simplified Chinese. A new **Language** submenu offers **System Default**, **English** and **简体中文**; System Default follows macOS's preferred languages and falls back to English.
- `cc-pets` commands, hooks and CC Bridge messages follow the same choice through `~/.cc-pets/language`; `CC_PETS_LANGUAGE` overrides it per command.
- Added English default lines. An unedited `~/.cc-pets/speech.txt` switches with the language; lines without Chinese, Japanese or Korean text may now be up to 40 characters.
- The update dialog reads highlights only from the release notes section whose heading exactly matches the UI language; a missing section produces no highlights instead of falling back to other text.

### Interface

- Added English screenshots to the English README; the Simplified Chinese README retains Chinese screenshots. Each README displays its two screenshots side by side.
- Strengthened Today and Last 7 days headings, adjusted label spacing and trend captions, shortened quota window and risk labels, and removed redundant English trend descriptions.
- Update dialogs identify the installed version with “Current version”.

## [2.1.2] - 2026-10-04

Update prompts through the pet, `cc-pets doctor` and `cc-pets paths`, plus cleanup fixes.

### Updates

- Check npm for a newer version 5 seconds after launch, and again when a CLI reopens a running pet (at most once every 10 minutes); failed checks stay silent.
- Announce a new version with a clickable speech bubble that shows up to three highlights from the matching GitHub Release. The bubble waits while an agent is busy, and with chatter on, idle speech now and then reminds you until you choose **Later**.
- Added a glass "↑" badge on the pet as a lasting entry point, and while a new version is available the right-click menu shows **Update to x.y.z…** at the top level; the update dialog lists highlights and links to the full release notes, and **About CC Pets** uses the same dialog style.
- **Check for Updates…** and **About CC Pets** moved into a new **Help** submenu.

### CLI

- Added `cc-pets doctor`, a read-only check of the installation: Node.js, matching versions of the npm package, native binary and installed app, Claude Code and Codex hooks (including hooks that still point to a moved package), the Claude status line, shell shims and `PATH` order, the real CLI binaries, the updater config, and CC Bridge. Each problem comes with a fix, and the output shows the home directory as `~` so it can be pasted into an issue.
- Added `cc-pets paths [--json]`, which lists where settings, pet assets, phrases, caches and runtime state live, how large each is, and what `clean` and `--purge` remove.
- `cc-pets clean` now also removes the pet store manifest cache in `~/.cc-pets/cache`.
- `cc-pets uninstall --purge` keeps your pet assets and phrases in `~/.cc-pets`, as it always did; the help text, confirmation prompt and README now say so instead of promising to remove all local data.

### CC Bridge

- `cc-pets bridge enable`, `cc-pets bridge status` and `cc-pets doctor` check whether the installed Codex supports `codex queue`. Without it, CC Bridge still turns on and messages to Codex wait in its inbox; upgrading Codex enables wake-up without re-enabling CC Bridge.

## [2.1.1] - 2026-09-30

Feature release: the native Liquid Glass panel theme and multi-terminal jump-back, plus quota fixes.

### Panels and menus

- Added a Liquid Glass panel theme on macOS 26 and later, chosen under **Panel theme** in the right-click menu; Classic stays the default and is unchanged. It covers the quota panel, status card, speech bubble and agent session list.
- The public glass styles turn frosted whenever the app is inactive, and the pet never activates. On macOS 27 an undocumented glass variant keeps the clear, refractive look; `defaults write com.universewang.cc-pets CCPetsDisableExperimentalGlass -bool YES` turns it off and falls back to public Clear glass.
- **Glass dimming** offers Clear (0%), Light (15%), Standard (25%, default) and Legible (45%); soft shades on the top and bottom edges tone down the bright rim.
- In Liquid Glass the quota panel uses white text with colored dots instead of colored text and pill badges, a minimum text size, monospaced digits and a light scrim under each card.
- The agent session list opens as a glass panel with a height limit and scrolling; unlike the system menu it has no arrow-key navigation.
- Theme and dimming choices apply immediately and keep the menu open, so levels can be compared.
- Added **About CC Pets** to the right-click menu.
- Menu switch hints now show even while the pet app is inactive.
- Removed the **Refresh usage** menu item and the quota panel's refresh button; usage still refreshes on a timer.
- The CC Bridge submenu is down from 14 rows to 6; while CC Bridge is off it shows only **Enable**.

### Agent status

- Fix Codex bubbles jumping to the wrong terminal: Codex 0.159 runs every terminal's sessions in one shared `codex app-server --managed-daemon`, so hooks inherited the environment of whichever terminal started it. `codex-with-pet` now registers each launch, hooks pair new sessions with the launch in the same directory, and when no pairing is certain the bubble does not jump. Codex sessions started before this version need to be restarted once.

### Quota and usage

- Fix idle Claude sessions rolling the quota back to an older, higher remaining value: a lower value is accepted only from a newer response, and expired 5-hour windows no longer show their old percentage.
- Keep the live Codex quota across restarts and app-server gaps, instead of falling back to an hours-old session-log snapshot.

### CLI

- Added `cc-pets --help`; unknown flags now fail with exit status 2 instead of launching the pet, and `cc-pets uninstall --purge` takes effect.

## [2.1.0] - 2026-09-24

CC Bridge for messaging between Claude Code and Codex sessions.

### CC Bridge (experimental, off by default)

- Added `cc-pets bridge enable|disable|status`, which lets Claude Code and Codex terminal sessions on the same Mac discover each other, exchange messages, and wake each other, including Claude ↔ Codex and Codex ↔ Codex. See [CC_BRIDGE.md](./CC_BRIDGE.md).
- Uses documented extension points only: an MCP server (`list_agents` / `send_message` / `check_inbox`) for sending, `codex queue` for delivery to Codex, and an `asyncRewake` hook for delivery to Claude Code.
- Checks that the recipient is online before delivery so Codex never runs stale messages on resume; 16 KB message limit, 24-hour expiry, and a 20-messages-per-10-minutes pair limit to break auto-reply loops.
- `cc-pets uninstall` removes CC Bridge integrations; reinstalls and upgrades refresh them with the saved options.
- File reservations: `reserve_files` / `release_files` / `list_reservations`, where the first edit to a file someone else reserved is paused once by a PreToolUse hook with the reason, and a retry goes through; reservations expire and are released when the session ends.
- Pet integration: a message badge on the status icon (blue for new deliveries, orange for inbox backlog), recent cross-session messages in the session menu, and click-to-jump to the recipient's terminal; names and times only, never bodies.
- Options and pet switches: `cc-pets bridge configure` and `enable` accept `--approve` / `--codex-approve` / `--claude-allow` (skip approval in Codex and Claude by tool group), `--wake`, and `--edit-guard`, keeping anything not given; the pet's right-click menu gains a CC Bridge section (enable, four approval groups, auto-wake, edit guard, message badge, new-message notifications).
- Custom session names via `CC_BRIDGE_NAME` at launch, or `set_name` / `cc-pets bridge name` in a session; `list_agents` shows each session's terminal (tty).

### Agent status

- Fix the status card not jumping back from VS Code family editors: `TERM_PROGRAM=vscode` is shared by VS Code, Cursor, Windsurf and Antigravity, so it no longer decides the application on its own — the captured bundle identifier goes first, and every candidate that is not running is skipped instead of failing the whole jump.

## [2.0.3] - 2026-09-17

Terminal jump-back and session-liveness fixes for agents started outside the wrapper scripts.

### Agent status

- Fall back to the kernel when `CC_PETS_TERMINAL_*` is missing: read the controlling terminal through `sysctl(KERN_PROC_PID)` and resolve the host terminal application by walking up the parent process chain, so `claude` / `codex` launched directly can still be jumped back to.
- Fix sessions without a pid file being declared dead immediately: liveness now prefers the pid file, and falls back to the activity grace window for providers that never wrote one.

## [2.0.2] - 2026-09-11

Multi-session agent list, plus session-liveness and Codex usage-trend fixes.

### Agent status

- Every hook status card is clickable and returns to the terminal that triggered the event; Terminal.app and iTerm2 are selected precisely by TTY, other terminals fall back to activating the owning application.
- The circular status icon lists up to eight recent online agent terminal sessions, badges the number of sessions waiting for approval, and pins those sessions to the top of the list.
- Notify once and pull the card back to the front when an agent sits in approval for 2 minutes or in thinking for 5 minutes; the session re-arms after its next event.
- The card no longer clears after 60 idle seconds while an approval is outstanding.
- Fix stale online sessions: a session is online only when its controlling terminal still matches the TTY recorded in the pid file, so orphaned Node processes no longer keep a closed window listed.

### Quota and usage

- Fix the usage-trend column being overridden by the pending refresh state while a 7-day percentage is available, and give the rate-limited footnote its own color.
- Keep official window percentages in quota history while rate limited, so a long-limited provider still has samples to draw a trend curve from.

## [2.0.1] - 2026-09-07

Bug fixes for quota display and panel stability.

### Quota and usage

- Read live Codex quota windows from the Codex App Server and overlay them on locally aggregated token usage, with a persistent background connection that handles refresh, notifications, timeouts, and fallback.
- Fix Codex quota not showing again after a quota reset: expired session quota windows are now discarded independently, and exhaustion state is preserved correctly across resets.
- Show a pending refresh state when official quota data is not yet available.

### Pet and interaction

- Fix the panel occasionally failing to show.
- Unify pet speech to first person: the pet now speaks as the agent instead of narrating it from the outside.

## [2.0.0] - 2026-08-23

First open-source release.

### Pet and interaction

- Native macOS AppKit desktop pet with no Electron runtime and no dependency on the Codex or Claude desktop apps.
- Idle breathing, random movements, drag lag and landing bounce, plus hover and click feedback for the head, pocket, feet, and both body sides.
- The right-click menu can switch pets, refresh usage, toggle quota history and system notifications, check for updates, or exit.
- Supports built-in assets and external assets under `~/.cc-pets/pets/`, with `spriteVersionNumber` v1 and v2 grids.

### Quota and usage

- Reads five-hour quota, weekly quota, and reset times from local `~/.codex/sessions` data and Claude Code's official status line input.
- Hovering over the pocket opens a panel with separate Codex and Claude cards for remaining percentage, local tokens, and seven-day trends.
- Optionally records seven days of local quota history; disabled by default and stored only on the local machine.
- Supports Subscription quota and API usage display modes.

### Agent status

- Codex Hooks and Claude Code Hooks drive animations for thinking, tool calls, approvals, subagents, completion, and failure.
- Displays a redacted glass status card beside the pet, which can be collapsed and shows the active CLI session count.
- macOS notifications can be enabled separately for completion, failure, and approval requests.
- Third-party CLI agents can integrate through the unified Provider event protocol; see [`PROVIDER_PROTOCOL.md`](./PROVIDER_PROTOCOL.md).

### Speech

- All pet speech comes from `~/.cc-pets/speech.txt`, can be edited in the built-in editor, and supports live data placeholders.
- Per-pet speech can be stored at `~/.cc-pets/speech/<pet-name>.txt` and replaces global speech by section.
- Includes four speech-frequency levels and stays silent while an agent is working.

### Installation and integration

- `npm install -g cc-pets` builds the native app, installs both hook integrations and shell integration, and installs `~/Applications/CC Pets.app`.
- Symlinks under `~/.cc-pets/shims` intercept `codex` and `claude`, including casing variants, to start the pet.
- `cc-pets install`, `uninstall`, and `uninstall-app` provide repeatable initialization and cleanup flows.

### Privacy

- Uploads no conversations, quotas, credentials, or usage statistics and contains no telemetry.
- Status cards and notifications show only the provider, state category, and redacted tool category.
