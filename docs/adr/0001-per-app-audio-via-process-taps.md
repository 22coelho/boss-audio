# Per-app audio via Core Audio process taps, not a virtual driver

Boss Audio must capture and replay each app's output independently. Since macOS 14.2, Core Audio process taps (`CATapDescription` plus `AudioHardwareCreateProcessTap`) provide this without installing anything system-wide. We chose taps over a virtual audio driver (an AudioServerPlugIn, BlackHole-style) because a driver needs an admin install, reroutes all system audio through it, and is harder to remove safely. The accepted costs are a modern macOS floor, the "System Audio Recording" permission, and no access to protected audio. Deployment target is macOS 26.

Status: accepted (validated by the #2 spike, 2026-12-09).

## Considered Options

- **Virtual audio driver**: mature and pre-14.2 capable, but requires installation, changes the user's routing, and can leave a Mac silent if it fails.
- **ScreenCaptureKit**: can capture app audio, but needs the broader Screen Recording permission and periodic re-approval; worse fit for a mixer.

## Consequences

Permission handling is a first-class part of the product, not an afterthought: no muting tap is created before permission is confirmed, and revocation must pause the mixer.
