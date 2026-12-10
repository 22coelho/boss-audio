# Master is folded into each Channel's gain, and meters are post-gain

Boss Audio's Master must affect every Channel, but each Channel already has its
own private aggregate and IOProc (ADR-0002). Adding a shared master output stage
would mean rebuilding the audio graph whenever a Channel appears or disappears,
which is exactly what ADR-0002 avoids. Instead the `Mixer` combines Channel
Volume, Channel mute and Master into the single gain each IOProc already applies.

Status: accepted (2026-12-10).

## Decision

- The `Mixer` owns the policy; a `ChannelHandle` receives one effective gain:
  `muted ? 0 : volume × master`, with Master mute and Master Volume in `0...1`.
- Channel mute is gain 0, not a closed or rebuilt Channel. The saved Volume is
  kept, so unmute returns to it, and the real-time ramp makes mute click-free.
- Master Volume and mute are independent of per-app Volume and mute. Lowering or
  muting Master never rewrites a Channel's Volume.
- A Channel that opens while Master is down or muted starts at the product, so
  apps that appear later cannot jump to full level.
- Each row's Level Meter is the peak of the IOProc's **input** (the App's own
  output, before Volume, mute and Master) since the last poll, read and reset by
  the main thread 30 times a second while at least one Channel exists. Turning a
  Channel down therefore does not hide that the App is playing; silence still
  reads zero.
- Master never moves macOS System Volume. The app contains no Core Audio property
  setter at all; `MixerTests.testAppNeverSetsCoreAudioProperties` guards that.

## Why per-channel Master is acceptable

With no boost above 100%, a Channel's gain never exceeds 1. At 100% Master and a
100% Channel the effective gain is exactly 1.0, so the app's samples pass through
unchanged. Multiplying Master in before the per-channel full-scale clip is
therefore unity at the top and attenuates identically to a post-sum Master for
all settings below it. No limiter is required. "Unity" here is gain 1.0: the
IOProc still converts channel layouts when a device needs it, exactly as it did
before this ticket.

The parent design allows per-channel Master "provided it is mathematically
equivalent and does not duplicate clipping". Each Channel already clips its own
output at full scale before the hardware sums the aggregates, so the Master
multiply does not add a second clip stage.

## Consequences

- Master changes reach every Channel with one atomic gain update each; no graph
  rebuild and no interruption to any other Channel.
- The real-time path stays one multiply per sample, plus a per-sample maximum for
  the meter and one atomic compare-and-exchange.
- Meters are read on the main thread; the IOProc only publishes a peak and never
  formats or draws. Because the meter is pre-gain, muting a Channel does not make
  a still-playing App look silent.
- Master is not persisted; it starts at 100% and unmuted on every launch.
  Per-app Volume and mute are persisted by bundle ID (ADR-0006), so a returning
  App starts at the level the person left it at.
