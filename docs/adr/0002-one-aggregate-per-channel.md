# One aggregate device and IOProc per channel

Each Channel gets its own private aggregate device (the real output plus that channel's tap) and its own IOProc, rather than one shared aggregate mixing every tap. Apps appear and disappear constantly — notification pings, browser helpers — and per-channel isolation means a new app does not force a rebuild of the whole audio graph. It also keeps the real-time callback trivial: one tap in, one gain, one output.

Status: accepted (2026-12-09), validated by the #2 spike.

## Evidence

Measured on macOS 27.2.1 (26B131), Apple Silicon, AirPods Pro at 48 kHz stereo, with the harness in `spike/` (see `spike/FINDINGS.md`):

- Two independent channels ran concurrently at 0.5 and 0.25 gain. Measured output/input peak ratios were exactly 0.500 and 0.250.
- A third tap was created on one channel's App at gain 0 and destroyed three seconds later. Both existing channels reported zero sample-time gaps before, during and after, and their IOProc call counters kept increasing. The isolated churn run was audibly clean.
- Destroying channel 1 while channel 2 kept running left channel 2 at zero gaps and its call counter rising (896 → 1097); the user reported the remaining audio clean and full volume restored after both channels were destroyed.
- Gaps were counted as any sample-time delta greater than one frame, so a single dropped buffer would register. None did.
- Muting behaved as required: `.mutedWhenTapped` at gain 0 made the App fully silent; 0.5 and 1.0 were clean in listening checks.
- The tap input and aggregate output used the same layout (one buffer, 2 channels, 512 frames) on this 48 kHz AirPods configuration, so no sample-rate conversion or ring buffer was needed.

## Consequences

More Core Audio objects and callbacks than a shared aggregate: one tap, one private aggregate and one IOProc per Channel. That overhead was acceptable with three simultaneous taps.

The assumption this decision rested on — creating or destroying one channel's aggregate does not disturb audio on the others — held. Because the product never creates two taps for the same App, the transient double-tap in the spike was stricter than production.

Gain changes and channel start/stop still switch the App's audio path abruptly. The spike's first multi-stage run reported artefacts that isolated 0/0.5/1.0 holds could not reproduce; implement short fades on gain changes and tap start/stop (polish/recovery tickets) instead of assuming the switch is inaudible.

The spike's IOProc also records buffer layout, sample-time gaps and peak meters for measurement. The product callback should keep only gain application and atomic meter updates; those diagnostics do not belong in the shipping real-time path.
