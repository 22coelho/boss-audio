# Brand assets

`Assets.xcassets` holds two checked-in asset sets, both generated from the same
star path by `make-icons.swift`:

- `MenuBarStar.imageset` — an 18×18 pt PDF with a template rendering intent. The
  panel header and the menu-bar item share it, so macOS can tint it for light,
  dark and high-contrast menu bars.
- `AppIcon.appiconset` — the 16–512 pt app icon slices. The 824×824 orange tile
  sits on the standard macOS margin, carries a 135° `#FFC46B → #F26A0A`
  gradient, and holds the white outline star at 58% of the tile width.

The `Contents.json` files are checked in. Only the image files are regenerated:

```sh
cd app/Assets
swiftc -O make-icons.swift -o /tmp/boss-audio-make-icons
/tmp/boss-audio-make-icons ../..   # repo root
```

The source artwork is `star-alt-3.svg`. Its author, collection and CC Attribution
license are recorded in the root `CREDITS.md`.
