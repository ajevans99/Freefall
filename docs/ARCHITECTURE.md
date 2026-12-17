# Architecture

Freefall is a macOS app that sees your screen and acts on it by writing commands. Everything runs on your Mac: the **client** (screen, input, overlay) and the **engine** (what to show the model, what it wrote). Only the model call can leave the device, and only if you choose a cloud backend.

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
| `Backends` | `ScriptedBackend` (replay and the built-in demo). Real model adapters are added here. | no |
| `Client` | Capture, input execution, overlay, input monitor, command runner and `ClientRuntime`, which wires them to an engine. | yes |
| `FreefallUI` | `AppModel` and the SwiftUI views. | no |
| `Freefall` | The executable: `@main` only. | |

The engine is a library, not a process, but it only exchanges plain `Codable` values (`ClientEvent` in, `EngineEvent` out, frames as raw BGRA bytes), so it can move into a helper process later without changing its callers.

## The loop

1. `ClientRuntime` starts capture and forwards every screenshot to the engine as `ClientEvent.frame`.
2. The user's message arrives as `.utterance`. The engine appends a user turn to the transcript (with the newest screenshot only if the screen changed enough since the last one it sent) and calls the backend.
3. The backend streams text. `StreamParser` turns it into commands **as each line completes**, so the first command can run while the model is still writing the second.
4. Each command goes out as `EngineEvent.command` and is queued on the `CommandRunner`, which runs them in order and reports `commandFinished` for every one.
5. When the model has finished and its commands have run, the engine waits for the screen to stop changing (`settleQuiet`, capped by `settleMax`), then takes the next turn. A reply with no commands is treated as the final answer; `done` ends the task.
6. The engine stops itself after `maxStepsPerTask` model calls.

### Frames

Frames are captured at 10 fps, already scaled to the size the model sees (long edge about 1280 px), and copied once into `Data`. There is no video encoding anywhere. JPEG encoding happens only when a cloud backend actually needs it.

`FrameSelector` fingerprints each frame on a 96×54 grid and only sends a new screenshot when enough cells changed. Otherwise the model is told the screen did not change.

`zoom X Y W H` makes the engine ask the client for a native-resolution crop (`captureZoom`), which comes back as a `.zoom` frame and rides on the next turn.

### Context

The transcript is append-only so provider prompt caching (or a local KV cache) keeps hitting the same prefix. The one exception is compaction: when more than 8 screenshots are in the conversation, old ones are replaced by a text placeholder in a single block, keeping the newest 3, so the prefix changes rarely instead of every turn.

## Staying in control

- **Physical input wins.** `InputMonitor` runs a listen-only event tap on its own thread. Freefall's own events carry a marker (`SystemInputExecutor.marker`) and are ignored; a real click, key press, scroll or more than a few points of pointer travel is an intervention. `InterventionClassifier` holds these rules and is pure, so it is unit tested.
- **On intervention** the runtime tells the engine (`userIntervened`, which pauses the task) and, in the same breath, drops everything on the `CommandRunner` and releases held keys and buttons. The local flush never waits for the engine.
- **Confirm countdown.** `confirm "label" MS : ACTION` shows a countdown on the overlay. While it is showing, a short-lived consuming tap swallows Tab (run now) and Esc (cancel). Without the Accessibility permission that tap cannot be created, so Tab simply counts as an intervention and cancels the action: it fails safe.
- **Global stop.** Control-Option-Escape is registered with Carbon's hot key API (no permission needed) and works from any app.
- **Dry run.** `DryRunExecutor` posts nothing and shows on the overlay what it would have done. It needs only Screen Recording.
- **Visible cloud use.** When a backend reports `isRemote`, the window shows a banner for as long as a task runs.

## Permissions

| Permission | Why |
| --- | --- |
| Screen Recording | ScreenCaptureKit |
| Accessibility | Post `CGEvent`s; install the confirm key gate |
| Input Monitoring | Listen-only event tap to notice the user taking over |

Freefall is not sandboxed. Its own windows are excluded from capture, so the model never reads its own labels.

## Testing without permissions

Everything that decides behavior is pure or injectable, and most of it is covered by tests that need no permission and no model:

- `CommandLanguage`: parsing, round-tripping, and splitting a stream at every possible byte boundary.
- `Engine`: the whole loop against a scripted backend and a `TestClock`.
- `Client`: `ScreenGeometry`, `InputPlanner`, `InterventionClassifier`, `OverlayModel`, `CommandRunner`, and `ClientRuntime` end to end with a synthetic screen, a recording executor and a fake monitor.
- `FreefallUI`: `AppModel` with a fake runtime factory.

What cannot run headless (live capture, posting real events, the event taps, drawing the overlay) is listed in [MANUAL_QA.md](MANUAL_QA.md).

## Where the next milestones plug in

- **Speech in**: produces `ClientEvent.utterance`. Nothing in the engine changes.
- **Other backends** (Anthropic, Gemini, realtime APIs, an in-process MLX model): implement `ModelBackend`, a function from `ModelRequest` to a stream of text chunks and usage. The request carries a stable `sessionID` for cache keys.
- **Guardian check**: sits between `EngineEvent.command` and `CommandRunner.enqueue` in `ClientRuntime`.
- **Tasks and memory**: engine-side notes fed through the transcript.
