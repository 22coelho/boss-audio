# Pause, quit and crash safety: tear down the reader before the Tap

The product can silence an App's direct output only for as long as a
`.mutedWhenTapped` Tap is alive and being read. Pause, quit and a crash must all
end that state. Pause and quit can run code; a force-kill cannot. This ADR
records the teardown order, what each path does, and the measurement that shows
a force-kill restores direct audio.

Status: accepted (2026-12-10). Superseded in part by ADR-0006: per-app Volume
and mute are now persisted by bundle ID, so an App that stopped while paused
returns at its stored level.

## Decision

- **Teardown order is fixed and enforced in `AudioChannel.destroy()`**: stop the
  IOProc, destroy the IOProc, destroy the private Aggregate Device, destroy the
  Tap, then release the shared state. The Tap goes last because destroying it is
  what lifts `.mutedWhenTapped`; a Tap must never outlive the reader that applies
  gain. `Mixer` closes every Channel through this one path.
- **Pause** closes every Channel and stops discovery, so every App plays
  directly. Each Channel's Volume and mute are already persisted by bundle ID
  (ADR-0006); Pause persists the paused state and does not touch the Master or
  macOS System Volume.
- **Resume** restarts discovery. The first report rebuilds a Channel for every
  App that is still Audible, at its persisted Volume and mute and the current
  Master gain. An App that stopped while paused returns at its stored Volume and
  mute, like any returning App.
- **Quit** runs the same shutdown from an `NSApplication.willTerminate`
  observer, so the panel's Quit button, Cmd-Q and a logout all restore direct
  output.
- **Startup state**: only whether the Pause Control was engaged is persisted
  (`UserDefaults`, key `com.coelho22.boss-audio.mixer.isPaused`). A paused launch
  creates no Tap and runs no probe; Resume runs the normal Permission gate first,
  because a launch never treats an old grant as current proof. Per-app
  persistence remains #8.
- **No signal handler or watchdog.** A force-kill runs none of the app's code,
  so the only safe design is to own no out-of-process audio state: the Tap and
  private Aggregate Device belong to the process, `coreaudiod` destroys them with
  it, and the muting ends with the Tap.

## Evidence for force-kill

Measured on 2026-12-10, macOS 27.2.1 (26B131), Apple Silicon, default output over
HDMI, with the shipping Debug app (`com.coelho22.boss-audio`):

1. Google Chrome played a generated 440 Hz tone. Boss Audio confirmed Permission
   and logged the live Channel at 21:20:22:
   `level Google Chrome in=0.250 out=0.250 gain=1.00 callbacks=94`.
2. The process was killed with `kill -9` (no `willTerminate`, no teardown).
3. A fresh `--verify` launch was started 3 s later. The non-muting Permission
   Probe observed audio after 0.56 s (`permission: confirmed`), reopened Chrome's
   Channel, and logged `in=0.250 out=0.250` again.

The probe can only hear Chrome if Chrome's direct output is audible, so this
proves the muting did not survive the kill. Counting HAL objects would not work:
private Taps and aggregates are not returned by
`kAudioHardwarePropertyTapList` / the device list to another process. The check is
therefore made by observing the audio itself.

## Considered Options

- **Catch signals and clean up on `SIGKILL`**: impossible; nothing runs.
- **Recreate a tap on next launch to "unmute"**: wrong, and it would silence the
  App again to make the check. Never create a muting Tap without a live reader.
- **Leave Channels open while paused at gain 0**: rejected. It keeps every Tap,
  Aggregate and IOProc alive while claiming to hand audio back, and a stalled
  IOProc would keep the App muted.

## Consequences

- Pause and Resume cost a full teardown/rebuild, matching the device-change and
  Check Again paths. The spike showed one Channel's teardown does not disturb the
  others, but Pause deliberately closes them all.
- A paused launch has no audio objects at all, so the first Resume always pays the
  Permission check, then rebuilds each Channel at its persisted Volume and mute
  (ADR-0006). Master starts at 100% and unmuted on every launch (ADR-0004).
- The manual QA matrix must keep a force-kill case; it is the only path that
  cannot be covered by unit tests.
