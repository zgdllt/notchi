# Notchi

A macOS notch companion that reacts to Claude Code and Codex activity in real-time.

[![Download for macOS](assets/download-macos.svg)][dmg]

## Demo

Classic Notch (v1.3.2) and the Native Dynamic Island preview, side by side.

https://github.com/user-attachments/assets/ee6f0746-90bd-4fe0-9e03-9d229191acea

The video uses sample session and usage data, with composited island motion
and a Clock Live Activity exchange. The download above is the classic release.

## What it does

- Reacts to Claude Code and Codex events in real-time (thinking, working, permission requests, compaction, errors, completions)
- Analyzes prompt sentiment via Anthropic or OpenAI APIs to show emotions (happy, elated, sad, neutral, sob)
- Click to expand and see session time and usage quota
- Tracks daily cost and token usage over the last 30 days, per provider or combined
- Supports multiple concurrent sessions, each with its own mascot from the Claude or Codex sprite family
- Shows running subagents as mini mascots beside their parent, and lets you click into each one's activity
- Sound effects for events with support for importable custom sounds (optional, auto-muted when terminal is focused)
- Available in English, 日本語, 简体中文 / 繁體中文, 한국어, and Tiếng Việt (follows your system language)
- Auto-updates via Sparkle

## Requirements

- macOS 15.0+ (Sequoia)
- MacBook with notch
- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) and/or [Codex](https://openai.com/codex/) installed

## Install

1. [Download the latest DMG][dmg] (all versions are on the [releases page](https://github.com/sk-ruban/notchi/releases))
2. Open the DMG and drag Notchi to Applications
3. Launch Notchi, it auto-installs Claude Code and Codex hooks on first launch (whichever are present)
4. If a macOS keychain popup appears asking for access (used for API usage stats), click **Always Allow** so it won't prompt again

   <img src="assets/keychain-popup.png" alt="Keychain access popup" width="450">

5. *(Optional)* Click the notch to expand → open Settings → paste your Anthropic or OpenAI API key. This enables sentiment analysis of your prompts so the mascot reacts emotionally

   <img src="assets/emotion-settings.png" alt="Emotion analysis settings" width="400">

6. Start using Claude Code or Codex and watch Notchi react
7. Track usage by clicking on the usage bar

   <img src="assets/usage-dashboard.png" alt="Usage dashboard with cost chart and quota bars" width="450">

### Finish Codex setup

If Codex shows **Needs Approval**, open **Settings → Agent Hooks → Codex**.

<img src="assets/codex-setup.png" alt="Codex hook approval setup in Notchi" width="400">

Click **Open in Terminal**, enter `/hooks` and approve `notchi-codex-hook.sh` under **SessionStart**, **UserPromptSubmit** and **Stop**. Then **start a new Codex chat and send a message**.

### Display modes

Notchi uses one app and one set of hooks, sessions, and usage data for both modes.
On builds that include the native island, choose **Display Mode** from the
Notchi status menu. Changes take effect without restarting Notchi or the agents.

- **Automatic:** uses the native island on the built-in display of the 14-inch
  and 16-inch PROLED XDR MacBook Pro on macOS 27.3 or newer. Other Macs, external-only
  setups, and older SDK or macOS versions keep the classic notch.
- **Classic Notch:** uses Notchi's original panel, including its animated sprites
  and in-panel Claude approvals.
- **Native Island:** uses the system Live Activity with no Notchi main window or
  custom overlay. Use this choice if macOS supports Live Activities but your
  display is not recognized by Automatic. macOS controls where the activity appears.

#### Native Dynamic Island preview

Choose **Start Island** in the Notchi status menu. If there is no session or
quota ring, this opens a temporary empty view that you can close. Notchi does
not take focus from an unattended hook. Once started with content, the activity
can update and end while another app is in front.

- **Compact:** the left slot defaults to the displayed mascot's quota ring,
  and the right slot to the latest session's mascot. The ring needs usage
  tracking and available quota data. Either slot can be remapped in
  **Appearance**. When the last session and ring are gone, Notchi dismisses
  unless settings or usage is open. macOS can show just one slot when
  another activity is visible. Expand the island for separate quota and
  session links.
- **Sessions:** the expanded island uses the original terrain and agent
  sprites. Hide the activity list for a larger grass view, or bring it back
  on the same sessions page. Select a character or a session for recent
  activity, or jump back to its client. The saved session name takes priority
  over the workspace label. Clients may generate names from chat text.
  **Show Conversation** is off by default and controls short prompt and reply
  previews, not the saved name.
- **Usage:** the dashboard includes 30-day cost and token history, individual
  days, top model, quota and reset times, and extra usage where available.
  Estimated costs are marked partial when model pricing is missing.
  Switch providers or open **All** to see combined totals and Claude account
  breakdowns where there is data. Opening usage from Settings keeps the
  return path to Settings while you browse providers, accounts, and dates.
- **Settings:** open the gear in the expanded island, or choose **Island
  Settings** from the status menu, even without a session. It includes sound,
  startup and shortcut settings, background and slot choices, provider hooks,
  Claude accounts, emotion analysis, and updates. Apple team-signed builds use
  App Intents. Ad-hoc local builds use WidgetKit links for navigation and
  settings, without opening a Notchi main window. Sensitive and destructive
  actions still require device authentication. A few recovery controls remain
  available in the status menu.

**Not yet equivalent to v1.3.2:** macOS owns placement, hover and sizing, and
an ordinary background request cannot make the island appear on its own.
The sprites change poses but do not play the original continuous animation.
Reply to Claude and Codex prompts in their clients. Shortcut recording, file
selection, sensitive text input, and some updater actions use temporary dialogs.

Earlier 27.3 beta 3 (26C5056a) previews exercised native rendering, Clock
coexistence, and Codex CLI and Claude Code hooks. The dual-mode verification
build passed classic panel expansion, collapse, and session cleanup with
isolated hook events on a Dynamic Island Mac. Automatic selected the native mode
and stayed hidden without a session. The local Xcode build also passed manual
empty startup, dismissal, and an in-island appearance toggle without opening
a separate window. Switching with a live activity and Clock coexistence still
need to be checked on this build. These smoke tests do not replace testing the
same exported app on both Mac types, including in-island App Intents actions.
For the release checklist, see [Contributing](CONTRIBUTING.md#dual-mode-release).

## How it works

```
Claude Code / Codex --> Hooks (shell scripts) --> Unix Socket --> Event Parser --> State Machine --> Animated Sprites
```

Notchi registers shell script hooks with Claude Code and Codex on launch. When either agent emits events (tool use, thinking, prompts, permission requests, compaction, session start/end), the hook script sends JSON payloads to a Unix socket. The app parses these events, runs them through a state machine that maps to sprite animations (idle, working, sleeping, compacting, waiting), and uses Anthropic or OpenAI to analyze user prompt sentiment for emotional reactions.

Each session gets its own agent sprite. Expand the notch panel or native activity
to see its activity feed, session info, and usage stats. In the classic panel,
subagents get a smaller sprite beside their parent and their own activity feed.

## Contributing

If you have any bugs, ideas, or would like to contribute through pull requests, please check out [Contributing to Notchi](CONTRIBUTING.md).

## Support

Notchi is free and open source. If it's useful to you, you can [sponsor development](https://github.com/sponsors/sk-ruban), which helps cover the Apple Developer account that keeps builds signed and notarized.

## Community Ports

- [notchi-for-windows](https://github.com/AptatoX/notchi-for-windows) by [@AptatoX](https://github.com/AptatoX), a community-made Windows port of Notchi
- [pixel-companion](https://github.com/Emi-Dz/pixel-companion) by [@Emi-Dz](https://github.com/Emi-Dz), a community-made Windows desktop companion inspired by Notchi

## Credits

- [Claude Island](https://github.com/farouqaldori/claude-island): design inspiration for the app
- [Readout](https://readout.org): design inspiration for [notchi.app](https://notchi.app)
- [Aseprite](https://www.aseprite.org/): sprite design

## License

GPL-3.0-only. See [LICENSE](LICENSE).

[dmg]: https://github.com/sk-ruban/notchi/releases/download/v1.3.3/Notchi-1.3.3.dmg
