# Manual QA

The automated tests cover the logic. These checks cover what needs a real display, real permissions and a human, which no headless run can do. Work through them on a Mac with the built app (`scripts/bundle.sh`, then `open build/Freefall.app`).

Tip: macOS ties permissions to the app's code signature. With the default ad-hoc signature it asks again after every rebuild. Build with `SIGN_IDENTITY="Apple Development: …" scripts/bundle.sh` to keep them.

## Permissions

- [ ] Launch with nothing granted. The window lists Screen Recording, Accessibility and Input Monitoring, each with a **Grant…** button that opens the right System Settings pane.
- [ ] Grant each one. The checklist updates within a second or two without relaunching. (Screen Recording may need a relaunch.)
- [ ] With Dry run on, only Screen Recording is required.

## Seeing the screen

- [ ] Start the scripted demo. The preview pane fills with your screen within a second.
- [ ] The purple "recording" indicator is on during a task and goes away shortly after it ends.
- [ ] The overlay text and ink you see on screen do **not** appear in the preview (Freefall's own windows are excluded).
- [ ] On a Retina display, coordinates land where the overlay says they do: the demo's square is drawn around the middle of the screen and the pointer traces it.

## Overlay

- [ ] Labels, marks and strokes draw over other apps and over full-screen apps, and clicks pass through them.
- [ ] Ink fades out by itself after about 20 seconds.
- [ ] The confirm countdown appears near its target, counts down smoothly and shows "Tab to go now · Esc to cancel".

## Pointer and keyboard (use a scratch app such as TextEdit)

Run these with a model or script that issues one command each, and check the result with your own eyes.

- [ ] `move` absolute and relative; the cursor goes where expected.
- [ ] `click`, `click right`, `click double` (selects a word), `click triple` (selects a line).
- [ ] `drag` selects text, and moves a file in Finder.
- [ ] `scroll 5` scrolls **down** and `scroll -5` scrolls **up**; `scroll 5 0` scrolls **right**. (If the direction is reversed on your setup, the sign flip lives in `InputPlanner.planScroll`.)
- [ ] `type "hello\nworld"` types two lines. Try emoji, accented letters and a 200-character string.
- [ ] `key cmd+a`, `key cmd+shift+4`, `key spotlight` (Spotlight opens), `key space_right` (switches Space).
- [ ] `hold shift` then `click` extends a selection; `release shift` lets go. After a cancel mid-`hold`, Shift is not stuck.

## Taking over

- [ ] While the demo runs, move the mouse. The pointer stops being driven, the status says "Paused", and the model is not called again until you send a message.
- [ ] The same for pressing any key, and for scrolling.
- [ ] Freefall's own pointer moves and key presses never trigger this by themselves (run the demo hands off the whole way).
- [ ] Clicking in Freefall's own window to start a task does not pause it immediately.
- [ ] After a pause, sending a new message resumes, and the model's next request mentions that you took over.

## Confirm

- [ ] During a countdown, **Tab** runs the action immediately and the Tab does not reach the app underneath.
- [ ] **Esc** cancels it and nothing runs.
- [ ] Moving the mouse cancels it. Let it run out untouched and the action runs.
- [ ] Without the Accessibility permission, Tab cancels instead of proceeding (fail safe).

## Stop

- [ ] **Control-Option-Escape** stops the task from any app, releases anything held and clears the countdown.
- [ ] The **Stop** button and the menu bar item do the same.
- [ ] If another app already owns the shortcut, the footer says so.

## Model providers

- [ ] With the OpenAI-compatible model selected and no key, the window explains what is missing and Run does nothing.
- [ ] **Test connection** with a valid LM Studio or Ollama vision model shows a green result with the model's answer ("red").
- [ ] **Test connection** with a wrong key shows the provider's complaint; with the server stopped it says nothing is listening.
- [ ] With a cloud provider, the first Run shows the consent dialog; Cancel starts nothing; "Only for this session" asks again next session; the other choice does not ask again until **Ask again before sending screenshots** is pressed in Settings.
- [ ] While a cloud session runs the banner is visible and the menu bar icon is the cloud one; with LM Studio or Ollama there is no banner and no dialog.
- [ ] Commands start executing while the model is still writing (watch the log: lines appear one by one, not all at the end).
- [ ] Stop and taking over the mouse cancel an in-flight request (the server log shows the connection closing).
- [ ] After a session, the Latency panel shows numbers and `~/Library/Logs/Freefall/Latency/` has a new `.jsonl` file with no API key in it.
- [ ] Typing an `http://` address for a public host in Settings is refused with a message asking for `https://`; `http://localhost…` and LAN addresses are accepted.
- [ ] The key survives a restart; rebuilding with an ad-hoc signature may ask for Keychain access again (sign with a stable identity to avoid that).

## Voice (GPT-Live)

These need a real microphone, speakers and an OpenAI key with GPT-Live access. A minute of talking costs about $0.05 ($0.07 with screen video).

- [ ] In Settings → Voice, **Test voice** reports how fast GPT-Live answered. With a wrong key it shows OpenAI's complaint.
- [ ] With the OpenAI provider selected, the voice section says it uses that key. With another provider it shows its own key field, and both keys survive a restart.
- [ ] The first **Talk** asks for the Microphone (the checklist gains a Microphone row), then shows the voice consent dialog. Cancel starts nothing; "Only this time" asks again next time; "Start voice" doesn't ask again until **Ask again before starting voice**.
- [ ] Turning on **Share my screen with GPT-Live** after agreeing to audio only asks again, and the dialog mentions the screen.
- [ ] Denying the Microphone shows an error and starts nothing; typed tasks still run.
- [ ] While voice is on, the banner and the menu bar waveform are visible, and macOS's orange microphone indicator is on. After **End voice** all three go away.
- [ ] Ask for something ("open Calculator"). GPT-Live acknowledges, Freefall does it, and GPT-Live says the result in a sentence. Your words and its replies appear in the log as captions.
- [ ] Ask for something long, then say "stop". Freefall stops at once, even if GPT-Live is still talking, and GPT-Live doesn't start the task again.
- [ ] Talk over GPT-Live while it is speaking. It stops talking and listens; a task that is running carries on.
- [ ] During a `confirm` countdown, "yes" runs it now, "no" cancels it (status "Paused: you said no"), and saying nothing lets it run when the countdown ends.
- [ ] With speakers (not headphones) at normal volume, GPT-Live doesn't hear itself and answer its own voice.
- [ ] **Mute** stops sending your voice (GPT-Live doesn't react to speech) and **Unmute** resumes.
- [ ] Type a prompt while voice is on. The task runs, and asking GPT-Live "what did I just ask for?" gets a sensible answer.
- [ ] Stay quiet with no task running. Voice ends after the configured quiet minutes, and the log shows the billed seconds.
- [ ] With screen sharing on, ask "what's on my screen?". GPT-Live describes it; small text may be wrong.
- [ ] After a voice session, the latency panel shows the voice rows and the billed seconds, and the `.jsonl` file has `delegation` and `voice_session` lines and no API key.

## Displays

- [ ] With two displays, the overlay and pointer mapping are right on the main display.
- [ ] Unplugging a display mid-task does not crash the app.
