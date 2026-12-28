# AGENTS.md

This project conforms to Bevry's skills.
Reference their remote URLs only — do not pull their contents into this file.
When a referenced skill applies with your project's tweaks, the local `<name>.md` file at this repo root references the remote URL and lists the tweaks underneath;
this process is documented in the upstream repo's [local tweaks pattern](https://github.com/bevry-vibes/skills#local-tweaks-pattern).

- https://github.com/bevry-vibes/skills/blob/main/policy.md — **applies.** Bevry's AI policy, mandating which AIs are permitted
- https://github.com/bevry-vibes/skills/blob/main/secrets.md — **applies.** Secrets come only from their documented locations; never probe for them, print them, or commit them
- https://github.com/bevry-vibes/skills/blob/main/author.md — **applies.** Authorship: identities, the co-author and assisted-by trailers, and signing — human commits sign through 1Password, agent-made commits are never signed
- https://github.com/bevry-vibes/skills/blob/main/commits.md — **applies.** Commit hygiene and the release flow
- https://github.com/bevry-vibes/skills/blob/main/conventions.md — **applies.** The bevry/base config files, Simplified Technical English, the wrapping rule, and splat naming
- https://github.com/bevry-vibes/skills/blob/main/plans.md — **applies.** Cross-harness plan recording in `.plans/`
- https://github.com/bevry-vibes/skills/blob/main/design.md — **applies.** Evergreen decisions and hard-won lessons live in `DESIGN.md`
- https://github.com/bevry-vibes/skills/blob/main/build.md — **applies** to packaging, signing, and artifacts. This is a windowed GUI app with a CLI, not a menu-bar-only app, and it has no login item.
- https://github.com/bevry-vibes/skills/blob/main/automate.md — **applies.** Never grant System & App Protection Override or Input Monitoring to a terminal or harness. The grants belong to `Kindle macOS Automator.app` only.
- https://github.com/bevry-vibes/skills/blob/main/python.md — **does not apply.** The project has no Python code.
- https://github.com/bevry-vibes/skills/blob/main/powershell.md — **does not apply.** The project has no PowerShell code.
- https://github.com/bevry-vibes/skills/blob/main/zig.md — **does not apply.** The project has no Zig code.
- https://github.com/bevry-vibes/skills/blob/main/zcode.md — **does not apply.** The project uses no ZCode delegation.
- https://github.com/bevry-vibes/skills/blob/main/minimax.md — **does not apply.** The project uses no MiniMax model tweaks.
- https://github.com/bevry-vibes/skills/blob/main/emdash.md — **does not apply.** The project has no EmDash site.
- https://github.com/bevry-vibes/skills/blob/main/cloudflare.md — **does not apply.** The project has no Cloudflare deployment.

## project rules

- Read [DESIGN.md](./DESIGN.md) before you change the engine. It holds the Kindle for Mac lessons and the reason for each guard in `KindleDriver`.
- Target macOS 27 with Swift 6.4 (`swift-tools-version: 6.4`, `.macOS(.v27)`). Move both together when a newer rolling release has a stable release that is at least three months old.
- Use `MacosTCC` from bevry-vibes/macos-tcc for permission status and requests, and macos-tcc's `sign-helper-app.sh` for signing. Do not call the TCC APIs directly or duplicate signing steps.
- The app needs Files & Folders access to the Kindle app data container to read the Kindle database, plus System & App Protection Override for Kindle for Mac only and Input Monitoring to act. Use `KindleAccess` for the per-target System & App Protection Override check and request on macOS 27.3; do not ask for control of all apps. macOS 27 denies other-app data access by default and does not prompt. Keep the Files & Folders pane as the request path in the banner, and do not ask for Full Disk Access: it is a superset that the app does not need.
- Use `SayVoiceCore` from bevry-vibes/say-voice. `scripts/build.sh` generates the bundled `say-voice.swift` from the SwiftPM checkout, and the app runs it with `/usr/bin/swift`. Never call `/usr/bin/say` or an external `say-voice` install.
- Never grant System & App Protection Override or Input Monitoring to a terminal, Ghostty, or OpenCode. Launch the signed app from `~/Applications` when it must request a permission.
- The app is the only engine. The CLI sends requests to the running app over the local control socket. Do not add a second process that drives the Kindle UI.
- `AppModel` is the single source of truth for the GUI. Do not mirror its state in views.
- The queue lives in memory only. Quitting the app clears it. No action runs without a user click or a CLI request.
- Do not put personal book titles, personal ASINs, account data, or voice preferences in source files, tests, docs, or fixtures. Use made-up IDs in tests.
- Keep logs and diagnostics free of account data. Diagnostics on the local machine can contain book IDs and titles from the Kindle window and database.
- The app is signed with the `Bevry Self-Signing` identity. Do not switch to ad-hoc signing for installed builds; the permission grants depend on the signature.
- The bundle identifier is `com.bevry.kindle-macos-automator`. Do not use another prefix.
