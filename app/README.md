# Boss Audio app

The shipping menu-bar app. Ticket #3 added the app shell and the System Audio
Recording permission gate; #4 added the first live Channel; #5 generalises it to
one Channel per Audible App, with helper processes grouped under their App; #6
adds per-app mute, live level meters and a Master that is separate from System
Volume; #7 adds the Pause Control, safe quit and crash/force-kill recovery; #8
persists each App's Volume and mute by bundle ID; #9 follows the Output Device,
recovers from sleep/wake and `coreaudiod` restarts, and re-gates Permission
before every rebuild; #10 adds the menu-bar icon states, muted-row and VoiceOver
polish, keyboard focus and the Launch at Login toggle; #11 makes the real-time
path pure and statically checked, and adds the Release build for daily use.

## Build and run

```sh
./app/build.sh
open build/DerivedData/Build/Products/Debug/BossAudio.app
```

For daily use, build the optimized configuration and copy it to `/Applications`
so the Login Item can register it:

```sh
./app/build.sh release
cp -R build/DerivedData-Release/Build/Products/Release/BossAudio.app /Applications/
open /Applications/BossAudio.app
```

The wrapper uses Xcode 27.2 when it is installed, even if `xcode-select` still
points at Command Line Tools. Build products live under `build/`, which is
ignored by git. The app is versioned as 1.0.

The repo ships its pre-commit hook in `.githooks`. Enable it once per clone:

```sh
git config core.hooksPath .githooks
```

The hook runs `./app/build.sh test`, so a commit cannot land with a stale
project file or a failing unit suite.

`build.sh` also checks that every file under `app/Sources` is in the app target
and every file under `app/Tests` is in the test target. The project uses
explicit file lists, so a new Swift file is invisible until it is added there;
the check fails fast rather than letting the build drift. `app/check-project.py`
also enforces that the sources shared by the app and test targets
(`AudioApp`, `AudioBackend`, `GainSmoother`, `LaunchAtLogin`, `Log`, `Mixer`,
`PanelPresentation`, `PermissionState`, `RealtimeDSP`, `SystemSettings`) appear
in both; put testable pure code in one of those files or add the new file to both
targets.

`app/check-realtime.py` fails the build if the IOProc or the sample loop grows a
construct that is not safe on an audio thread: logging, string formatting,
collections, allocation, locks, assertions or dispatch. It parses the named
function bodies, so the guard can be satisfied only by keeping the real-time path
to pointers and arithmetic (ADR-0008).

The app is ad-hoc signed with the stable bundle ID `com.coelho22.boss-audio`.
Keep that identifier fixed: TCC keys the System Audio Recording grant to it.

Branding lives in `app/Assets.xcassets`: a template `MenuBarStar` shared by the
menu bar and panel header, and the orange-gradient `AppIcon`. Both are generated
from the same star path by `app/Assets/make-icons.swift`; the source artwork,
license and regeneration steps are in `app/Assets/README.md` and the root
`CREDITS.md`.

## Tests

```sh
./app/build.sh test
```

The tests exercise the `Mixer` facade against a fake `AudioBackend`, including
permission gates, device changes, wake, `coreaudiod` recovery and the
auto-paused recovery states, the pure `GainSmoother` ramp, the launch-at-login
default-off/registration model against a fake service, the menu-bar and
VoiceOver presentation strings, and the bundle's `LSUIElement` /
usage-description invariants. `RealtimePathTests` drives the same sample path the
IOProc runs with fixed buffers: unity passthrough, full-scale clipping, mute and
the pre-gain meter, a continuous gain ramp across buffers, mono fan-out,
multi-channel downmix and independent Channels. The Core Audio boundary is not
mocked; it is covered by manual QA and by the #2 spike.

## Reference implementation

The #2 spike is the working reference for taps, aggregates and the IOProc:
`spike/Sources/AudioSpike.swift` (`AudioChannel`, `channelIOProc`,
`discoverApps`), with measured behaviour in `spike/FINDINGS.md`. The shipping
ports live in `app/Sources/AudioChannel.swift` and `app/Sources/AudioDiscovery.swift`.

## Where things live

- `Mixer.swift` — UI facade, permission states, Channel lifecycle, Volume, mute,
  Master, meters, the Pause Control, Recovery and the persisted App Settings.
- `AudioApp.swift` — `AudibleApp` identity and pure helper grouping.
- `AudioDiscovery.swift` — HAL process list, discovery and diagnostics.
- `AudioChannel.swift` — one live tap, private aggregate, real-time IOProc and
  peak meter.
- `RealtimeDSP.swift` — the pure, allocation-free sample loop the IOProc calls,
  with gain ramp, clipping and channel-layout conversion.
- `CoreAudioBackend.swift` — permission probe, discovery polling, channel
  creation and audio-environment listeners.
- `PermissionProbe.swift` — the non-muting probe tap.
- `CoreAudioSupport.swift` — HAL property readers and private aggregate helpers.
- `LaunchAtLogin.swift` — `SMAppService` login-item status and the default-off
  toggle model, behind a testable service seam.
- `PanelPresentation.swift` — menu-bar symbol/label choice and the VoiceOver and
  percentage strings shared by the app and panel.
- `MixerPanel.swift` — the menu-bar panel.
- `app/Tests` — `Mixer` against a fake backend, grouping and DSP.

## Permission flow

- The app is menu-bar-only (`LSUIElement`), with no Dock icon and no main window.
- The panel starts by explaining why System Audio Recording is needed. No tap is
  created until the person presses **Allow System Audio Access**.
- That button starts a private, explicitly **unmuted** tap. This is the only tap
  the onboarding path can create; no muting tap exists before confirmation.
- Permission is confirmed only when non-silent audio actually flows through the
  tap. A successful `OSStatus` or a started device is not enough. The spike
  showed denial returns `noErr` while delivering silence.
- If nothing is heard within 25 seconds, or the person presses **Stop Waiting**,
  the panel explains what may have happened and offers a link to
  System Settings › Privacy & Security › Screen & System Audio Recording, plus
  **Try Again**.
- **Check Again** re-runs the probe. The same gate runs automatically after an
  environment change (see “Output device, sleep and recovery”), which is how a
  revoked grant is detected: permission is evaluated when a Tap is created, so
  an existing Tap keeps working until the next rebuild. The UI never retries in a
  loop on its own; only an unresolved Recovery retries when the environment
  changes again.
- Every launch starts unverified and asks for a fresh audio check. That is
  deliberate until permission persistence is added; the app never treats an old
  grant as current proof.
- The probe is destroyed after every outcome and on quit. Because it is never
  muting, force-quitting or crashing cannot leave the Mac silent.
- A launch in the Paused state creates no tap and runs no probe; **Resume** runs
  the same permission check first, because a launch never assumes an old grant is
  still current.

## Per-app volume, mute, meters and Master

- Once permission is confirmed, the app polls the HAL process list every 0.5 s.
  Every real App with output (`IsRunningOutput`) gets exactly one Channel.
  Discovery groups all of an App's Audio Processes under its responsible PID
  using `responsibility_get_pid_responsible_for_pid`, a private libsystem symbol
  resolved at run time, so Chrome, Slack and WebKit helpers share one row.
  When no App is Audible the poll halves to 1 s and app icons are resolved once
  per bundle, so an idle mixer does almost no work; a newly playing App can wait
  one interval before its row appears.
- If that symbol is unavailable, discovery falls back to one row per process:
  each process is resolved as its own responsible PID, and rows still appear for
  processes that are themselves running Apps. Daemons and command-line tools
  have no running `NSRunningApplication` or no bundle identity, so they are
  neither listed nor tapped. Boss Audio's own bundle and PID are always excluded.
- Each app's single tap targets every Audio Process the app owns, including
  helpers that are not producing output yet, so audio from an already-running
  helper is covered. If the owned set itself changes, only that App's Channel is
  rebuilt, at the same Volume; other Channels keep running untouched.
- A Channel is one `.mutedWhenTapped` tap, one private aggregate and one IOProc
  (ADR-0002). Its row shows the app icon, name, a live meter, a 0–100% slider and
  a mute button. Adding or removing a Channel never interrupts audio on another
  Channel.
- Slider changes update an atomic gain target; the IOProc ramps toward it over
  10 ms, so drags do not click or pop. A new channel also fades in from silence.
- Mute drives that Channel's gain to zero without discarding its Volume, so
  unmute returns to the level the person had set. A muted row shows a slash icon,
  a tinted background and “Muted · N%”, so it is not mistaken for a broken app.
  Changing the slider while muted keeps the new Volume for unmute.
- Volume and mute are persisted by bundle ID, so they survive both the app
  quitting and Boss Audio relaunching. An app that has never been adjusted starts
  at 100% and unmuted. The entries live in `UserDefaults` under
  `com.coelho22.boss-audio.mixer.apps`; a corrupt or unknown entry is ignored on
  its own and never disturbs another app's Channel.
- Each row's meter is the peak of the App's own output since the last poll, read
  and reset on the main thread 30 times a second while Channels exist. It is
  measured before Volume, mute and Master, so it shows which App is making sound
  even when that Channel is turned down; a silent app reads zero. Metering stays
  allocation-free: a per-sample maximum and one atomic compare-and-exchange, all
  inside the IOProc.
- Master is a separate 0–100% Volume and mute below the rows. It multiplies every
  Channel's gain; the per-app Volumes are untouched, so raising Master restores
  the mix. Master mute and per-app mute are independent. A Channel that appears
  while Master is down or muted starts at the product.
- Master is Boss Audio's own gain, **not** macOS System Volume. The app never
  calls a Core Audio property setter, so moving either control cannot move the
  other. `MixerTests.testAppNeverSetsCoreAudioProperties` guards that.
- Channel Volume × Master is one multiply in the IOProc, clipped at full scale.
  There is no boost, so 100% Master with a 100% Channel is exactly unity (1.0) and
  no limiter is needed.
- When an app stops being Audible its row disappears and its channel is torn
  down, restoring direct output. **Check Again** releases every channel before it
  re-runs the permission probe.

## Pause, quit and crash safety

- **Pause** closes every Channel and stops discovery, so every App plays
  directly. No Tap, private Aggregate Device or IOProc survives, and nothing can
  be left muted. The panel shows Paused, the menu-bar star dims, and Master and
  the per-app Volume and mute are untouched.
- **Resume** restarts discovery. The first report recreates each Channel at its
  persisted Volume and mute and the current Master gain. Settings survive the
  Pause, the App quitting and a launch of Boss Audio, so a returning App comes
  back at the level the person left it at; an App that has never been adjusted
  starts at 100% and unmuted. Master starts at 100% and unmuted on every launch
  (ADR-0004).
- The active/paused choice is stored in `UserDefaults` under
  `com.coelho22.boss-audio.mixer.isPaused` and read at launch. Starting paused
  does not probe or create a tap; **Resume** checks permission first.
- **Quit** runs the same shutdown from `Mixer`'s `willTerminate` observer, so the
  panel button, Cmd-Q and logout all restore direct output.
- Teardown order per Channel is fixed in `AudioChannel.destroy()`: stop the
  IOProc → destroy the IOProc → destroy the private Aggregate Device → destroy
  the Tap → release the shared state. The Tap goes last because destroying it is
  what lifts `.mutedWhenTapped`; a Tap must never outlive the reader applying
  gain. ADR-0005 records the decision and the force-kill measurement.
- **Force-kill** runs no teardown code. Taps and private aggregates belong to the
  process, so `coreaudiod` destroys them with it, and the muting ends with the
  Tap. Verified on 2026-12-10 with `kill -9` while Chrome played a 440 Hz tone:
  the live Channel was logging `in=0.250 out=0.250`, and after the kill a fresh
  `--verify` launch heard Chrome again in 0.56 s and reopened its row at 0.250.
  Private taps are not listed to other processes, so the proof is observed audio,
  not a HAL object count.

## Output device, sleep and recovery

- Channels are built against the current Output Device, so a change invalidates
  every one of them. The backend watches
  `kAudioHardwarePropertyDefaultOutputDevice`, `kAudioHardwarePropertyServiceRestarted`
  and `NSWorkspace.didWakeNotification`. A `coreaudiod` restart also drops those
  listeners, so the backend re-registers them after a short delay, retrying
  briefly while the service comes back, and only then reports the restart.
- A **Recovery** is the same teardown-then-gate path for every trigger. It first
  closes every Channel, so every App plays directly and no muting Tap outlives
  its device. It then runs the non-muting Permission Probe against the current
  Output Device. On `audioObserved`, discovery restarts and each returning App is
  rebuilt at its persisted Volume and mute and the current Master (ADR-0007).
- A failed Recovery leaves the Mixer **paused with an explanation**, never
  silent: no Channel or probe is alive, the panel says every App is playing
  directly, and it offers **Try Again** (plus System Settings when access could
  not be confirmed). The menu-bar icon shows the paused symbol.
- A change while no Channel is alive defers the gate until the next Audible App.
  Nothing is muted at that moment, and a probe would have no audio to hear, so a
  silent headphone switch or a wake with nothing playing stays confirmed instead
  of faking a permission failure. The gate runs as soon as an App starts
  producing output.
- Unplugging the active output and plugging it back in needs no relaunch: while
  a Recovery is unresolved, the next environment change retries the gate. A
  first-run or person-driven check is never retried behind the person's back,
  because a retry can raise the system prompt.
- If the gate hears audio but not one Channel can open while Apps are Audible,
  the Mixer enters Recovery too. "Confirmed but empty" is not a state it shows.
- The Pause Control still wins: while paused, environment changes do nothing.
  Resume runs the normal gate on the current device.
- **Revocation** is detected at the next rebuild, not continuously. The #2 spike
  measured that a TCC reset leaves existing taps delivering audio; permission is
  evaluated when a Tap is created, and a new Tap after revocation yields silence
  with `noErr`. Re-gating before every rebuild is what turns that silence into a
  paused, explained state.

## Menu-bar icon, accessibility and Launch at Login

- The menu-bar item is a custom template star (`MenuBarStar`) and stays present
  in every state, including first run, Pause, Recovery and a silent mixer. While
  paused, in Recovery or during an automatic re-gate it dims to 45%, so the
  difference does not rely on a tint alone. Its accessibility label is
  “Boss Audio” or “Boss Audio, paused”. The panel header uses the same asset.
- A muted Channel Row is marked three ways: the slashed speaker button, the word
  “Muted” inside the Volume capsule, and the tinted row. The word is the cue
  that survives greyscale and colour blindness.
- VoiceOver reads each row as “<App>, N percent, muted/unmuted”. The Volume
  Slider is labelled “Volume for <App>”, reports the same Volume and mute state,
  and stays adjustable. The decorative app icon, Level Meter and visual
  percentage are hidden from VoiceOver so they do not repeat or interrupt it.
  Master and its Slider follow the same pattern.
- The panel takes keyboard focus when it opens: the app activates and the
  panel’s window becomes key. With macOS Keyboard Navigation enabled, Tab then
  moves through each row’s Slider and mute button, Space toggles the focused
  control, and the arrow keys adjust a focused Slider. `focusSection()` keeps
  each row, Master, the action buttons and the footer as coherent focus groups.
- **Launch at Login** is a switch backed by `SMAppService.mainApp` and defaults
  off: the status is read at launch, but nothing is registered unless the person
  turns it on. If macOS reports `requiresApproval`, the switch stays on and the
  panel offers **Open Login Items**. A failed registration is shown in the panel
  instead of silently flipping the switch back. A `.notFound` status is treated
  as not registered, so the toggle can still attempt registration and surface
  the error.
- Registration survives relaunches because it lives in the system’s Login Items,
  not in `UserDefaults`. Turning the switch off unregisters it.
- A Debug copy under `build/DerivedData` may not be eligible for Login Item
  registration. Verify the real path with the app installed and launched from
  `/Applications`.

## Performance and ship readiness

Measured on 2026-12-11 on Apple Silicon, macOS 27.2.1, output at 48 kHz with
512-frame buffers:

- The IOProc runs at about 94 callbacks per second per Channel. A live Channel
  logged `in=0.200 out=0.100 gain=0.50`, and mute logged `in=0.200 out=0.000`,
  so gain and clipping behave as the unit suite says.
- Release with nothing playing uses 0.2–0.3% CPU and about 18 MB. With Channels
  open the debug level lines showed 93–99 callbacks per second, and the UI meter
  updated 30 times a second without disturbing that cadence.
- There is no per-sample allocation, logging, formatting, lock or Objective-C
  message on the audio path. `app/check-realtime.py` enforces that statically and
  `RealtimePathTests` covers its arithmetic; ADR-0008 records the contract.
- The unit suite is 122 tests. `./app/build.sh test` runs it, and the pre-commit
  hook runs the same command.

The remaining ship checks are the parts that need a person and real hardware:
VoiceOver and keyboard passes, Login Item approval, sleep/wake, output-device
switching, `coreaudiod` restart, permission revocation, and a multi-hour
daily-use soak. They are tracked on ticket #11.

## Debugging the audio path

Debug builds log lifecycle and levels to the unified log. Start a stream before
launching:

```sh
log stream --level info --predicate 'subsystem == "com.coelho22.boss-audio"'
```

`--verify` starts the permission check without opening the panel, which makes
headless runs possible:

```sh
open build/DerivedData/Build/Products/Debug/BossAudio.app --args --verify
```

For discovery alone, use the read-only diagnostic. It creates no taps, needs no
permission, and is safe to run while audio is playing:

```sh
./app/build.sh diagnose
```

It prints whether the responsible-PID symbol is available, every HAL process
object with its PID, responsible PID, bundle and `IsRunningOutput`, then the
grouped Audible Apps the mixer would show.

Play audio in another app and look for `permission probe`, `audible apps:`,
`channel row opened:`, `channel row rebuilt:`, `channel started:`, `mixer paused`,
`mixer resumed`, `environment changed`, `mixer paused for recovery` and the
once-per-second `level` lines. `out` should track `in * gain`, and `gain` is the
effective target (Channel Volume × Master, zero when either mute is on). Logging
is compiled out of Release, and the IOProc only updates atomics; all formatting
happens on the main thread.

## Manual QA checklist

Ship-readiness:

- [ ] `./app/build.sh release` succeeds; copy the app to `/Applications` and use
      that copy for the rest of this checklist.
- [ ] With no app playing, Activity Monitor shows Boss Audio near idle (well under
      1% CPU) and its footprint stays small over several minutes.
- [ ] Play audio in three apps at different Volumes for several minutes: no
      clicks, pops or dropouts, and the meters track independently.

Core behaviour:

- [ ] Launch: no Dock icon; menu-bar icon remains visible.
- [ ] Click the icon: panel opens; click elsewhere: panel dismisses.
- [ ] With nothing playing, the menu-bar icon is still visible and the panel
      opens.
- [ ] Press Pause: the menu-bar star dims and the panel still opens; Resume
      restores it to full opacity.
- [ ] First run: Launch at Login is off and System Settings › General › Login
      Items does not list Boss Audio.
- [ ] Turn Launch at Login on: Boss Audio appears in Login Items and starts after
      a log out and back in (or a relaunch). Turn it off: it is removed and no
      longer starts.
- [ ] If macOS requires approval, the panel says so and Open Login Items opens
      the right pane; approving there is reflected when the panel reopens.
- [ ] Launch at Login checks use the app installed and launched from
      `/Applications`; the Debug build under `build/DerivedData` may be refused.
- [ ] First run: explanation and the button are present; pressing it shows the
      macOS System Audio Recording prompt.
- [ ] Grant, then play audio in another app: panel reaches “Permission
      confirmed”.
- [ ] Play audio in an app: a row appears with its icon and name, slider at 100%.
- [ ] Drag the slider: that app gets quieter or louder immediately, with no click
      or pop, and the percentage follows.
- [ ] Play audio in a second and third app while the first is playing: each gets
      its own row at 100%, and dragging one slider does not change the others.
- [ ] Mute one playing app: only it goes silent, its row reads “Muted”, and the
      other rows keep playing. Unmute: it returns to its slider level.
- [ ] Move a muted app's slider, then unmute: the new level takes effect.
- [ ] VoiceOver pass: each row announces app name, Volume and mute state; its
      slider is adjustable; Master and every mute button are reachable.
- [ ] Keyboard pass (turn on System Settings › Keyboard › Keyboard navigation):
      Tab reaches each row, Master, the buttons and the Launch at Login toggle;
      the arrow keys adjust a focused slider; Space toggles mute; no control
      requires a mouse.
- [ ] Each playing row's meter moves with that app and falls to zero when the app
      goes silent; one row's meter never follows another app. Turning that row
      down or muting it does not stop its meter.
- [ ] Drag Master down: every app gets quieter together and their per-app
      percentages stay put. Open Control Center: macOS System Volume has not
      moved. Move System Volume: Master and the per-app levels have not moved.
- [ ] Mute Master: every app goes silent. Unmute: each returns to its own Volume,
      and any per-app mute is still in effect.
- [ ] With Master and one app both at 100%, that app sounds unchanged from
      direct playback, with no distortion.
- [ ] Turn Master to 50%, then start audio in a new app: its row appears and
      starts at half level, not full.
- [ ] Play audio in Chrome, Slack or a WebKit app: helpers do not create extra
      rows; the App has exactly one row and one slider controls all its output.
- [ ] Stop one of several playing apps: only its row disappears; the remaining
      apps keep playing at their set volumes with no interruption.
- [ ] While Chrome plays, open or close a tab that uses audio: the Chrome row
      stays, its Volume is preserved, and other rows keep playing.
- [ ] Play audio from a command-line tool (`afplay`, for example): no row
      appears and its volume is unchanged.
- [ ] Stop the controlled app: its row disappears; play it again and the row
      returns at the Volume and mute it had. An app that was never adjusted
      returns at 100% and unmuted.
- [ ] Set one app to some Volume and another to mute, quit Boss Audio and
      relaunch: each app's row returns at its own Volume and mute; the apps do
      not inherit each other's settings.
- [ ] Deny, or press **Stop Waiting**: recovery copy and a working System
      Settings link appear; **Try Again** starts a fresh check.
- [ ] Play no audio: the check times out into recovery, not confirmation.
- [ ] Press **Pause** while apps are playing: every app keeps playing at its
      direct level, rows disappear, the panel shows Paused and the menu-bar icon
      changes. The apps' audio is not interrupted beyond the normal switch.
- [ ] Press **Resume**: each app's row returns with its previous Volume, mute and
      the current Master. Move a slider, Pause and Resume again: the new level is
      kept.
- [ ] Pause, then quit and relaunch: the app starts paused with no probe and no
      rows. Press **Resume**: the permission check runs, then each row returns at
      its persisted Volume and mute.
- [ ] Quit from the panel while rows are visible: the app exits and every app's
      direct audio is restored.
- [ ] Quit with Cmd-Q while rows are visible: direct audio is restored the same
      way (the panel button is not required).
- [ ] Force-kill while rows are visible: `kill -9 $(pgrep -x BossAudio)`. Audio
      keeps playing. Relaunch with `--verify`; the log shows
      `permission: confirmed` within a second and the row returns, proving the
      app's output was audible after the kill (ADR-0005).
- [ ] Revoke access in System Settings, press **Check Again**, play audio: the
      panel returns to recovery instead of confirming.
- [ ] While rows are visible and apps are playing, switch the Output Device to
      headphones: the rows disappear for the gate, then return with the same
      Volume, mute and Master. No app is left silent.
- [ ] Switch the Output Device while nothing is playing: the panel does not
      claim access was lost. Play audio in an app: the row appears and the gate
      runs at that point, not before.
- [ ] While rows are visible, unplug the active output: no app is left silent.
      Plug it back in (or choose another output): rows return automatically at
      their saved levels, without pressing **Try Again**.
- [ ] Play audio, then sleep and wake the Mac: the menu-bar icon returns to
      active and the rows come back at their saved levels without a relaunch.
- [ ] With rows visible, restart the audio service:
      `sudo launchctl kickstart -k system/com.apple.audio.coreaudiod`. Discovery
      and the rows recover automatically after the service returns.
- [ ] Revoke System Audio Recording access in System Settings, then switch the
      Output Device (or let the Mac wake). The panel shows **Mixer paused** with
      an explanation, every app keeps playing directly, and **Try Again** /
      **Open System Settings** work. No app is left silent.
- [ ] Revoke access and press **Check Again** without any app playing: the panel
      falls back to the ordinary recovery screen with the System Settings link,
      not a confirmed mixer.
