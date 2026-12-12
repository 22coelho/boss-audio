# Boss Audio

Boss Audio is a macOS menu-bar mixer that gives each app its own volume and mute.

## Language

**App**:
A user-facing macOS application as shown in the mixer, grouping every audio process it owns, including helpers.
_Avoid_: Application, program, client

**Audio Process**:
A Core Audio process object that sends audio to an output; one app may own several.
_Avoid_: PID, stream

**Audible**:
An app that is currently producing output, and normally therefore has a channel
and a row in the mixer. While the Pause Control is engaged an app can be Audible
without a channel or a row, because every app plays directly.
_Avoid_: Playing, active, running

**Permission**:
macOS's System Audio Recording grant that lets Boss Audio read an app's output.
_Avoid_: Access, authorization

**Permission Probe**:
A private, non-muting Tap that proves Permission is working by observing audio; it writes silence to its own Aggregate Device.
_Avoid_: Test tap, check, capture

**Tap**:
The system object that copies a single app's output audio.
_Avoid_: Capture, hook, stream

**Aggregate Device**:
A private device that combines taps with a real output device so the mixer can read and replay audio. It is not installed system-wide.
_Avoid_: Virtual device, driver, loopback

**Channel**:
One app's Tap, private Aggregate Device and IOProc, together with its volume and mute setting.
_Avoid_: Strip, track, fader

**IOProc**:
The Core Audio callback that reads a Channel's Tap and writes its gain-adjusted samples to the private Aggregate Device. It runs on an audio thread, so it may only copy samples, do arithmetic and update atomics.
_Avoid_: Callback, render loop, audio thread

**Real-time Path**:
The code the IOProc runs on every buffer: gain ramp, full-scale clipping, channel-layout conversion and the input peak for the Level Meter. Kept pure and allocation-free, and checked statically (ADR-0008).
_Avoid_: Hot path, DSP chain, audio loop

**Channel Row**:
The menu-bar panel's view of one Channel: app icon, name, Volume, mute state,
Level Meter and controls.
_Avoid_: Strip, track

**Mixer**:
The full set of channels, shown in the menu-bar panel.
_Avoid_: Dashboard, board

**Volume**:
An app's user-facing level from 0% to 100%, where 100% is the app's original level.
_Avoid_: Gain, level, loudness, boost

**Mute**:
Silencing a Channel without changing its Volume, so unmuting restores the level
the person had set.
_Avoid_: Silence, disable, zero

**App Settings**:
An App's persisted Volume and Mute, keyed by bundle ID so both survive the App
quitting and Boss Audio relaunching. An App that has never been adjusted has
none and starts at 100%, unmuted.
_Avoid_: Levels, state, preferences

**Level Meter**:
The live bar on a Channel Row showing the App's own output level, measured before
Volume, mute and Master.
_Avoid_: VU meter, spectrum, waveform

**Master**:
The mixer-wide Volume and mute that apply to every App at once. It is Boss
Audio's own control, not macOS System Volume.
_Avoid_: System volume, global volume

**System Volume**:
macOS's own output level, which is separate from the mixer and its Master.
_Avoid_: Master, global volume

**Pause Control**:
The master switch that stops the mixer reading every tap, restoring each app's direct output. Whether it is engaged is remembered across launches; Resume rebuilds each channel at the Volume and mute it had.
_Avoid_: Bypass, disable, off

**Launch at Login**:
The optional Login Item registration, backed by `SMAppService`, that starts Boss Audio when the person logs in. It defaults off and is changed only by the person.
_Avoid_: Auto-start, startup app, login helper

**Recovery**:
The automatic teardown and rebuild that follows an output device change, a wake from sleep or a system audio service restart. Recovery hands every app back to direct playback, re-runs the Permission Probe, then rebuilds each Channel at its App Settings. When it cannot prove Permission or open a Channel it leaves the Mixer paused with an explanation.
_Avoid_: Retry, restart, reconnect

**Output Device**:
The macOS default output that Channels are built against. Boss Audio follows it and rebuilds on a change; it has no device picker.
_Avoid_: Speaker, sink, route
