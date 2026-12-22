# Command language

Freefall's model speaks a small, line-based language. It is the same for every backend: any model that can stream text can drive the Mac with it, with no provider-specific tool calling.

The reference below is generated from the source of truth, `Sources/CommandLanguage/CommandReference.swift`, and a test fails if the two drift apart. To refresh it after changing the language, run `UPDATE_DOCS=1 swift test --filter CommandReferenceDocsTests`.

## Rules

- One command per line. A command runs as soon as its line is complete, so commands start executing while the model is still writing the rest of its reply.
- Coordinates are pixels in the screenshot the model was shown: `(0, 0)` is the top-left corner, x grows right and y grows down. The prompt tells the model the screenshot size. Freefall maps these to real screen points, so the model never has to think about Retina scaling.
- `move +DX -DY` (both numbers signed) moves relative to the current pointer position.
- Text is double-quoted. Inside quotes, `\"`, `\\`, `\n`, `\t` and `\r` are escapes.
- Lines starting with `#` or `//` are comments. Markdown code fences are skipped, because models like to add them.
- A line that does not parse is reported back to the model on its next turn and the rest of the reply still runs.
- `wait` takes milliseconds (`500`, `500ms`) or seconds (`1.5s`), up to 60 seconds.
- Colors: `accent`, `red`, `orange`, `yellow`, `green`, `cyan`, `blue`, `purple`, `pink`, `white`, `black`, `gray`.
- Named key shortcuts: `spotlight`, `space_left`, `space_right`, `mission_control`.

## Safety

- `confirm "label" MS : ACTION` shows a countdown over the screen before it runs a pointer or keyboard action. **Tab** runs it immediately, **Esc** cancels it, and a click, scroll or any other key cancels it too. Moving the mouse doesn't, but the action then waits until the mouse is still. Nothing runs until the countdown ends.
- When the user clicks, scrolls or presses a key, every queued command is dropped, held keys and buttons are released, and the model is told the user took over. While they only move the mouse, pointer and keyboard commands wait until it has been still for a second.
- The system prompt asks the model to wrap anything consequential (sending, buying, posting, deleting, changing settings) in `confirm`.

## Reference

<!-- reference:start -->
### `move`

```
move X Y
move +DX -DY
```

Move the pointer. Plain numbers are an absolute position in picture pixels. Numbers that both carry an explicit sign are an offset from the current position.

Examples:

```
move 640 360
move +40 -12
```

### `click`

```
click [left|right|middle|double|triple] [X Y]
```

Click at the current pointer position, or at X Y when given.

Examples:

```
click
click 640 360
click right 200 90
click double 410 300
```

### `drag`

```
drag [X1 Y1] X2 Y2
```

Press the left button at X1 Y1 (default: the current position), move to X2 Y2 and release.

Examples:

```
drag 300 200 520 200
drag 900 400
```

### `scroll`

```
scroll [DX] DY [at X Y]
```

Scroll the wheel by a number of lines. Positive DY scrolls down and positive DX scrolls right. With `at`, the pointer moves there first.

Examples:

```
scroll 5
scroll 0 -3 at 640 360
scroll 2 0
```

### `type`

```
type "text"
```

Type literal text into the focused field. Quote the text and escape quotes and backslashes with a backslash. Use `key enter` to press Return.

Examples:

```
type "hello world"
type "she said \"hi\""
```

### `key`

```
key CHORD
```

Press and release a key or a chord. Modifiers are cmd, ctrl, option, shift and fn, joined with +. Keys are letters, digits, enter, tab, space, escape, backspace, forwarddelete, up, down, left, right, home, end, pageup, pagedown, f1 to f20, and minus, equal, comma, period, slash, backslash, semicolon, quote, grave, leftbracket, rightbracket, plus. Shortcuts: mission_control, space_left, space_right, spotlight.

Examples:

```
key enter
key cmd+c
key cmd+shift+4
key spotlight
```

### `hold`

```
hold KEY
hold mouse [left|right|middle]
```

Press a key or mouse button and keep it down until `release`. Held input is released automatically when the task ends or the user takes over.

Examples:

```
hold shift
hold mouse
```

### `release`

```
release KEY
release mouse [left|right|middle]
```

Release a key or mouse button that was held.

Examples:

```
release shift
release mouse
```

### `wait`

```
wait MS
```

Pause before the next command. Accepts 500, 500ms or 1.5s, up to 60 seconds. Use it to let a page or animation settle.

Examples:

```
wait 500
wait 1.5s
```

### `confirm`

```
confirm "label" MS : ACTION
confirm cancel
```

Show a visible countdown of MS milliseconds (500 to 30000) and run ACTION when it ends. The user can press Tab to proceed immediately, or press Escape or click to cancel. Always use this before anything consequential: sending, buying, posting, deleting, or closing without saving. ACTION is one of move, click, drag, scroll, type or key. `confirm cancel` dismisses a pending confirmation.

Examples:

```
confirm "Send the message" 3000 : click 812 604
confirm cancel
```

### `label`

```
label X Y "text" [color]
```

Draw a short text label on the screen overlay at X Y.

Examples:

```
label 400 300 "Here"
label 400 300 "Here" red
```

### `pen`

```
pen X1 Y1 X2 Y2 … [color]
```

Draw a freehand stroke through the points on the screen overlay.

Examples:

```
pen 100 100 200 120 300 100
pen 100 100 300 100 green
```

### `mark`

```
mark X Y W H [color]
```

Highlight a rectangle on the screen overlay, like a marker.

Examples:

```
mark 100 80 240 40
mark 100 80 240 40 yellow
```

### `clear`

```
clear
```

Remove every label, stroke and mark from the overlay.

Examples:

```
clear
```

### `zoom`

```
zoom X Y W H
```

Ask to see a rectangle of the screen at full resolution. The crop arrives with the next screenshot. Use it to read small text.

Examples:

```
zoom 100 80 320 180
```

### `done`

```
done ["message"]
```

End the task. The optional message is shown to the user. Without `done`, Freefall shows you the next screenshot and you continue.

Examples:

```
done
done "Opened the settings page"
```
<!-- reference:end -->
