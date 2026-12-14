# Kaona — Google Play listing

The Android version, in `android/`, is the same app as on the iPhone: the same
application ID (`com.lucasmoreau.kaona`), the same Kaona Pro product ID, the same
privacy promise. This page is the Play Console side of it, in the order the
console asks.

## What is different from the iPhone

The listing must only promise what Android does. Not ported, or done differently:

- **No slow motion yet.** CameraX's high-speed sessions do not take the effect
  that draws the look, so a slowed clip would come out without it.
- **No RAW (DNG) yet.** The Neutral output is a full-quality JPEG without the look.
- **Night mode is the phone's own** (CameraX's Night extension, on phones that
  offer it - the Galaxy S24+ does); the look is applied to the photograph
  afterwards, not shown live. Handheld stacking is not ported.
- **Long exposures** (the iPhone's tripod mode) are ported: one to thirty seconds
  of viewfinder frames averaged, at viewfinder resolution.
- **The Camera Control is replaced by the volume buttons**, which fire the shutter.
- **No macro switch, no depth-based bokeh, no 48 MP toggle.**
- **The map is OpenStreetMap**, drawn by osmdroid; Apple's MapKit does not exist
  here. Tiles are asked for under the app's own name, cached as their headers say,
  and credited on the map, as the OSM tile policy requires
  (operations.osmfoundation.org/policies/tiles). The policy warns that access can
  be withdrawn from heavy users; if that ever happens, the fallback is a hosted
  OSM-derived service.

## The steps

1. **Upload key** (once, on the PC, by Lucas - the passwords are his). Made on
   16 October 2026; certificate SHA-256 `7E:5E:52:62:14:54:4C:64:E5:AB:1C:EF:71:24:2E:3F:0B:50:90:7B:AA:CE:4B:A9:DE:C9:EF:BD:0A:33:EB:F5`,
   valid until 2054:

   ```bash
   "/c/Program Files/Android/Android Studio/jbr/bin/keytool.exe" -genkeypair -v -keystore /e/Websites/lumiere/android/upload-keystore.jks -alias upload -keyalg RSA -keysize 2048 -validity 10000
   ```

   Then `android/keystore.properties` (git ignores it, and ignores `*.jks`):

   ```
   storeFile=upload-keystore.jks
   storePassword=...
   keyAlias=upload
   keyPassword=...
   ```

   Keep a copy of both files in a safe backup: losing the upload
   key is recoverable (Play Console can reset it) but slow.

2. **Build the bundle**: `./gradlew bundleRelease` in `android/` with `JAVA_HOME`
   set to Android Studio's `jbr`. The result is
   `android/app/build/outputs/bundle/release/app-release.aab`. Install the
   release APK on the phone first (`./gradlew assembleRelease`, then
   `adb install`): it is minified by R8, and only a run on the phone proves
   nothing it needs was stripped.

3. **Create the app** in Play Console: name below, default language English
   (United States), App, Free. Accept the declarations.

4. **Play App Signing**: accept Google's management of the app signing key and
   upload the first bundle to **Internal testing** - this registers the upload key.

5. **App content** (Policy › App content): the answers below.

6. **Main store listing**: the texts and graphics below, then the French
   translation (Add translation › French (France)).

7. **Monetise › Products › One-time products**: Kaona Pro, below. Needs the
   payments profile (merchant account) - Lucas's, in Play Console's settings.

8. **Testing**, then production - see "Testing before production".

## App name (30 characters)

| | Name |
|---|---|
| English (US) | `Kaona Lens – Film Looks & LUTs` |
| French (France) | `Kaona Lens – Argentique & LUT` |

Kaona Lens from the start on Play: Lucas chose the name on 17 October 2026,
when creating the app (package `com.lucasmoreau.kaona`, permanent). The App
Store takes it with version 1.0.1 (`docs/app-store.md`).

## Short description (80 characters)

- EN: `Film looks live in the viewfinder, your own presets, and a photo editor.`
- FR: `Looks argentiques en direct dans le viseur, vos presets et un éditeur photo.`

## Full description (4000 characters)

### English

```
Kaona Lens is a camera that shows you the finished photograph before you take it.

Choose a look and see it live in the viewfinder, on the scene in front of you. Kaona keeps the original alongside, so you can change your mind later.

CAMERA
• Film-inspired looks, live in the viewfinder and at full resolution
• Manual controls: shutter speed, ISO, focus, exposure compensation
• Long exposures for light trails and silky water, and night mode on phones that offer it
• Video with the look recorded in, and time-lapse
• The volume buttons as a shutter, and a QR code reader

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
• Save your edits as presets, and back them all up to one file

No account, no ads, no tracking. Your photos never leave your phone unless you share them.
```

### Français

```
Kaona Lens est un appareil photo qui vous montre la photo finie avant même de la prendre.

Choisissez un look et voyez-le en direct dans le viseur, sur la scène devant vous. Kaona garde aussi l'original : vous pouvez toujours changer d'avis.

APPAREIL PHOTO
• Looks inspirés du film, en direct dans le viseur et en pleine résolution
• Réglages manuels : vitesse, ISO, mise au point, correction d'exposition
• Poses longues pour les traînées de lumière et l'eau soyeuse, et mode Nuit sur les téléphones qui le proposent
• Vidéo avec le look enregistré, et accéléré
• Les boutons de volume comme déclencheur, et un lecteur de QR codes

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
• Enregistrez vos retouches comme presets, et sauvegardez le tout dans un seul fichier

Pas de compte, pas de pub, pas de pistage. Vos photos ne quittent jamais votre téléphone, sauf si vous les partagez.
```

## Release notes (version 1.0)

- EN: `The first Android version of Kaona Lens.`
- FR: `La première version Android de Kaona Lens.`

## Graphics

Made from the App Store's assets, in `store-screenshots/google-play/` (outside git):

- **App icon**: `kaona-icon-512.png` - 512 × 512, no transparency (Play rounds it).
- **Feature graphic**: `kaona-feature-graphic-1024x500.png` - 1024 × 500, the
  App Store header's photograph, centre-cropped. No text: Play lays the name
  beside it.
- **Phone screenshots**: 2 to 8, JPEG or PNG without transparency, each side
  between 320 and 3840 px, **the long side at most twice the short one**. The
  Galaxy S24+ screen is 19.5:9 - over 2:1 - so its captures are cropped to
  1080 × 2160 (or 1440 × 2880) before upload; at least four at 1080 px or more
  wide make the listing eligible for promotion. They must show the Android app:
  the iPhone screenshots are not allowed here.

### The 1.0 screenshots

Eight, in `store-screenshots/google-play/phone-upload/`, numbered in upload
order: viewfinder, look strip, editor with the wand, eraser stroke, curves,
manual controls, gallery, map - the App Store's set without the colour tab,
since Play takes eight at most. 1440 × 2880 PNG without alpha, 1.8 to 5.1 MB.

Made on the Galaxy S24+ with the demo mode of debug builds
(`android/app/src/main/java/com/lucasmoreau/kaona/app/Demo.kt`) and
`tools/android-screenshots.sh` (`push`, `seed`, `shots`, then `clean`): the
same photographs and places as the App Store's (credits in
`docs/app-store.md`), shown and filed through the real pipeline. The demo
keeps apart from the phone owner's settings, gallery and places, and its
photographs go to DCIM/Kaona Demo, which `clean` removes. All ten raw captures
are in `store-screenshots/google-play/phone/`.

Before a run: the phone unlocked (the demo keeps the screen on, it cannot wake
it), and no floating window of another app on screen - an accessibility
overlay such as an auto-clicker's shows in every capture and cannot be hidden
by the app.

The eraser's result is not shown, as on the App Store: the beach chair goes,
shadow included, but where the fill crosses from wet to dry sand it leaves a
step that shows at full size.

## One-time product: Kaona Pro

- Product ID: `com.lucasmoreau.kaona.pro` (the app asks for exactly this one).
- Name: `Kaona Pro`.
- Description: EN `Presets and LUTs, curves and colour, the eraser, batch looks, and backups.` · FR `Presets et LUT, courbes et couleur, gomme, looks par lots et sauvegardes.`
- One purchase option, "Buy", the same price as on the App Store; Play converts
  it for other countries.
- The app acknowledges every purchase (an unacknowledged one is refunded after
  three days) and restores them from Settings › Kaona Pro › Restore purchases.
- To try it without paying: Settings › License testing in Play Console, add the
  Google account of the phone; it buys with test cards. Debug builds unlock Pro
  on their own, unless Settings › Simulate the free version is on.

## App content

- **Privacy policy**: `https://lucasmoreau.fr/kaona/privacy` - see "The web page"
  below: it still speaks of the iPhone only.
- **App access**: all functionality is available without special access (no
  account; Pro is a purchase, not a restriction Google needs to get past).
- **Ads**: the app contains no ads.
- **Content rating** (IARC questionnaire): category "Utility, Productivity,
  Communication, or Other"; no violence, sexuality, language, controlled
  substances or gambling; users cannot interact or exchange content inside the
  app; it does not share the user's location with other users; it sells digital
  goods (Kaona Pro); no unrestricted web access (a QR code's link opens in the
  phone's own browser). Expected: Everyone / PEGI 3 / USK 0.
- **Target audience**: 13 and over (13-15, 16-17, 18+); the app is not designed
  to appeal to children. Below 13 would bring the Families policy for no reason.
- **News app**: no. **Government app**: no. **Financial features**: none.
  **Health**: none. **Advertising ID**: not used - no library adds the permission.
- **Data safety**: see below.

### Data safety

Google's definition: data is *collected* when the app sends it off the phone.
Kaona sends nothing to its developer, but one thing does leave the phone: the
map asks OpenStreetMap's servers for the images of the area on screen, and that
area is where the photos were taken. It is used only to draw the map and kept
nowhere - what Google calls *processed ephemerally* - but it is location, and
the honest form says so:

Since 16 October 2026 a second thing can leave the phone: a bug report, sent
from Settings › Report a bug to the developer's Discord channel, only when the
person taps Send - what they wrote, the phone's model, Android's and Kaona's
versions, the language, and the technical log if they leave it in. No name, no
email, no identifier. Discord keeps it for the developer, which makes it a
service provider: collected, not shared.

- Does the app collect or share any of the required user data types? **Yes.**
- Is all of the user data encrypted in transit? **Yes** (tiles and reports go over HTTPS).
- Can users request that their data be deleted? **No**: nothing ties a report
  to a person, and reports are deleted once the problem is solved (the in-app
  policy says so). If the public policy one day offers deletion on request by
  email, the answer becomes Yes.
- **Location › Approximate location**: collected, **not shared**; processed
  ephemerally: **yes**; users can choose: **yes** (only when they open the map,
  and only for photos taken with Save location on); purpose: **App functionality**.
- **App info and performance › Diagnostics** (the technical log in a report):
  collected, **not shared**; processed ephemerally: **no**; users can choose:
  **yes**; purpose: **Analytics** (finding and fixing faults).
- **App activity › Other user-generated content** (what the person writes in a
  report): collected, **not shared**; processed ephemerally: **no**; users can
  choose: **yes**; purpose: **Analytics**.
- Everything else: not collected. Photos and videos never leave the phone unless
  the person shares them with the system's share sheet, which Google's form
  exempts as a user-initiated transfer; purchases are Google Play's own billing
  system, whose payment data the app never sees. The phone's model and Android
  version are not among the form's data types.

The alternative reading - that map tiles for a region are not "user data" - would
let the form say "No data collected", as the App Store's App Privacy does. The
conservative answer above costs one line on the listing and cannot be held against
the app later.

## Testing before production

Personal developer accounts created after 13 November 2023 must run a **closed
test with at least 12 testers opted in continuously for at least 14 days** before
they can apply for production; a tester who leaves and rejoins starts their 14
days again. Organisation accounts (with a D-U-N-S number) are exempt.

1. **Internal testing** first (up to 100 testers, no review wait): the phone's
   Google account, to check the install from Play, the purchase with a licence
   tester, and that R8 stripped nothing.
2. **Closed testing**: a Google Group or an email list of at least 12 people who
   accept the invitation (the opt-in link) and install the app; keep them in for
   14 days, and keep the feedback - the production application asks about it.
3. **Apply for production** from the Dashboard: questions on the closed test
   (how testers were found, how they used the app, what feedback came and what
   changed), on the app (audience, value, expected first-year installs) and on
   readiness. Google answers in about seven days.
4. **Production**: the same bundle can be promoted; staged rollout optional.

## The web page

`https://lucasmoreau.fr/kaona/privacy` covers both apps since 18 October 2026
(lucasmoreau-portfolio commit `315cea3`, with Lucas's agreement): Kaona on
iPhone and Kaona Lens on Android, the OpenStreetMap map, purchases through the
App Store or Google Play, and the Android bug reports. The same text is in
`docs/privacy.md`.

The app's own policy screen (Settings › Privacy policy) already says all this for
Android, dated 16 October 2026.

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

- EN: `No account needed, no ads, no tracking. Your photos never leave your phone unless you share them. Sign in with Kaona ID only if you want your settings and presets on all your devices.`
- FR: `Sans compte obligatoire, sans pub, sans pistage. Vos photos ne quittent jamais votre téléphone, sauf si vous les partagez. Connectez-vous avec Kaona ID seulement si vous voulez retrouver vos réglages et vos presets sur tous vos appareils.`

Release notes:

```
• Fourteen new looks. Lilas, Miel, Craie and Brume are free; ten more come with Kaona Pro.
• Kaona ID, optional: sign in to find your settings, recipes and - with Kaona Pro - your imported presets on every phone.
• Tidy up your imported presets: select several and delete them together.
```

```
• Quatorze nouveaux looks. Lilas, Miel, Craie et Brume sont gratuits ; dix autres viennent avec Kaona Pro.
• Kaona ID, facultatif : connectez-vous pour retrouver vos réglages, vos recettes et, avec Kaona Pro, vos presets importés sur chaque téléphone.
• Rangez vos presets importés : sélectionnez-en plusieurs et supprimez-les d'un coup.
```

- One-time product description: EN `Ten more looks, presets and LUTs, curves and colour, the eraser, batch looks, and backups.` · FR `Dix looks de plus, presets et LUT, courbes et couleur, gomme, looks par lots et sauvegardes.`
- **Data safety**: add *Personal info › Email address* and *App activity › Other user-generated content* (settings, recipes, presets): collected, not shared, optional, for app functionality and account management, encrypted in transit; data can be deleted. Account deletion: in the app (Settings › Kaona ID › Delete my Kaona ID) - Play also asks for a web address where deletion can be requested.
- **Screenshots**: the look strip shows eight looks; shoot it again with the twenty-two, a padlock in view.
- **Privacy policy**: `https://lucasmoreau.fr/kaona/privacy` says all this since 13 November 2026 (lucasmoreau-portfolio `3ac3d17`).

## Release notes (version 1.0.2, versionCode 3)

Play allows 500 characters per language.

```
• Fifteen languages, from Arabic (right to left) to Japanese and Simplified Chinese. Choose yours in Settings › Language.
• Safer Kaona ID sign-in: the link in the e-mail only works in Kaona Lens, on the phone that asked for it.
• Bug reports now go through the Kaona server.
```

```
• Quinze langues, de l'arabe (de droite à gauche) au japonais et au chinois simplifié. Choisissez la vôtre dans Réglages › Langue.
• Connexion Kaona ID plus sûre : le lien de l'e-mail ne fonctionne que dans Kaona Lens, sur le téléphone qui l'a demandé.
• Les signalements de bug passent maintenant par le serveur Kaona.
```

## Release notes (version 1.0.3, versionCode 4)

Sent to the alpha track on 4 December 2026 with `kaona-studio/scripts/play-upload.mjs`.

```
• Looks shared with Kaona Frame: sign in with Kaona ID and the presets you made in Kaona Frame arrive in Kaona Lens as recipes.
• A star beside the heart in the photo viewer: star photos in Kaona Lens without touching your photo library.
• Interface sounds can now be turned off type by type, in Settings.
• Safer pairing with another Kaona app: how old the code is, a warning when it comes from another network, and your signed-in devices in Kaona ID.
```

```
• Looks partagés avec Kaona Frame : connectez-vous avec Kaona ID et les presets créés dans Kaona Frame arrivent dans Kaona Lens sous forme de recettes.
• Une étoile à côté du cœur dans la visionneuse : marquez vos photos dans Kaona Lens sans toucher à votre photothèque.
• Les sons de l'interface se coupent maintenant type par type, dans Réglages.
• Appairage plus sûr avec une autre app Kaona : âge du code, alerte quand il vient d'un autre réseau, et vos appareils connectés dans Kaona ID.
```
