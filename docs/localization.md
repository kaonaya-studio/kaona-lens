# Localization

English is the source language. There are fifteen languages: French, kept by hand, and thirteen more made from `tools/i18n` (below). The language is
chosen in Settings (English by default, whatever the iPhone's language) and
switches at once — see `ios/Kaona/App/AppLanguage.swift` for how.

## Writing text in the code

- A literal passed straight to SwiftUI — `Text("…")`, `Button("…")`,
  `Label("…", systemImage:)`, `Section("…")`, `.navigationTitle("…")` — is
  translated by itself.
- Text that travels as a `String` before it is shown (a helper's parameter, a
  message, an error, a ternary, a concatenation) must be written
  `String(localized: "…")`, or it stays in English.
- Text kept in a static table or an enum's raw value is looked up where it is
  shown — `Text(LocalizedStringKey(value))` — and its English is listed in
  `ios/tools/localization/manual.txt`, since Xcode cannot find it.
- Logs, keys, identifiers and the names of looks are never translated.

## Updating the translations

Everything runs from `ios/tools/localization/`.

1. On the Mac, export what the compiler found:

       cd ios && xcodebuild -exportLocalizations -project Kaona.xcodeproj \
           -localizationPath ~/loc -exportLanguage fr CODE_SIGNING_ALLOWED=NO

   and copy `~/loc/fr.xcloc/Localized Contents/fr.xliff` here as `fr.xliff`.
2. `python build_strings.py collect` — the list to translate, `strings.json`.
3. `python translate.py strings.json fr.json` — translates only what `fr.json`
   does not have yet (with the app's glossary). Read the new lines
   in context and correct them in `fr.json`, which is the translation memory.
4. `python build_strings.py write` — the `en.lproj` / `fr.lproj` tables of the
   app and both extensions. Build.

## The thirteen other languages (tools/i18n)

Spanish, German, Italian, Portuguese (Brazil), Dutch, Polish, Turkish, Russian,
Arabic, Swedish, Japanese, Korean and Simplified Chinese.

1. `python tools/i18n/collect.py` - every phrase of both apps, with the French
   beside it, in `tools/i18n/source.json`.
2. Each language is `tools/i18n/<code>.json`, `{english: translation}`.
   `python tools/i18n/check.py <code>` checks it: every key, the same
   placeholders, the line breaks, the names never translated.
3. `python tools/i18n/write.py <codes...>` writes the iPhone's `.lproj` tables
   (app and both extensions) and Android's `assets/i18n/<code>.strings` and
   `res/values-<qualifier>/strings.xml`. English and French are not touched.

A phrase added to the app: run collect.py, add it to each `<code>.json`, check,
write. The machine-made translations should be read by a native speaker before
release. Counted phrases keep the app's singular/plural pair; in Polish,
Russian and Arabic the plural is written "Photos: %lld" so it reads for any
number. Arabic runs right to left on both phones.
