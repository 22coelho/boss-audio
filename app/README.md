# Boss Audio app

The shipping menu-bar app. Ticket #3 starts it with the app shell and the
System Audio Recording permission gate; per-app channels arrive in #4.

## Build and run

```sh
./app/build.sh
open build/DerivedData/Build/Products/Debug/BossAudio.app
```

The wrapper uses Xcode 27.2 when it is installed, even if `xcode-select` still
points at Command Line Tools. Build products live under `build/`, which is
ignored by git.

The app is ad-hoc signed with the stable bundle ID `com.coelho22.boss-audio`.
Keep that identifier fixed: TCC keys the System Audio Recording grant to it.

## Tests

```sh
./app/build.sh test
```

The tests exercise the `Mixer` facade against a fake `AudioBackend`, plus the
bundle's `LSUIElement` / usage-description invariants. The Core Audio boundary is
not mocked; it is covered by manual QA and by the #2 spike.

## Permission flow

- The app is menu-bar-only (`LSUIElement`), with no Dock icon and no main window.
- The panel starts by explaining why System Audio Recording is needed. No tap is
  created until the person presses **Allow System Audio Access**.
- That button starts a private, explicitly **unmuted** tap. This is the only tap
  the onboarding path can create; no muting tap exists before confirmation.
- Permission is confirmed only when non-silent audio actually flows through the
  tap. A successful `OSStatus` or a started device is not enough. The spike
  showed denial returns `noErr` while delivering silence.
- If nothing is heard within 25 seconds, or the person presses **Stop Waiting**,
  the panel explains what may have happened and offers a link to
  System Settings › Privacy & Security › Screen & System Audio Recording, plus
  **Try Again**.
- **Check Again** re-runs the probe, which is also how revoked permission is
  detected in this ticket. The UI never retries in a loop.
- Every launch starts unverified and asks for a fresh audio check. That is
  deliberate until permission persistence is added; the app never treats an old
  grant as current proof.
- The probe is destroyed after every outcome and on quit. Because it is never
  muting, force-quitting or crashing cannot leave the Mac silent.

## Manual QA checklist

- [ ] Launch: no Dock icon; menu-bar icon remains visible.
- [ ] Click the icon: panel opens; click elsewhere: panel dismisses.
- [ ] First run: explanation and the button are present; pressing it shows the
      macOS System Audio Recording prompt.
- [ ] Grant, then play audio in another app: panel reaches “Permission
      confirmed”.
- [ ] Deny, or press **Stop Waiting**: recovery copy and a working System
      Settings link appear; **Try Again** starts a fresh check.
- [ ] Play no audio: the check times out into recovery, not confirmation.
- [ ] Quit from the panel while checking: the app exits and audio is unchanged.
- [ ] Revoke access in System Settings, press **Check Again**, play audio: the
      panel returns to recovery instead of confirming.
