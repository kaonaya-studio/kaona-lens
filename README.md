# Kaona

Application photo iOS avec rendu couleur mesuré, pas deviné.

Publiée sous le nom **Kaona** (« Kaona – Film Camera & Presets » sur l’App Store),
identifiant `com.lucasmoreau.kaona`. Son nom de travail était Lumière ; il ne reste
que dans les noms de champs que l’app écrit dans les presets XMP et les retouches
(`LumiereExposure`, `LumiereCalib…`), gardés pour que ce qui est déjà enregistré
reste lisible.

Le projet a trois parties :

- **`tools/`** — chaîne de mesure en Python (tourne sur Windows). Reconstruit un
  Look sous forme de LUT 3D à partir de paires d'images avant/après.
- **`ios/`** — l'application : capture ProRAW, développement neutre maison, LUT
  appliqué en direct dans le viseur. Voir [`ios/README.md`](ios/README.md).
- **`docs/calibration.md`** — comment fermer les deux écarts résiduels (base
  render, et preview vs still).

L'ordre de travail : mesurer le LUT (§3–4), le déposer dans
`ios/Kaona/Resources/Looks/`, builder l'app, puis calibrer. Des LUT provisoires
sont déjà en place pour que l'app tourne avant la séance de mesure :

```bash
python tools/make_placeholder_lut.py
```

---

## 1. Pourquoi mesurer plutôt que tâtonner

Les presets Lightroom « à la Leica » que l'on trouve en ligne sont des
approximations à l'œil. Un Leica Look est, selon toute vraisemblance, une
transformation couleur **globale** appliquée après le rendu neutre : deux indices
le montrent — le curseur d'intensité 0–100 % (interpolation linéaire entre
neutre et look) et le grain exposé comme paramètre séparé, à 0 par défaut.

Une transformation globale se **mesure exactement**. Il suffit de deux exports de
la même photo, l'un sans le Look, l'autre avec : chaque coordonnée de pixel
fournit un échantillon exact de la transformation. Assez d'échantillons répartis
dans le cube RGB, et on la reconstruit comme LUT 3D.

Corollaire important : **on ne décode jamais la mire depuis la photo**. La mire
n'a qu'un seul rôle, mettre beaucoup de couleurs distinctes devant le capteur.
Précision colorimétrique de l'écran, flou d'objectif, moiré, reflets — tout cela
est sans effet sur la justesse du résultat.

---

## 2. Prérequis

```bash
python -m pip install numpy pillow
```

Rien d'autre. Vérifie la chaîne complète sur une vérité-terrain synthétique :

```bash
python tools/selftest.py
```

Résultat attendu : ΔE00 moyen < 1 sur la scène de validation. (Le dossier
`tools/_selftest/` est jetable.)

---

## 3. Protocole de prise de vue

### a) Générer les mires

```bash
python tools/make_chart.py --out charts --width 3840 --height 2160
```

Mets la résolution réelle de ton écran. Deux fichiers sortent :

- `chart_cube.png` — 13 824 pavés de couleur unie, couverture discrète dense du cube
- `chart_ramps.png` — dégradés teinte × saturation à sept valeurs, rampe de gris,
  et un balayage de carnations (la zone où Eternal bouge le plus)

### b) Préparer l'écran

- affichage **plein écran, zoom 100 %**, fond noir autour
- **désactive** Night Light / lumière nocturne, True Tone, HDR, luminosité auto
- pièce sombre, écran perpendiculaire à l'objectif, pas de reflet
- luminosité écran ~70 % (à 100 % beaucoup de dalles écrêtent les hautes lumières)

### c) Photographier avec Leica LUX

Une photo par mire, **Look désactivé, grain 0**. Cadre la mire large dans
l'image. Sous-expose légèrement (**−0,3 à −0,7 EV**) : un blanc écrêté renvoie
plusieurs entrées différentes vers 255 et pollue la mesure. Pas besoin de
trépied — les deux exports viennent de la *même* photo.

Fais aussi **une troisième photo d'une scène réelle et colorée** : ce sera le jeu
de validation, il ne doit pas servir à l'ajustement.

### d) Exporter deux fois chaque photo

Dans la bibliothèque LUX, pour chacune des trois photos :

1. Look **off / Standard** → exporter → `off_cube.jpg`, `off_ramps.jpg`, `off_scene.jpg`
2. Look **Eternal, intensité 100 %, grain 0** → exporter → `on_cube.jpg`, `on_ramps.jpg`, `on_scene.jpg`

Contraintes sur l'export, elles comptent :

- **même résolution, même recadrage** dans les deux versions (aucun crop, aucun redressement)
- sortie **sRGB sans gain map HDR** — sur iOS, réglage « Le plus compatible », ou
  passe les fichiers dans un utilitaire qui aplatit la gain map. Deux images
  identiques en RGB s'affichent différemment selon leur gain map, ce qui
  fausserait tout.
- qualité JPEG maximale, ou HEIF/PNG si disponible

> Si LUX ne permet pas de rechanger le Look après coup sur une photo déjà prise :
> repli — deux photos consécutives sur trépied, Look off puis Eternal, scène
> parfaitement statique. Il faudra alors une étape d'alignement (homographie) que
> l'on ajoutera au besoin.

---

## 4. Reconstruire le LUT

```bash
python tools/fit_lut.py \
  --pair off_cube.jpg  on_cube.jpg \
  --pair off_ramps.jpg on_ramps.jpg \
  --out luts/eternal.cube --title "Eternal 100"
```

À lire dans la sortie :

- `cube coverage` — part des cellules du cube 33³ réellement mesurées. > 85 % est bon.
- `robust pass` — échantillons rejetés comme aberrants. > 2 % signale un désalignement
  entre les deux exports (recadrage ? redressement automatique ?).
- `near-clipped` — si > 2 %, refais la photo plus sombre.

### Valider sur la scène tenue à l'écart

```bash
python tools/validate_lut.py --lut luts/eternal.cube \
  --off off_scene.jpg --on on_scene.jpg --report-dir reports
```

C'est **l'expérience décisive**, celle qui répond à la vraie question :

| ΔE00 moyen | Conclusion |
| --- | --- |
| < 1,0 | Transformation globale. Le LUT est une reproduction fidèle. |
| 1,0 – 2,5 | Très proche. Ajoute des paires avant de supposer un second étage. |
| > 3,0 | Traitement adaptatif au contenu : un LUT seul ne suffira pas, il faut un étage de contraste local. |

`reports/off_scene_error.png` localise l'erreur : noir = correspondance, rouge =
ΔE00 ≥ 5. Si le rouge se concentre sur les carnations ou les hautes lumières, on
saura exactement quoi ajouter.

### Tester sur tes propres photos

```bash
python tools/apply_lut.py --lut luts/eternal.cube --intensity 0.6 --grain 0.15 mes_photos/*.jpg
```

Mêmes commandes que celles qu'exposera l'app : `intensity` reproduit le curseur
0–100 %, `grain` un grain monochrome pondéré par la luminance.

---

## 5. Du LUT vers iOS

Deux points à ne pas rater côté application.

**L'espace d'application.** `CIColorCube` de Core Image travaille dans l'espace
de travail *linéaire* du contexte. Notre LUT est ajusté en sRGB encodé gamma.
Utiliser `CIColorCubeWithColorSpace` en passant explicitement l'espace sRGB —
sinon le rendu sera faux, et faux de manière subtile.

**La base neutre.** Le LUT encode `LUX-neutre → Eternal`. Il ne rendra
correctement que posé sur une base équivalente : capture RAW/ProRAW via
`AVCapturePhotoOutput`, rendu neutre maison (balance des blancs, courbe tonale
douce, saturation neutre), *puis* LUT, *puis* blend d'intensité, *puis* grain.
Appliquer ce LUT sur le JPEG déjà cuit d'Apple (Smart HDR, accentuation,
saturation) ne donnera jamais le même résultat.

Si l'écart de base render persiste, on mesure une **seconde LUT de calibration**
`notre-rendu → LUX-neutre` avec la même méthode, et on compose les deux en une
seule.

---

## 6. Cadre légal

Le LUT est dérivé de tes propres photos, pour ton usage personnel — c'est de
l'interopérabilité, pas du piratage. En revanche : ne le redistribue pas, et
n'appelle pas le filtre « Leica Eternal » si l'app est publiée. Le nom et le
rendu commercial sont leur propriété. Choisis ton propre nom.
