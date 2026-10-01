# CLAUDE.md

Guidance for Claude Code when working in this repository. User-facing docs: `README.md`. Talk to the user in Russian; code comments are in Russian too.

## What this is

BigIsland — native macOS menu-bar-less app (Swift 6 / SwiftUI + AppKit, SwiftPM, no Xcode project). A black "island" under the MacBook notch that expands on hover and hosts pluggable features (tabs). Features: screenshots tray, pomodoro stopwatch with study history.

User priorities, in order: **speed, smoothness, easy to add/remove features.**

## Build & run

```sh
./build.sh
```

- `build.sh` = `swift build -c release` + hand-made `.app` bundle (`Info.plist` with `LSUIElement`, `NS*FolderUsageDescription`) + ad-hoc `codesign` with a designated requirement on the bundle id (so the TCC folder permission survives rebuilds), then always replaces `/Applications/BigIsland.app` and launches it. Never run `build/BigIsland.app` directly: the login item points to `/Applications`, and a stale copy there came back after an OS update.
- Only Command Line Tools are installed (`xcodebuild` is unavailable) — don't suggest Xcode-only steps.
- No XCTest/Testing without Xcode. Logic checks live in `selfTest()` (in `PomodoroFeature.swift`), run with `swift run --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk BigIsland --selftest` (CLT 27 lacks the `SwiftUIMacros` plugin that SDK 27's `@State` needs, so `build.sh` builds against SDK 26 too).
- Verify UI visually: `screencapture -x -R x,y,w,h out.png` of the notch area. Main screen is 1710×1107 pt, notch centered at x=855. Synthetic hover needs posting a `CGEvent` `.mouseMoved` (a small swiftc helper); the user may be moving the real mouse at the same time, so a failed hover capture is not necessarily a bug — retry. Synthetic clicks need ~50–80 ms between mouseDown and mouseUp, otherwise SwiftUI buttons highlight but don't fire.
- Pomodoro history is the user's real data (`~/Library/Application Support/BigIsland/pomodoro.json`). If a test adds study time, quit the app, remove it from the JSON, relaunch.

## Architecture

- `main.swift` — `NSApplication` with `.accessory` activation policy.
- `AppDelegate.swift` — **feature registry** (`features` array), one `IslandController` per `NSScreen` (rebuilt on `didChangeScreenParametersNotification`), one global `NSEvent` monitor for `.mouseMoved`/`.leftMouseDragged` fanned out to all islands.
- `Island/IslandController.swift`
  - `IslandModel` (`ObservableObject`): `isExpanded`, `selectedFeatureID`, notch size, `size`/`expandedSize` (height = selected feature's `contentHeight`), `maxExpandedSize` (panel size).
  - `IslandController`: borderless non-activating `NSPanel` at `.mainMenu + 3`, all Spaces + fullscreen. Notch size from `safeAreaInsets.top` and `auxiliaryTopLeft/RightArea`; screens without a notch get an invisible 200 pt zone.
  - Hover: collapsed → global monitor checks `hotRect` (notch). Expanded → `ignoresMouseEvents = false` and a 30 Hz timer polls `NSEvent.mouseLocation` against `expandedRect` (the global monitor doesn't see events over our own window). Doesn't collapse while a mouse button is pressed (drag in progress).
  - `FirstMouseHostingView` — clicks work without activating the app.
  - `KeyPanel` (`canBecomeKey = true`) — text fields accept typing without activating the app. On collapse, if the panel is key, `orderOut` + `orderFrontRegardless` hands the keyboard back to the previous app.
- `Island/IslandView.swift` — black `UnevenRoundedRectangle`-clipped shape; header = one menu button (current feature + chevron, left of the camera) + quit button. The button toggles `IslandModel.menuOpen`: the content area shows the feature list instead of the selected feature's `makeView()`. `menuOpen` resets on collapse.
- `Island/Theme.swift` — design tokens, spec in `DESIGN.md` (read it before any UI work): one accent `#2997ff` (fill `#0066cc` for primary pills), tile `#272729`, weights 400/600 only, radius 8 for cells/thumbnails, capsules for buttons, `PressStyle` (scale 0.95), no shadows. Use these tokens in new UI.
- `Features/IslandFeature.swift` — protocol: `id`, `title`, `icon` (SF Symbol), `contentHeight` (default 150), `start()`, `stop()`, `makeView() -> AnyView`. `@MainActor`. Tab switch animates height with `IslandView.spring`.
- `Features/Screenshots/ScreenshotsFeature.swift`
  - Folder: `DispatchSource` `.write` on the folder from `com.apple.screencapture` `location` (currently `~/Documents/Screenshots`), diffing a set of visible image filenames. Read once at start.
  - Clipboard: polls `NSPasteboard.general.changeCount` every 0.5 s; takes any `png`/`tiff` unless the pasteboard has `.fileURL` (Finder copies); writes PNG to `$TMPDIR/BigIsland/` (wiped on start) off the main thread.
  - Thumbnails via `CGImageSourceCreateThumbnailAtIndex` (max 360 px) off main. Max 40 shots, in-memory only.
  - Drag out: `.onDrag { NSItemProvider(contentsOf: url) }`.
  - Folder `open()` runs off the main thread: first access to ~/Documents triggers a blocking TCC prompt.
- `Features/Pomodoro/PomodoroFeature.swift`
  - Phases `idle/study/rest`, **no auto-switching**: study runs until "Отдых", rest until "Учиться". Targets 50 / 10 / 30 min (long rest after 4 completed studies) only play a sound (`Glass`/`Hero`) via a one-shot `Timer`; the stopwatch keeps counting.
  - Persistence: `~/Library/Application Support/BigIsland/pomodoro.json` = `{days: {"yyyy-MM-dd": seconds}, session}`. Atomic writes on every phase change and every 60 s during study (`flush`, split across midnights by `split`). On decode failure: back up to `pomodoro.broken-*.json` and set `canSave = false` — **never overwrite history**.
  - On launch, a study gap > 120 s since `lastFlush` is not counted.
- `Features/Pomodoro/PomodoroView.swift` — `TimelineView` 1 Hz stopwatch (no per-second `@Published`), ISO-week month calendar (`Calendar(identifier: .iso8601)`), cells show studied time instead of the day number. Colors: study = `Theme.accent`, rest = `Theme.muted`. Double-click a day cell → the calendar header becomes an hours/minutes editor (Enter/✓ save, Esc/✕ cancel) → `setStudied` (flushes the live tail first, 0 removes the day, capped at 24 h).
- `Features/Speech/SpeechFeature.swift` — TTS: `x-ai/grok-voice-tts-1.0` (voice `eve`, mp3) via OpenRouter `/api/v1/audio/speech`. A paste into the `TextEditor` (text grows by >1 UTF-16 unit) starts speaking. Text is split by `NLTokenizer` sentences into chunks (first ≤ 200 chars for a fast start, then ≤ 1500), fetched sequentially at most 2 chunks ahead of playback, played one by one with `AVAudioPlayer`. Downloaded mp3s stay in memory for `spokenText`: while the field text equals it the primary button is «Повтор» (replay from cache, fetches only missing chunks); any edit turns it back into «Озвучить» and the next speak drops the cache. Stop cancels in-flight fetches but keeps the cache. Key: env `OPENROUTER_API_KEY`, otherwise `~/Library/Application Support/BigIsland/.env` (`envValue` parser, covered by selftest). Not Keychain: with the ad-hoc signature macOS asks for the login password after every rebuild — don't move it back. The model was chosen by the user after comparing samples in `tts-compare/compare.sh`.
- `Features/Layout/` — Punto Switcher–style RU⇄EN auto-switch, own code written after reading MIT projects (mikakostoev/layout-switcher, RuSwitcher, KeySwitcher). `LayoutRules.swift`: words are stored as key presses (`Key`) and read in any layout via `UCKeyTranslate` (`KeyLayout`); switch only if the typed reading is not a word and the other one is (`NSSpellChecker` + short-word / tech-word lists; stretched words with 3+ repeated letters — «хмммм», «дааааа» — are checked squeezed to 2 and 1 letters only, the spell checker accepts «vvvvvv»); if the dictionary knows neither, trigram statistics decide (`LayoutTrigrams.swift`, generated from hermitdave/FrequencyWords, gap > 40, ≥ 4 letters, never for Latin in code mode). `Typing` holds the word + up to 3 short words before it: when a word gets switched, the short ones that read as words in the target layout are fixed too («b ghbdtn» → «и привет»). In Russian layout `.` is «ю» and `@` is `"`, so file names with a known extension («СДФГВУюьв» → `CLAUDE.md`) and emails switch to English as a whole, as do listed terms with digits («у2у» → `e2e`; only from `knownWords` — the spell checker accepts any word with a digit); digits with «ю» between them become a number («9ю5» → `9.5`) without switching the layout. Covered by `layoutSelfTest()` incl. whole phrases. `LayoutFeature.swift`: active `CGEventTap` on the main run loop (needs Accessibility), decides on Space, erases with backspaces, types the fix as unicode events marked with `eventSourceUserData`, then `TISSelectInputSource`. Code mode (bundle ids in `codeApps`, `com.jetbrains.*`; clicking the app name in the view toggles it per app, stored in `UserDefaults` `layout.codeOverrides`): Latin that looks like code (punctuation, camelCase, < 3 letters) is never turned into Russian; Return/Tab don't end a word. Double ⌥ converts the last word; undoing an auto-fix adds it to exceptions (`UserDefaults`). Only ru/en layouts; Kazakh and others are ignored. Secure input is skipped.
- `Features/Awake/AwakeFeature.swift` — Amphetamine-like "don't sleep, even with the lid closed". Only `pmset -a disablesleep 1` survives lid close (IOPMAssertion/caffeinate don't), and it needs root: tries `sudo -n pmset …` first; otherwise one `osascript … with administrator privileges` prompt runs pmset and installs `/etc/sudoers.d/bigisland` (validated with `visudo -cf`) allowing only `pmset -a disablesleep 0|1` without a password. State is read from `pmset -g` (`SleepDisabled`), not stored. Optional duration (∞/1/2/4/8 h, in-memory one-shot `Timer` → `toggle()`); otherwise turned off only in `stop()` (app quit); no battery limit (removed at user request).
- `Features/Mixer/MixerFeature.swift` — per-app volume/mute. Lists `kAudioHardwarePropertyProcessObjectList`, groups process objects by owner app (`responsibility_get_pid_responsible_for_pid` via dlsym, then bundle-id prefix: Chrome Helper / WebKit.GPU → the browser; processes without an `NSRunningApplication` — daemons like corespeechd — are hidden). Rows = apps with `IsRunningOutput` or a non-default setting. Refresh: listeners on process list + default output, plus a 1 Hz poll only while the view is visible. Volume slider 0–200 % (snaps to 100 %). An app with volume ≠ 100 % or mute gets an `AppTap`: `CATapDescription(stereoMixdownOfProcesses:)` with `.mutedWhenTapped` + private aggregate device (default output as main subdevice) + IOProc copying the last input buffer × gain (Float32). No tap at 100 %. Tap is rebuilt when the app's process set or the default output changes. Needs `NSAudioCaptureUsageDescription`; min macOS 14.4. Settings are in-memory.
- Feature menu (`IslandView.featureList`) lays features out in columns of 5; the 6th+ go to the right.
- `PillButton` (in `Theme.swift`) — shared primary/secondary capsule button.

## Invariants — don't break these

- **Never animate the window frame.** The panel is created at max size; only the SwiftUI shape inside animates. Collapsed panel must have `ignoresMouseEvents = true` so it's click-through.
- Expanded content has a **fixed frame** (`expandedSize`) so it scales instead of reflowing while the shape resizes, and the shape **clips** it.
- Content transition is symmetric: `.scale(0.3, anchor: .top) + .opacity`, `easeIn 0.15` — faster than the shape spring (`response 0.38`) so content never lags behind. Values were tuned by the user by hand; don't change without being asked.
- The "flash on new screenshot" (peek) feature was deliberately removed at user request — don't re-add.
- No base classes, no plugin loading, no event bus. Add capabilities only when a real feature needs them.
- Study history must never be lost or silently reset.
- Swift 6 compiler in Swift 5 language mode (`Package.swift`). Callbacks from timers/monitors/dispatch sources hop into `MainActor.assumeIsolated { … }`; background work uses `Task.detached` + `nonisolated static` helpers.

## Adding a feature

New folder `Features/<Name>/`, a `@MainActor final class …: ObservableObject, IslandFeature`, and one line in `AppDelegate.features`. Keep `start()` cheap and event-driven; idle CPU should stay ~0.
