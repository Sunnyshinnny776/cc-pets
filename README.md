<p align="center">
  <img src="docs/images/cover.png" alt="CC Pets v2.6.0 with HD ByteMochi, Pet Studio, Antigravity and Slack messaging across Macs">
</p>

# CC Pets

English | [简体中文](./README.zh-CN.md)

A native macOS desktop pet for Codex, Claude Code, and Antigravity (CLI and App). Launch CC Pets
directly or start a supported CLI to see session activity, quota, and local token usage.

> The app and CLI are available in English and Simplified Chinese (see [Language](#language)).

## v2.6.0

### New features

- **Find a pet or make your own.** HD ByteMochi blinks, looks around and naps after a few quiet minutes.
  Preview PetDex community pets on the Pet page or add a gesture to your own pet in Pet Studio.
- **Track Antigravity sessions.** Check CLI and App activity, filter token usage by client
  and see Gemini subscription quota for each account.
- **Work across Macs.** Connect Slack under Bridge → Remote Connections to discover online
  sessions on other Macs, exchange messages and files, and keep replies in the same thread.
- **Return to Rex.** Click a status card to focus the local session. Enable Remote Control in Rex to select the tab as well.

### Bug fixes

- Fixed an intermittent crash when switching animations.
- Fixed a crash when processing low-quota alerts.
- Fixed status cards jumping to the wrong terminal after resuming a Codex session.

See the [release notes and upgrade tips](./docs/release-notes-v2.6.0.md) and [full changelog](./CHANGELOG.md).

## Screenshots

<p align="center">
  <img src="docs/images/liquid-glass-panel.en.png" width="48%" alt="English Agent Usage panel with quota, tokens, trends, and system status"> <img src="docs/images/liquid-glass-menu.en.png" width="48%" alt="English right-click menu with English selected in the Language submenu">
</p>

## Features

- Supports English and Simplified Chinese in the app and CLI, with live UI language switching.
- Offers Classic and native Liquid Glass panel themes on macOS 26 and later.
- Starts with Codex, Claude Code, or Antigravity CLI and closes when the last CLI launched through CC Pets exits, unless Codex or Antigravity desktop is still running.
- Shares one pet across simultaneous sessions from supported CLIs.
- Shows five-hour and weekly remaining quota, reset times, local token counts, and seven-day trends in the hover panel.
- Converts reset times to the Mac's current system time zone.
- Responds to thinking, tool, approval, subagent, completion, and failure events.
- Displays a redacted glass status card with the active CLI session count.
- Returns to the terminal that triggered an event when its hook status card is clicked, including sessions started without the wrapper scripts.
- Lists up to eight recent online Agent terminal sessions from the status card icon.
- Badges the status icon with the number of sessions waiting for approval and pins those sessions to the top of the list.
- Speaks up when an Agent sits in approval or thinking longer than its threshold.
- Announces new versions through the pet with release highlights and updates from the right-click menu. Prerelease builds such as `2.6.0-beta.3` are offered the stable release of the same version or later.
- Supports optional local quota history and macOS notifications.
- Supports third-party CLI agents through a provider event protocol.
- Includes editable global and per-pet speech.
- Offers **Chatter → Line Source → Pet-specific Lines / Default Lines**. Pet-specific lines
  override shared sections; default lines use only the editable shared speech file. The
  selection persists across pet changes and restarts, with pet-specific lines selected initially.
- Includes one original pet and can download compatible assets from PetDex.
- Opens the Main menu, a regular app window with an overview, your sessions and CC Bridge messages, token usage by model, every setting and built-in diagnostics (see [Main menu](#main-menu)).
- Can also live in the menu bar: sessions, per-account quota and today's tokens one click away, or hide the desktop pet entirely (see [Menu bar](#menu-bar)).
- Uses native AppKit with no Electron runtime.

## Requirements

- macOS 13 or later
- Node.js 18 or later, for npm only: it installs and updates CC Pets, while the app and
  its `cc-pets` commands, hooks and CC Bridge run natively
- A configured copy of Codex, Claude Code, or Antigravity CLI (`agy`)
- zsh
- For builds from source, Xcode Command Line Tools (`xcode-select --install`)

## Installation

### Install from npm

```bash
npm install -g cc-pets@latest --allow-scripts=cc-pets
# Open a new terminal after the first installation.
codex
# or
claude
# or
agy
```

The `--allow-scripts=cc-pets` option allows recent npm versions to run the
package's `postinstall`. That step verifies the publisher-signed universal app and CLI, installs the supported hook
integrations, configures shell shims, and installs `~/Applications/CC Pets.app`.
If npm installed the package without running its scripts, initialize it manually:

```bash
cc-pets install
```

To persist the npm install-script allowlist for future installations:

```bash
npm config set allow-scripts=cc-pets --location=user
```

The allowlist only affects future installs, so reinstall the package or run
`cc-pets install` after changing it.

When launched through `codex-with-pet` or `claude-with-pet`, CC Pets captures the
terminal identity before the agent starts, which is the most precise source. A
session started directly — plain `codex` / `claude`, or a terminal window opened
before the shims were installed — falls back to the kernel: the controlling
terminal and the host terminal application are resolved from the process tree, so
its status cards are clickable as well. Such a session writes no pid file, so it
stays in the recent-session list while its hooks keep emitting events and leaves
the list after 60 idle seconds.

Every hook status card is clickable. The circular status icon lists up to eight
recent online Agent terminal sessions. Terminal.app and iTerm2 are selected
precisely by TTY; Ghostty 1.4+ also selects the exact tab and split. Rex selects
the session; turn on Remote Control in Rex Settings → General to select the tab
as well. Sessions on remote Rex hosts are not supported. VS Code and
JetBrains IDEs use their bundled extensions for exact terminal selection. Without
an extension, or for Warp, WezTerm and older Ghostty versions, the owning app is
brought forward. macOS may request Automation permission for Terminal.app, iTerm2,
Ghostty and Rex. Manage permissions and extensions in Settings → Terminal Jump.

### Install from source

```bash
git clone https://github.com/Sunnyshinnny776/cc-pets.git
cd cc-pets
npm install -g . --ignore-scripts
cc-pets install
# Open a new terminal after the first installation.
codex
# or
claude
# or
agy
```

CC Pets installs `cc-pets`, `codex-with-pet`, `claude-with-pet`, and `agy-with-pet`. It creates
`codex`, `claude`, and `agy` shims under `~/.cc-pets/shims` and adds one marked block to
`~/.zshrc`; the real CLI binaries are not replaced. The shims also handle casing
variants on the default case-insensitive macOS filesystem.

If a real CLI is not on the current `PATH`, set its absolute path:

```bash
export CODEX_REAL_BIN=/absolute/path/to/codex
export CLAUDE_REAL_BIN=/absolute/path/to/claude
export AGY_REAL_BIN=/absolute/path/to/agy
```

The wrappers pass the current terminal environment through unchanged. They do not
load or execute `.env` files.

## Multi-Account

CC Pets automatically detects and integrates the official `~/.claude`, `~/.codex`, and
`~/.gemini` Homes for installed CLIs. Custom Homes such as `~/.claude-x` or `~/.codex-work` are never
scanned automatically: add them explicitly from **Main menu → Multi-Account**.
The folder name is used as the account name by default and is preserved exactly;
you can rename an account from its Manage menu on the same page. Each provider has its own
circular quota-card carousel, and the Usage page can filter local token history
by account.

An Antigravity Home is the Gemini root that contains `antigravity-cli/`. After adding a custom
root in Multi-Account, use it when opening a session with `agy`.

```bash
CC_PETS_ANTIGRAVITY_HOME=/absolute/path/to/gemini-root agy
```

Pet Hooks and usage collection are configured when an account is added. If CC
Bridge is already enabled, its Hooks, permissions, and MCP registration are also
configured immediately; otherwise they are added automatically when CC Bridge is
enabled later.

## Shadowrocket launch check

Enable **Main menu → Settings → Launch Protection → Shadowrocket** (off by default).
Each proxy app has its own preference; Shadowrocket is the first supported option.
When Claude or Codex uses an official endpoint, CC Pets wrappers require a connected
Shadowrocket VPN and a valid exit IP / region from the service's HTTPS `/cdn-cgi/trace`. Failures
print a reason and return a nonzero exit code before registering a session or sending
a starting event. Disabling the option skips all network checks. For `agy`, only the
Shadowrocket connection is checked: Google's service domains have no `/cdn-cgi/trace`
endpoint, so the exit region can't be verified.

Claude defaults to `api.anthropic.com`. Codex uses the current Home's `auth.json` to select
`chatgpt.com` for ChatGPT login or `api.openai.com` for API-key login. If the mode is unknown
and both possible endpoints are official, both exits must pass.
The response must contain valid `ip`, `loc` and matching `h` fields. `CN` and `HK` exits,
unknown regions, invalid responses, non-200 HTTP responses and connection / TLS / timeout
failures block launch. Successful probes print the domain, exit IP and region.
Each attempt has an 8-second connect timeout, a 15-second total request timeout and a
16-second process watchdog. Temporary transport failures and HTTP 502 / 503 / 504 retry
once after 1 second; VPN status is checked again before retrying. Two timed-out requests
take about 31 seconds per domain, plus VPN checks and process overhead. Blocked regions,
invalid trace responses and certificate errors are not retried. Failure messages distinguish
connection, response and process timeouts and include attempt counts and cumulative DNS /
TCP / TLS / response timings. There is no separate DNS lookup or homepage HEAD request.
Probes send no account credentials,
verify TLS certificates, ignore `~/.curlrc` and do not follow redirects.

Claude reads network environment settings from the current `CLAUDE_CONFIG_DIR/settings.json`
and terminal proxy variables, including an overridden `ANTHROPIC_BASE_URL`. Codex supports
common single-line string routing settings in `CODEX_HOME/config.toml` (`model_provider`,
`profile`, `model_providers.<id>.base_url`, `chatgpt_base_url`), `--profile` / `-p`,
`OPENAI_BASE_URL` and terminal proxy variables. Custom endpoints, Codex local models, and
Claude's Bedrock, Vertex, and Foundry modes skip the VPN and exit-region checks. If routing
cannot be determined from the supported settings, CC Pets prints a reason and allows startup.
Enable **Strict Routing** to block startup in that case. Enterprise-managed network
configuration is outside the supported scope. The check does not validate account access,
service-supported countries or future routing changes. It recognizes the Shadowrocket VPN
configuration, not just its running process. Original CLI binaries and desktop clients bypass it.

## CC Bridge

[CC Bridge](./CC_BRIDGE.md) is optional and off by default. It lets local Claude Code,
Codex, and Antigravity CLI sessions exchange messages and reserve files. Antigravity's native
`agy` interface reads messages on its next model invocation. [Antigravity App](./CC_BRIDGE.md#antigravity-app)
shares the CC Bridge switch. Bridge sets up the Sidecar automatically for an initialized App. Session IDs are validated;
PID fallback is accepted only for a unique live session. Ambiguous shared-host identities
are rejected rather than guessed. Codex delivery uses the recipient's Home.
The optional [Slack adapter](./CC_BRIDGE.md#slack) supports Slack bots and discovers online sessions from Macs registered in a shared Slack channel. Use `computer/session` to send messages and attachments. Replies stay in the original thread.
For Codex sessions sharing an app-server PID, agents pass the current `session_id` from
Bridge hook context on each MCP call. Reconnect MCP after updating to load the new tool definitions.

In Chinese, generated session names include an animal alias for readability; use the
original name or ref when addressing messages. Transient Codex tasks without persisted
transcripts are not registered as recipients, but still receive file reservation checks.

Unconfirmed inbox messages are recoverable after a crash. A crash between output and
confirmation may repeat the same message ID; delivery does not mean the recipient has
read or accepted it. Turning off auto-wake also stops existing watchers from taking new
messages. Disabling Bridge blocks CLI send, rename and inbox operations; incomplete
integration removal returns an error and can be retried. See the guide for configuration
and delivery details, and the [changelog](./CHANGELOG.md) for fixes.

## Commands

```bash
cc-pets build                 # Verify the packaged runtime, or rebuild a source checkout.
cc-pets                       # Start independently from a CLI session.
cc-pets --foreground          # Run in the foreground for debugging.
cc-pets --version             # Print the installed version.
cc-pets --status              # Print parsed Codex quota data.
cc-pets --history             # Print local quota history as JSON.
cc-pets clean                 # Remove rebuildable state and caches.
cc-pets doctor                # Check the installation and integrations, with fixes.
cc-pets open [page]           # Open the Main menu (pages: overview, sessions, bridge, usage, pet, accounts, alerts, general, diagnostics).
cc-pets paths                 # List where settings, caches and data are stored.

cc-pets pet search otter      # Search the configured asset source.
cc-pets pet add boba          # Install an asset into CC Pets' own directory.
cc-pets pet list              # List installed assets.
cc-pets pet remove boba       # Remove an installed asset.

cc-pets --help                # List all commands.
cc-pets install               # Repair or reinitialize integrations.
cc-pets bridge enable            # CC Bridge (experimental, off by default); see CC_BRIDGE.md.
cc-pets bridge status            # Show CC Bridge state and online sessions.
cc-pets bridge disable           # Remove CC Bridge integrations.
cc-pets uninstall             # Remove integrations and restore the status line.
cc-pets uninstall --purge     # Also remove the app, app data and preferences after confirmation; keeps assets and phrases in ~/.cc-pets.
cc-pets uninstall-app         # Remove only ~/Applications/CC Pets.app.

codex-with-pet                # Start the pet and enter Codex CLI.
claude-with-pet               # Start the pet and enter Claude Code CLI.
agy-with-pet                  # Start the pet and enter Antigravity CLI.
```

`package.json` is the single version source. Use `npm version patch`, `minor`, or
`major` for a future release; npm runs the test suite and the build writes the
version into the generated app's `Info.plist`. Every release also updates both
READMEs, both changelogs, the cover version, and [release status](./docs/release-status.md).
Commit the bilingual `docs/release-notes-vX.Y.Z.md` before tagging; follow the
[Release notes rules](./CONTRIBUTING.md#github-release-notes).

## Agent integration

### JetBrains IDE terminal jump

Local Reworked terminals in IntelliJ-based IDEs 2026.2 / 2026.3 (IntelliJ IDEA,
PyCharm, WebStorm, GoLand, CLion, PhpStorm, RubyMine, Rider, etc.) support exact tab selection through
the **CC Pets Terminal** plugin. Open **Settings → General → Terminal Jump** in CC Pets:
each detected IDE has its own row, and **Install** writes the bundled plugin into that IDE's
plugin folder after you confirm. Restart the IDE if it was running, then open a project to
connect automatically; no port configuration is needed. When a newer plugin ships with
CC Pets, the row offers **Update**. IDEs with a customized plugin folder (`idea.plugins.path`)
fall back to **Settings → Plugins → ⚙ → Install Plugin from Disk**. Each IDE, stable and EAP
build keeps its own plugins. Classic and remote terminals are not supported yet.
See [plugin details](plugins/jetbrains/README.md) for installation and build instructions.

### VS Code terminal jump

VS Code 1.80+ and its forks (Cursor, Windsurf, VSCodium, Insiders, etc.) jump to the exact
integrated terminal — in the panel, a split or the editor area — through the **CC Pets Terminal**
extension. In **Settings → General → Terminal Jump**, each detected app has its own row;
**Install** runs that app's own command line tool with the bundled VSIX after you confirm.
Open windows usually connect on their own; otherwise run **Developer: Reload Window**. Apps
without a command line tool fall back to **Extensions → ⋯ → Install from VSIX…**. Without the
extension, a card only brings the app forward. Remote windows (SSH, WSL, containers) are not
supported. See [extension details](plugins/vscode/README.md).

### Agent hooks

Status card titles show the session and its state. Generated CC Bridge names use the
short `directory.animal` form; custom names are preserved. Without a Bridge name, the
card uses the working directory name, falling back to the agent name. Hover to see
the full session name and working directory. Long titles retain the animal suffix.

Codex Hooks and Claude Code Hooks drive the pet's agent-state animations. After a
first installation or a Codex Hook update, start Codex and run `/hooks` to review
and trust the CC Pets Hook. Codex skips untrusted user hooks.

Persistent Codex desktop chats also appear in the session list and online counts while
their app instance is running. Transient background tasks are excluded. Restarting CC Pets
can restore recent desktop records without replaying animations or notifications; unfinished
states return as idle. A session-end event removes the chat and switches to another live
session or returns the pet to idle, without a completion animation. Without an end event,
a desktop chat may remain listed until its app exits. Desktop start events do not play
the CLI startup animation.

The Claude Code integration merges into `~/.claude/settings.json` while preserving
existing `env`, `model`, `statusLine`, and hook settings. Its quota collector is
injected into the existing status line script without changing the configured
script path or output.

The Antigravity CLI integration uses global Gemini hooks for the status card, approval and stall
reminders, the Main menu, the menu bar and notifications, matching Claude and Codex. Antigravity
App conversations share the same hooks, appear as "Antigravity App" and focus the App when
clicked. Approval state is available for the CLI only. Use `agy` to keep the native terminal UI and `agy-with-pet` to
invoke the launcher explicitly. `cc-pets doctor` checks the launcher, hooks and Bridge MCP
registration, and `cc-pets paths` lists their configuration files.

Third-party CLI agents can send redacted state events through standard input:

```bash
printf '%s' '{"schemaVersion":1,"provider":"MyAgent","state":"thinking"}' \
  | cc-pets provider-event
```

See [Provider protocol](./PROVIDER_PROTOCOL.md). The protocol does not accept
prompts, command text, file contents, or model output.

## Main menu

Besides the right-click menu and the hover quota panel, CC Pets has a regular app
window for your sessions, usage and settings. Open it from the right-click menu
(**Main menu**), the app menu, or the terminal:

```bash
cc-pets open               # the page you used last
cc-pets open overview
cc-pets open sessions
cc-pets open bridge
cc-pets open usage
cc-pets open accounts
cc-pets open general       # also: pet, accounts, alerts, diagnostics
```

<p align="center">
  <img src="docs/images/main-menu-overview.en.png" width="48%" alt="Main menu Overview page with the pet, today's token usage and quota cards for each account"> <img src="docs/images/main-menu-usage.en.png" width="48%" alt="Main menu Usage page with a 30-day daily chart stacked by model and a per-model table">
</p>

- **Sidebar** — the current pet, animated, with its status, then two groups: **Workbench**
  (Overview, Sessions, Bridge, Usage, Pet, Multi-Account) and **General** (Alerts,
  Settings). Diagnostics sits at the bottom with a badge when something needs fixing.
- **Overview** — the pet and what it is doing, today's total usage with input, output, cached input and requests,
  a notice when diagnostics found problems, and compact account cards using the hover
  panel's data. Plan mode shows 5-hour and weekly quota rings, reset times and weekly pace.
  API mode shows monthly calls and total tokens, with daily call averages and input/output
  tokens underneath. Every registered account has its own card in a two-column grid.
  **Check Diagnostics** sits next to the account name only when that account has a
  diagnostic warning or failure; missing quota data alone does not trigger it.
  Existing Plan/API pills remain available per registered account, inheriting the old
  provider preference until customized. Accounts identified as API authentication are
  fixed to API usage and cannot switch; subscription accounts can still choose either
  display. Unknown authentication keeps manual switching available. Detection runs in the
  background without retaining keys or authentication command output.
- **Sessions** lists local sessions with pending approvals first. Session shows the provider and nickname,
  such as **Codex · otter**. The list abbreviates Antigravity CLI and App as **Agy** and **Agy App**. Worktree shows the current directory name, keeping complete trailing words when space is tight.
  Hover over either name to see it in full. Doing shows the current tool with the last activity time below.
  Under Action, click **Go to Terminal** (a terminal icon in narrow windows) to return to the session.
- **Bridge** — recent message activity, Slack remote connections, session behavior, tool approvals and message alerts.
- **Usage** — local Claude Code, Codex, Antigravity CLI, and Antigravity App token usage for the last 7, 30 or 90 days. The All view includes every source, and Antigravity CLI and App each have a separate filter. The same
  five numbers as the overview lead the page: total usage (input + cache write + output +
  cached input + background usage), input, output, cached input with its hit rate, and requests. Background usage from local Codex SQLite logs contributes to the total only, without an inferred token breakdown. The daily bar
  chart stacks models in fixed colors and can switch between those five measures; click a model in the legend or the table to see only that
  model, and hover a bar for that day's numbers. Everything is counted from local session
  logs; nothing is sent anywhere. A per-day archive keeps history after Claude Code prunes
  old transcripts.
- **Multi-Account** — add Claude, Codex, or Antigravity CLI Homes, view paths and integration status, and manage repairs, names, relocation and removal of custom Home integrations. Under **Hover Panel**, choose each account’s usage display mode and reorder quota cards.
- **Pet / Alerts / Settings** — pet preferences grouped by purpose (Pet:
  picker, deletion of unselected custom pets with confirmation, size, chatter, click reactions and Codex import; Alerts: notifications and the status
  card; Settings: language, window appearance, system status, display location, panel appearance and the pet sprites folder), plus finer controls such as the click-reaction thresholds and a
  continuous glass dimming slider (the menu keeps its four presets). Changes apply to the
  desktop pet immediately, and changes made in the menu show up here. The right-click menu keeps only the everyday items: Pets, Pet Size,
  Show Status Card, Usage Display and Panel Theme.
- **Diagnostics** — the same checks as `cc-pets doctor`, problems first: each with its area,
  the suggested fix command and a copy button. Passing checks fold into one line. The PATH
  order check only points you to `cc-pets doctor` in a terminal, since the pet's own PATH
  isn't your terminal's. Version checks compare the local package, running binary and installed App;
  source checkouts are labeled as a local source package, npm installations as a local npm package,
  and unrecognized locations as a local package. These labels do not indicate publication on npm;
  the update checker queries published versions separately.
  **Re-check** and **Copy Report** (paths are shown as `~`, so it is safe to paste into an
  issue). Registered accounts' Hooks and Claude status line issues offer **Auto-fix** and
  **Fix All**. Configuration and affected scripts are backed up before changes, then checks
  run again automatically. The page shows backup locations and any failures; each backup's
  `manifest.json` records original paths, permissions and backup files. Other issues retain
  their manual commands. Plain `cc-pets doctor` remains read-only.

The Main menu window is created when you open it and released when you close it; its pages
do not run background tasks while closed. The Dock icon and application menus appear only
while the window is open; clicking the Dock icon brings a minimized window back. The optional
menu bar status icon follows Settings → Show In independently of this window.

### Message courier

With CC Bridge on, a mini ByteMochi runs in when a cross-session message arrives and tosses a letter to the round icon
on the status card, where the unread count and terminal links live. When the card is hidden, your pet gets the
letter.
The unread badge lights up when the first letter lands.
Messages that arrive before the toss share one courier, one letter each, up to 20. Later ones get another courier.

It is on by default and can be turned off under **Bridge → Bridge Settings → Pet alerts → Courier animation**. It does not appear with Reduce Motion on.

### Menu bar

**Main menu → Settings → Show In** chooses where CC Pets appears: **Desktop Pet** (default),
**Pet + Menu Bar**, or **Menu Bar Only**. With a menu bar icon:

- **Left-click** opens a compact glass panel in the same style as the hover panel: the pet and
  what it is doing, up to five online sessions (awaiting approval first; click one to jump to
  its terminal), one row per account with a 5-hour quota ring, weekly quota left and the next
  reset (API accounts show this month's tokens and calls; plan accounts are listed first), today's total tokens, **Show Pet**
  and **Main menu**. When an update is available, **Update to x.y.z…** appears here too. Trends,
  token breakdowns and system status stay in the hover panel and the Main menu. Click outside
  the panel or press Esc to close it.
- **While a session awaits approval**, left-click jumps straight to its terminal instead (the
  first one in the session list, so the next click goes to the next one). ⌥-click still opens
  the panel, and the panel opens as usual when that session's terminal can't be resolved.
- **Right-click** (or Control-click) opens the same menu as right-clicking the pet, including
  **Main menu** and **Quit**.
- The icon is an outlined terminal window with a `>_` prompt that takes the status card's color:
  normal menu bar color while idle, blue while an agent works, green after a task completes and
  red after a failure. Awaiting approval, the only state that needs you, shows orange `•••`. It returns to the normal
  menu bar color when the status card goes back to idle (about a minute without new events),
  so Hook activity stays visible even with the pet hidden.
- The icon shows a red count of sessions awaiting approval. **Quota in Menu Bar** adds the
  lowest 5-hour quota left among plan accounts, in orange at 20% or below and red at 10%. With
  the switch off no number is shown, even when quota is low.

**Menu Bar Only** hides the pet, its status card, speech bubbles, update bubble and hover
panel. Chatter is skipped without using up its hourly budget, so low-quota warnings are only
visible as the menu bar color. Agent tracking, quota collection and system notifications keep
running. The icon goes away with the pet when the last managed CLI exits, unless
Codex desktop is still running. Standalone launches stay open until you quit.

## Pet interaction

| Interaction | Response |
| --- | --- |
| Hover over the head | Head interaction animation |
| Hover over the pocket | Pocket animation and quota panel |
| Hover over the feet | Foot interaction animation |
| Hover on either body side | Directional interaction animation |
| Click | Playful response animation |
| Drag left or right | Directional drag animation |
| Right-click | Pets, size, status card, usage display, panel theme, CC Bridge, Help, open the window, and quit |

**Pet Size** in the right-click menu offers a 50%–200% slider with a live percentage
and **Reset Size** to return to 100%. The pet scales around its feet, and its size
persists across pet changes and restarts.
Hook status cards and speech bubbles shrink with the pet below 100%, including
their text, icons, and click targets. At 100% and above they keep their original size.

The **Panel theme** submenu offers **Classic** and **Liquid Glass**. Classic is the
default. Changes apply immediately to the quota panel, status card, and speech
bubble, and persist across restarts. Liquid Glass uses native system glass and is
available on macOS 26 and later only. Building native glass support requires the
macOS 26 SDK or later. The same submenu has a **Glass dimming** setting for the quota
panel, status card, and speech bubble: Clear (0%), Light (25%), Standard (50%), or Legible (100%). Lower levels
look more transparent; higher levels keep text readable over light backgrounds.

### Language

The **Language** option on the window's **Settings** page offers **System Default** plus every bundled language,
currently **English** and **简体中文**. System Default follows the first supported
entry in macOS's preferred languages and falls back to English. Menus and panels switch right away; system
buttons in dialogs follow after the next launch. The choice is written to
`~/.cc-pets/language`, so `cc-pets` commands, hooks, and CC Bridge messages use the
same language; set `CC_PETS_LANGUAGE=en` or `zh-Hans` to override it for one
command. If you never edited `~/.cc-pets/speech.txt`, it switches to the default
lines of the new language; edited lines are left alone. To contribute another
language, see [Adding a language](./CONTRIBUTING.md#adding-a-language).

The pet switcher scans only built-in assets and `~/.cc-pets/pets/`. It does not
scan `~/.petdex/pets/` or `~/.codex/pets/`. To use assets installed by Codex,
enable **Import Codex Pets** on the window's **Pet** page; CC Pets copies valid
assets into its own directory without overwriting names already present.

External assets use their directory name in the menu. The app caches the list and
rescans when the modification time of `~/.cc-pets/pets/` changes, so CLI add/remove
operations do not require a restart or rebuild.

CC Pets supports the Codex `spriteVersionNumber` layouts:

- v1 or a missing version: `1536×1872`, an `8×9` grid
- v2: `1536×2288`, an `8×11` grid
- cell size: `192×208`

The first nine rows contain idle, right drag, left drag, right-side interaction,
head, pocket, feet, click, and left-side interaction animations. The two v2 rows
add 16-direction mouse tracking while idle.

### Pet Studio

Open **Main menu → Pet → Pet Studio** and click **Install Skill** for the client you use.
Start a new session in that client and paste a prompt to create a pet, upgrade a
pet, add an animation or repair artwork. The workspace also opens from this page.
New artwork requires image generation or your own images.

The app bundles [cc-pets-studio](skills/cc-pets-studio/SKILL.md) for offline
installation. Each client is opt-in. App updates leave client installations
alone. Use this page to check versions, update or uninstall a managed skill.
Local edits are backed up to `~/.cc-pets/skill-backups/` after confirmation.
Manual installations, pets and workspace files are preserved.

| Client | Installation directory |
|---|---|
| [Codex CLI](https://developers.openai.com/codex/skills) | `~/.agents/skills/cc-pets-studio/` |
| [Claude Code](https://code.claude.com/docs/en/skills) | `~/.claude/skills/cc-pets-studio/` |
| [Antigravity CLI](https://antigravity.google/docs/cli/gcli-migration/) | `~/.gemini/antigravity-cli/skills/cc-pets-studio/` |

**Make an enhanced copy.** Studio supports the same [idle layers](skills/cc-pets-studio/references/hd-clips.md#眼睛与偶发动作) as ByteMochi.
Add aligned eye patches for natural blinking and optional gaze shifts, or separate parts for occasional twitches and tail swishes.
Existing full-body blink clips remain random gestures until eye layers are added.
Run the native `cc-pets studio` command directly or let your agent use the skill.
Update older installations in Pet Studio. The example uses the assets installed with the app.

```sh
sheet="$HOME/Applications/CC Pets.app/Contents/Resources/BundledPets/ByteMochi"
work="$(cc-pets studio workspace ByteMochi)"
cc-pets studio inspect "$sheet" "$work/idle.png"
cc-pets studio plan "$sheet" "$work/plan" --kind creature
```

ByteMochi already includes high-resolution artwork, layers and gestures. For layered pets, export the parts with
`cc-pets studio inspect "$sheet" "$work/layers" --export-layers`. After editing, run
`cc-pets studio repair "$sheet" "$work/package" --layers "$work/layers"` to preserve the other gestures and settings.

For pets without layers, use the pet directory as the source and check the numbered poses in `idle.png` first.
For a matching blink pair, run `cc-pets studio build "$sheet" "$work/package" --blink CLOSED OPEN`. Pass the closed
frame followed by the matching open frame. Illustrations can use `--smooth`
to change scaling. Review `preview.gif` in the new folder (original on the
left) and check `idle-review.json` for motion between adjacent poses, including
the loop seam. Choose one installation mode after review.

- **Add** with `cc-pets studio install "$work/package" --mode add`. The new
  name is the original name plus `-HD`. An existing destination stops installation.
- **Replace** an installed external pet with `cc-pets studio install "$work/package" --mode replace`.
  The installer moves the entire original directory to `backup-*/<name>/` in this run
  before publishing the new version under the original name. It attempts to
  restore the backup if publication fails.

Only runtime files go into `~/.cc-pets/pets/`. Drafts and previews stay in
`~/.cc-pets/workspace/<name>/<run>/`. The optional `cc-pet.json`
is bound to the sheet's hash, so rebuild it after changing the image. Older
versions ignore it.

For a nonliving character, use `--kind machine`, `--kind object` or `--kind abstract`.
These keep the original sprite animation and disable extra breathing, spontaneous
glances, cursor tracking, multi-click emotions and landing squash. For a stationary
object, add `--idle-frame 0` after checking that frame. Use `--track` to opt into
existing v2 directions. Standby requires an explicit clip.

The plan contains a reference sheet and a list of artwork to supply. The [asset guide](skills/cc-pets-studio/references/hd-clips.md)
covers full row assembly, independent layers and optional standby, resume and accent clips.
For [individual gestures](skills/cc-pets-studio/references/gestures.md) with
weights and cooldowns, try `--kind humanoid --personality lazy --actions yawn stretch chin-rest` when planning.
`--actions` replaces the default list. For a full build, the skill assesses each visible part,
expression, gesture and state, including movements specific to the character.
Use `plan` with options such as `--features blink gaze twitch twitch` to require a blink layer,
gaze and two independent twitch layers. Pass the plan directory to `build --plan DIR` alongside
the artwork. Studio rejects missing planned gestures and features. Review the previews for visual quality.

Run `cc-pets studio budget "$work/package"` on a built package or an installed enhanced pet directory.
Animation strips and idle layers share a 24-million-pixel budget, with a warning at 90% usage.
Each strip and the combined layer atlas are limited to 12 million pixels each. The base sheet has a separate limit.
Older clients may skip animations above 12 million pixels in total. New builds use JSON booleans for
`scan`, `track`, `emotes` and `rigid`. The player also accepts 0 and 1 from older packages.

## Quota and local usage data

Codex quota data comes from the official Codex App Server interface. CC Pets starts
the installed Codex CLI as `codex app-server --stdio`, reads the current windows with
`account/rateLimits/read`, and follows `account/rateLimits/updated` notifications. The
server-side values replace the rate-limit snapshots recorded in local `token_count`
events under `~/.codex/sessions`; a local snapshot is used only when it is newer than
the last server value. A `window_minutes` value of `300` is the five-hour window and
`10080` is the weekly window. CC Pets displays remaining percentage and does not
substitute expired history when a current window is unavailable.

Claude quota data comes from `rate_limits.five_hour` and
`rate_limits.seven_day` in Claude Code's official status line input. These values
are available for Claude.ai Pro/Max subscriptions after the session's first API
response. Missing values display as `--`.

Local token counts are usage observations, not subscription quota. Codex counts
come from local session events. Claude counts come from assistant usage records
under `~/.claude/projects`, aligned to the server reset window and deduplicated
across resume, fork, and compaction copies.

The persistent app reads `~/.codex` and `~/.claude` by default instead of inheriting
session-specific `CODEX_HOME` or `CLAUDE_CONFIG_DIR` values. Advanced users can
override these with `CC_PETS_CODEX_HOME` and `CC_PETS_CLAUDE_CONFIG_DIR`.

Antigravity CLI reads local transcripts from `~/.gemini/antigravity-cli/brain`, or from the registered
CLI Home. Antigravity App reads the separate transcript folder at `~/.gemini/antigravity/brain`.
CC Pets displays the two sets of Token and request counts separately. The hover panel also shows
Antigravity alongside Codex and Claude, with its display mode under Hover Panel in Multi-Account. Drag the
providers under **Multi-Account → Hover Panel → Quota Card Order** to change the card order. CC Pets reads subscription quota
for each signed-in account through `agy -p /usage --output-format json` and displays the available
five-hour and weekly windows once per account. API-key mode displays local usage.

Local seven-day quota history is disabled by default. When enabled, it is stored
only at `~/Library/Application Support/CC Pets/quota-history.json`, retains seven
days, and records at most once every 15 minutes.

In API usage mode, the monthly token trend shows today's usage and recorded days on
separate lines; hover over it for the selected account's peak usage. Codex exhaustion
markers expire five minutes after sampling, including when recovered from cache.

## Speech

Low-quota reminders track subscription accounts independently at 20%, 10% and 5%
remaining, name the triggering account, and queue during cooldown. Initial samples,
expired windows and API-usage accounts do not trigger reminders. General quota
placeholders use the subscription account with the least remaining quota.

The pet's speech comes from `~/.cc-pets/speech.txt`. Open **Chatter → Edit Lines…**
on the window's **Pet** page to edit, validate, preview, or restore it. Lines are grouped
under stable situation tags such as `[idle]`, `[done]`, and `[state_thinking]`.
Each line is limited to 30 characters if it contains Chinese, Japanese, or Korean
text, and to 40 characters otherwise.

Supported live placeholders are `{quota5h}`, `{resetTime}`, `{toolName}`,
`{sessionMin}`, `{failCount}`, and `{hour}`. A line is skipped if one of its values
is unavailable.

Per-pet overrides live at `~/.cc-pets/speech/<pet-name>.txt` (the built-in asset
uses `builtin-ByteMochi.txt`). A missing section falls back to global speech; a present
section replaces that global section; an empty present section keeps the pet silent
for that situation.

The four speech-frequency presets coordinate an hourly budget, cooldown, idle
threshold, and probability. Speech stays silent while an agent is actively working.
Advanced debugging values use the existing app preferences domain:

```bash
defaults write com.universewang.cc-pets CCPetsSpeechFrequency -string chatty
defaults write com.universewang.cc-pets CCPetsSpeechCooldown -float 0
defaults write com.universewang.cc-pets CCPetsSpeechHourlyBudget -int 100
defaults write com.universewang.cc-pets CCPetsBoredomScale -float 0.1
defaults write com.universewang.cc-pets CCPetsSpeechDebugTag -string quota_low
defaults delete com.universewang.cc-pets CCPetsSpeechCooldown
```

`com.universewang.cc-pets` is the existing technical bundle/preferences identifier.

## Pet assets

This project does not operate an asset registry. The repository and npm package
contain one original built-in pet, ByteMochi, distributed under the
MIT License. All other assets are downloaded by the user to
`~/.cc-pets/pets/<name>/` and are not part of this repository or npm package.

The `cc-pets pet` command consumes PetDex's public manifest at
`https://petdex.dev/api/manifest` and accepts downloads only from allowlisted
`assets.petdex.dev` URLs. CC Pets downloads and renders those files locally; their
licenses, copyrights, and terms remain with their respective authors and platforms.

```bash
cc-pets pet search otter
cc-pets pet add boba otterumells
cc-pets pet add petdex:boba --as boba-petdex
cc-pets pet list
cc-pets pet remove boba
cc-pets pet source
cc-pets pet dir
```

The source and installation record is stored separately in `.source.json`; upstream
`pet.json` remains unchanged. A conflicting local name is never overwritten. The
`--as` option accepts localized names but rejects path separators, whitespace, and
consecutive `..` sequences.

### Discover Pets in the app

The window's **Pet** page has a **Discover Pets** tab for browsing and installing
community pets without the CLI: 25 per page with page jump, search, a kind filter
(characters / creatures / objects) and **Hide Installed**. Click a card for an animated
preview. **Use** downloads the pet into `~/.cc-pets/pets/` and switches to it; **Install
Only** just downloads it.

The list defaults to PetDex's own gallery order, most installed first. Besides the
manifest, the tab makes these requests:

- `https://petdex.dev/api/pets/search?sort=installed` for the 300 most installed pets
  (5 requests, cached for 6 hours). The PetDex website uses this endpoint but doesn't
  document it; if it fails, the list keeps manifest order.
- `https://assets.petdex.dev/pets/<slug>/preview.webp` for card thumbnails (tens of KB
  each). The full sprite sheet is downloaded only for the detail preview, or when a
  thumbnail is missing.

Both are cached under `~/.cc-pets/cache/`: `popular-petdex.json`, and up to 200 MB of
images in `petdex-previews/`. `cc-pets clean` removes them.

### Importing Codex assets

CC Pets never renders directly from `~/.codex/pets/`. Enable **Import Codex Pets** on the
window's **Pet** page to copy assets containing `spritesheet.webp` or `spritesheet.png` into
`~/.cc-pets/pets/`. Existing names are skipped, imports are idempotent, and disabling
the option does not delete previously copied files.

PetDex's own CLI installs to `~/.petdex/pets/`, which CC Pets does not scan. Use
`cc-pets pet add` when you want an asset installed into CC Pets' own directory.

Set `CC_PETS_PETS_DIR` to use another asset directory. Apps started through `open`
do not inherit shell variables; use `cc-pets --foreground` or `launchctl setenv` if
the native app also needs the override.

See [Third-party notices](./THIRD_PARTY_NOTICES.md) before using or redistributing
external assets.

## Privacy

- Optional Shadowrocket launch protection (off by default) checks the local VPN state and sends HTTPS requests to the configured service’s `/cdn-cgi/trace` endpoint. The endpoint sees the connection’s exit IP; probes send no account credentials, verify TLS and do not follow redirects. See [Shadowrocket launch check](#shadowrocket-launch-check) for routing and support limits.
- Token accounting also reads local Codex SQLite logs and thread metadata, and keeps derived usage totals and incremental-read cursors in local caches; it does not upload those logs.
- Installed terminal extensions listen only on `127.0.0.1` and authenticate local requests. They store instance metadata and a local access token in `~/Library/Application Support/CC Pets/ide-instances/` with owner-only permissions. Extension installation writes to the selected IDE’s plugin/extension directory after confirmation; scripted terminal jumps require macOS Automation permission.
- Codex quota is read through the official Codex App Server started from your installed Codex CLI with its existing sign-in; Claude quota comes from the status line input Claude Code passes locally. Token counts are read from local Codex and Claude Code files.
- Antigravity token counts are read from local CLI and App transcripts. Subscription quota comes from running your installed `agy` with its existing sign-in (`agy -p /usage --output-format json`).
- To tell API accounts from subscription accounts, CC Pets reads the authentication settings in each registered Home (Claude `settings.json`; Codex `auth.json` and `config.toml`) and may run that Home's `claude auth status` / `codex login status` locally. Only the resulting mode is kept, in memory; keys, emails and command output are not stored.
- Diagnostics repairs back up the affected configuration files and scripts to `~/Library/Application Support/CC Pets/diagnostic-backups/` (owner-only) before changing them; the backups stay on this Mac.
- Hooks write redacted state events and quota cache files to the current user's temporary directory. Events may include working-directory, Home and transcript paths for session labels and lifecycle tracking, but not transcript contents.
- Local quota history is disabled by default and retains seven days when enabled.
- Status cards show session labels, state and redacted tool categories; tooltips may show the full session name and working directory. Agent notifications show provider and redacted status, without conversation content.
- By default, CC Pets uploads no conversations, quotas, credentials, or usage statistics. CC Pets contains no telemetry. The optional Slack adapter posts messages addressed to Slack peers, including the sender’s Bridge name and ref, to their configured channels. Attachments sent across Macs are uploaded to the channel and visible to its members. Computer peers also exchange session names, routing identifiers, providers and busy/idle states.
- Slack tokens saved under Remote Connections are stored in your macOS Keychain. `~/.cc-pets/bridge-remote.json` keeps only references to them, along with the channel and computer settings.
- Opening **Discover Pets** or using `cc-pets pet` to search or install requests the pet list, previews and assets from `petdex.dev` and `assets.petdex.dev`. These requests carry the CC Pets version but no account or usage data. Lists and previews are cached under `~/.cc-pets/cache/`.
- On launch, and when a CLI reopens the running pet, CC Pets asks the npm registry for the latest version (at most once every 10 minutes per run); only when a newer version exists does it read that version's committed release notes from the tag through raw.githubusercontent.com, then jsDelivr, with the GitHub Release API as a fallback. These requests carry no account or usage data.
- Exiting the pet or running `cc-pets uninstall` leaves no background daemon running.
- [CC Bridge](./CC_BRIDGE.md) is off by default. When enabled, messages between sessions are stored
  in the current user's temporary directory (owner-only, 24-hour expiry); it is the only feature
  that stores message content.

## Uninstall

Remove integrations while the npm package is still installed:

```bash
cc-pets uninstall
cc-pets uninstall-app
source ~/.zshrc
npm uninstall -g cc-pets
```

The uninstaller removes only CC Pets-marked hooks, shell configuration, and shims,
and restores the previous Claude status line. Other user settings and hooks remain.

## Project status and trademarks

CC Pets is a community open-source project with no affiliation, authorization, or
official partnership with OpenAI, Anthropic, PetDex, or any character rights holder.
Codex, ChatGPT, Claude, their icons, and their trademarks belong to their respective
owners. When installed application icons are unavailable, CC Pets uses bundled Claude
and Codex fallback icons with normalized sizing. Their sources and separate ownership
are documented in [Third-party notices](./THIRD_PARTY_NOTICES.md); these icons are not
covered by the project's MIT License.

## License

The code and the original ByteMochi built-in asset use the [MIT License](./LICENSE).
External assets do not automatically receive this project's license. See
[Third-party notices](./THIRD_PARTY_NOTICES.md).
