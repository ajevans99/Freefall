# Architecture

Freefall is a macOS app that sees your screen and acts on it by writing commands. Everything runs on your Mac: the **client** (screen, input, overlay) and the **engine** (what to show the model, what it wrote). Only the model call can leave the device, and only if you choose a cloud backend. Voice is the other exception: it uses OpenAI's GPT-Live, which only talks and hands the work to the engine (see [Voice](#voice-gpt-live)).

```mermaid
flowchart LR
  subgraph Client["Client (this Mac)"]
    Capture["ScreenCaptureClient<br/>ScreenCaptureKit"]
    Runner["CommandRunner"]
    Exec["SystemInputExecutor<br/>CGEvent"]
    Overlay["OverlayController<br/>click-through panel"]
    Monitor["InputMonitor<br/>CGEventTap"]
  end
  subgraph Engine["Engine (in process)"]
    Loop["Engine loop"]
    Frames["FrameSelector"]
    Ctx["Transcript<br/>append-only"]
    Parser["StreamParser"]
  end
  Backend["ModelBackend<br/>scripted · OpenAI-compatible · local"]

  Capture -- "Frame" --> Loop
  Loop --> Frames --> Ctx --> Backend
  Backend -- "text stream" --> Parser --> Loop
  Loop -- "CommandEnvelope" --> Runner
  Runner --> Exec
  Runner --> Overlay
  Runner -- "CommandResult" --> Loop
  Monitor -- "user took over" --> Runner
  Monitor -- "userIntervened" --> Loop
```

## Modules

| Module | Role | Needs permissions |
| --- | --- | --- |
| `CommandLanguage` | Grammar, tokenizer, `Command` model, streaming line parser, reference text. No dependencies. | no |
| `Engine` | The session loop: frame selection, append-only transcript, backend calls, settling, interventions. Talks to the outside only through `ClientEvent` and `EngineEvent`. | no |
| `Backends` | `ScriptedBackend` (replay and the built-in demo) and `OpenAICompatibleBackend`: Chat Completions over SSE for OpenAI, OpenRouter, LM Studio, Ollama and similar. No permissions, no dependencies beyond `URLSession`. | no |
| `Client` | Capture, input execution, overlay, input monitor, command runner and `ClientRuntime`, which wires them to an engine. | yes |
| `Voice` | GPT-Live: the event protocol, `LiveSession`, the WebSocket transport, WebRTC signaling, and `VoiceConversation`, which bridges GPT-Live's client delegation to Freefall's runtime. Depends on `Engine` for its event types only. | no |
| `VoiceWebRTC` | `WebRTCLiveTransport`: microphone, speaker and optional screen video over WebRTC, using LiveKit's prebuilt `LiveKitWebRTC.framework` (pinned exact). | microphone |
| `Diagnostics` | Session recordings: `SessionRecorder` (writes a session's folder off the main thread), `RecordingBackend` (a `ModelBackend` decorator that records each request, the exact JPEGs sent and the streamed reply), `RecordingStore` (folders and retention), `SessionRecording` (reads a folder back into a per-turn timeline), `PointerMarkers` and `ReplayExporter`. | no |
| `Telemetry` | `SessionTracer`, which turns a session's events into OpenTelemetry spans, and `TracePipeline` (OTLP/HTTP export via `opentelemetry-swift`). | no |
| `FreefallUI` | `AppModel`, `SettingsModel`, `SetupModel`, `RecordingsModel`, Keychain, the command bar and its panel, setup, details (with the recordings viewer), settings and the permission helper. It reaches voice through `VoiceClient`, so it doesn't link WebRTC. | no |
| `Freefall` | The executable: `@main` and the app delegate, which plugs `WebRTCLiveTransport` into `VoiceClient` and starts the command bar. `scripts/bundle.sh` embeds and signs the framework and the icon. | |

The engine is a library, not a process, but it only exchanges plain `Codable` values (`ClientEvent` in, `EngineEvent` out, frames as raw BGRA bytes), so it can move into a helper process later without changing its callers.

## The app

```mermaid
flowchart LR
  Bar["CommandBarController<br/>non-activating NSPanel"] --> View["CommandBarView<br/>capsule + ActivityFeedView"]
  View --> Model["AppModel"]
  Setup["Set Up Freefall<br/>SetupView · SetupModel"] --> Model
  Details["Details window<br/>preview · log · latency · recordings"] --> Model
  Model -- "SessionEvent" --> Observers["SessionRecorder · SessionTracer"]
  Model -- "grantButtonTapped" --> Guide["PermissionGuideClient"]
  Guide --> Settings["System Settings pane"]
  Guide --> Helper["PermissionHelperController<br/>panel with the drag tile"]
  Model --> Runtime["ClientRuntime"]
```

- **Command bar.** `CommandBarController` owns a borderless, non-activating `NSPanel` that floats on every Space. Typing in it doesn't activate Freefall, so the app you were using stays in front. The panel is anchored by the middle of its bottom edge; the feed grows upward, and the spot is remembered after you drag it. The controller watches `AppModel.isCommandBarShown` and `isTaskRunning` (`Observations`). ⌃⌥Space (a second `GlobalHotkey`) and a Dock click show it. Esc, a ✕ that appears on hover (not while a task runs) and the menu bar's **Hide Command Bar** clear `isCommandBarShown`.
- **Out of the model's way.** Freefall's windows are excluded from capture, so the model can't see the bar. While a task runs, the panel ignores the mouse, so synthetic clicks land on the app underneath. It also gives up key status, so typing goes to that app. While you move the mouse Freefall holds its actions (`AppModel.isPointerBusy`), so the bar takes clicks then, and again once the task pauses or ends.
- **Feed.** `AppModel.activity` is the bar's feed for the current session: what you asked, `ActivityStep` (a command in words, with repeats counted), captions, notes, warnings and an `ActivityResult`. `log` keeps the raw lines for **Details**. Five seconds after a task stops, `AppModel.isFeedCollapsed` folds the steps into one line (`FoldedActivity`: the latest request and a step count) above how it ended; the pointer over the bar (`commandBarHoverChanged`) or new activity opens it again. The screenshot and voice consents are cards in the feed rather than dialogs, and so is the `confirm` countdown (`PendingConfirm`). The countdown card has no buttons, because the bar lets clicks through while a task runs and a click counts as taking over; Tab, Esc and the spoken answers apply.
- **Setup.** `SetupModel` steps through `SetupStep`, passing over permissions that are already granted. A step moves on by itself a second after the permission poll reports it granted. `AppModel.watchPermissions()` polls every second, but only while a view that shows permissions is on screen (setup, Settings → Permissions, the command bar's missing-permission warning); otherwise permissions are checked when Freefall becomes active and before a task starts. `AppSettings.setupCompleted` records that setup was finished; setup opens at launch until then, or when a task permission is turned off.
- **Granting a permission.** `grantButtonTapped` asks macOS first: the system prompt, which also adds Freefall to the list the first time. If that didn't grant it, `PermissionGuideClient` opens the privacy pane and shows the helper panel. The helper holds `AppBundleTile`, which drags `Bundle.main.bundleURL` with the pasteboard types Finder uses for a file drag (`AppBundleDragItem`; approach from PermissionFlow, MIT). System Settings' lists accept such a drop. The helper finds the System Settings window through `CGWindowListCopyWindowInfo` bounds, which need no permission, and places itself beside it with `HelperPanelPlacement`. It closes once the permission is granted or System Settings quits. The microphone list doesn't take drops, so the microphone uses macOS's prompt, or the pane after a "no".

## The loop

1. `ClientRuntime` starts capture and forwards every screenshot to the engine as `ClientEvent.frame`.
2. The user's message arrives as `.utterance`. The engine appends a user turn to the transcript (with the newest screenshot only if the screen changed enough since the last one it sent) and calls the backend.
3. The backend streams text. `StreamParser` turns it into commands **as each line completes**, so the first command can run while the model is still writing the second.
4. Each command goes out as `EngineEvent.command` and is queued on the `CommandRunner`, which runs them in order and reports `commandFinished` for every one.
5. When the model has finished and its commands have run, the engine waits for the screen to stop changing (`settleQuiet`, capped by `settleMax`), then takes the next turn. A reply with no commands is treated as the final answer; `done` ends the task.
6. The engine stops itself after `maxStepsPerTask` model calls.

### Sessions

A session is one `ClientRuntime` and one engine conversation, so a follow-up message sees every earlier turn. It starts with the first message and stays open between tasks. When a task finishes, stops, fails or pauses (and voice is off), `AppModel` lets the overlay's last marks linger, then calls `ClientRuntime.pauseCapture()`. That sends `ClientEvent.pauseScreen`; the engine ignores it while a task is running, and otherwise forgets its last screenshot, drops frames still in flight and answers `EngineEvent.screenWanted(false)`, on which the runtime stops capture and hides the overlay. The next utterance finds no screenshot, so the engine goes to `waitingForScreen` and emits `screenWanted(true)`; the runtime starts capture again and the fresh first frame starts the turn. Because the engine decides, a message that arrives while capture is pausing is never left without a screen. The runtime applies `screenWanted` changes one at a time, in order. If capture can't start again, or macOS ends the stream, the runtime sends `captureFailed`: the task fails and capture stays off until the next message asks for it.

The session ends on **End session**, after `AppModel.idleSessionTimeout` (10 minutes) with no task, or when a message arrives after the backend, provider, Dry run or diagnostics settings changed: that session ends first and the message starts a new one with the new settings.

### Frames

Frames are captured at 10 fps, already scaled to the size the model sees (long edge about 1280 px), and copied once into `Data`. There is no video encoding anywhere. JPEG encoding happens only when a cloud backend actually needs it.

`FrameSelector` fingerprints each frame on a 96×54 grid and only sends a new screenshot when enough cells changed. Otherwise the model is told the screen did not change.

`zoom X Y W H` makes the engine ask the client for a native-resolution crop (`captureZoom`), which comes back as a `.zoom` frame and rides on the next turn.

### Context

The transcript is append-only so provider prompt caching (or a local KV cache) keeps hitting the same prefix. The one exception is compaction: when more than 8 screenshots are in the conversation, old ones are replaced by a text placeholder in a single block, keeping the newest 3, so the prefix changes rarely instead of every turn.

## The OpenAI-compatible backend

`OpenAICompatibleBackend` sends the whole transcript to `POST {baseURL}/chat/completions` with `stream: true` and yields each text delta as it arrives, so the engine can run a command while the model is still writing the next one. Notes:

- **One adapter, many servers.** Presets for OpenAI, OpenRouter, LM Studio and Ollama only fill in a base URL, a default model, which token-limit field to send (`max_completion_tokens` for OpenAI, `max_tokens` elsewhere) and extra headers. Anything else that speaks the same API works with the Custom preset.
- **Screenshots** are JPEG data URLs. `FrameEncodingCache` encodes each frame once, so the append-only transcript produces identical bytes every turn (which keeps provider prefix caches hitting) and the CPU cost is paid once per frame. `imageDetail` maps to OpenAI's `detail` hint.
- **Caching hints.** `prompt_cache_key` carries the session ID for OpenAI. Token usage, including cached prompt tokens when the provider reports them, comes back through `ModelChunk.usage` and shows up in the latency log.
- **Streaming.** `ServerSentEventDecoder` is a byte-at-a-time decoder (any line ending, comments, multi-line `data:`), tested one byte at a time and through the real `URLSession` with replies split at several sizes. A server that ignores `stream` and answers with a plain JSON body is also handled.
- **Errors** become readable sentences (`OpenAIBackendError`): missing key, rejected key, rate limit with `Retry-After`, server errors, an unreachable server, and error objects sent inside the stream. Text received before a dropped connection is kept.
- **Cancellation.** Cancelling the consumer, which the engine does on stop, intervention and redirection, cancels the `URLSession` task and closes the connection.
- **Where the key lives.** The API key is stored in the Keychain (one item per provider preset) and is never part of the saved settings. Everything else is in `UserDefaults`.
- **Consent.** The first time a task would send screenshots to a server that is not on this Mac, `AppModel` asks (once per host, or just for this session). Only loopback addresses count as local; a server elsewhere on your network is still another machine.
- **Encryption.** The backend and the settings refuse plain `http` unless the host is on this Mac or your own network (loopback, private and link-local addresses, `.local` and single-label names), so a key and screenshots never cross the internet unencrypted. The app's Info.plist sets `NSAllowsLocalNetworking`, so App Transport Security lets those local `http` servers through; the rule above is what keeps public hosts on `https`. Credentials typed into the base URL are rejected; use the key field.
- **Connection test.** `checkConnection()` sends a small request with a red test image and reports what the model said, so a wrong URL, key, model or a model without vision fails in Settings and not in the middle of a task.

## Voice (GPT-Live)

GPT-Live (`gpt-live-1.2`) is a full-duplex voice model. Freefall runs it in **client delegation** mode (`delegation` omitted from the session). GPT-Live holds the conversation; when it decides the user wants something done it sends `session.delegation.created`, and the app does the work. That event carries no text, so `VoiceConversation` keeps its own record of what was said from the transcript events (`ConversationLedger`).

```mermaid
sequenceDiagram
  participant U as User
  participant L as GPT-Live
  participant V as VoiceConversation
  participant R as ClientRuntime + Engine
  U->>L: speech (WebRTC audio)
  L-->>V: input_transcript.delta
  L-->>V: delegation.created
  L->>U: "Got it, sending it now."
  V->>R: utterance: what the user said + note
  R-->>V: commands, status
  V->>L: thinking.append: progress summary (at most every 4 s)
  R-->>V: finished "Sent."
  V->>L: commentary.append "Freefall finished the task: Sent."
  L->>U: "Done, it's sent."
```

**Mapping.**

| GPT-Live | Freefall |
| --- | --- |
| `delegation.created` | GPT-Live voices its own short acknowledgment (Freefall leaves that on). The user's words since the last handoff, plus a line of what GPT-Live had just said, go to the runtime as an ordinary request (`ClientEvent.utterance`). It replaces a running task, exactly like typing a new prompt. A delegation with no new speech is answered with "nothing new" and ignored. |
| (none) | Each spoken request carries an app note: it is a speech transcript and the `done` message will be read aloud, so keep it short. The note rides on the request, not in the system prompt, so the cached prompt prefix is the same with and without voice. |
| `commentary.append` | Results: `done` messages, questions, failures. GPT-Live says them in its own words. |
| `thinking.append` | Progress (a summary of commands, at most every 4 s), pauses, stops and what the user typed. Used in later replies; not spoken when it arrives. |
| `session.close` → `session.closed` | End voice or the quiet-minutes timer. The final usage is the billed seconds. |

**Spoken commands Freefall acts on itself.** Some words must work even if GPT-Live misses them or is mid-sentence. `SpokenIntent` recognises a few short phrases (up to five words from a small vocabulary; any negation, as in "don't stop", disqualifies the phrase):

| Heard | When | What happens |
| --- | --- | --- |
| "stop", "wait", "cancel", "hold on"… | a task is running | Stops at once, the same as the Stop button. GPT-Live is told it stopped. |
| "yes", "go ahead", "send it"… | a `confirm` countdown is showing | Runs the action now, like Tab. Settles for 300 ms first, so "yes but…" is not taken as a yes. |
| "no", "don't", "cancel"… | a `confirm` countdown is showing | Cancels the action, like Esc, and pauses the task with `InputScope.voice`. The model is told "The user said no to the action you were about to take". |
| silence | a `confirm` countdown is showing | The countdown runs out and the action goes ahead, exactly as without voice. |

Talking over GPT-Live (barge-in) only interrupts its speech; GPT-Live handles that itself. It is not a physical takeover, and a running task carries on unless the user says stop or asks for something else. Touching the mouse or keyboard still pauses the task as always, and GPT-Live is told.

**Lifecycle.** The microphone button checks the key, asks for the microphone, shows the voice consent card (and the screenshot consent for a cloud task provider), then starts a session or joins the open one, and keeps it open while voice is on. Capture runs while voice shares the screen, and otherwise from the first spoken task until voice ends. When voice ends, the session goes idle as it does after a typed task. Voice ends on **End** (the waveform button), **End session**, when GPT-Live closes the session (its time limit, a content stop, a lost connection), or after `idleMinutes` (default 2) with no speech, no task and no countdown.

**Transports.** The app uses WebRTC: `POST /v1/live/sessions` with the SDP offer starts the session, the microphone and GPT-Live's voice are audio tracks, and events go over the `oai-events` data channel. WebRTC's audio engine runs with Apple's voice processing on, so GPT-Live doesn't hear itself through the speakers. Screen video, when enabled, is a send-only H.264 track that must be in the first offer; frames are capped at 2 per second. GPT-Live refuses an offer without an audio section, so even without a microphone the transport offers receive-only audio. The WebSocket transport carries the same events plus base64 PCM; the tests, the opt-in live tests and the Settings check use it.

**Privacy.** Voice is the one feature that sends audio off the Mac. The consent card lists what goes to OpenAI: microphone audio, typed prompts, progress summaries, and screen video if that setting is on. Agreeing to audio only does not cover screen sharing. Voice uses the OpenAI provider's Keychain item. While voice is on, the command bar says what is being sent, with the billed seconds, and the menu bar shows a waveform.

## Latency

`Engine` emits a `turnLatency` for every model call and a `commandLatency` for every command. `LatencyRecorder` collects them and `LatencySummary` reports median, p90 and worst case (nearest-rank, so every number is a real measurement) for:

| Measure | Meaning |
| --- | --- |
| Screen → first command | Screenshot captured until the first command it produced was parsed: how long you wait before anything happens. The headline number. |
| Screen → every command | The same, for each command; later commands in a reply take longer. |
| Command ready → executed | Parsed until the client reports it done. |
| Model: first words / full reply | Request sent until the first text / the end of the reply. |
| Prompt cache hit | Cached prompt tokens over prompt tokens, when the provider reports both. |
| Voice: speech end → handed over | The user stopped speaking until GPT-Live delegated, on GPT-Live's own timeline. |
| Voice: handed over → first command / result back | The delegation arrived until the engine's first command, and until the result was sent back to GPT-Live. |

Every model call gets a `turnLatency`, including one that failed or was cancelled (`TurnOutcome`, with a `TurnCancellation` reason such as `userIntervened` or `newMessage`). Those are counted separately and left out of the distributions. **Details** shows these live, plus the seconds GPT-Live billed. When a session ends, the raw measurements are saved as JSON lines to `~/Library/Logs/Freefall/Latency/` (a `session` line naming the backend, then one `turn`, `command`, `delegation` or `voice_session` line each, dates as seconds since 1970), so providers and models can be compared with `jq`.

## Diagnostics

`AppModel` hands everything it learns about a session to its `SessionObserver`s as `SessionEvent`s: the request, every `ClientRuntime.Event` except raw frames, and voice events. The observers are a `SessionRecorder` when **Record sessions** is on and a `SessionTracer` when **Send traces** is on. `RecordingBackend` wraps the selected backend in `RuntimeFactory`, so the recorder also sees each model request (the messages added since the last one, the system prompt when it changes, the frames as the backend encoded them via `ModelBackend.encodedImage(for:)`) and the raw stream, including failures and cancellations. The engine adds `EngineEvent.trace` for what only it knows: a new conversation, which screenshot a turn used and how much the screen had changed (`screenChosen`), and settle waits (`settleStarted`/`settleEnded`).

The recorder writes on a background task; the tracer builds each turn's spans with explicit start and end times once the next turn starts or the session ends, and the pipeline exports them in batches. Both finish when the runtime shuts down. Every module logs through `FreefallLog` (subsystem `io.github.ajevans99.Freefall`, one category per module). See [DIAGNOSTICS.md](DIAGNOSTICS.md) for the files, the viewer, replays, logs and spans.

## Staying in control

- **Physical input wins.** `InputMonitor` runs a listen-only event tap on its own thread. Freefall's own events carry a marker (`SystemInputExecutor.marker`) and are ignored; a real click, key press or scroll is an intervention. More than a few points of real pointer travel is not: it is reported as `pointerActive`, at most five times a second. `InterventionClassifier` holds these rules and is pure, so it is unit tested.
- **On intervention** the runtime tells the engine (`userIntervened`, which pauses the task) and, in the same breath, drops everything on the `CommandRunner` and releases held keys and buttons. The local flush never waits for the engine.
- **Moving the mouse** makes the monitor send `pointerMoved`, and `CommandRunner` holds pointer and keyboard actions (overlay ink, `wait` and `release` go on) until the pointer has been still for a second. It reports `pointerBusy` while the user moves the mouse, and `waitingForPointer` while an action is held. A held action goes ahead 150 ms after `pointerBusy(false)`, so the command bar has stopped taking clicks by then. A takeover or stop drops it like anything else queued. The task never pauses for movement alone.
- **Confirm countdown.** `confirm "label" MS : ACTION` shows a countdown on the overlay. While it is showing, a short-lived consuming tap swallows Tab (run now) and Esc (cancel). Without the Accessibility permission that tap cannot be created, so Tab simply counts as an intervention and cancels the action: it fails safe.
- **Global stop.** Control-Option-Escape is registered with Carbon's hot key API (`GlobalHotkey`, no permission needed) and works from any app. Each hot key's handler checks the pressed key's ID, so the stop and command bar shortcuts never trigger each other.
- **Dry run.** `DryRunExecutor` posts nothing and shows on the overlay what it would have done. It needs only Screen Recording.
- **Visible cloud use.** When the selected backend is not on this Mac, the model chip shows an orange cloud, the feed says where screenshots go while a session runs, and the menu bar icon changes. Before the first screenshot goes to a new host, a card in the command bar asks for permission.

## Permissions

| Permission | Why |
| --- | --- |
| Screen Recording | ScreenCaptureKit |
| Accessibility | Post `CGEvent`s; install the confirm key gate |
| Input Monitoring | Listen-only event tap to notice the user taking over |
| Microphone | Voice only. It joins the checklist when you first press the microphone button, and setup offers it as a step you can skip. |

Freefall is not sandboxed. Its own windows are excluded from capture, so the model never reads its own labels. macOS keys the permissions to the code signature, so sign builds with a stable identity. `INSTALL=1 scripts/bundle.sh` keeps one copy in `~/Applications`, so System Settings has a single Freefall to list.

## Testing without permissions

Everything that decides behavior is pure or injectable, and most of it is covered by tests that need no permission and no model:

- `CommandLanguage`: parsing, round-tripping, and splitting a stream at every possible byte boundary.
- `Engine`: the whole loop against a scripted backend and a `TestClock`; latency summaries and the JSONL export, including failed and cancelled turns; trace events; and every replay in `Tests/EngineTests/Replays/` run to `done`.
- `Diagnostics`: a real engine recorded end to end (files, frames as sent, outcomes, compaction, retention), the reader's timeline, pointer markers, replay export round-trips, and a fake API key that must appear in no file.
- `Telemetry`: the span tree, attributes and error status against an in-memory exporter, and marker strings (request, typed text, transcripts, labels, failure reasons) that must reach no span.
- `Backends`: the OpenAI-compatible adapter against a `URLProtocol` stub (headers, body, SSE split at every size, error mapping, dropped connections, cancellation) and against a real loopback HTTP server, to prove text arrives while the server is still talking.
- `Client`: `ScreenGeometry`, `InputPlanner`, `InterventionClassifier`, `OverlayModel`, `CommandRunner`, and `ClientRuntime` end to end with a synthetic screen, a recording executor and a fake monitor.
- `FreefallUI`: `AppModel` and `SettingsModel` with a fake runtime factory (sessions are recorded into a temporary store; tracing gets a fake pipeline), an in-memory Keychain, and fake connection tester and latency log. The system Keychain gets one real round trip test (skipped when `CI` is set). The voice lifecycle (consent, permissions, delegation to a real runtime, captions, typed prompts, muting, the quiet-minutes timer, the latency log) runs against a fake GPT-Live. The command bar's feed (and its folding) and confirm card, setup's progression, guided granting, the helper's placement and the drag pasteboard are tested too.
- `Voice`: the event protocol, the WebSocket transport against a loopback server, signaling against a `URLProtocol` stub, and `VoiceConversation` against a fake transport and a `TestClock` (delegation, spoken stop/yes/no, progress, results, interruptions, idle).
- `VoiceWebRTC`: real WebRTC between two peer connections on this Mac, with an in-process stand-in for OpenAI that answers the offer. It checks the event channel, H.264 screen video actually decoding on the other side, and refused keys. No audio devices are touched.

What cannot run headless (live capture, posting real events, the event taps, drawing the overlay) is listed in [MANUAL_QA.md](MANUAL_QA.md).

## Where the next milestones plug in

- **Speech in**: GPT-Live already produces `ClientEvent.utterance` through `VoiceConversation`. On-device speech would do the same, with `VoiceTaskControl` as the seam.
- **Other backends** (Anthropic, Gemini, realtime APIs, an in-process MLX model): implement `ModelBackend`, a function from `ModelRequest` to a stream of text chunks and usage. The request carries a stable `sessionID` for cache keys. `BackendKind`, `RuntimeFactory` and the settings model are where a new one is selected and configured.
- **Guardian check**: sits between `EngineEvent.command` and `CommandRunner.enqueue` in `ClientRuntime`.
- **Tasks and memory**: engine-side notes fed through the transcript.
