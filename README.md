<p align="center">
  <img src="app/Assets.xcassets/AppIcon.appiconset/icon_512x512.png" width="160" alt="Boss Audio app icon">
</p>

<h1 align="center">Boss Audio</h1>

<p align="center">Per-app volume for macOS.</p>

Boss Audio is a menu-bar app that gives every app its own volume and mute. Turn
down a video without touching your music, mute a call, or set one app louder
than the rest.

Each app gets its own slider, mute button and live level meter. A separate
Master control adjusts the whole mix. Boss Audio follows the current output
device — speakers, headphones or display — and never changes macOS System
Volume. There is no driver and no virtual output device to configure.

- Volume and mute per app
- Live level meters
- Master volume and mute
- Pause to return every app to direct output
- Launch at Login
- VoiceOver and keyboard navigation

## Install

Boss Audio is currently built from source. There is no prebuilt download yet.

**Requirements**

- macOS 26 or later
- Xcode 27.2 or later

**Steps**

1. Clone the repository:

   ```sh
   git clone https://github.com/22coelho/boss-audio.git
   cd boss-audio
   ```

2. Build the optimized app:

   ```sh
   ./app/build.sh release
   ```

3. Copy it to Applications:

   ```sh
   cp -R build/DerivedData-Release/Build/Products/Release/BossAudio.app /Applications/
   ```

4. Open it:

   ```sh
   open /Applications/BossAudio.app
   ```

5. Click the star in the menu bar and choose **Allow System Audio Access**.
   When macOS asks, enable Boss Audio under **System Settings → Privacy &
   Security → Screen & System Audio Recording**.

6. Optional: turn on **Launch at Login** in the panel.

Boss Audio has no Dock icon. Once it is running, use the star in the menu bar to
open the mixer.
