# Calibration

Deux écarts subsistent après l'installation d'un LUT mesuré. Ce document dit
comment les fermer, dans l'ordre où ça vaut le coup de s'y attaquer.

---

## 1. Écart de base render — Lumière vs LUX

Le LUT encode `LUX-neutre → Eternal`. Il ne rend juste que posé sur une base
équivalente à LUX-neutre. Notre base, elle, c'est `CIRAWFilter` avec
`boostAmount = 0` suivi de la courbe maison — proche, mais pas identique.

### Mesurer l'écart

1. Une scène statique, sur trépied, lumière constante.
2. Photographie-la avec **LUX, look off** → export sRGB sans gain map.
3. Photographie la même scène avec **Lumière, look = Neutral**.
4. Recadre les deux à l'identique (les champs de vision diffèrent légèrement).
5. Mesure :

```bash
python tools/validate_lut.py --lut tools/identity.cube \
  --off kaona_neutral.jpg --on lux_neutral.jpg
```

Le ΔE00 rapporté *est* l'écart de base render.

### Corriger

**Voie A — régler les molettes.** Cinq valeurs dans
`RenderPipeline.developNeutral` gouvernent la base : `boostAmount`,
`boostShadowAmount`, `contrastAmount`, `colorNoiseReductionAmount`,
`sharpnessAmount`, plus les cinq points de `applyHouseCurve`. Itère à la main
jusqu'à faire baisser le ΔE.

**Voie B — composer un second LUT.** Plus rigoureux, et beaucoup plus rapide.
Ajuste un LUT de calibration `notre-base → LUX-neutre` avec la même méthode que
le look :

```bash
python tools/fit_lut.py --pair kaona_neutral.jpg lux_neutral.jpg \
  --out luts/base_match.cube --title "Base match"
```

Puis compose les deux en un seul LUT — aucun coût à l'exécution, l'app continue
d'appliquer un LUT unique :

```python
import lutlib, numpy as np
base  = lutlib.read_cube('luts/base_match.cube')
look  = lutlib.read_cube('luts/eternal.cube')
grid  = lutlib.identity_lut(33).reshape(-1, 3)
comp  = lutlib.apply_lut(lutlib.apply_lut(grid, base), look).reshape(33, 33, 33, 3)
lutlib.write_cube('ios/Kaona/Resources/Looks/eternal.cube', comp, title='Eternal')
```

> La voie B demande que les deux photos soient recadrées au même champ, ce qui
> est manuel et imparfait. Utilise les mires plutôt qu'une scène réelle : les
> pavés de couleur unie tolèrent un désalignement de quelques pixels, une scène
> détaillée non.

---

## 2. Écart preview / still

Le viseur affiche des frames déjà tone-mappées par l'ISP ; le fichier final part
d'un développement RAW linéaire. Le look s'applique donc sur deux bases
différentes et le viseur paraît plus contrasté que le résultat.

### Mesurer

1. Look = Neutral, scène statique, trépied.
2. Capture d'écran du viseur (bouton volume + latéral).
3. Déclenche pour obtenir le still.
4. Recadre la capture d'écran au même champ que le still, même résolution.
5. Ajuste la transformation :

```bash
python tools/fit_lut.py --pair screenshot_cropped.png still.jpg \
  --out luts/preview_match.cube --title "Preview match"
```

Ce LUT est `preview-ISP → notre-base-neutre`. Une courbe 1D suffira
probablement : vérifie-le en regardant si la transformation touche les couleurs
ou seulement la tonalité.

### Corriger

Remplace le corps de `matchPreviewToNeutral` dans `RenderPipeline.swift` :

- si l'écart est purement tonal → un `CIFilter.toneCurve()` avec les cinq points
  lus sur la diagonale du LUT ;
- s'il y a aussi une dérive couleur → charge `preview_match.cube` comme n'importe
  quel autre LUT et applique-le avant le look.

---

## 3. Le look est-il vraiment global ?

À trancher **avant** de perdre du temps sur les deux points ci-dessus :

```bash
python tools/validate_lut.py --lut luts/eternal.cube \
  --off off_scene.jpg --on on_scene.jpg --report-dir reports
```

Si le ΔE00 moyen dépasse 3 sur une scène tenue à l'écart, alors qu'il est bas sur
les mires, Eternal comporte un étage adaptatif au contenu et aucun LUT ne le
reproduira. Regarde `reports/off_scene_error.png` pour savoir où :

| Zone rouge | Cause probable | Piste |
| --- | --- | --- |
| Hautes lumières | roll-off dépendant de la scène | compression de highlights adaptative |
| Ombres | relevé d'ombres adaptatif | courbe locale sur masque de luminance |
| Contours | contraste local / clarté | unsharp mask basse fréquence |
| Carnations | détection de peau | masque de teinte sur les carnations |

Dans ce cas, ajuste plusieurs LUT par tranche d'exposition et interpole entre
elles selon la luminance moyenne de l'image — c'est ce qui approche le mieux un
étage adaptatif sans avoir à le reproduire exactement.
