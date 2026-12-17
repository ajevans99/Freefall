# Freefall

An open-source, local-first voice and screen computer-use agent for macOS.

Freefall looks at your screen and operates your Mac for you: it moves the pointer, clicks, types, scrolls and draws on a transparent overlay. Both the client (screen capture, input, overlay) and the engine (frame selection, context, command parsing) run on your Mac. The model is pluggable: local models are the goal, and you can bring your own API key for a cloud provider.

**Status:** early development. The app shell is working and runs against a scripted demo model; the OpenAI-compatible backend is next. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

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

## How it works

- You say or type what you want. Freefall sends the model a screenshot and a short command language reference.
- The model replies with one command per line, such as `click 640 360` or `type "hello"`. Each line runs the moment it is complete, while the model is still writing.
- When the screen settles, the model gets a new screenshot and continues, until it writes `done`.
- If you touch the mouse or keyboard, everything queued is dropped and the model is told you took over. Consequential actions go through `confirm`, a visible countdown you can skip with Tab or cancel with Esc.

The command language is documented in [docs/COMMAND_LANGUAGE.md](docs/COMMAND_LANGUAGE.md).

## Privacy

With a local or scripted backend nothing leaves your Mac. With a cloud backend, screenshots are sent to that provider, and Freefall shows a banner for as long as a task runs.

## Contributing

Run `swift test` before sending a change. Anything that needs a real screen or permissions is covered by the checklist in [docs/MANUAL_QA.md](docs/MANUAL_QA.md).

## License

MIT. See [LICENSE](LICENSE).
