# Manual QA

The automated tests cover the logic. These checks cover what needs a real display, real permissions and a human, which no headless run can do. Work through them on a Mac with the built app: `INSTALL=1 SIGN_IDENTITY="Apple Development: …" scripts/bundle.sh`, then `open ~/Applications/Freefall.app`.

Tip: macOS ties permissions to the app's code signature. With the default ad-hoc signature it asks again after every rebuild, and that is still true with `INSTALL=1`. Sign with a stable identity to keep them. `INSTALL=1` puts every build at the same path, so System Settings shows one Freefall.

## Install

- [ ] `INSTALL=1 SIGN_IDENTITY=… scripts/bundle.sh` while Freefall is running quits it, replaces `~/Applications/Freefall.app` and prints that path. A second run from another worktree replaces the same copy.
- [ ] The installed app shows Freefall's icon in Finder, the Dock and the System Settings lists.
- [ ] After reinstalling with the same identity, permissions are still granted. After an ad-hoc install (no `SIGN_IDENTITY`), the script warns and macOS asks again.

## Permissions and setup

- [ ] Launch with nothing granted and setup never done. **Set Up Freefall** opens on the welcome step; no command bar yet.
- [ ] On each of Screen Recording, Accessibility and Input Monitoring, **Open System Settings** opens the right pane. A small helper panel appears beside the System Settings window with Freefall's icon and follows the window when you move it.
- [ ] Drag the icon from the helper into each list. Freefall is added (the copy at the path you launched, e.g. `~/Applications/Freefall.app`). Turn it on: the step shows **Allowed** and moves on by itself within about two seconds, and the helper says so and closes.
- [ ] The tile in the setup window itself can be dragged in the same way.
- [ ] Remove Freefall from a list with "−" and grant again: dragging it back in works.
- [ ] Screen Recording: after turning it on, **Relaunch Freefall** (in the step and in the helper) quits and reopens the app, which then sees the screen.
- [ ] Closing System Settings closes the helper. Its × button closes it too.
- [ ] Microphone: **Allow Microphone…** shows macOS's prompt. After a "no", the button opens the Microphone pane instead (no helper, since that list doesn't take drops). **Skip, I'll Type** moves on.
- [ ] **Skip for Now** on a required permission reaches **Almost set**, which lists what is still off; the command bar then says what is missing and **Set Up…** reopens setup.
- [ ] **Start Using Freefall** closes setup and shows the command bar. Relaunching goes straight to the bar. Turning a task permission off in System Settings brings setup back at the next launch.
- [ ] Settings → Permissions lists all four with live status, **Grant…**, the drag tile, **Run Setup Again** and **Relaunch Freefall**.
- [ ] With Dry run on, only Screen Recording is required.

## Command bar

- [ ] **⌃⌥Space** shows the bar over any app, including a full-screen one, with the cursor in the field, and hides it again. A Dock click and the menu bar's **Show Command Bar** show it too; while it is showing, that item reads **Hide Command Bar** and hides it. Esc hides it when nothing is running.
- [ ] Hovering the bar shows a small ✕ at the capsule's top-left corner; clicking it hides the bar. The ✕ does not appear while a task runs.
- [ ] Typing in the bar doesn't take the menu bar away from the app you were in (Freefall is not activated).
- [ ] Drag the bar somewhere else; it reopens there after hiding, and after a relaunch. Unplugging that display puts it back above the Dock.
- [ ] Return runs the task. As soon as it starts, keystrokes go to the app underneath, not the bar, and clicks on the bar pass through to whatever is below (try a task that clicks where the bar sits).
- [ ] The feed grows upward and shows steps in words ("Clicked ×2", "Typed “hello”", "Pressed ⌘S"), a "Thinking…" row while the model works, then a Done/Stopped/Failed card. Long sessions scroll inside the feed.
- [ ] Move the mouse during a task: it doesn't pause. The bar takes clicks while you move (try **Stop**), the feed says "Waiting while you use the mouse…" while an action is held, and Freefall carries on about a second after you stop. Clicking elsewhere pauses the task, and the bar then takes clicks (End session, typing a follow-up).
- [ ] A few seconds after a task ends or pauses, the feed folds to one line (“request” · N steps) above how it ended. Pointing at the bar opens it again, and it folds again a few seconds after the pointer leaves. It stays open while a task runs.
- [ ] The model chip switches between the demo and your provider, toggles Dry run (a yellow badge), and opens Model Settings. It is disabled while a task runs or voice is on, and shows an orange cloud for cloud providers.
- [ ] After a task ends, the placeholder reads "Tell Freefall something else…". A follow-up that refers to the last task ("now do the same in Notes") works, because the session keeps the conversation. **Details → Recordings** shows both requests in one session.
- [ ] Change the model chip or Dry run between tasks: the next message starts a new session (the log says "Settings changed, so Freefall starts a new session") and the feed starts over.
- [ ] Ten minutes after the last task, the session ends by itself and **End session** disappears from the feed.
- [ ] **Details** opens the screen preview, the raw log and latency; **Clear** empties the feed but not the log.
- [ ] The bar looks right in light and dark mode, with Reduce Transparency on, and with a large text size.

## Seeing the screen

- [ ] Start the scripted demo with **Details** open. The preview fills with your screen within a second.
- [ ] The purple "recording" indicator is on during a task and goes away shortly after it ends, though the session stays open. It comes back with the next message.
- [ ] The overlay text and ink you see on screen, and the command bar, do **not** appear in the preview (Freefall's own windows are excluded).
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

- [ ] While the demo runs, click somewhere. The pointer stops being driven, the status says "Paused", and the model is not called again until you send a message.
- [ ] While the demo runs, move the mouse without clicking. Nothing pauses; the next click or keystroke waits until the mouse has been still for about a second. Resting a hand on the mouse (a few points of jitter) doesn't hold it up.
- [ ] The same for pressing any key, and for scrolling.
- [ ] Freefall's own pointer moves and key presses never trigger this by themselves (run the demo hands off the whole way).
- [ ] Clicking the command bar's send button to start a task does not pause it immediately.
- [ ] After a pause, sending a new message resumes, and the model's next request mentions that you took over.

## Confirm

- [ ] During a countdown, **Tab** runs the action immediately and the Tab does not reach the app underneath.
- [ ] **Esc** cancels it and nothing runs.
- [ ] A click or any other key cancels it. Moving the mouse doesn't; if the countdown runs out while you move it, the action waits until the mouse is still. Let it run out untouched and the action runs.
- [ ] The command bar shows the countdown too, with its label and a bar that runs out, and goes away when it is answered.
- [ ] Without the Accessibility permission, Tab cancels instead of proceeding (fail safe).

## Stop

- [ ] **Control-Option-Escape** stops the task from any app, releases anything held and clears the countdown.
- [ ] The **Stop** button and the menu bar item do the same.
- [ ] If another app already owns the shortcut, the feed's footer says to use the Stop button. If another app owns ⌃⌥Space, setup's last step says to use the menu bar icon.

## Model providers

- [ ] With the OpenAI-compatible model selected and no key, the command bar explains what is missing, offers **Settings…**, and nothing runs.
- [ ] **Test connection** with a valid LM Studio or Ollama vision model shows a green result with the model's answer ("red").
- [ ] **Test connection** with a wrong key shows the provider's complaint; with the server stopped it says nothing is listening.
- [ ] With a cloud provider, the first run shows the consent card above the bar; Cancel starts nothing; "Only for this session" asks again next session; the other choice does not ask again until **Ask again before sending screenshots** is pressed in Settings.
- [ ] While a cloud session runs, the feed says where screenshots go and the menu bar icon is the cloud one; with LM Studio or Ollama there is no cloud notice and no consent card.
- [ ] Commands start executing while the model is still writing (watch the feed or **Details**: lines appear one by one, not all at the end).
- [ ] Stop and taking over the mouse cancel an in-flight request (the server log shows the connection closing).
- [ ] After a session, the Latency section in **Details** shows numbers and `~/Library/Logs/Freefall/Latency/` has a new `.jsonl` file with no API key in it.
- [ ] Typing an `http://` address for a public host in Settings is refused with a message asking for `https://`; `http://localhost…` and LAN addresses are accepted.
- [ ] The key survives a restart; rebuilding with an ad-hoc signature may ask for Keychain access again (sign with a stable identity to avoid that).

## Voice (GPT-Live)

These need a real microphone, speakers and an OpenAI key with GPT-Live access. A minute of talking costs about $0.05 ($0.07 with screen video).

- [ ] In Settings → Voice, **Test voice** reports how fast GPT-Live answered. With a wrong key it shows OpenAI's complaint.
- [ ] With the OpenAI provider selected, the voice section says it uses that key. With another provider it shows its own key field, and both keys survive a restart.
- [ ] The first press of the bar's microphone asks for the Microphone (the bar says it's missing until granted), then shows the voice consent card. Cancel starts nothing; "Only this time" asks again next time; "Start voice" doesn't ask again until **Ask again before starting voice**.
- [ ] Turning on **Share my screen with GPT-Live** after agreeing to audio only asks again, and the card mentions the screen.
- [ ] Denying the Microphone shows an error and starts nothing; typed tasks still run.
- [ ] While voice is on, the bar's voice notice and the menu bar waveform are visible, and macOS's orange microphone indicator is on. After **End** all three go away.
- [ ] Ask for something ("open Calculator"). GPT-Live acknowledges, Freefall does it, and GPT-Live says the result in a sentence. Your words and its replies appear in the feed as bubbles and in **Details** as captions.
- [ ] Ask for something long, then say "stop". Freefall stops at once, even if GPT-Live is still talking, and GPT-Live doesn't start the task again.
- [ ] Talk over GPT-Live while it is speaking. It stops talking and listens; a task that is running carries on.
- [ ] During a `confirm` countdown, "yes" runs it now, "no" cancels it (status "Paused: you said no"), and saying nothing lets it run when the countdown ends.
- [ ] With speakers (not headphones) at normal volume, GPT-Live doesn't hear itself and answer its own voice.
- [ ] **Mute** stops sending your voice (GPT-Live doesn't react to speech) and **Unmute** resumes.
- [ ] Type a prompt while voice is on. The task runs, and asking GPT-Live "what did I just ask for?" gets a sensible answer.
- [ ] Stay quiet with no task running. Voice ends after the configured quiet minutes, and the feed shows the billed seconds.
- [ ] With screen sharing on, ask "what's on my screen?". GPT-Live describes it; small text may be wrong.
- [ ] After a voice session, the latency section in **Details** shows the voice rows and the billed seconds, and the `.jsonl` file has `delegation` and `voice_session` lines and no API key.

## Diagnostics

- [ ] Run a task. When it ends, **Details** lists it under **Recordings** with its request, time and length; `~/Library/Logs/Freefall/Sessions/` has a matching folder with `session.json`, `events.jsonl`, `system-prompt.txt` and `frames/`.
- [ ] Selecting it shows one card per turn: the screenshot the model was sent (matching what was on screen then), numbered markers where it moved, clicked, dragged or scrolled, the model's text, each command with ✓/✗/⊘ and its time, and the settle wait. Clicking a screenshot enlarges it.
- [ ] Take over by clicking mid-task: the recording shows the intervention, and if the model was still writing, a turn cancelled because you took over. Stopping while the model writes shows a turn cancelled as "stopped".
- [ ] With a cloud provider and a wrong key, the failed turn shows the provider's error and the latency summary counts a failed turn.
- [ ] `grep -rF "<your key>" ~/Library/Logs/Freefall` finds nothing.
- [ ] **Show in Finder**, **Export as Replay…** (the `.jsonl` loads with `ScriptedTurn.parseReplay`) and **Delete** work; the recording being written can't be deleted.
- [ ] With **Keep the screenshots the model saw** off, the next recording has no `frames` and the cards say the screenshot wasn't kept. With **Record sessions** off, no folder is written.
- [ ] After 21 sessions only the newest 20 folders remain.
- [ ] `log stream --level debug --predicate 'subsystem == "io.github.ajevans99.Freefall"'` shows turns, requests, commands and capture while a task runs, and nothing every second while Freefall sits idle with no permissions window open.
- [ ] Start Jaeger (see [DIAGNOSTICS.md](DIAGNOSTICS.md)), turn on **Send traces** and press **Send Test Trace**: it reports success, and with Jaeger stopped it says nothing accepted the trace. After a task, Jaeger's UI shows service **Freefall** with a session span, turns, `chat <model>` spans with token counts, and command spans; none contain your request or typed text.
- [ ] An `http://` collector address for a public host is refused with a message asking for `https`.

## Displays

- [ ] With two displays, the overlay and pointer mapping are right on the main display.
- [ ] Unplugging a display mid-task does not crash the app.
