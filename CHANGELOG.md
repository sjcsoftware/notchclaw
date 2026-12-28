# Changelog

## 1.1.1
- **Shorter model names.** Claude models show as `sonnet-5-6` or `opus-5-6`, and GPT models as `sol-6-2`. You can say them that way too: "switch model to sol 6.2".
- Fix: a long model name slid under the Mac's notch. Each side of the header now stays on its own side. When the agent's name and the model don't both fit, as in the chat, only the model is shown.

## 1.1.0
- **API spend in the notch.** When the session's model runs on an API key (Claude, for example), the top right shows what you've spent instead of the Codex meter. Click it to choose **Today**, **Last 7 days**, or **This month**, and to see the split by provider if you use more than one. The choice is also in **Settings › Notch**.
  - The amount covers all agents and channels on your gateway. OpenClaw estimates it from tokens and list prices, so it isn't an invoice. Providers you use through a subscription login are never counted as money.
  - With a Codex (ChatGPT) login, the 5-hour or weekly meter works as before. If you use both, the header follows the session's model.

## 1.0.4
- **Restart and Quit buttons in Settings**, at the bottom of every tab.
- Fix: the **Stop** button (and saying "stop") did nothing when the model or the gateway couldn't be reached. Stop now works immediately, in every state: while the model is waking, while the screen is being read or the message is being sent, mid-reply (the text so far stays), and while offline. It also denies the session's pending approval prompts. Nothing a stopped run sends later brings it back, and a stop made offline is passed on to the gateway after reconnecting.
- Fix: the chat could stay on "Waking the model" forever. A run that shows no sign of life for 2 minutes now ends with an error, so you can try again. Time spent waiting for your approval doesn't count, and long tool runs aren't affected.
- Fix: a reply that finished while NotchClaw was disconnected left the chat stuck as busy. Reconnecting now picks up the finished reply.
- Fix: answering a plugin's approval prompt now uses the gateway's plugin approval method.

## 1.0.3
- **New app icon.** A coral lobster claw reaching down out of the MacBook notch, on an indigo-to-violet background. It's drawn by `scripts/make-icon.swift` at every size, with glows scaled so the small Dock and menu sizes stay crisp.

## 1.0.2
- Fix: Screen Recording (and microphone) permission showed as on in System Settings but NotchClaw still wasn't allowed after an update. Builds were signed ad hoc, so macOS tied each grant to one exact build. Builds are now signed with a requirement based on the bundle identifier, so permissions carry over to later updates.
- **Reset Permission** buttons in **Settings › Screen** and **Settings › Voice** clear the stale entry so macOS asks again. Use them once after updating to 1.0.2 if access is on but not working, then quit and reopen NotchClaw.

## 1.0.1
- Shorter, clearer text throughout Settings.
- **Settings › Screen › Test Capture** has a **Clear** button to remove the preview.
- The usage window choice is now **5 hours** or **Weekly**. Codex (ChatGPT login) has no daily window, so "Daily" is gone from Settings and the usage meter. A saved "Daily" choice switches to 5 hours.
- The "Reading your screen…" chip shows a pulsing eye instead of a spinner.

## 1.0.0
- **Visual intelligence.** Ask NotchClaw about what's on your screen: "what's this error?", "summarize this page", "translate this", "what does this chart say?". NotchClaw captures the display you're working on with ScreenCaptureKit (never its own notch or windows), reads its text on-device with Apple's Vision framework (English, Korean, Japanese, Chinese, and 30 more languages), and sends both with your message so the agent can answer, summarize, translate, explain, or extract from it.
  - It shares the screen automatically when a message refers to it (in English, Korean, Japanese, and Chinese). The new **eye** button in the chat lights up when your screen will be shared, and a click flips it for that message. Voice questions work the same way.
  - Messages that carried your screen show a **Screen shared · App** chip, also after reloading history.
  - **Screen glow.** While NotchClaw reads your screen, the edges of your work area (below the menu bar, above the Dock, side to side) glow in the notch's Siri colors, so a capture never goes unnoticed. The glow itself never appears in screenshots.
- **NotchClaw node.** NotchClaw also joins your OpenClaw gateway as a node, so your agent can look at your screen on its own when a request needs it, even from other chats. It offers OpenClaw's standard `screen.snapshot` command, which the default macOS command policy allows, and publishes a `notchclaw_screen` agent tool and a `notchclaw-screen` skill with the node protocol (`node.pluginTools.update`, `node.skills.update`). Nothing needs configuring in OpenClaw. The gateway asks to approve the new node once: with **Admin access**, NotchClaw approves itself; otherwise **Settings › Screen** shows the exact `openclaw devices approve` / `openclaw nodes approve` command. The notch outline flashes and a toast appears every time the agent looks.
- **Settings › Screen.** Turns visual intelligence on or off (on by default; off means nothing is ever captured and the node disconnects), turns automatic sharing on or off, shows Screen Recording permission with shortcuts to grant it, has a **Test Capture** button with a preview, and shows the node's status and approval commands.
- Vision's text models load in the background at launch, and OCR has a 5-second deadline, so a cold start never holds up a reply (the image still goes out).

## 0.8.0
- **Check for Updates.** A new **Settings › Updates** tab (also in the app menu and the menu bar icon's menu) checks GitHub for the newest release. If there is one, NotchClaw downloads it, verifies its SHA-256 checksum, code signature, bundle ID, and version, swaps itself in place, and restarts. When it comes back, Settings opens to show which version you updated from. Your settings, gateway token, device identity, and approvals are kept, because they live outside the app bundle. If NotchClaw can't replace itself (for example it's running from the DMG or a read-only folder), it says why and links to the Releases page.
- Releases now include `NotchClaw-x.y.z.zip` (plus a `.sha256`) next to the DMG. In-app updates use the zip, so they never need to mount a disk image.

## 0.7.0
- **LaTeX math in replies.** Equations are typeset instead of showing raw TeX. Inline math (`\(…\)`, `$…$`) sits on the text baseline. Display math (`\[…\]`, `$$…$$`, or a bare `\begin{align}`) is centered and scrolls sideways when it's wider than the chat. Supported: fractions, roots, sub- and superscripts, sums and integrals with limits, `\left…\right` delimiters, matrices, `cases`, `aligned`, accents, `\boxed`, `\text`, Greek, `\mathbb`/`\mathcal`/`\mathbf`, and the usual operators and arrows. Math is set in the STIX Two Math font that ships with macOS, with no new dependencies. Prices like "$5 and $10" stay plain text. Right-click an equation to copy its LaTeX.

## 0.6.6
- Fix: you can scroll all the way back through a conversation. NotchClaw used to load only the last 40 transcript rows, and tool calls and results count as rows, so tool-heavy chats showed just a handful of messages. It now loads 150 rows up front and automatically fetches earlier pages when you reach the top (keeping your place), skipping past pages that contain only tool activity. An "Earlier messages" control at the top also loads more on click.

## 0.6.5
- Fix: scrolling in the chat. The panel no longer re-applies its click-through flag on every pointer update (which could cut trackpad scroll gestures off), and scrolls over the open notch that macOS delivers elsewhere are applied to the chat.
- A slim, trackless scrollbar that blends into the notch (thin translucent capsule; brightens on hover; draggable) replaces the hidden one.
- Fix: generated images now appear on live replies. Images committed to the transcript after the reply (under an internal run id) are attached as they arrive via `session.message`, matched by run, caption, or latest reply, with a short transcript re-check as a backstop.

## 0.6.4
- Fix: scrolling works again in the chat. 0.6.3 hid the scrollbar with `.scrollIndicators(.never)`, which on macOS removes the scroller and with it wheel/trackpad scrolling; the scrollbar is now hidden with an invisible overlay scroller instead.
- A **↓ button** appears at the bottom of the chat whenever you've scrolled up; click it to jump to the latest message.
- Auto-scroll is sticky: new reply text only pulls you down if you're already at the bottom, so you can read earlier messages while the agent is replying.

## 0.6.3
- Removed the scrollbar from the chat (and from wide code blocks and tables), including when macOS is set to always show scroll bars.

## 0.6.2
- **Live progress while the agent works.** Instead of sitting on "Waking the model", NotchClaw shows what the agent is doing right now: tool steps as they start and finish (with spinners and checkmarks), the agent's own commentary ("I'll check the logs first…"), its plan, and elapsed time. It's a card in the chat, a one-line caption under the agent on the home screen, and a running-tool line under a streaming reply. NotchClaw now subscribes to OpenClaw's tool-event stream to get this.

## 0.6.1
- Fix: the minimized notch no longer glows when there's no new message. Repeated terminal events for a run, the same reply committed under a second run id, silent runs, and replies you already read now leave the notch dark (and no longer duplicate the reply in chat).
- Fix: a streamed snapshot frame could repeat its last chunk of text.

## 0.6.0
- **Session picker.** The home screen's session tile shows the current session; click it to start a **New session** (no admin needed), jump to a recent session, or reset the current one (admin).
- The usage meter in the header now reads **OpenAI mark · percent · bar**.
- Session lists skip sub-agent and cron sessions and use parameters older gateways accept.

## 0.5.2
- Fix: opening Chat from the home screen no longer shows a black panel until you scroll.
- New session and Compact need OpenClaw's `operator.admin` scope. **Settings › Gateway › Admin access** can now request it, shows the exact `openclaw devices approve` command to run on the gateway host, keeps NotchClaw working on its current access while approval is pending, and switches over automatically once approved. Without admin, those buttons explain what's needed instead of failing.

## 0.5.1
- Syntax highlighting in code blocks: keywords, strings, numbers, comments, types, functions, built-ins, and decorators, for Python, Swift, JavaScript/TypeScript, shell, JSON, Go, Rust, C-family, Java/Kotlin, Ruby, SQL, YAML, CSS, PHP, and Lua. Unknown languages stay plain.

## 0.5.0
- The minimized notch opens only when the pointer is actually inside it (edges included), not when it passes nearby.
- New **Settings › Notch › Minimized notch size** tuner: adjust width and height with sliders or steppers and watch the notch resize live, outlined in blue, to match your Mac's hardware notch.
- The minimized notch's visible body now defaults to the detected hardware notch size.

## 0.4.1
- Fix: agent-generated images now display. Managed images arrive as short-lived media-ticket URLs, which NotchClaw now fetches from the gateway origin (renewing an expired ticket once); attachments missing from live events are recovered from the transcript.
- Relicensed under GPL-3.0 (previously MIT).
- README: table of contents.

## 0.4.0
- New app icon: a graphite squircle with a lit notch and spectrum claw marks.
- Native charts in replies via ```chart blocks, rendered with Swift Charts (bar, line, area, point, pie).
- Inline images generated by the agent (`image_generate`), loaded with `artifacts.download`; click to open, right-click to copy or save.
- README, screenshots, license, contributing guide, CI, and a schema-validating mock gateway.

## 0.3.2
- Hold-to-talk always opens the default screen; recognition falls back from on-device to server, and errors show in the speech bubble.
- Settings warn when the shortcut is already taken by another app.

## 0.3.1
- More natural side margins; removed the ring around the agent emoji.

## 0.3.0
- Header redesigned as "Name · model ··· n% usage"; polished controls.

## 0.2.0
- New default screen with the agent in the middle and controls around it; chat opens on demand.
- Minimized notch is a plain black box; replies glow and open in chat.
- Fixed the panel collapsing while reaching for buttons.

## 0.1.0
- First version: gateway client, notch overlay, chat, voice, usage, settings.
