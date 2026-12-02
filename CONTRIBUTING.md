# Contributing to Notchi

Thanks for your interest in contributing! This document covers how to report bugs, suggest features, and submit pull requests.

## Quick Guide

### I found a bug

Search [existing issues](https://github.com/sk-ruban/notchi/issues) first. If it hasn't been reported, open an issue with steps to reproduce, your macOS version, and any relevant logs.

### I have an idea for a feature

Open an issue describing what you'd like to see and why. Let's discuss scope and approach before any code gets written.

### I'd like to contribute code

1. Find an existing issue (or open one first to discuss your idea)
2. Comment on the issue to let others know you're working on it
3. Submit a PR that references the issue

Pull requests without a corresponding issue may be closed or sit indefinitely.

## Local Development

1. Clone the repo
2. Open `notchi/notchi.xcodeproj` in Xcode
3. Build and run (`⌘R`)

The app auto-installs Claude Code hooks on launch, so just start a Claude Code session to see it in action.

## Dual-Mode Release

The regular test workflow keeps the older SDK coverage. A dual-mode archive
requires full Xcode with the macOS 27.3 SDK or newer and the App Intents
metadata processor. Select an installation via `DEVELOPER_DIR` and run
`bash scripts/verify-dual-mode.sh --toolchain` before building.

The tag workflow defaults to GitHub's `xcode-27` image and searches its
installed Xcodes. If it does not yet offer a compatible SDK, configure
`NOTCHI_RELEASE_RUNNER` and `NOTCHI_RELEASE_DEVELOPER_DIR` for a prepared
release runner, or wait for the hosted image to update. The release workflow
and local release script stop before notarization unless the exported app
and widget contain both architecture slices and App Intents metadata and
share an Apple signing Team ID. Use `bash scripts/verify-dual-mode.sh --local
<Notchi.app>` to check packaging of an ad-hoc test build; that build uses
links instead of App Intents and cannot validate the signed interaction path.

Before tagging, test the same exported app on both types of Mac:

- On a traditional notch Mac, verify Automatic uses the original panel,
  animations, usage details, and Claude approvals.
- On a Dynamic Island Mac, verify Automatic uses the system island. Start a
  real agent turn, open its activity, check settings and usage actions, and run
  a Clock timer during the test. Close the last session and check that Notchi
  dismisses if there is no quota ring.
- Switch both ways during a session. Verify no overlapping Notchi surfaces,
  no lost session, and that any outstanding Claude prompt goes back to Claude
  when the classic panel closes. Check external-only and reopened-lid behavior.

## Code Style

- Match existing patterns — read through the codebase before making changes
- `@MainActor` is the default isolation (project-wide setting)
- Prefer small, focused PRs over broad refactors
- Don't add unnecessary dependencies

## Hook Safety

**Never manually edit `~/.claude/settings.json`.** Hook changes go through:
- `notchi/notchi/Resources/notchi-hook.sh` (the hook script)
- `notchi/notchi/Services/HookInstaller.swift` (hook registration)

Rebuild and relaunch the app to apply hook changes.

## License

By contributing, you agree that your contributions will be licensed under GPL-3.0-only.
