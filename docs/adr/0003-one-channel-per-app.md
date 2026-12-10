# One Channel per App, grouped by responsible PID

Every Audible App gets exactly one Channel, even when it runs several Audio
Processes. Discovery reads the HAL process object list and groups each process by
its responsible PID, so Chrome's renderers, Slack's helpers and WebKit's content
processes collapse into the App the person recognises. All of an App's process
objects go into that App's single tap, rather than creating a tap and a row per
helper.

Status: accepted (2026-12-09), built on the #2 spike's helper-grouping check.

## Decision

Identify an App by two things:

- its **responsible PID**, which owns helpers and survives helper churn within
  one app launch, and
- a **running `NSRunningApplication`** with a non-empty bundle identifier.

A process object is collected into the group for its responsible PID, and a
group is Audible when any of its process objects has `IsRunningOutput`. The
result is sorted by App name.

Each Audio Process must also expose a non-empty bundle identifier through
`kAudioProcessPropertyBundleID`. That is the direct guard against command-line
tools: `afplay`, for example, can be attributed to a GUI app it was launched
from, but it has no bundle of its own.

The responsible PID comes from `responsibility_get_pid_responsible_for_pid`, a
private libsystem symbol resolved with `dlsym` at run time. There is no public
Core Audio property that answers the same question.

## Fallback when the symbol is unavailable

If `dlsym` cannot resolve the symbol, the resolver returns the process's own PID.
Discovery then produces one row per process instead of grouping helpers. This is
intentional: rows still appear for processes that are themselves running Apps,
so audio does not silently go unrepresented. Helpers that are not
`NSRunningApplication`s have no row and are not tapped in that mode; the honest
degradation is per-process, not a missing mixer.

The lookup also answers `-1` for some processes with no owning App, such as
launchd daemons. Grouping treats any non-positive answer the same way: the
process falls back to its own identity rather than being collected into a `-1`
group that could never resolve to a running App. The bundle and
`NSRunningApplication` checks then exclude those daemons from the mixer.

The fallback is exercised by `AudioAppGroupingTests.testFallbackProducesOneRowPerProcess`
and `testNegativeResponsiblePIDFallsBackToTheProcess`, which drive the pure
grouping seam with an identity resolver and a `-1` resolver. The real symbol is
resolution-tested by the spike on macOS 27.2.1, where it grouped Discord's four
process objects and Helium's three into one row each.

## Why one tap per App

- One tap per App matches the row the person sees: one slider controls every
  helper the App owns.
- It avoids overlapping taps for the same App, which the spike flagged as a test
  case but not a production configuration.
- It keeps the process list manageable: a browser with many helper processes
  does not create many aggregates, IOProcs and rows.

A tap's process list is fixed when the tap is created. When helper churn changes
the set of Audio Processes an App owns, the `Mixer` rebuilds that App's Channel
at its current Volume. Creating and destroying one Channel's aggregate does not
disturb the others (ADR-0002), so the other rows keep playing.

## Consequences

- Non-app audio is excluded by construction: a process must expose a bundle
  identity, and its responsible PID must resolve to a running
  `NSRunningApplication`. Daemons and command-line tools are neither listed nor
  tapped.
- The app depends on a private symbol. Its unavailability is a supported,
  documented degradation rather than a crash or a silent omission.
- A helper appearing or disappearing is a discovery change even when the App's
  name and bundle stay the same. `AudibleApp` equality includes the owned process
  set so that change reaches the `Mixer`.
- Rebuilding a Channel is allowed to interrupt that one App briefly; it is never
  allowed to interrupt another App's Channel.
