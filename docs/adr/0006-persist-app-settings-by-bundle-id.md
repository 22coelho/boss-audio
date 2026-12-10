# Per-app Volume and mute are persisted by bundle ID in UserDefaults

A Channel lives only while its App is Audible, and a PID is not a stable name
across app launches. If the mixer kept Volume and mute only in memory, quitting
an App or quitting Boss Audio would throw the person's levels away. The mixer
therefore remembers each App's Volume and mute under its bundle ID, which is
the identity that survives both kinds of relaunch.

Status: accepted (2026-12-10). Supersedes the "one Resume only" consequence in
ADR-0005: an App that stops while paused now returns at its stored level.

## Decision

- `MixerStateStore` gains per-App settings keyed by bundle ID, alongside the
  existing Pause Control. The store is the only persistence boundary; the
  `Mixer` asks it when a Channel opens and writes to it whenever the person
  changes Volume or mute.
- The production store is `UserDefaults`, as for the Pause Control. Settings
  live under `com.coelho22.boss-audio.mixer.apps` as a dictionary from bundle ID
  to a small `{ volume, muted }` dictionary.
- A change is written immediately, not only on Quit. A force-kill then loses at
  most nothing, and Pause/Resume does not need a second copy of the settings.
- An App with no stored entry opens at Volume 1 and unmuted. A stored Volume is
  clamped to `0...1` on read, and a non-finite Volume is treated as corrupt.
- Stored entries are read one at a time. An entry that is missing a field, has
  the wrong type or is not a dictionary is treated as absent for that bundle ID
  only; other Apps' entries and Channels are unaffected.
- Master is deliberately **not** persisted. It starts at 100% and unmuted on
  every launch (ADR-0004), so persisted per-app levels cannot be silently
  attenuated by a stale Master.

## Why bundle ID, not PID or App name

- The PID changes when an App quits and relaunches, which is exactly the case
  the ticket must survive.
- The display name is not guaranteed unique and can be localized.
- The bundle ID is already the identity discovery uses to exclude daemons and
  command-line tools, and it is fixed for the life of the App.

## Considered Options

- **A JSON file written with `Codable`**: one encoder/decoder and a schema, but
  it needs its own atomic-write and error handling. `UserDefaults` already
  provides both, and the data is tiny.
- **Persist inside `ChannelRow` or the Channel**: the row and the tap are
  transient; neither has a lifetime that can be trusted across a launch.
- **Persist Master too**: the ticket is scoped to per-app Volume and mute, and
  restoring a quiet Master on launch would make every App look broken.
- **Prune entries for uninstalled Apps**: unnecessary for correctness and would
  discard levels when an App is temporarily absent. Unknown entries are ignored
  defensively instead.

## Consequences

- Returning Apps and relaunched sessions rebuild at the level the person set,
  including mute, without changing the rule that a never-adjusted App is at
  100% and unmuted.
- `UserDefaults` holds one small dictionary per adjusted App; it grows with the
  Apps the person has adjusted and is not pruned.
- Correctness lives in a pure store seam that the unit suite exercises with
  `InMemoryMixerStateStore` and a throwaway `UserDefaults` suite; the audio path
  is unchanged.
