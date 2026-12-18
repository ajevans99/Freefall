# Freefall

An open-source, local-first voice and screen computer-use agent for macOS.

Freefall looks at your screen and operates your Mac for you: it moves the pointer, clicks, types, scrolls and draws on a transparent overlay. Both the client (screen capture, input, overlay) and the engine (frame selection, context, command parsing) run on your Mac. The model is pluggable: local models are the goal, and you can bring your own API key for a cloud provider.

**Status:** early development. The app shell works against a scripted demo model and against any OpenAI-compatible server (OpenAI, OpenRouter, LM Studio, Ollama) with your own API key. On-device speech, an in-process local model and more providers are next. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Run it

Requires macOS 26 and Xcode 26 (Swift 6.2).

```sh
scripts/bundle.sh
open build/Freefall.app
```

Grant Screen Recording, Accessibility and Input Monitoring when asked. Pick the scripted demo, turn on **Dry run** if you want to watch without it touching anything, type something and press Run. Press **⌃⌥⎋** at any time to stop.

```sh
swift build
swift test
```

The tests need no permissions and no model.

## Use a real model

Choose **OpenAI-compatible model** and open **Provider settings** (⌘,):

| Provider | Base URL | Key |
| --- | --- | --- |
| OpenAI | `https://api.openai.com/v1` | required |
| OpenRouter | `https://openrouter.ai/api/v1` | required |
| LM Studio | `http://localhost:1234/v1` | not needed |
| Ollama | `http://localhost:11434/v1` | not needed |
| Anything else with the same API | your URL | if the server wants one |

Pick a model that accepts images, paste your key (it goes in the Keychain, never into a file) and press **Test connection**: it sends a small test image and shows what the model said. With LM Studio or Ollama everything, client and model, stays on this Mac.

Freefall asks before it first sends screenshots to a server that is not on this Mac, shows a banner while a task runs, and swaps the menu bar icon. For speed, a smaller or lower-detail model and a low reasoning effort help most. As one data point (single measurement, warm, M5 Max, a 27B vision model served by Ollama, a 2,140-token prompt including one screenshot): first text after 3.6 s with the model's default thinking, and after 0.67 s (full reply in 0.98 s, 2,135 of 2,140 prompt tokens served from cache) with reasoning effort set to `none`. The **Latency** panel shows how long it takes from a screenshot to the first command and to execution, and each session's raw numbers are saved to `~/Library/Logs/Freefall/Latency/`.

## How it works

- You say or type what you want. Freefall sends the model a screenshot and a short command language reference.
- The model replies with one command per line, such as `click 640 360` or `type "hello"`. Each line runs the moment it is complete, while the model is still writing.
- When the screen settles, the model gets a new screenshot and continues, until it writes `done`.
- If you touch the mouse or keyboard, everything queued is dropped and the model is told you took over. Consequential actions go through `confirm`, a visible countdown you can skip with Tab or cancel with Esc.

The command language is documented in [docs/COMMAND_LANGUAGE.md](docs/COMMAND_LANGUAGE.md).

## Privacy

With a local or scripted backend nothing leaves your Mac. With a cloud backend, screenshots and your request are sent to that provider using your API key. Freefall asks before the first screenshot goes to a new host, shows a banner and a different menu bar icon while a task runs, and sends nothing when no task is running. The API key is kept in the Keychain. Only loopback addresses count as "on this Mac".

## Contributing

Run `swift test` before sending a change. Anything that needs a real screen or permissions is covered by the checklist in [docs/MANUAL_QA.md](docs/MANUAL_QA.md). To exercise a real model server, set `FREEFALL_LIVE_BASE_URL` and `FREEFALL_LIVE_MODEL` (and optionally `FREEFALL_LIVE_API_KEY` and `FREEFALL_LIVE_REASONING_EFFORT`) and run `swift test --filter LiveServerTests`; it sends only a synthetic test image.

## License

MIT. See [LICENSE](LICENSE).
