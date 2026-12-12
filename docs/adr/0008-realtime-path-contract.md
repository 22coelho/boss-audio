# The real-time path is pure, allocation-free and statically checked

The IOProc runs on an audio thread. Swift's default runtime is not equipped for
that: an allocation can block on the allocator's lock, logging formats a string
and writes to a Mach port, and Objective-C or Swift runtime calls can take locks
of their own. Any of those can miss a buffer deadline and produce a dropout.
Ticket #11 made that contract explicit, moved the sample arithmetic out of the
callback so it could be tested, and added a static check so a later edit cannot
quietly reintroduce forbidden work.

Status: accepted (2026-12-11, ticket #11).

## Decision

- **One pure sample function.** `RealtimeDSP.render` copies one tap buffer to one
  output buffer, applies the ramping gain, clips at full scale, converts channel
  layouts and returns the input peak. Its inputs are pointers, channel counts, a
  frame count and an `inout GainSmoother`; it allocates nothing and touches no
  app state. `AudioChannel`'s IOProc is reduced to reading the
  `AudioBufferList` and calling it once per output buffer.
- **`inout` on a local copy.** The IOProc copies `state.smoother` onto the stack,
  passes it by `inout`, and writes it back afterwards. Passing a class property
  directly would take an exclusive-access check on the audio thread; the copy is
  plain arithmetic.
- **One pass for gain and meters.** The meter peak is measured inside the same
  loop that applies gain, before the multiply, instead of a second pass over the
  input. The meter still follows the App's own output, not the applied gain.
- **No logging, formatting or Swift runtime objects.** `Log` is compiled out of
  Release, but Debug must be real-time-safe too. The IOProc updates atomics and
  returns; the one-per-second `level` line is formatted on the main thread.
- **A static guard.** `app/check-realtime.py` parses the named IOProc and DSP
  bodies (comments and string literals removed) and fails the build on logging,
  string formatting, collections, allocation, locks, assertions, `try`/`await`
  and dispatch. `./app/build.sh` runs it before every action, alongside the
  target-membership check.
- **Deterministic coverage.** `RealtimePathTests` drives the function with fixed
  buffers: unity passthrough, clipping instead of wrapping, mute as silence with
  a still-live meter, a continuous gain ramp that settles and continues across
  buffers, mono fan-out, multi-channel downmix, and independent Channels.

## Why not keep the loop in the IOProc

The loop was correct, but it could only be exercised on real hardware with an
App playing. Extracting it makes every sample-level rule a unit test, and the
static check names the one function a reviewer must keep clean. The IOProc keeps
only the parts that need HAL pointers, so the untestable surface is smaller.

## Measured behaviour

On macOS 27.2.1 on Apple Silicon, output at 48 kHz with 512-frame buffers:

- 94 IOProc callbacks per second per Channel, steady while audio played; the
  callback counter advanced every second with no interruption.
- A 0.20 input at gain 0.50 rendered 0.10; mute rendered 0.000 while the meter
  still read 0.200, so the meter is pre-gain.
- Two Apps plus a helper were discovered and tapped; the helper did not get its
  own row.
- Release idle CPU with nothing playing is 0.2–0.3%, 18 MB footprint. Discovery
  polls every 0.5 s while an App is Audible and every 1 s while idle, and app
  icons are resolved once per bundle instead of on every poll.

The live QA matrix (VoiceOver, Login Items approval, sleep/wake, output-device
switch, `coreaudiod` restart and TCC revocation) still needs a person at the
machine; the results are tracked on ticket #11.

## Consequences

- The audio path has one named place for arithmetic and one named place for
  policy. A new gain rule belongs in `RealtimeDSP` and gets a test; a new HAL
  read belongs in the IOProc and must stay on the allowed-token list.
- The static check is a denylist, not a proof. It catches the mistakes this
  codebase has actually made (logging, formatting, collections) but cannot prove
  the absence of every runtime lock. Code review and the measured callback rate
  remain the backstop.
- Debug builds stay more expensive than Release: the once-per-second level log
  and `--verify` are diagnostics, not the shipping configuration.
