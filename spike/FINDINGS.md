# Spike findings — taps, permission, per-channel isolation

Ticket: [#2](https://github.com/22coelho/boss-audio/issues/2)
Harness: `spike/` (this directory)
Date: 2026-12-09
Machine: Apple Silicon, macOS 27.2.1 (26B131), Command Line Tools + SDK 27.2
Output device during runs: AirPods Pro, 48 kHz, 2 ch, Float32
App: ad-hoc signed `build/BossAudioSpike.app`, bundle ID `com.coelho22.boss-audio`

## How the harness works

- Build with `./spike/build.sh`; run `open build/BossAudioSpike.app`.
- A probe tap is created first with `.unmuted`, private aggregate, gain 0, and writes
  silence to its aggregate output. Permission is only treated as confirmed when
  non-silent audio is observed in its input buffers.
- Channels create `.mutedWhenTapped` taps, one private aggregate per channel, one
  IOProc per channel, and copy tap input to the aggregate output with gain applied.
- Autorun modes used for measurement:
  - `--autorun --app A --app2 B` — two concurrent channels, then churn.
  - `--autorun --app A --gain X --hold N [--churn]` — fixed gain for N seconds.

## Results

### 1. Capture and replay at reduced gain

Reference tone (QuickTime, 440 Hz) and the show (Helium) were measured over
2.5–3 s windows. Peaks are from the real-time callback, after applying gain.

| Channel | Gain | Input peak | Output peak | Ratio |
| --- | --- | --- | --- | --- |
| QuickTime | 0.50 | 0.3003 | 0.1502 | 0.500 |
| Helium | 0.25 | 0.3268 | 0.0817 | 0.250 |
| Helium | 1.00 | 0.2901 | 0.2901 | 1.000 |
| Helium | 0.00 | 0.2969 | 0.0000 | 0.000 |

Input/output buffer layout was identical in every run: one buffer, 2 channels,
512 frames in and out, Float32 at 48 kHz, so no conversion or ring buffer was
needed in this configuration. On other devices the layouts may differ and need a
buffer/frame-size strategy.

Peak ratios are level evidence only; the artefact evidence is the listening checks
below. Each listening check used the same machine and output device.

Listening checks (same machine, same output):

- Gain 0: the tapped app was **fully silent** (mute behaves as specified).
- Gain 0.5: **clean, only quieter**.
- Gain 1.0: **clean, indistinguishable from direct playback**.
- 20 s hold at unity gain with a second tap created at +5 s and destroyed at
  +10 s: **clean throughout**, no click or dip.

Caveat: the first multi-stage run (0.5 → 0 → 1.0 → churn, with a 440 Hz reference
tone) was reported by the user as having artefacts. Rapid gain switching and the
reference tone are the likely cause; isolated holds at 0, 0.5 and 1.0, and the
isolated churn run, could not reproduce it. Gain changes and tap start/stop should
still be faded in the product, and the acceptance listen should be repeated in #4.

### 2. Two concurrent channels, churn and destroy

QuickTime at 0.5 and Helium at 0.25 ran simultaneously. A third tap was created on
QuickTime at gain 0 and destroyed three seconds later; then channel 1 was destroyed
while channel 2 kept running.

- Both channels kept zero sample-time gaps before, during and after the transient:
  `channel1 gaps=0 delta=0; channel2 gaps=0 delta=0`.
- Gaps are counted when the sample-time delta exceeds one frame, so a single dropped
  buffer would register.
- IOProc call counters kept increasing on both channels throughout.
- Destroying channel 1 left channel 2 at zero gaps and its call counter rising
  (896 → 1097). The user reported the remaining audio clean and the show back at
  full volume after both channels were destroyed.
- Gain was re-verified in the isolated holds (table above); after the churn the run
  measured continuity, not level.


### 3. Permission behaviour

`tccd` decisions were read from the unified log; harness behaviour from
`~/Library/Logs/BossAudioSpike.log`.

**First grant.** On the first tap, the system showed the System Audio Recording
prompt (UserNotificationCenter, buttons `Permitir` / `Não permitir`). After Allow:

```
Handling access request to kTCCServiceAudioCapture ... ReqResult(Auth Right: Allowed (User Consent))
PROBE: start=0 tap=163 aggregate=164 ... 48000Hz ch=2 float=yes
PERMISSION CONFIRMED: audio observed peak=0.3088
```

The grant persisted across rebuilds and re-signing of the same bundle ID, including
different `cdhash` values. A clone with a different bundle ID prompted separately.

**Denial.** After resetting only the clone and choosing `Não permitir`:

```
ReqResult(Auth Right: Denied (User Consent))
PROBE: start=0 tap=163 aggregate=164 ... 48000Hz ch=2 float=yes
PROBE: no audio after 25s.
```

`AudioHardwareCreateProcessTap`, aggregate creation and `AudioDeviceStart` all
returned `noErr`; the tap delivered silence for 25 s while QuickTime was audibly
playing. Denial persisted on relaunch with no prompt and the same silent success.
**`noErr` alone must never be treated as permission.**

**Revocation.** TCC was reset while a granted two-channel run was streaming. The
existing taps kept delivering: ratios after the reset were still 0.500 and 0.250,
call counters kept rising, and gaps stayed 0. When the churn created a new tap after
the reset, TCC asked again (`Unknown (None)` → `Allowed (User Consent)`), and the
new tap then worked.

Implication: permission is evaluated at tap creation, not continuously. Revocation
does not stop an existing tap, and a new tap silently yields silence until consent
is granted again. The product's permission check has to be based on observed audio,
and any rebuild after revocation must re-gate and warn rather than assume success.

Caveat: "revocation" here was a TCC database reset via `tccutil`, not the System
Settings toggle. The toggle may terminate the app or behave differently on this OS
build; the reset is the stricter check for whether a running tap notices.

### 4. Helper-process grouping

`responsibility_get_pid_responsible_for_pid` was available and used to group process
objects by responsible PID:

```
APP "Discord" bundle=com.hnc.Discord pid=39888 processes=4
APP "Helium"  bundle=net.imput.helium  pid=70597 processes=3
```

Multiple Core Audio process objects collapse into one App row, including apps that
were not producing output at that moment. Processes with no `NSRunningApplication`
(e.g. CLI audio) were skipped, as intended for the product.

## Consequences for the product

- ADR-0001 (process taps, no driver) and ADR-0002 (one aggregate + IOProc per
  channel) hold on this machine.
- Keep the permission gate based on observed non-silent audio, not return codes.
- Fade gain changes and channel start/stop; do not rely on the absence of sample-time
  gaps as proof of an artefact-free switch.
- Do not create overlapping taps for the same App; the churn case is a test only.
- On device change or recovery, expect to recreate taps; after revocation that will
  prompt or produce silence, so re-run the permission probe.
- Ignore the app's own bundle in App discovery: writing silence through the probe's
  aggregate marks the app as producing output.
