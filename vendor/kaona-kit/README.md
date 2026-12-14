# Kaona Kit

The suite's sounds and gestures, copied untouched from `kaona-studio`
(`docs/kaona-studio/kit/`). One folder per version, only the current one kept;
a copy is never edited here - a fault is reported in the suite's `INBOX.md`
and fixed in a new version.

**1.3.0** (fiche `HANDOFFS/35`): `sons-natifs/` and the kit's `README.md`. The
WAVs are byte for byte those of 1.0.0 and 1.2.0; `sons.json` now gives each
sound its type (`groupe`), the list of types and the key of the muted types,
`kaona:sons:off`. The web files (`kaona-sons.js`, `kaona-motion.js/.css`, the
settings block, the demo) are not used here: Lens is native.

Kaona Lens plays ten of the native sounds, the same bytes:
- iPhone: `ios/Kaona/Resources/Sounds/<id>.wav`
- Android: `android/app/src/main/res/raw/kaona_<id>.wav` (hyphens become
  underscores: `res/raw` allows no hyphen)

The ten: `shutter`, `done`, `cancel`, `error`, `drop`, `toggle-on`,
`toggle-off`, and `click`, `notify`, `open`, heard only when their type is
switched back on in Settings (the first sound of each type, as the kit's
settings block does).

The sound types, the switches and the filter are written in Swift
(`ios/Kaona/UI/KaonaSounds.swift`) and Kotlin (`android/.../app/KaonaSounds.kt`)
from `sons.json`. The gestures are rewritten in SwiftUI
(`ios/Kaona/UI/KaonaMotion.swift`, `KaonaMotion12.swift`) and Compose
(`android/.../ui/KaonaMotion.kt`, `KaonaMotion12.kt`) with the kit's durations
and curves ("La version native" in the README; 1.3.0 adds no gesture).
