# Contributing to NotchClaw

Thanks for helping! NotchClaw is a small, dependency-free macOS app, and we'd like to keep it that way.

- [Development](#development)
- [How it works](#how-it-works)
- [Guidelines](#guidelines)
- [Commits and PRs](#commits-and-prs)
- [Releases](#releases)
- [Privacy and security](#privacy-and-security)
- [Troubleshooting](#troubleshooting)

## Development

Only the Xcode Command Line Tools are needed. The build scripts select the macOS 26 SDK when it's present, because the macOS 27 SDK's SwiftUI macros ship only with full Xcode.

```bash
scripts/test.sh          # unit tests (Swift Testing; works with just the Command Line Tools)
scripts/build.sh         # release .app + DMG in dist/ (add --desktop to copy the DMG to ~/Desktop)
scripts/screenshots.sh   # regenerate README screenshots and the icon preview
```

**Develop without a real agent.** `tools/mock-gateway` is a fake gateway that checks every request against OpenClaw's published protocol schema and streams a canned reply with a chart and an image:

```bash
cd tools/mock-gateway && npm install && PORT=18799 npm start
# then set the gateway URL in NotchClaw to ws://127.0.0.1:18799
```

The original product brief lives in [docs/IDEA.md](docs/IDEA.md).

## How it works

NotchClaw is an operator client for the [OpenClaw Gateway WebSocket protocol](https://github.com/openclaw/openclaw/tree/main/docs/gateway/protocol) (v4).

```
Sources/NotchClaw/
├── App/        main, AppDelegate (menus, status item, settings window), AppModel (wiring), Updater
├── Gateway/    GatewayClient (handshake, RPC, events, reconnect), DeviceIdentity (Ed25519), JSON
├── Agent/      AgentSession (chat stream, history, approvals, model/effort/compact, usage, images)
├── Notch/      NotchController (panel, hover, click-through), Home/Chat views, glow & animations
├── Markdown/   Block parser, renderer, Swift Charts blocks
├── Voice/      Carbon hold-to-talk hotkey, speech capture, voice-command parser
├── Vision/     ScreenReader (ScreenCaptureKit + Vision OCR), ScreenIntent, ScreenNode (OpenClaw node), ScreenEdgeGlow
└── Settings/   Preferences and the Settings window
```

- **Handshake.** NotchClaw waits for `connect.challenge` and signs the challenge-bound payload with a per-install Ed25519 key. It then sends `connect` as an `operator` with `operator.read`, `operator.write`, and `operator.approvals`, and stores the device token the gateway issues.
- **Streaming.** It subscribes with `sessions.messages.subscribe` and renders `chat` events (`delta`, `final`, `error`), restoring history with `chat.history`.
- **Stopping.** `AgentSession.abort()` ends everything locally first, then sends `chat.abort` without a run id (the gateway aborts the session's active and queued runs). Stopped run ids are remembered and their later events dropped. Aborts that can't get through are retried by run id after reconnecting. A run with no output for `AgentSession.startupTimeLimit` ends the same way, with an error.
- **Controls** call `sessions.patch` (model, `thinkingLevel`), `sessions.compact`, `sessions.reset`, `chat.abort`, `exec.approval.resolve`, `usage.status`, and `artifacts.download`.
- **API spend** (`APISpend`) adds up `sessions.usage` (`aggregates.modelDaily`, cost per day and provider) for the providers that `models.authStatus` reports as using an API key. Start the mock gateway with `MOCK_API_KEY=1` to see it.
- **Liveness.** A tick and ping watchdog, `NWPathMonitor`, and wake notifications trigger an immediate reconnect, with exponential backoff (up to 10 s) otherwise.
- **Visual intelligence** has two paths, both behind **Settings › Screen** (on by default):
  - *Direct.* When a message refers to the screen (`ScreenIntent`, or the composer's eye toggle), `ScreenReader` captures the active display with ScreenCaptureKit, excluding NotchClaw's own windows. OCR runs on-device with Vision, at no more than 2048 px wide (Vision's accurate recognizer can take a minute on a full Retina frame) and with a 5 s deadline. The image goes as a `chat.send` image attachment, and a `<notchclaw-screen>` block with the app, window title, and OCR text goes ahead of the message (stripped again when history loads).
  - *Node.* A second connection with the same device identity in role `node` declares `screen.snapshot` (on OpenClaw's default macOS allowlist, so no gateway config). After connecting it publishes a `notchclaw_screen` tool (`node.pluginTools.update`, bound to `screen.snapshot`) and a `notchclaw-screen` skill (`node.skills.update`). Its `screen.snapshot` result is both a valid OpenClaw `ScreenSnapshotResult` (`format`, `base64`, …) and an agent tool result (`content: [text, image]`), which the gateway passes to the model as-is for node-published tools. The node needs device and command-surface approval once. With `operator.admin`, NotchClaw approves itself (`device.pair.approve`, `node.pair.approve`). Otherwise it reads `node.list` for its `pendingRequestId` and shows the command.
  - `ScreenEdgeGlow` puts a click-through panel (`sharingType = .none`) over the display's visible frame while any capture runs.
- **The notch** is a borderless, non-activating `NSPanel` above the menu bar. It's click-through everywhere except the visible notch, so it never blocks the apps underneath.

## Guidelines

- **No third-party dependencies.** Use Apple frameworks (SwiftUI, AppKit, Charts, Speech, CryptoKit, Network).
- **Match the surrounding code**: naming, comment density, `@MainActor @Observable` models, and small focused views.
- **Be a good Mac citizen**: support VoiceOver labels, keyboard access, and Reduce Motion for any new animation.
- **Protocol changes**: follow OpenClaw's [gateway protocol docs](https://github.com/openclaw/openclaw/tree/main/docs/gateway/protocol) and check new requests against the mock gateway, which validates them against the published schema.
- **Add tests** for parsing and protocol logic in `Tests/NotchClawTests`.
- **UI changes**: run `scripts/screenshots.sh` and include before/after images in your PR.

## Commits and PRs

- Use [Conventional Commits](https://www.conventionalcommits.org/) (`feat(notch): …`, `fix(voice): …`).
- Keep PRs focused, and describe how you tested (real gateway, mock gateway, or both).

## Releases

In-app updates (`App/Updater.swift`) read GitHub's `releases/latest` for `sjcsoftware/notchclaw`, so a release has to look like this:

1. Bump `VERSION`, add a `CHANGELOG.md` entry, commit, and push to `main`.
2. Run `scripts/build.sh`. It signs ad hoc with the designated requirement `identifier "dev.notchclaw.app"` (rather than the default cdhash), so users' Screen Recording and Microphone grants survive updates. It writes `NotchClaw-<version>.dmg`, `NotchClaw-<version>.zip`, and a `.sha256` file for each to `dist/`.
3. Publish a non-draft, non-prerelease release tagged `v<version>` with all four files:

   ```bash
   gh release create v<version> dist/NotchClaw-<version>.{dmg,zip}{,.sha256} --title "NotchClaw <version>" --notes "…"
   ```

The updater installs only if the release's version is newer than the running app's. It also requires the **zip** (the DMG is for manual installs) and a checksum (GitHub's asset digest or the `.zip.sha256` file). The unpacked app has to pass `codesign --verify --strict` and carry the same bundle ID and version as the tag. If the zip is missing, the update fails with a "try again in a few minutes" message, so upload it together with the DMG.

To test visual intelligence without a real agent, start the mock gateway with `MOCK_OUT=<dir> MOCK_NODE_PAIRING=1`. It validates node requests against the protocol schema, simulates both approvals, saves every screenshot it receives to `<dir>`, and asks the node for `screen.snapshot` when a message contains `agent-look`. In DEBUG builds, `NOTCHCLAW_HEADLESS=1` hides the notch and windows, and `NOTCHCLAW_SUPPORT_DIR=<dir>` keeps test credentials away from the installed app's. Use both whenever you run a debug build next to your everyday NotchClaw.

To test stopping, run a debug build with `NOTCHCLAW_STOP_TEST=1 NOTCHCLAW_STARTUP_LIMIT=4` against the mock gateway, and kill and restart the mock when it says so. A message containing `never-start` makes the mock behave like an unreachable model, and `MOCK_ACK_DELAY=<ms>` delays the `chat.send` answer.

To test an update locally without publishing anything, run a debug build bundled as an older version with `NOTCHCLAW_UPDATE_TEST=1` and `NOTCHCLAW_UPDATE_FEED=<url of a releases/latest-shaped JSON>`. Both are DEBUG-only.

## Privacy and security

- The gateway token and device key are stored in `~/Library/Application Support/NotchClaw/credentials.json` with `0600` permissions.
- Speech is transcribed by **Apple's Speech framework**, on-device when the model is available. Audio is only captured while you hold the shortcut.
- Screenshots are taken only while **visual intelligence** is on: when you send a message that refers to the screen (or turn on the eye toggle), or when your agent calls the NotchClaw node's screen tool. The screen edges glow during every capture, and the notch outline flashes when the agent looks. NotchClaw's own windows are never captured. Images and OCR text go only to your gateway and aren't stored on the Mac.
- NotchClaw talks only to the gateway you configure, plus GitHub (`api.github.com` and the release download) when you click **Check for Updates**. It has no analytics or telemetry.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| "Approve this Mac on your gateway" | Run `openclaw devices approve <id>` on the gateway host |
| "Gateway token doesn't match" | Re-enter `gateway.auth.token` in Settings › Gateway |
| Holding <kbd>⌥ Space</kbd> does nothing | Another app may own that shortcut (Settings › Voice warns about this); pick a different one |
| "Turn on Dictation…" in the bubble | Enable **System Settings › Keyboard › Dictation**, or allow Speech Recognition |
| No usage meter or API spend | The gateway's model uses neither a Codex/ChatGPT login nor an API key, or **Show usage** is off |
| Microphone or Screen Recording is on in System Settings but NotchClaw says not allowed | The grant belongs to a build from before 1.0.2. Click **Reset Permission** (Settings › Screen or Voice), allow again, then quit and reopen |
| "Sent without screen · Screen Recording is off" | Allow NotchClaw in **System Settings › Privacy & Security › Screen & System Audio Recording**, then quit and reopen it |
| Settings › Screen says "Waiting for approval" | Turn on **Admin access** (NotchClaw then approves itself) or run the command shown there on the gateway host |
| A screenshot went out without OCR text | Vision was still loading its models (only right after launch); the image itself was sent |
