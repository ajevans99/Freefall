# Diagnostics

When a task goes wrong you want to know what the model saw, what it wrote, what ran and how long each step took. Freefall keeps that in three places:

- **Session recordings** on this Mac, with a viewer in **Details** (on by default).
- **Live logs** in macOS's unified log.
- **OpenTelemetry traces**: timings and counts only, sent to a collector you run (off by default).

Their settings are in **Settings → Diagnostics**. They apply from the next session.

## Session recordings

Each session (from the first request until **End session**, ten minutes without a task, or a message after a settings change; including every follow-up and everything said while voice was on) is written to its own folder:

```
~/Library/Logs/Freefall/Sessions/20261222-142712/
  session.json        what ran and how it ended: request, backend, model, host, counts, outcome
  system-prompt.txt   the system prompt (system-prompt-2.txt if it changed mid-session)
  events.jsonl        every event, in order, one JSON object per line: {"at": <seconds since 1970>, "event": …}
  frames/frame-N.jpg  each screenshot exactly as it was sent to the model (unless screenshots are off)
```

`events.jsonl` has:

- your requests, typed or spoken;
- for each model call, the messages added since the last call (text, and references to the frames), and whether the history was compacted;
- the model's raw streamed text, token usage, and how the call ended: finished, failed (with the error) or cancelled;
- every command as parsed, lines the parser rejected, and each command's result (completed, failed with a reason, or cancelled) with when it started and finished;
- which screenshot each turn used and whether it was new, settle waits (how long, why they ended, how often the screen changed), zooms, interventions, `confirm` countdowns, notices and status changes;
- with voice: transcript phrases, delegations, spoken stop/yes/no, delegation timings and how the conversation ended.

Recordings stay on this Mac. They contain what you asked and what was typed for you, and (unless **Keep the screenshots the model saw** is off) your screen as the model saw it. API keys are never written: the provider's key only ever goes into the HTTP request, and a test runs a session with a fake key through the OpenAI-compatible backend and checks no file contains it. Freefall keeps the newest 20 recordings and deletes older ones when a new session starts; the one being written is never deleted. Turn **Record sessions** off to stop writing them.

## The viewer

**Details** (from the command bar or the menu bar) lists recordings under **Now**. A recording shows:

- A header: the request, when, how long, backend, model and settings, the outcome and how many turns, commands, failed or cancelled turns and screenshots there were.
- Your requests, voice captions, interventions, `confirm` countdowns, notices and how the task ended, in order, each with its time since the session started.
- One card per model call ("turn"):
  - The screenshot the model had in front of it, with numbered markers where pointer commands landed (blue move, pink click, purple drag, teal scroll; a faded marker means the command used the pointer's current position). Click it to enlarge. If the screen hadn't changed, the model wasn't sent a new screenshot; the card says so and shows the last one it was sent, with how many grid cells changed.
  - **Screenshot age**: how old that picture was when the request went out. A long age right after a command that changes the screen (typing in Spotlight, opening a menu) means the model was looking at a stale screen.
  - Time to first text, full reply time, and prompt, output and cached tokens.
  - The model's text, then each command with ✓, ✗ (and why) or ⊘ (cancelled), its marker number and how long it took to run.
  - Lines the parser rejected, and the error if the call failed.
  - The settle wait after the commands: how long, whether the screen went quiet or Freefall gave up waiting, and how many changes it saw.

The toolbar has **Show in Finder**, **Export as Replay…** and **Delete**.

## Turning a recording into a regression test

**Export as Replay…** writes the model's replies in the format `ScriptedBackend` replays: one `{"turn":N,"text":…,"delayMs":…}` line per streamed piece, an `{"turn":N,"error":…}` line for a call that failed, and `#` comments naming the request and model. Load it with `ScriptedTurn.parseReplay` and the engine gets exactly the same text, piece by piece, without a model.

Replays saved in `Tests/EngineTests/Replays/` are run by `ReplayTests`, which checks that each one reaches `done` without a line the parser rejects. To pin down a bug, add a focused test that loads the replay and checks the behavior you fixed. Screenshots aren't part of a replay, so tests about what the model saw need their own frames.

## Live logs

Freefall logs to the unified log under the subsystem `io.github.ajevans99.Freefall`, with categories `engine`, `backend`, `runner`, `capture`, `voice`, `ui`, `recorder` and `telemetry`. Watch it while Freefall runs:

```sh
log stream --level debug --predicate 'subsystem == "io.github.ajevans99.Freefall"'
log stream --level debug --predicate 'subsystem == "io.github.ajevans99.Freefall" && category == "engine"'
log show --last 10m --info --debug --predicate 'subsystem == "io.github.ajevans99.Freefall"'
```

Console.app shows the same with a subsystem filter. The logs say what happened (turn started, request sent, HTTP status, command failed, capture restarted, voice delegated) but not what was asked, typed or seen; use a recording for that.

Freefall only checks permissions while a window that shows them is open (setup, Settings → Permissions, or a missing-permission warning in the command bar), when it becomes active, and before it starts a task. Each check asks macOS's privacy database, so the log stays quiet otherwise.

## OpenTelemetry

Turn on **Send traces** and Freefall sends each session to an OpenTelemetry collector over OTLP/HTTP when the session ends. The default collector is `http://localhost:4318` (traces go to `/v1/traces`). Plain `http` is accepted only for this Mac or your local network; anything else needs `https`. **Send Test Trace** sends one span named `freefall.test` and says whether the collector took it.

The spans, all under the service `Freefall`:

| Span | From → to | Attributes |
| --- | --- | --- |
| `freefall.session` | session start → session end | `freefall.backend`, `server.address`, `gen_ai.request.model`, `freefall.reasoning_effort`, `freefall.dry_run`, `freefall.voice`, `freefall.requests`, `freefall.outcome`; events for each request, intervention, confirm and how the task ended |
| `freefall.turn` | screenshot captured → last command run | `freefall.turn.outcome` (and `freefall.turn.cancel_reason` or `http.response.status_code`), `freefall.commands`, `freefall.zooms`, `freefall.parse_errors`, `freefall.screen.sent`, `freefall.screen.changed_cells` |
| `freefall.capture_to_request` | screenshot captured → request sent | |
| `chat <model>` | request sent → reply finished | `gen_ai.operation.name`, `gen_ai.request.model`, `server.address`, `gen_ai.usage.input_tokens`, `gen_ai.usage.output_tokens`, `gen_ai.usage.cache_read.input_tokens`, `freefall.time_to_first_token_ms`; a `first_token` event |
| `command <kind>` | parsed → executed | `freefall.command.kind`, `freefall.command.outcome`, `freefall.command.queue_ms`, `freefall.command.capture_to_ready_ms`; error status when it failed |
| `freefall.settle` | commands done → screen quiet | `freefall.settle.reason`, `freefall.settle.screen_changes`, `freefall.settle.zooms` |
| `freefall.voice.delegation` | GPT-Live delegated → result sent | `freefall.voice.outcome`, `freefall.voice.speech_end_to_delegation_ms` |

Spans never carry screenshots, prompts, the model's text, typed text, command arguments, `confirm` labels, transcripts, error messages from commands or keys. A test runs sessions full of marker strings through the tracer and checks none reach a span.

### A collector on this Mac

[Jaeger](https://www.jaegertracing.io/docs/latest/getting-started/) is the simplest. With Docker:

```sh
docker run --rm --name jaeger -p 16686:16686 -p 4318:4318 cr.jaegertracing.io/jaegertracing/jaeger:2.23.0
```

Without Docker, download `jaeger-<version>-darwin-arm64.tar.gz` from [Jaeger's releases](https://github.com/jaegertracing/jaeger/releases) and run `./jaeger`; with no arguments it starts the same all-in-one collector. Then open <http://localhost:16686> and pick the service **Freefall**. Jaeger keeps traces in memory, so they're gone when it stops.

For dashboards as well, Grafana's all-in-one image takes OTLP on the same port: `docker run --rm -p 3000:3000 -p 4318:4318 grafana/otel-lgtm`, then open Grafana at <http://localhost:3000> and look under Explore → Tempo.

To check a collector from the command line, `FREEFALL_LIVE_OTLP=http://localhost:4318 swift test --filter LiveCollectorTests` sends a test span and a short scripted session.

## Latency logs

The per-session latency files in `~/Library/Logs/Freefall/Latency/` (see [ARCHITECTURE.md](ARCHITECTURE.md#latency)) also record model calls that failed or were cancelled, with an `outcome` field, so a gap between turns has an explanation. The latency summary in **Details** counts them separately and keeps them out of the timing distributions.
