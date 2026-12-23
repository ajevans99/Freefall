# Freefall

An open-source, local-first voice and screen computer-use agent for macOS.

Freefall looks at your screen and operates your Mac for you: it moves the pointer, clicks, types, scrolls and draws on a transparent overlay. Both the client (screen capture, input, overlay) and the engine (frame selection, context, command parsing) run on your Mac. The model is pluggable: local models are the goal, and you can bring your own API key for a cloud provider.

**Status:** early development. The app shell works against a scripted demo model and against any OpenAI-compatible server (OpenAI, OpenRouter, LM Studio, Ollama) with your own API key. You can also talk to it: OpenAI's GPT-Live holds the spoken conversation and hands the work to Freefall. On-device speech, an in-process local model and more providers are next. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Run it

Requires macOS 26 and Xcode 26 (Swift 6.2).

```sh
scripts/bundle.sh
open build/Freefall.app
```

The first launch opens **Set Up Freefall**, which takes you through Screen Recording, Accessibility and Input Monitoring one at a time, then Microphone (optional, for voice) and a model. **Open System Settings** opens the right privacy pane. A small panel then follows the System Settings window with Freefall's icon in it: drag the icon into the list and turn its switch on. Each step moves on by itself once macOS reports the permission. Screen Recording takes effect only after Freefall restarts, so that step has a **Relaunch Freefall** button.

After setup, Freefall lives in a floating command bar. Press **⌃⌥Space** (or click the Dock icon) to show or hide it, type what you want and press Return. Esc, the ✕ that appears when you hover over the bar, and the menu bar's **Hide Command Bar** hide it too. Its model chip picks the scripted demo or your provider and has **Dry run**, which shows what Freefall would do without touching anything. The feed above the bar shows each step in words, then how the task ended; a few seconds later the steps fold into one line, and pointing at the bar shows them again. **Details** opens the live screen preview, the raw command log, latency and recordings of earlier sessions. Press **⌃⌥⎋** at any time to stop, or click, scroll or type to take over. Just moving the mouse doesn't stop anything: Freefall waits until it has been still for a second before its next click or keystroke. While a task runs the bar lets clicks through and gives the keyboard back to your app: the model can't see Freefall's windows, so it must never click or type into them. While you move the mouse, the bar takes clicks again, so you can reach **Stop**.

Messages you type while a session is open continue one conversation, so a follow-up like "now do the same in Notes" knows what came before. Between tasks Freefall stops capturing your screen and waits. The session ends after ten minutes with no task, when you click **End session** in the feed, or when your next message follows a change to the model chip or Dry run (that message starts a new session with the new settings).

### Keep your permissions across rebuilds

macOS ties these permissions to the app's code signature. An ad-hoc signature (the default) changes with every build, so macOS forgets what you granted each time. Sign with a stable identity, and install every build to the same place:

```sh
security find-identity -v -p codesigning          # pick an "Apple Development" identity
INSTALL=1 SIGN_IDENTITY="Apple Development: …" scripts/bundle.sh
open ~/Applications/Freefall.app
```

`INSTALL=1` quits any running Freefall, replaces `~/Applications/Freefall.app` in place (`INSTALL_DIR` changes the folder) and prints the path. Builds from any checkout or worktree then become the same app, so System Settings lists one Freefall and the setup's drag tile always points at that copy. If two certificates share a name, pass the SHA-1 hash that `security find-identity` prints. Ad-hoc builds installed this way still lose their permissions on every install.

```sh
swift build
swift test
```

The tests need no permissions and no model.

## Use a real model

Choose **OpenAI-compatible model** in the command bar's model chip and open **Model Settings…** (⌘,):

| Provider | Base URL | Key |
| --- | --- | --- |
| OpenAI | `https://api.openai.com/v1` | required |
| OpenRouter | `https://openrouter.ai/api/v1` | required |
| LM Studio | `http://localhost:1234/v1` | not needed |
| Ollama | `http://localhost:11434/v1` | not needed |
| Anything else with the same API | your URL | if the server wants one |

Pick a model that accepts images, paste your key (it goes in the Keychain, never into a file) and press **Test connection**: it sends a small test image and shows what the model said. With LM Studio or Ollama everything, client and model, stays on this Mac.

Freefall asks before it first sends screenshots to a server that is not on this Mac, marks the model chip with an orange cloud, says so above the bar while a task runs, and swaps the menu bar icon. For speed, a smaller or lower-detail model and a low reasoning effort help most. OpenAI's default here is `gpt-6.1-terra`. In one run against `api.openai.com` with its default reasoning effort it answered both turns with the right commands: first text after 1.82 s (full reply 1.95 s), then 1.40 s (1.55 s) on the second turn, when 2,291 of 2,338 prompt tokens came from cache. That was a 2,300-token prompt with one 1280×720 screenshot. Terra takes reasoning effort `none`, `low`, `medium`, `high` and `xhigh`, but refuses `minimal`. The previous default, `gpt-6-luna`, costs a tenth as much and answered sooner (first text after 0.88–1.13 s in two warm runs); type it into Settings if speed matters more. With effort `none` luna was faster still (0.78 s) but sometimes answered in prose instead of commands, so Freefall leaves the effort on the model's default. As a local data point (single measurement, warm, M5 Max, a 27B vision model served by Ollama, a 2,140-token prompt including one screenshot): first text after 3.6 s with the model's default thinking, and after 0.67 s (full reply in 0.98 s, 2,135 of 2,140 prompt tokens served from cache) with reasoning effort set to `none`. The **Latency** section of **Details** shows how long it takes from a screenshot to the first command and to execution, and each session's raw numbers are saved to `~/Library/Logs/Freefall/Latency/`.

## Talk to it

Press the microphone in the command bar and speak. OpenAI's GPT-Live (`gpt-live-1.2`) listens and answers out loud. When you ask for something on your Mac, it hands the request to Freefall, which does the work with whichever model you chose above and reports back for GPT-Live to put into words. This is GPT-Live's *client delegation* mode: GPT-Live never touches your Mac itself.

- It uses your OpenAI API key (the one above, or its own field in **Settings → Voice** when another provider does the tasks). GPT-Live costs about $0.05 a minute, $0.07 with screen video, plus the task model's tokens.
- Say "stop", "wait" or "cancel" while a task runs and Freefall stops at once, without waiting for GPT-Live. While a `confirm` countdown is showing, "yes" runs the action now and "no" cancels it; saying nothing lets it go ahead as usual.
- You can keep typing while voice is on; GPT-Live is told what you typed.
- Voice ends when you press **End** (the waveform button) or after a few quiet minutes (2 by default).
- **Share my screen with GPT-Live** (off by default) also streams the screen as video so it can talk about what's there. Freefall's own model gets its screenshots either way.

## How it works

- You say or type what you want. Freefall sends the model a screenshot and a short command language reference.
- The model replies with one command per line, such as `click 640 360` or `type "hello"`. Each line runs the moment it is complete, while the model is still writing.
- When the screen settles, the model gets a new screenshot and continues, until it writes `done`.
- If you click, scroll or press a key, everything queued is dropped and the model is told you took over. If you only move the mouse, Freefall waits until it is still before its next action. Consequential actions go through `confirm`, a visible countdown you can skip with Tab or cancel with Esc. The command bar shows it too.

The command language is documented in [docs/COMMAND_LANGUAGE.md](docs/COMMAND_LANGUAGE.md).

## When something goes wrong

Every session is recorded on your Mac, in `~/Library/Logs/Freefall/Sessions/`: the screenshots the model was sent, what it wrote, every command and how it went, and how long each step took. Open **Details** to go through a recording turn by turn, with markers on each screenshot where the model clicked, and export it as a replay for a regression test. Freefall also logs to the unified log (`log stream --level debug --predicate 'subsystem == "io.github.ajevans99.Freefall"'`) and can send OpenTelemetry traces (timings and counts, never content) to a collector such as Jaeger. All of this is in **Settings → Diagnostics** and explained in [docs/DIAGNOSTICS.md](docs/DIAGNOSTICS.md).

## Privacy

With a local or scripted backend nothing leaves your Mac. With a cloud backend, screenshots and your request are sent to that provider using your API key. Session recordings stay on your Mac and never contain API keys; turn them, or just their screenshots, off in **Settings → Diagnostics**. Traces are off unless you turn them on, go only to the collector you name, and carry no screenshots, prompts, typed text or transcripts. Freefall asks before the first screenshot goes to a new host, says so above the command bar and shows a different menu bar icon while a task runs, and sends nothing when no task is running: between tasks it doesn't capture the screen at all.

Voice is cloud-only for now. While it is on, your microphone audio, anything you type and short summaries of what Freefall is doing go to OpenAI. So does a live video of your screen, if you turned that on. Freefall asks before the first conversation (and again if you later turn on screen sharing), shows what is being sent above the command bar and a waveform in the menu bar while voice is on, and turns the microphone off when voice ends. The API key is kept in the Keychain. Only loopback addresses count as "on this Mac".

## Contributing

Run `swift test` before sending a change. Anything that needs a real screen or permissions is covered by the checklist in [docs/MANUAL_QA.md](docs/MANUAL_QA.md). To exercise a real model server, set `FREEFALL_LIVE_BASE_URL` and `FREEFALL_LIVE_MODEL` (and optionally `FREEFALL_LIVE_API_KEY` and `FREEFALL_LIVE_REASONING_EFFORT`) and run `swift test --filter LiveServerTests`; it sends only a synthetic test image. To try GPT-Live, set `FREEFALL_LIVE_VOICE=1` and `FREEFALL_LIVE_API_KEY` and run `swift test --filter "LiveVoiceTests|LiveAppVoiceTests|LiveScreenShareTests"`. Together these cost a few cents: a start-and-close check, a spoken request carried out by the engine, and a check of whether GPT-Live can read text on a shared screen. Keep the Mac awake while they run. To check sending traces, start a collector (see [docs/DIAGNOSTICS.md](docs/DIAGNOSTICS.md)) and run `FREEFALL_LIVE_OTLP=http://localhost:4318 swift test --filter LiveCollectorTests`.

## License

MIT. See [LICENSE](LICENSE).
