# Boss Audio spike

Throwaway harness for ticket #2: validate Core Audio process taps, the System
Audio Recording permission, helper-process grouping, and per-channel aggregates
(ADR-0002). Nothing here ships; the app starts in #3. The window and autorun flags
are measurement aids, not product UI.

## Build and run

```sh
./spike/build.sh
open build/BossAudioSpike.app
```

The script compiles with Command Line Tools only (`swiftc` + `codesign`), produces
an ad-hoc-signed `build/BossAudioSpike.app`, and uses the real bundle ID
`com.coelho22.boss-audio` so TCC sees a proper app identity instead of Terminal.
Put `NSAudioCaptureUsageDescription` in `spike/Info.plist`; without it macOS denies
audio capture silently.

Logs: `~/Library/Logs/BossAudioSpike.log`.

The first probe is created with `.unmuted` and read-only (it writes silence to its
private aggregate). Only after non-silent audio is observed does the harness treat
permission as confirmed and allow muting taps.

## UI buttons

- **Probe Permission** — recreate the read-only global tap and wait for non-silent
  audio. Confirmation requires audio to actually flow; `noErr` alone proves nothing.
- **Refresh Apps** — list process objects, group helpers by responsible PID, and
  report `kAudioProcessPropertyIsRunningOutput`.
- **Add Channel (50%)** — create a `.mutedWhenTapped` tap + private aggregate +
  IOProc for the first Audible app not yet controlled.
- **Churn 5s** — put a second tap on the same app at gain 0 for 3 s, then destroy
  it, and compare gap counters on the existing channel.
- **Remove All** — destroy every channel; direct audio must come back.

## Unattended run

Generate a reference tone and play it in a real app, then:

```sh
open -a "QuickTime Player" /path/to/tone.wav
osascript -e 'tell application "QuickTime Player" to play document 1'
open build/BossAudioSpike.app --args --autorun --app com.apple.QuickTimePlayerX
```

The harness waits for permission and an Audible target, measures input/output
peaks at gains 0.5, 0.0 and 1.0, runs the churn test, destroys the channel, and
writes `AUTO RATIO`, `AUTO CHURN` and `AUTO DONE` lines to the log.

For a listening check at one fixed gain:

```sh
open build/BossAudioSpike.app --args --autorun --app net.imput.helium --gain 0 --hold 10
open build/BossAudioSpike.app --args --autorun --app net.imput.helium --gain 1 --hold 20 --churn
```

`--churn` creates a second tap on the same app at gain 0 five seconds into the
hold and destroys it five seconds later, so a glitch at either moment is isolated.

Results from the spike run are recorded in `FINDINGS.md`.

## What the spike must answer

1. Does the permission prompt appear, and does a denied tap return `noErr` while
   delivering silence?
2. Does `.mutedWhenTapped` mute the app's direct output and let the IOProc's
   output replace it (0.5 gain audibly quieter, 1.0 unchanged, 0.0 silent)?
3. Do helper processes group correctly under the responsible PID?
4. Does creating/destroying a second tap on a controlled app cause gaps in the
   existing channel's sample timeline or an audible dropout?
5. Does destroying the channel restore direct audio with no muting left behind?
