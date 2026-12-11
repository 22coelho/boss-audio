# Recovery re-gates Permission before rebuilding Channels

A Channel is bound to one output device and to a fixed list of Audio Processes.
Both can vanish while Boss Audio runs: the person plugs in headphones, unplugs
the active output, the Mac sleeps, or `coreaudiod` restarts and destroys every
HAL object. The old Channels then have no reader, and a `.mutedWhenTapped` Tap
whose IOProc has stopped would silence the App while replaying nothing. Recovery
must therefore start by handing audio back, and every rebuild must prove
Permission again rather than assume it.

Status: accepted (2026-12-10, ticket #9).

## Decision

- **Detect the three environment changes** with HAL listeners on the system
  object — `kAudioHardwarePropertyDefaultOutputDevice` and
  `kAudioHardwarePropertyServiceRestarted` — plus
  `NSWorkspace.didWakeNotification`. A `coreaudiod` restart also invalidates the
  listeners themselves, so the backend re-registers them after a short delay and
  retries briefly while the service comes back before reporting.
- **Release every Channel first.** On any environment change the `Mixer` closes
  all Channels through the one teardown path (ADR-0005), so every App plays
  directly before anything else happens. No muting Tap is allowed to outlive the
  device it was built against.
- **Re-run the Permission Probe before rebuilding any muting Tap.** The #2 spike
  showed that a new Tap after revocation silently delivers silence while
  returning `noErr`, so a successful aggregate or a started device is not proof.
  The non-muting probe hears the Apps directly, so the gate costs no silence.
- **Defer the gate when no Channel is alive.** A change with nothing under
  control leaves nothing muted, and a probe would have no audio to hear. The
  Mixer keeps its confirmation and runs the gate when the next Audible App gives
  the probe something to verify. A silent headphone switch or a wake with
  nothing playing therefore does not fake a permission failure.
- **Success rebuilds at saved Settings.** The outcome handler restarts
  discovery, and the first report recreates each returning App at its persisted
  Volume and mute (ADR-0006) and the current Master gain (ADR-0004).
- **Failure leaves a paused, explained Mixer.** The `Mixer` records a
  `RecoveryReason` and keeps every Channel closed. The panel states that every
  App is playing directly, explains what could not be confirmed, and offers
  **Try Again** (and System Settings for access). The menu-bar icon shows the
  paused symbol. This is a runtime state, separate from the persisted Pause
  Control: a relaunch re-gates from scratch rather than starting "paused for
  recovery".
- **No silent failure.** If the gate confirms but not one Channel can open while
  Apps are Audible, the Mixer also enters Recovery instead of showing a
  confirmed-but-empty panel.
- **Recoveries retry, onboarding does not.** While a Recovery is unresolved, a
  later environment change (the output coming back) retries the gate
  automatically. A first-run or person-driven permission failure is never
  retried behind the person's back, because a retry can raise a system prompt.
- **The Pause Control wins.** While paused, environment changes do nothing: no
  probe, no tap, no retry. Resume runs the normal gate on the current device.

## Why re-gate instead of rebuilding directly

Rebuilding directly would be faster and would usually work, but it cannot tell a
grant from a revoked grant: both produce `noErr` and a tap that yields silence.
The spike measured that revocation does not stop existing taps — permission is
evaluated at tap creation — so a rebuild is precisely the moment a revoked grant
becomes observable. Gating then is the only place the product can detect it
without polling for a prompt it must not raise. It also keeps one rule for every
rebuild: `Allow`, `Try Again`, `Check Again`, Resume and Recovery all prove
audio before creating a muting Tap.

## Consequences

- A device switch, wake or service restart costs a full teardown and a
  sub-second direct-playback gap while the probe hears audio. That matches the
  Pause and Check Again paths, and the #2 spike showed one Channel's teardown
  does not disturb another.
- A gate normally uses the 25 s probe deadline. A silent environment change with
  no Channel to replace defers the gate instead of timing out into a false
  "access could not be confirmed"; it runs as soon as an App becomes Audible. A
  Recovery retry starts immediately, because the change may be the output
  returning, and its explanation covers the case where nothing was playing.
- Revocation is detected at the next rebuild, not continuously. An existing Tap
  keeps delivering after a TCC reset (measured in the #2 spike), so there is no
  signal to react to until a Tap is recreated. The System Settings toggle may
  also terminate the app, in which case the launch gate handles it.
- `RecoveryReason` is not persisted. Only the person's Pause Control is
  (ADR-0005), so a crash during Recovery cannot make the next launch claim to be
  paused for a stale reason.
- The unit suite drives environment changes through `FakeAudioBackend`; the HAL
  listeners, listener re-registration and real wake behaviour are covered by the
  manual QA matrix.
