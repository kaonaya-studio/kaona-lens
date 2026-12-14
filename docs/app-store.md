# Kaona — App Store listing

Everything App Store Connect asks for, ready to paste, and the order to do it in.

## The steps

1. **Business** (App Store Connect › Business), once per account:
   - the **Paid Apps Agreement**, accepted by the Account Holder: needed to sell
     Kaona Pro, and for the purchase to work even in TestFlight;
   - a **bank account** (IBAN) and the **tax forms**: the U.S. W-8BEN is
     required (it certifies a non-U.S. developer; the France–U.S. treaty
     applies), the others are optional;
   - the **EU Digital Services Act** trader status: selling Kaona Pro makes the
     account a trader, and the EU product page then shows the contact details
     given there.
   Bank and tax details are entered by Lucas himself.
2. **Bundle ID** (developer.apple.com › Certificates, Identifiers & Profiles ›
   Identifiers › +): App ID, explicit, `com.lucasmoreau.kaona`. The extensions'
   IDs are registered by Xcode at the upload.
3. **App record** (App Store Connect › Apps › + › New App): iOS, name
   `Kaona – Film Camera & Presets`, primary language English (U.S.), bundle ID
   `com.lucasmoreau.kaona`, SKU `kaona`, full access.
4. **In-app purchase** (the app › Monetization › In-App Purchases › +):
   Non-Consumable, reference name `Kaona Pro`, product ID
   `com.lucasmoreau.kaona.pro`; price; localizations and review screenshot
   below. Family Sharing on - once on it cannot be turned off.
5. **Upload**: on the Mac, Xcode › open `~/kaona/ios/Kaona.xcodeproj`, scheme
   Kaona, destination Any iOS Device (arm64), Product › Archive, then Distribute
   App › App Store Connect › Distribute. Version 1.0, build 1; each later upload
   needs a higher build number (`CURRENT_PROJECT_VERSION` in project.yml), or:

   ```
   ssh mac 'cd ~/kaona/ios && echo upload > .archive-request && touch .build-request'
   ```

   which archives and uploads with a date-and-time build number.
6. **TestFlight**: once processed (10-30 min), add yourself as an internal
   tester and install it from the TestFlight app. Buying Kaona Pro there is
   free (sandbox).
7. **Version 1.0** page, **App Information**, **App Privacy**, **Pricing and
   Availability**: the texts below. Then Add for Review › Submit.

## Names and subtitles (30 characters each)

| | Name | Subtitle |
|---|---|---|
| English (U.S.) | `Kaona – Film Camera & Presets` | `Live vintage looks & LUTs` |
| French (France) | `Kaona – Argentique & Presets` | `Looks vintage en direct & LUT` |

A word in the name is not repeated in the subtitle or the keywords: Apple reads
the three together. Another app is called just "Kaona", which is why the store
name never stands alone.

### Version 1.0.1: Kaona Lens

Lucas renames the app Kaona Lens (17 October 2026, while 1.0 was waiting for
review): the name is locked while a version is in review, so it changes with
the next one, as Google Play already has it. Apple checks the name is free when
the 1.0.1 page is saved.

| | Name | Subtitle |
|---|---|---|
| English (U.S.) | `Kaona Lens – Film Looks & LUTs` | `Live vintage camera & presets` |
| French (France) | `Kaona Lens – Argentique & LUT` | `Appareil photo rétro & presets` |

- The subtitles change too: the old ones repeated "looks" and "LUT", now in the name.
- FR keywords lose "appareil photo" and "rétro", now in the subtitle:
  `pellicule,vintage,filtre,grain,manuel,retouche,gomme,nuit,ralenti,accéléré,analogique,35mm,jetable`.
  The EN keywords stay as they are.
- The descriptions and the review notes begin "Kaona Lens is..." / "Kaona Lens est...".
- The name under the icon becomes "Kaona Lens" (`CFBundleDisplayName`), as on
  Android; the purchase stays "Kaona Pro". The bundle ID never changes.
- In the review notes, say the app was renamed from Kaona.

## Promotional text (170 characters)

- EN: `Shoot with the look already on: film-inspired looks in the viewfinder, your own Lightroom presets, and an editor that erases what you didn't want.`
- FR: `Photographiez avec le rendu déjà là : looks inspirés du film dans le viseur, vos presets Lightroom, et un éditeur qui efface ce qui gêne.`

## Description

### English

```
Kaona is a camera that shows you the finished photograph before you take it.

Choose a look and see it live in the viewfinder, on the scene in front of you. Kaona keeps the full-resolution original alongside, so you can change your mind later.

CAMERA
• Film-inspired looks, live in the viewfinder and at full resolution
• Manual controls: shutter speed, ISO, focus, exposure compensation
• Night mode that stacks frames for clean low-light shots
• Slow motion up to 240 fps and time-lapse, with smooth speed ramps
• Camera Control support, and a QR code reader

EDITOR & GALLERY
• Exposure, contrast, clarity, texture, dehaze, grain, halation, vignette
• The magic wand: one tap for a balanced starting point
• Crop, straighten, undo — and every edit can be reopened later
• A map of your photos, by where you took them
• Share at the size and format you want, with location removed by default

KAONA PRO — one purchase, no subscription
• Import your own Lightroom presets and LUTs, calibrated for every photo
• Curves, and the hue, saturation and luminance of each colour
• Erase objects: paint over a cable, a passer-by, a speck of dust
• Apply a look to many photos at once
• Save your edits as presets, and back them all up to iCloud Drive

No account, no ads, no tracking. Your photos never leave your iPhone unless you share them.
```

### Français

```
Kaona est un appareil photo qui vous montre la photo finie avant même de la prendre.

Choisissez un look et voyez-le en direct dans le viseur, sur la scène devant vous. Kaona garde aussi l'original en pleine résolution : vous pouvez toujours changer d'avis.

APPAREIL PHOTO
• Looks inspirés du film, en direct dans le viseur et en pleine résolution
• Réglages manuels : vitesse, ISO, mise au point, correction d'exposition
• Mode Nuit qui empile les images pour des photos propres en basse lumière
• Ralenti jusqu'à 240 i/s et accéléré, avec des rampes de vitesse douces
• Compatible avec la Commande de l'appareil photo, et lecteur de QR codes

ÉDITEUR ET GALERIE
• Exposition, contraste, clarté, texture, voile, grain, halo, vignettage
• La baguette magique : un point de départ équilibré en une touche
• Recadrage, redressement, annulation — et chaque retouche se rouvre plus tard
• Une carte de vos photos, à l'endroit où vous les avez prises
• Partage à la taille et au format voulus, localisation retirée par défaut

KAONA PRO — un seul achat, sans abonnement
• Importez vos presets Lightroom et vos LUT, calibrés pour chaque photo
• Courbes, et teinte, saturation et luminance couleur par couleur
• Gomme : peignez sur un câble, un passant, une poussière
• Appliquez un look à plusieurs photos d'un coup
• Enregistrez vos retouches comme presets, et sauvegardez le tout sur iCloud Drive

Pas de compte, pas de pub, pas de pistage. Vos photos ne quittent jamais votre iPhone, sauf si vous les partagez.
```

## Keywords (100 characters, commas, no spaces)

Trademarks such as Lightroom stay out of the keywords - App Review rejects
them there - though the description can say which presets the app reads.

- EN: `analog,retro,35mm,grain,raw,manual,editor,eraser,night,slow motion,timelapse,disposable,aesthetic`
- FR: `appareil photo,pellicule,vintage,filtre,rétro,grain,manuel,retouche,gomme,nuit,ralenti,accéléré`

## In-app purchase: Kaona Pro

- Reference name: `Kaona Pro` · Product ID: `com.lucasmoreau.kaona.pro` · Non-Consumable
- Display name (EN and FR): `Kaona Pro`
- Description (45 characters): EN `Presets, curves, eraser, batch looks, backups` · FR `Presets, courbes, gomme et sauvegardes`
- Review screenshot: the Pro screen (Settings › Kaona Pro).
- Review notes: `Unlocks importing Lightroom presets and LUTs, the Curves and Colour tabs, the object eraser, applying a look to several photos, saving an edit as a preset, and backups. Bought from Settings › Kaona Pro, or from any locked feature.`

## App Review notes (version page)

```
Kaona is a camera and photo editor. There is no account and no sign-in.

Kaona Pro is a non-consumable in-app purchase (com.lucasmoreau.kaona.pro). To review it: on the camera screen, the gear icon at the top opens Settings › Kaona Pro › Unlock Kaona Pro. Locked features open the same screen: in the editor, the Curves and Colour tabs and the eraser button; in the gallery, Select › Apply look; in Settings › Presets & LUTs, Import.

The map: take a photo with Settings › Save location on, then open the gallery and tap the map button at the top.

The camera needs a real device; the Simulator has none.
```

## App Information and the rest

- **Category**: Photo & Video.
- **Content rights**: no third-party content.
- **Age rating**: every question "None" / "No" → 4+.
- **Privacy Policy URL**: `https://lucasmoreau.fr/kaona/privacy`
- **Support URL**: `https://lucasmoreau.fr/kaona` (also the Marketing URL).
- **Copyright**: `2026 Lucas Moreau`
- **App Privacy**: "Data Not Collected".
- **Pricing**: Free; every territory except China mainland, which requires an
  ICP filing number; Kaona Pro priced on its own page.
- **Availability**: Apple Vision Pro and Mac (Apple Silicon) unchecked - Kaona
  needs an iPhone camera.
- **Version release**: manual, so the launch day is chosen; that day
  lucasmoreau.fr/kaona swaps "Coming soon" for the App Store link,
  `https://apps.apple.com/app/id6822408791`.

## Screenshots

Required since 2026: at least one screenshot for the *iPhone with Dynamic
Island (medium display)*, 1206 × 2622 or 1179 × 2556 - a 6.9-inch file dropped
there is refused as "File dimensions are invalid". The large display (6.9-inch,
1320 × 2868, what the iPhone 17 Pro Max Simulator captures) is optional but
worth giving. Up to 10 per size, the same set for both languages, and no alpha
channel: the Simulator's PNGs have one and must be flattened.

Optional, shown from iOS 27: the *Header and Search Results* tab of the
version page - a header at 3840 × 1646 (21:9) and a search results image at
3:2, 1920 × 1280 to 3840 × 2560. Kaona's header is one photograph, graded with
restraint by the app: the 25 de Abril bridge at dusk, Argentique at 55%, grain
0.3, halation 0.35, vignette 0.25, in 16:9 (variants: cliffs in Argentique, the
Tagus at dusk in Mémoire 50%). A first version - one view in bands of four
looks at full strength - read as a filter demo rather than photography. The
search results image is three screenshots over a view of Alfama, blurred. No
text, so nothing to localize.

The 1.0 set (nine, in this order): viewfinder, look strip, editor with the
wand, eraser stroke, curves, colour, manual controls, gallery, map. Made in the
Simulator with the demo mode of debug builds (`ios/Kaona/App/Demo.swift`): a
photograph stands in for the camera, and the gallery is filled through the real
save path from `Documents/Demo/seed.json`, each photograph with a look and a
place around Lisbon. The Simulator's photo permission had to be written into
its `TCC.db` with the device shut down (`auth_value` 2, `auth_version` 2):
`simctl privacy grant photos` is not enough on iOS 26.

The eraser's result is not shown: on a large area, or across a sky gradient or
a shoreline, the fill still leaves a visible patch.

Photographs from Unsplash (Unsplash License: free for commercial use,
attribution not required, given here anyway). The tram's operator emblem and
badges were painted out.

- Evan Verni (tram), Daniel J. Schwarz (Azenhas do Mar), Bodega (fisherman),
  Yevheniia (bougainvillea), Marcus Lenk, Jeison Higuita, Hongbin, Soma Laszlo
  (Belém), imren tutuncu, Aleksandr Zaitsev, Mick Haupt, Jessica Arends, Alice
  Butenko, Edgar, Junior Ramos, Lisha Riabinina, Julia Solonina (Pena), Joana
  Abreu, Michel Silva (Cascais), Tiago Wolf, Rock Vincent Guitard, Berfin
  Işıldak, Joao Barrias.
- Header and search results: Tobias Reich (bridge), Ferhat Deniz Fors
  (cliffs), Eduardo Goody (the Tagus), João Reguengos (Alfama).

## Next version: Kaona ID and fourteen looks (validated by Lucas, 13 November 2026)

What changes in the listing with the version that carries the fourteen new
looks and Kaona ID. Everything else stays as above.

Description, first bullet of CAMERA:

- EN: `• Twelve looks, from film classics to soft mattes, live in the viewfinder and at full resolution`
- FR: `• Douze looks, des classiques argentiques aux mats doux, en direct dans l'application et en pleine résolution`

Description, a bullet added at the top of KAONA PRO:

- EN: `• Ten more looks: dusk violets, warm ochres, pale mattes`
- FR: `• Dix looks de plus : violets de crépuscule, ocres chauds, mats clairs`

Description, last line (there is an account now, and it is optional):

- EN: `No account needed, no ads, no tracking. Your photos never leave your iPhone unless you share them. Sign in with Kaona ID only if you want your settings and presets on all your devices.`
- FR: `Sans compte obligatoire, sans pub, sans pistage. Vos photos ne quittent jamais votre iPhone, sauf si vous les partagez. Connectez-vous avec Kaona ID seulement si vous voulez retrouver vos réglages et vos presets sur tous vos appareils.`

Release notes:

```
Kaona is now Kaona Lens.

• Fourteen new looks. Lilas, Miel, Craie and Brume are free; ten more come with Kaona Pro.
• Kaona ID, optional: sign in to find your settings, recipes and - with Kaona Pro - your imported presets on every phone.
• Tidy up your imported presets: select several and delete them together.
• The buttons now turn the right way when you hold the phone sideways.
```

```
Kaona devient Kaona Lens.

• Quatorze nouveaux looks. Lilas, Miel, Craie et Brume sont gratuits ; dix autres viennent avec Kaona Pro.
• Kaona ID, facultatif : connectez-vous pour retrouver vos réglages, vos recettes et, avec Kaona Pro, vos presets importés sur chaque téléphone.
• Rangez vos presets importés : sélectionnez-en plusieurs et supprimez-les d'un coup.
• Les boutons tournent maintenant dans le bon sens quand vous tenez le téléphone à l'horizontale.
```

- In-app purchase description (45 characters): EN `10 more looks, presets, curves, eraser` · FR `10 looks de plus, presets, courbes, gomme`
- In-app purchase review notes: `Unlocks ten more built-in looks (shown with a padlock in the look strip), importing Lightroom presets and LUTs, the Curves and Colour tabs, the object eraser, applying a look to several photos, saving an edit as a preset, backups, and keeping imported presets with a Kaona ID. Bought from Settings › Kaona Pro, or from any locked feature.`
- Not before 1.0 is approved: the purchase is in review with it.
- **App Privacy** (App Store Connect): no longer "Data Not Collected". Declare *Contact Info › Email Address* and *User Content › Other User Content* (settings, recipes, presets), both **linked to the user**, **not used for tracking**, purpose *App Functionality*. Collection is optional (only when signing in).
- **Review notes**: say that an account is optional, and give the reviewers' sign-in: the address and six-digit code set on the server (`REVIEW_EMAIL`, `REVIEW_CODE` in the NAS `.env`), which signs in without any mail.
- **Screenshots**: the look strip shows eight looks; shoot it again with the twenty-two, a padlock in view.
- **Privacy policy**: `https://lucasmoreau.fr/kaona/privacy` says all this since 13 November 2026 (lucasmoreau-portfolio `3ac3d17`).

## Version 1.0.2 (26 November 2026)

Build 202611261401, sent from the Mac with the Admin API key on 26 November 2026. What's new, ready to paste:

```
• Kaona Lens now speaks fifteen languages: English, French, Spanish, German, Italian, Portuguese, Dutch, Polish, Turkish, Russian, Arabic (right to left), Swedish, Japanese, Korean and Simplified Chinese. Choose yours in Settings › Language.
• Safer Kaona ID sign-in: the link in the e-mail now only works in Kaona Lens, on the phone that asked for it. The six-digit code works as before.
```

```
• Kaona Lens parle maintenant quinze langues : anglais, français, espagnol, allemand, italien, portugais, néerlandais, polonais, turc, russe, arabe (de droite à gauche), suédois, japonais, coréen et chinois simplifié. Choisissez la vôtre dans Réglages › Langue.
• Connexion Kaona ID plus sûre : le lien de l'e-mail ne fonctionne plus que dans Kaona Lens, sur le téléphone qui l'a demandé. Le code à six chiffres fonctionne comme avant.
```

## Version 1.0.3 (4 December 2026)

Sent to App Store Connect for TestFlight; the build number is the date and time of the archive. **Not submitted for review**: App Privacy must first declare what Report a Bug sends. What's new, ready to paste:

```
• Looks shared with Kaona Frame: sign in with Kaona ID and the presets you made in Kaona Frame arrive in Kaona Lens as recipes.
• A star beside the heart in the photo viewer: star photos in Kaona Lens without touching your photo library.
• Interface sounds can now be turned off type by type, in Settings.
• Safer pairing with another Kaona app: how old the code is, a warning when it comes from another network, and your signed-in devices in Kaona ID.
• Report a bug: a small ladybird beside the Settings gear, at the top of the camera screen.
```

```
• Looks partagés avec Kaona Frame : connectez-vous avec Kaona ID et les presets créés dans Kaona Frame arrivent dans Kaona Lens sous forme de recettes.
• Une étoile à côté du cœur dans la visionneuse : marquez vos photos dans Kaona Lens sans toucher à votre photothèque.
• Les sons de l'interface se coupent maintenant type par type, dans Réglages.
• Appairage plus sûr avec une autre app Kaona : âge du code, alerte quand il vient d'un autre réseau, et vos appareils connectés dans Kaona ID.
• Signaler un bug : une petite coccinelle à côté de la roue des Réglages, en haut de l'écran de prise de vue.
```
