# Kaona Kit 1.3.0 : les sons et les animations de la suite Kaona

> Les sons d'interface et les petites animations du site Uppwind (le site du label de Lucas), rendus portables pour les huit produits Kaona.
> Fabriqué le 26 nov. 2026 (`1.1.0` le 27 nov. : centrage toast/barre + `KaonaMotion.select` en verre dépoli ; `1.2.0` le 27 nov. : la vague 2, 17 nouvelles briques, voir « Ce qui change dans 1.2.0 » ; **`1.3.0` le 30 nov. : les sons réglables type par type**, voir « Ce qui change dans 1.3.0 »).
> Demande de Lucas : que toutes ses applis aient des sons (clic, survol, notification, terminé, annulé…) et les animations faites pour Uppwind. Coordination : `../HANDOFFS/21-sons-et-animations-suite.md`, `../HANDOFFS/24-kaona-kit-1.1.0-et-coherence-suite.md`, `../HANDOFFS/27-kaona-kit-1.2.0-vague2-animations.md` et `../HANDOFFS/35-kaona-kit-1.3.0-sons-par-type.md`.

## Ce qu'il y a dans le kit
| Fichier | Pour quoi |
|---|---|
| `kaona-sons.js` | 15 sons d'interface, fabriqués par Web Audio (aucun fichier audio). `globalThis.KaonaSons`. **1.1.0 (Kit 1.3.0)** : les six types de sons, coupables un par un (`groupes`, `couperGroupe`, `jouerBrut`). |
| `kaona-sons-reglages.js` | **1.3.0, optionnel** : le bloc de réglages tout fait, « Interface sounds » puis un interrupteur par type (`KaonaSons.reglages`). Sa mise en page : les classes `.ksons*` de `kaona-motion.css`. |
| `kaona-motion.js` + `kaona-motion.css` | Les briques d'animation/UI. 1.0 : `swap`, `ring`, `check`, `shake` / `invalid` / `valid`, `flash`, `flip` / `leave`, `closeShrink` / `openGrow`, `toast` ; 1.1 : `select` ; **1.2 : `like`, `flyTo`, `bump`, `counter`, `playPause`, `volume`, `hud`, `pill`, `toggle`, `themeRipple`, `confirm`, `cascade`, `highlight`, `undoBar`, `enterFolder`, `slide`, `dissolve`**. `globalThis.KaonaMotion`. |
| `sons-natifs/*.wav` + `sons.json` | Les 15 sons en WAV 48 kHz, stéréo, 16 bits, pour Swift et Kotlin. Le manifeste donne la durée et la crête de chacun ; depuis 1.3.0, son type (`groupe`), la liste des types (`groupes`) et la clé des types coupés. |
| `render-sons.mjs` | Refait les WAV depuis `kaona-sons.js`, sans navigateur : `node render-sons.mjs`. |
| `demo.html` (+ `demo.css`, `demo.js`) | Chaque brique et chaque son, à essayer (par un petit serveur local, ou en double-cliquant). Depuis 1.2.0, sans script ni style en ligne, sous une CSP stricte (`script-src 'self'; style-src 'self'`), comme une appli. |
| `verifier-motion.mjs` | La vérification de la démo dans un Chrome sans écran (1.3.0, types coupés compris) : `node verifier-motion.mjs`. Voir « Vérifié ». |
| `CARTE-DES-GESTES.md` | 78 effets d'Uppwind rangés par geste générique (ouvrir, supprimer, copier…), avec leurs démos vivantes, et le plan appli par appli ; 1.2.0 : 173 effets de plus (la vague 2), le plan Vague 2 par appli, et les 211 écartés avec leur raison. |

## Installation (chaque dépôt)
1. **Copie** les fichiers dans ton dépôt, **dans un dossier qui porte la version**, sans les modifier :
   ```
   vendor/kaona-kit/1.3.0/kaona-sons.js
   vendor/kaona-kit/1.3.0/kaona-motion.js
   vendor/kaona-kit/1.3.0/kaona-motion.css
   vendor/kaona-kit/1.3.0/kaona-sons-reglages.js   (facultatif : le bloc de réglages des sons, interfaces web)
   vendor/kaona-kit/1.3.0/sons-natifs/      (applis natives seulement)
   ```
2. **Charge-les.**
   - Une page classique :
     ```html
     <link rel="stylesheet" href="vendor/kaona-kit/1.3.0/kaona-motion.css">
     <script src="vendor/kaona-kit/1.3.0/kaona-sons.js"></script>
     <script src="vendor/kaona-kit/1.3.0/kaona-motion.js"></script>
     <script src="vendor/kaona-kit/1.3.0/kaona-sons-reglages.js"></script>   <!-- facultatif, toujours après les deux autres -->
     ```
   - Un module (Vite, Electron, Tauri, Capacitor). L'import est un effet de bord : il pose `globalThis.KaonaSons` et `globalThis.KaonaMotion`.
     ```js
     import './vendor/kaona-kit/1.3.0/kaona-sons.js';
     import './vendor/kaona-kit/1.3.0/kaona-motion.js';
     import './vendor/kaona-kit/1.3.0/kaona-sons-reglages.js';   // facultatif, après les deux autres
     import './vendor/kaona-kit/1.3.0/kaona-motion.css';
     ```
3. **Compatibilité**
   - Aucune dépendance, aucun réseau, aucun `eval`, aucun gestionnaire en attribut : le kit passe une CSP stricte (`script-src 'self'`).
   - Il marche dans un renderer Electron avec `contextIsolation`, une WebView Tauri ou Capacitor, une popup ou une page d'options d'extension.
   - Un fichier importé deux fois ne fait rien de plus.
   - Sans DOM (Node, le service worker d'une extension) : rien ne casse ; `KaonaMotion` ne fait rien et `KaonaSons` ne joue rien.
4. **Mise à jour.** Une nouvelle version arrive par une nouvelle fiche `HANDOFFS/`, dans un nouveau dossier (`vendor/kaona-kit/1.3.0/`), qui remplace l'ancien : 1.3.0 garde tous les noms et toutes les signatures de 1.2.0 (rien à changer dans le code qui s'en sert). On ne corrige jamais une copie à la main ; on signale le défaut dans `INBOX.md`.

## Les sons : `KaonaSons`
```js
KaonaSons.jouer('click');                          // → true s'il part
KaonaSons.jouer('notify', { volume: 0.6, pan: -0.2 });
KaonaSons.couper(true);  KaonaSons.volume(0.8);    // l'interrupteur « Sons » des réglages, le volume (0,8 par défaut)
```
- `KaonaSons.ecouter(document)` branche tout seul les éléments marqués :
  - `data-kaona-son="click"` joue au clic ;
  - `data-kaona-survol="hover"` joue au survol, à la souris seulement.
  - Il rend une fonction qui débranche.
- `KaonaSons.liste()` rend `[{ id, fr, famille, nom, pour, survol }]`.
- `KaonaSons.etat()` rend `'aucun' | 'running' | 'suspended'`.
- `KaonaSons.session('ambient' | 'playback' | '')` concerne iOS Safari 16.4+. Une appli garde le défaut : un téléphone en silencieux reste silencieux.
- `couper()` est retenu dans `localStorage['kaona:sons'] = 'off'`, la même clé dans toute la suite. `couper()` sans argument rend l'état sans rien changer.
- 1.1.0 : `liste()` dit aussi le type de chaque son (`groupe`). Voir « Les types de sons » ci-dessous.

| id | alias (Uppwind) | Pour | Durée |
|---|---|---|---|
| `hover` | `grain` | survol d'une ligne de menu, d'un bouton, d'un secteur (souris seulement) | 41 ms |
| `click` | `grain-double-lent` | le clic, le choix | 161 ms |
| `notify` | `perle-feutree` | une notification (le son par défaut des toasts) | 892 ms |
| `message` | `cloche` | un message reçu d'une personne | 1,35 s |
| `chime` | `carillon` | un rappel, un message (variante de `message`) | 784 ms |
| `done` | `valide` | terminé : enregistré, exporté, envoyé, signé | 426 ms |
| `cancel` | `annule` | annulé (voulu), défaire, Échap | 344 ms |
| `error` | `refus` | refusé : un champ, un dépôt, une erreur | 275 ms |
| `copy` | `copie` | copié dans le presse-papiers, lien partagé | 86 ms |
| `toggle-on` / `toggle-off` | `allume` / `eteint` | un interrupteur, démarrer / arrêter (dictée, enregistrement) | 116 ms |
| `open` / `close` | `ouvre` / `ferme` | une fenêtre, un panneau qui s'ouvre / se ferme | 220 / 179 ms |
| `drop` | `goutte` | un petit événement : ajouté, déposé, créé | 126 ms |
| `shutter` | `declencheur` | une capture d'écran, une photo | 116 ms |

Les ids français sont acceptés aussi, avec ou sans accents (`'perle-feutrée'`, `'Éteint'`). Lucas a choisi `hover`, `click` et `notify`. Il a aimé les autres. `cancel` et `shutter` sont nouveaux : il peut les écouter sur https://beta.uppwind.com/effets/sons.html.

### Les types de sons (1.3.0, `kaona-sons.js` 1.1.0)
Chaque appli coupe ses sons d'un coup (`couper`) **ou type par type**, de la même façon partout. Le modèle vient de Kaona Flow (`apps/desktop/src/kaonaKit.ts`, `KAONA_SOUND_GROUPS`) : mêmes types, mêmes clés, ses réglages restent valables.

| Type (`id`) | Sons | Libellé anglais (fiche 35) |
|---|---|---|
| `hover` | `hover` | Hover (mouse over) |
| `click` | `click` | Clicks |
| `toggles` | `toggle-on`, `toggle-off` | Switches on / off |
| `notify` | `notify`, `message`, `chime` | Notifications and messages |
| `feedback` | `done`, `copy`, `cancel`, `error` | Done, copy, cancel, error |
| `windows` | `open`, `close`, `drop`, `shutter` | Windows, drops, capture |

```js
KaonaSons.groupes();                     // [{ id: 'hover', sons: ['hover'], coupe: false }, …] : les six, dans cet ordre
KaonaSons.couperGroupe('hover', true);   // → true (le nouvel état) ; false le rend ; sans second argument : dit l'état, comme couper()
KaonaSons.groupeCoupe('hover');          // → true
KaonaSons.groupeDe('toggle-off');        // → 'toggles' (ids français compris) ; null si inconnu
KaonaSons.jouer('hover');                // → false : son type est coupé
KaonaSons.jouerBrut('toggle-on');        // joue sans regarder les types (l'interrupteur général compte toujours)
```
- **Le filtre vit dans `jouer()`.** `ecouter()`, les toasts et toutes les briques de `KaonaMotion` passent par lui : ils suivent les types sans rien changer dans l'appli.
- **Les clés** : `localStorage['kaona:sons'] = 'off'` (tout coupé, inchangée depuis 1.0.0) et `localStorage['kaona:sons:off'] = '["hover","click"]'` (les types coupés, la clé de Flow). La liste est relue à chaque son : une autre fenêtre, ou l'ancien code de Flow qui écrit la clé lui-même, est suivi tout de suite. Une liste abîmée ne coupe rien.
- **Les sons propres à une appli** (la dictée de Flow) : l'appli leur donne ses propres ids (`'dict-start'`…), les coupe avec `couperGroupe('dict-start', true)` (rangés dans la même clé, jamais effacés par le kit, sans effet sur `jouer()`) et les joue par `jouerBrut()` après avoir lu `groupeCoupe('dict-start')`. Ils ne dépendent donc pas des types : couper « Switches » garde le début de la dictée.
- **Un changement** (`couper`, `couperGroupe`, ou un autre onglet de la même appli) envoie l'événement `'kaona-sons'` sur `globalThis` (`detail : { coupe, groupes }`).
- **Kaona Flow avant 1.3.0** pose son propre filtre sur `jouer()` (`installSoundGroupFilter`) sauf si `KaonaSons.__groupFilter` existe. Le kit 1.3.0 pose ce drapeau : l'ancien code de Flow ne fait plus rien, et ses sons de dictée passent bien par le `jouerBrut` du kit (sinon Flow l'aurait remplacé par le `jouer` filtré). Flow peut donc passer au kit 1.3.0 avant même de retirer son code.

### Le bloc de réglages tout fait (`kaona-sons-reglages.js`, facultatif)
```js
const bloc = KaonaSons.reglages(document.getElementById('sounds'), {
    labels: {
        title: t('settings.sounds.title'),          // « Interface sounds »
        desc: t('settings.sounds.desc'),            // facultatif
        types: t('settings.sounds.types'),          // facultatif : le titre de la liste des types
        groups: { hover: t('settings.sounds.group.hover'), click: t('settings.sounds.group.click'), toggles: t('settings.sounds.group.toggles'),
                  notify: t('settings.sounds.group.notify'), feedback: t('settings.sounds.group.feedback'), windows: t('settings.sounds.group.windows') },
        extras: t('settings.sounds.dictation'),     // facultatif : le titre des sons propres à l'appli
    },
    groupes: ['click', 'toggles', 'notify', 'feedback', 'windows'],   // facultatif ; téléphone, TV : sans 'hover'
    extras: [{ id: 'dict-start', label: t('settings.sounds.group.dict-start'), son: 'toggle-on' }],   // facultatif
    onChange: ({ coupe, groupes }) => {},           // facultatif
});
// → { el, refresh(), destroy() } ; null sans host, ou si kaona-sons.js est plus ancien que 1.1.0
```
- **Ce qu'il pose** : l'interrupteur général (titre, phrase), puis, en retrait, un interrupteur par type, puis les sons propres à l'appli. De vraies cases à cocher avec leur `<label for>`, habillées par `KaonaMotion.toggle.enhance` quand `kaona-motion.js` est chargé (sinon des cases ordinaires, qui marchent pareil).
- **Le comportement de Flow** : le général éteint coupe tout et cache la liste des types ; rallumé, il joue `toggle-on` et la liste revient avec ses réglages d'avant. Un type rallumé joue son premier son, pour qu'on l'entende. Le son part toujours *après* le changement d'état (jamais un son qui échappe à la coupure).
- **Aucun texte dedans** (tout vient de l'i18n de l'appli ; sans libellé, l'id du type), aucun style en ligne, aucun gestionnaire en attribut : la CSP stricte passe. Aucune animation à lui : seulement celles de `toggle`, sous les quatre garde-fous.
- **Mise en page** : `.ksons`, `.ksons__ligne`, `.ksons__texte`, `.ksons__titre`, `.ksons__desc`, `.ksons__soustitre`, `.ksons__types` (dans `kaona-motion.css`). Les couleurs : `currentColor` de l'appli ; `--ksons-dim` (la phrase, les sous-titres), `--ksons-gap`, `--ksons-indent`. Une appli qui a déjà sa page de réglages peut aussi garder ses propres lignes et les brancher sur l'API ci-dessus.

**Comment les brancher**
- **Un geste, un son.**
- **Le son part au geste de l'utilisateur.** Les seules exceptions sont les notifications et la fin d'un long travail (`done`).
- **Jamais de son au chargement.** Jamais de son en boucle, ni sur un défilement ou une frappe.
- **`hover` seulement sur des listes et des menus**, jamais sur toute la page. Le kit les espace déjà d'au moins 45 ms.
- **Un réglage « Interface sounds »** dans les réglages de l'appli : l'interrupteur général (`KaonaSons.couper()`) et, depuis 1.3.0, un interrupteur par type (`KaonaSons.reglages`, ou tes propres lignes sur `couperGroupe`). Ses libellés passent par l'i18n de l'appli. Sur téléphone et TV, pas de ligne « Hover ».
- **Kaona Player** joue de la musique : volume 0,5 au plus pour l'interface, et aucun son sur lecture / pause ni sur le volume.
- **Limite du navigateur** : le son ne peut naître qu'après un geste de l'utilisateur. Une notification qui arrive avant tout clic reste muette dans un navigateur ; Electron et Tauri n'ont pas cette limite.
- **Le tout premier son après le chargement sort plus bas** (jusqu'à -15 dB pour un grain).
  - Le compresseur de sortie de Chrome démarre à gain nul et remonte en un dixième de seconde environ.
  - Mesuré en rendu hors ligne (`OfflineAudioContext`), pas encore en direct. Uppwind a la même chaîne audio et devrait faire pareil.
  - Une fois le compresseur chauffé, les sons sont au bon niveau.
  - À trancher par Lucas (voir la fiche 21) : laisser tel quel, ou « chauffer » le son au premier `pointerdown`.

## Les animations : `KaonaMotion`
Trois lignes par brique. Chaque brique respecte les garde-fous ; voir les règles plus bas.

**swap** : le titre qui change en passant par le flou (420 ms). Le nouveau texte est posé tout de suite : un lecteur d'écran ou un test ne l'attendent pas.
```js
KaonaMotion.swap(titreEl, t('tabs.edit'));          // texte
KaonaMotion.swap(el, '<b>12</b> files', { html: true });
```
**ring** : l'anneau de graduations (minuteur, progression, compte de caractères). Il se règle à la souris, au doigt ou aux flèches ; `readOnly` en fait une image.
```js
const r = KaonaMotion.ring.create({ max: 60, value: 25, label: t('timer'), valueText: (v) => t('minutes', v), onChange: (v) => save(v) });
box.append(r.el);  r.center('25', t('min'));
r.set(30);  r.lit(12);  // la valeur, sans prévenir / combien de graduations allumées
```
Couleurs : `--kring-on`, `--kring-off`, `--kring-fg`, `--kring-dim` ; taille : `--kring-size`.

**check** : la coche dessinée, tracée en 320 ms. Elle a la taille et la couleur du texte. Jamais le caractère coche (U+2713).
```js
bouton.replaceChildren(KaonaMotion.check(), document.createTextNode(t('export.done')));
KaonaMotion.check({ draw: false });   // sans tracé
KaonaMotion.drawCheck(svg);           // retracer une coche déjà posée
```
**shake, invalid, valid** : dire non, dire oui.
```js
KaonaMotion.shake(fenetre);       // une fenêtre, une icône, un bouton grisé « dit non » (420 ms)
KaonaMotion.invalid(champ);       // tremble 380 ms, bord rouge + aria-invalid jusqu'à la prochaine saisie
KaonaMotion.valid(champ);         // bord vert 1,4 s
```
Couleurs : `--kaona-no`, `--kaona-yes`. Le message d'erreur reste celui de l'appli (son i18n).

**flash** : la commande de menu qui clignote deux fois (180 ms), puis la commande part.
```js
menu.addEventListener('click', (e) => {
  const item = e.target.closest('[role=menuitem]');
  KaonaMotion.flash(item, () => { fermerMenu(); lancer(item.dataset.cmd); }, e);
});
```
Couleur : `--kaona-accent`. Un clic donné par un script (`isTrusted` faux), ou le mode sans mouvement, part tout de suite. Kaona Wheel : `flash(secteur)` sans rappel, l'action lancée en même temps.

**flip, leave** : une liste qui se réordonne en glissant (260 ms), un élément qui s'en va.
```js
KaonaMotion.flip(liste, () => trier(liste));                         // conteneur, tableau, ou () => éléments
KaonaMotion.leave(ligne, () => KaonaMotion.flip(liste, () => ligne.remove()));   // supprimer
KaonaMotion.flip(grille, () => grille.prepend(nouveau), { stagger: 20 });       // le nouveau arrive en fondu
```
**closeShrink, openGrow** : la fenêtre qui rétrécit en se fermant (200 ms), et qui grandit en s'ouvrant (220 ms). Elles passent par la propriété `scale` : le `transform` et la position de la fenêtre ne bougent pas.
```js
KaonaMotion.closeShrink(fen, () => { fen.hidden = true; });
fen.hidden = false;  KaonaMotion.openGrow(fen);
```
**toast** : la pile de notifications de verre.
- Elle s'affiche en haut à droite, trois au plus, empilées ; le survol les déplie.
- Avec un délai, un fil du temps court en bas de la carte ; Échap ou la croix la ferment, la tirer vers la droite aussi.
- Un clic sur le texte fait la première action.
```js
KaonaMotion.toasts.configure({ label: t('notifications'), closeLabel: t('notifications.close') });   // une fois, et à chaque changement de langue
KaonaMotion.toast({ title: 'Kaona Flow', text: t('clip.received', device), when: t('now'), timeout: 4000, sound: 'notify' });
KaonaMotion.toast({ title, text, icon: monIconeSvg, actions: [{ label: t('open'), run: ouvrir }, { label: t('show'), run: montrer }] });
```
- **Les textes viennent toujours de l'appli** (son i18n, 15 langues). Le kit n'a que deux libellés de secours en anglais, la langue de repli de la suite : `Notifications` et `Close`.
- **Position** : `--kaona-toast-top`, `--kaona-toast-right`, `--kaona-toast-z`.
- **Thème** : les toasts suivent `prefers-color-scheme` (verre sombre ou clair). Une appli qui a son propre thème force le sien en reposant les variables sur `.ktoast`, par exemple pour rester sombre sur un système clair :
  ```css
  html[data-theme="dark"] .ktoast { --kt-fg: rgba(255,255,255,.94); --kt-dim: rgba(255,255,255,.6); --kt-glass: rgba(34,34,40,.6); --kt-solid: rgba(40,40,46,.97); --kt-btn: rgba(255,255,255,.13); --kt-btn-hi: rgba(255,255,255,.2); --kt-edge: rgba(255,255,255,.14); background: linear-gradient(180deg, rgba(255,255,255,.07), rgba(255,255,255,.02)), var(--kt-glass); }
  ```
- **`toasts.silence(true)`** est le « Ne pas déranger » : plus rien ne s'affiche.
- **Les autres commandes** : `toasts.close(id)`, `toasts.closeAll()`, `toasts.list()`.

**select** *(1.1.0)* : le menu déroulant en verre dépoli (remplace les `<select>` natifs opaques pour langues, thèmes, qualités, etc. avec navigation clavier, sons `hover`/`click`, flèche animée et coche SVG `check()`).
```js
const sel = KaonaMotion.select.create({
  label: t('theme'),
  value: 'graphite',
  options: [{ value: 'graphite', label: 'Graphite' }, { value: 'marianne', label: 'Marianne' }],
  onChange: (v) => setTheme(v)
});
conteneur.append(sel.el);

// Ou habiller un <select> existant sans casser son écouteur 'change' :
KaonaMotion.select.enhance(document.getElementById('mySelect'), { align: 'right' });
```

## Ce qui change dans 1.3.0 (les sons par type, 30 nov. 2026)
- **`kaona-sons.js` 1.1.0** : les six types (`hover`, `click`, `toggles`, `notify`, `feedback`, `windows`), `groupes()`, `groupeCoupe(id)`, `couperGroupe(id, coupe)`, `groupeDe(id)`, `jouerBrut(id, o)`, l'événement `'kaona-sons'`, le champ `groupe` de `liste()`. Voir « Les types de sons ».
- **`kaona-sons-reglages.js`** (nouveau, facultatif) : `KaonaSons.reglages(host, opts)`, le bloc « Interface sounds » et ses interrupteurs par type ; sa mise en page dans `kaona-motion.css` (`.ksons*`).
- **100 % rétro-compatible** : les noms et les signatures de 1.0, 1.1 et 1.2 ne changent pas. `KaonaMotion.version` vaut `'1.3.0'` (aucune brique ne change), `KaonaSons.version` `'1.1.0'`. Les clés de Flow (`kaona:sons`, `kaona:sons:off`) restent valables telles quelles.
- **Les WAV ne changent pas** (mêmes recettes) ; `sons.json` gagne les types.
- **La démo** : une section « Nouveau dans 1.3.0 : les sons par type » (le bloc, et chaque son à essayer avec son type) ; `verifier-motion.mjs` : les quatre gestes du bloc dans les cinq modes, et le cas « types coupés ».

## Ce qui change dans 1.2.0 (la vague 2)
- **17 briques nouvelles**, d'après la bibliothèque des effets d'Uppwind (les codes `s5·a3`… renvoient à `CARTE-DES-GESTES.md`). Elles suivent la règle de `swap` : **l'état final est posé tout de suite** (valeur, `aria-*`, classe, rappel), le mouvement ne fait que partir de l'ancien aspect. Sans mouvement : le résultat direct, les rappels tout de suite.
- **100 % rétro-compatible** : les noms et les signatures de 1.0 et 1.1 ne changent pas ; `KaonaMotion.version` vaut `'1.2.0'`. `kaona-sons.js` ne change pas (il reste en 1.0.0) ; les WAV non plus.
- **Garde-fous** : les quatre (`prefers-reduced-motion`, `html.kaona-calm`, `html.kaona-lite`, `html[data-perf="low"]`) valent pour chaque brique, en JS et en CSS (une seule liste `:is()` en fin de feuille).
- **Sons** : aucun n'est imposé. `o.sound: true` joue le son conseillé de la brique (ci-dessous), `o.sound: 'id'` en joue un autre ; rien sans `KaonaSons`.
- **Couleurs** : de nouvelles variables, toutes aux teintes Kaona (aucun doré) : `--kaona-like` (le cœur ; par défaut l'accent de l'appli, `var(--kaona-accent)` — décision de Lucas, 27 nov.), `--kaona-mark` (le surligneur, l'accent à 40 %), `--kpill-bg`, `--ktg-on` / `--ktg-off` / `--ktg-knob`, `--kvol-*`, et le verre des toasts pour `hud` et `undoBar` (`--kh-*`, `--ku-*`). Position : `--kaona-hud-bottom`, `--kaona-undo-bottom`, `--kaona-fly-z`.
- **La démo** passe une CSP stricte (aucun script ni style en ligne : `demo.css`, `demo.js`), et `verifier-motion.mjs` la vérifie (voir « Vérifié »).
- Le comportement des briques 1.0 / 1.1 n'a pas changé (le `toast` garde, avec `prefers-reduced-motion`, son fondu d'opacité de 160 ms : un fondu, pas un mouvement).

### Les briques 1.2.0
**like** : le cœur (`s5·a3`, `s8·d1`). Pose `aria-pressed` et `.is-liked` tout de suite ; en aimant, le cœur se tasse puis rebondit, un anneau et six éclats en partent (un calque fixe, rien n'est ajouté dans le bouton), et un petit cœur plein file vers `target`. Son conseillé : `drop`.
```js
bouton.append(KaonaMotion.like.icon());                       // le cœur en SVG (contour ; plein quand aimé)
KaonaMotion.like(bouton, aime, { target: aime ? lienTitresAimes : null, counter: { el: pastille, value: n }, sound: true });
```
**flyTo** : une copie qui vole en arc jusqu'à la cible (`s2·m1`, `s9·g6`, `s14·m3`). Deux lectures au début, une animation de transform (600 ms) ; à l'arrivée la cible sursaute (`bump`), `onArrive()` part. Son conseillé : `drop` (à l'arrivée).
```js
KaonaMotion.flyTo(pochette, iconeFile, { onArrive: () => KaonaMotion.counter(pastilleFile, file.length, { hideZero: true }) });
KaonaMotion.flyTo(source, cible, { el: monPetitDessin, scale: 0.5, arc: 60, duration: 600, bump: true });
```
**counter, bump** : le chiffre qui change d'un cran (`s9·a3`, `s4·d3`, `s10·m1`), la cible qui sursaute.
```js
KaonaMotion.counter(pastille, 4);                       // monte : saute d'un cran (420 ms) ; descend : se dégonfle (320 ms)
KaonaMotion.counter(pastille, 0, { hideZero: true });   // à zéro elle rentre puis el.hidden ; elle ressort au premier chiffre
KaonaMotion.bump(icone, { scale: 1.2 });
```
**playPause** : Lecture qui devient Pause (`s2·m2`). Les deux moitiés du triangle glissent vers les deux barres (la propriété `d`, 260 ms, ce petit SVG seulement ; sans `d` — Safari, WKWebView — l'icône tourne d'un quart), le bouton s'enfonce et lâche une onde. **Aucun son** (règle de Kaona Player).
```js
bouton.append(KaonaMotion.playPause.icon(false));      // false : le triangle (Lecture)
KaonaMotion.playPause(bouton, true);                   // en lecture : les deux barres ; le libellé (aria-label) reste à l'appli
```
**volume** : le réglage du volume (`s3·a1`, `s5·a5`, `s15·g10`). Le haut-parleur (ses ondes s'éteignent une à une ; coupé, un trait le barre), la glissière (souris, doigt, flèches ±5 %, Page ±10 %, Début / Fin), la bulle du chiffre ; couper vide le plein en glissant (440 ms) et « remettre » le remplit jusqu'au niveau d'avant. **Aucun son.**
```js
const v = KaonaMotion.volume.create({ value: 0.7, label: t('volume'), muteLabel: t('mute'), unmuteLabel: t('unmute'),
  valueText: (pct, coupe) => coupe ? t('muted') : t('volume.pct', pct), onInput: setVolume, onChange: save, onMute: setMuted });
barre.append(v.el);  v.set(0.4);  v.mute(true);  v.value();  v.muted();
```
Variables : `--kvol-w` (largeur), `--kvol-fg`, `--kvol-rail`, `--kvol-fill`. Les libellés de secours sont en anglais (`Mute`, `Unmute`) : passe toujours les tiens.

**hud** : le carré de verre façon Mac, seize pavés (`s6·b2`), en bas au centre ; il s'efface 1,3 s après le dernier appel. Pour les touches de volume, la luminosité, l'exposition.
```js
KaonaMotion.hud.show({ value: 0.56, label: t('volume.pct', 56) });       // l'icône par défaut : le haut-parleur
KaonaMotion.hud.show({ value: expo, icon: monIconeSoleil, label: t('exposure', expo) });
```
**pill** : la pastille qui glisse d'un onglet à l'autre (`s3·a3`, `s9·b5`). Elle est créée dans le conteneur (sous les onglets) ; elle glisse et s'étire depuis l'ancienne place (translate + scale, 340 ms). À rappeler au redimensionnement (`{ instant: true }`).
```js
KaonaMotion.pill(barreOnglets, ongletActif);                 // au clic
KaonaMotion.pill(barreOnglets, ongletActif, { instant: true }); // au chargement, au redimensionnement
```
Variables : `--kpill-bg`, `--kpill-radius`, `--kpill-shadow`. Le conteneur reçoit `position: relative` (en `:where()`, que ta feuille peut changer).

**toggle** : l'interrupteur qui s'étire comme une goutte (`s2·d2`). `role="switch"`, `aria-checked` posé tout de suite ; appuyé, le bouton rond s'allonge ; relâché, il file avec un petit rebond. Son conseillé : `toggle-on` / `toggle-off`.
```js
const s = KaonaMotion.toggle.create({ checked: true, labelledBy: 'sons-label', sound: true, onChange: (on) => KaonaSons.couper(!on) });
ligne.append(s.el);  s.set(false);  s.checked();
KaonaMotion.toggle.enhance(document.querySelector('#reduire'), { onChange: (on) => document.documentElement.classList.toggle('kaona-calm', on) });
```
`enhance` habille une case existante : elle reste la source (son `change` part toujours, son `<label>` marche toujours).

**themeRipple** : clair / sombre en cercle, l'accent qui se répand (`s3·b1`, `s6·b6`, `s8·b6`). `cover` (le thème) : un disque de la couleur du **nouveau fond** s'ouvre depuis le bouton (420 ms), `appliquer()` part quand il couvre tout, puis il s'efface (240 ms). `wave` (l'accent) : `appliquer()` tout de suite, une onde part du bouton. Grande surface : sautée aussi en `kaona-lite` et `data-perf="low"`.
```js
KaonaMotion.themeRipple(e, () => setTheme('light'), { color: '#eef1f6' });                 // e : l'événement, ou le bouton
KaonaMotion.themeRipple(pastille, () => setAccent(c), { mode: 'wave', color: c });
```
**confirm** : Save / Export / Send qui confirment (`s2·h3`, `s4·d2`, `s6·c4`). Le bouton se met au travail (un reflet passe **tant que le travail dure**, `aria-busy`), se remplit avec `progress(p)`, puis `done()` : vert (`--kaona-yes`) et une coche dessinée, et il revient tel quel 1,6 s après ; `fail()` : il secoue la tête et revient. Sons conseillés : `done`, `error`.
```js
KaonaMotion.confirm(bouton, { label: t('saving'), doneLabel: t('saved'), work: () => save(), sound: true });   // done / fail tout seuls
const c = KaonaMotion.confirm(bouton, { label: t('exporting') });
onProgress((p) => c.progress(p));  c.done(t('exported'));   // ou c.fail(t('export.failed'))
```
Pendant le travail, `bouton.dataset.kaonaBusy === '1'` : ignore les clics.

**cascade** : les éléments qui arrivent l'un après l'autre (`s3·a2`, `s2·d1`, `s7·b5`) : chacun monte de 8 px en apparaissant (260 ms, 35 ms d'écart, douze au plus).
```js
KaonaMotion.cascade(listeResultats, { key: (el) => el.dataset.id });   // pendant qu'on tape : seuls les NOUVEAUX arrivent
KaonaMotion.cascade(menu, { stagger: 22, distance: 4 });
```
**highlight** : le surligneur qui passe sur les mots trouvés (`s15·s1`, `s8·f2`), sans tenir compte des majuscules ni des accents. Seuls les nœuds texte sont touchés (jamais du HTML) ; rien dans `script`, `style`, `textarea`, `input`, ni `[data-kaona-nohl]`.
```js
const n = KaonaMotion.highlight(listeResultats, requete);   // → le nombre trouvé (pour « 1 / n »)
KaonaMotion.highlight.clear(listeResultats);
```
**undoBar** : « Annuler » avec son compte à rebours (`s6·a8`), en bas au centre, une seule à la fois. Survolée ou au focus, elle attend. Son conseillé : `cancel` (à l'annulation).
```js
KaonaMotion.undoBar({ text: t('deleted', nom), actionLabel: t('undo'), timeout: 5000, sound: true,
  onUndo: () => restaurer(ligne), onCommit: () => supprimerVraiment(id) });
```
**enterFolder** : le dossier dans lequel on entre (`s15·g3`) : `changer()` pose le nouveau contenu, puis la vue grandit depuis le dossier ; `{ back: true }` : la vue d'avant revient centrée sur le dossier d'où l'on sort. La vue coupe ce qui dépasse (`overflow: hidden`).
```js
KaonaMotion.enterFolder(vue, () => afficher(dossier), { from: tuileDossier });
KaonaMotion.enterFolder(vue, () => afficher(parent), { back: true, to: () => vue.querySelector(`[data-id="${dossier.id}"]`) });
```
**slide** : le contenu qui arrive du côté où l'on va (`s4·a4`, `s6·b5`, `s2·m3`) ; en arabe, le sens s'inverse tout seul.
```js
KaonaMotion.slide(pochette, () => afficherPiste(suivante), { dir: 1 });   // -1 : en revenant ; { axis: 'y' } : de bas en haut
```
**dissolve** : supprimer (`s15·m2`, `s15·g4`, `s7·f1`). `tiles` : les tuiles (`[data-kaona-tile]`) s'écartent vers leurs coins ; `sink` : ça s'enfonce, rangée par rangée ; `pop` : ça gonfle d'un rien et s'efface. Puis `puis()` : retire l'élément (et `flip` referme la liste). Son conseillé : `close`.
```js
KaonaMotion.dissolve(ligne, () => KaonaMotion.flip(liste, () => ligne.remove()), { mode: 'tiles' });
KaonaMotion.dissolve(fichiers, () => corbeille.replaceChildren(), { mode: 'sink', sound: 'drop' });
```

## Les règles de performance (les mêmes qu'Uppwind)
- **Rien ne tourne au repos.**
  - Le kit n'a aucune boucle `requestAnimationFrame` et aucun `setInterval`.
  - Chaque animation finit seule.
  - Le moteur audio ne naît qu'au premier son et s'endort 4 s après le dernier.
- **Seulement transform / opacity** (et les propriétés `translate` / `scale`). Des exceptions assumées, toutes courtes et sur de petits éléments :
  - le flou court de `swap`, sur un petit texte, 420 ms ;
  - le tracé de la coche (`stroke-dashoffset`, 320 ms, un SVG de 1em) ;
  - des couleurs : le bord et le halo d'un champ refusé ou accepté (200 ms), le trait des graduations de `ring` (180 ms), le fond des boutons des toasts au survol (140 ms). Sans mouvement, celles des champs et des graduations sont coupées ; celle des boutons reste (un simple changement de couleur).
  - 1.2.0 : la forme des deux moitiés de `playPause` (la propriété `d`, 260 ms, un SVG de 1em) ; le fond de l'interrupteur, du bouton `confirm` terminé et le remplissage du cœur (200 ms au plus) ; le disque de `themeRipple` en `cover` est grand (tout l'écran, 420 ms + 240 ms) : il est sauté sur un appareil modeste.
- **Deux états qui durent, et seulement tant qu'ils durent** (1.2.0) : le reflet de `confirm` pendant le travail (arrêté net à `done` / `fail`), le fil du compte à rebours de `undoBar` (une animation CSS, arrêtée pendant le survol, retirée avec la barre). Comme le fil du temps des toasts.
- **Jamais de width / height / top / left / margin animés.** Jamais de `backdrop-filter` qui change pendant une animation : le verre des toasts est posé une fois et ne bouge pas.
- **Aucune lecture de mise en page pendant une animation.** `flip` lit une fois avant et une fois après ; `ring` lit son centre une fois au début du geste.
- **Garde-fous** : `prefers-reduced-motion`, `html.kaona-calm` (le réglage « Réduire les animations » de l'appli), `html.kaona-lite` (un appareil modeste : plus de flou du tout), `html[data-perf="low"]`, et un onglet caché.
  - Le geste saute et le résultat s'affiche ; les rappels partent tout de suite.
  - L'appli pose ces classes sur `<html>` elle-même.
- **Pas de `:has()` large** dans une feuille toujours chargée. Pas de `will-change` permanent.
- **Vérifie avant de livrer**, dans un Chrome sans écran, le son coupé (`--mute-audio`, ou `new AudioContext({ sinkId: { type: 'none' } })`) :
  - 2 s après chaque geste, `document.getAnimations().filter(a => a.playState === 'running').length === 0` ;
  - pendant la seconde suivante, aucun appel à `requestAnimationFrame` ne vient de ton code (enveloppe-le et compte) ;
  - la console ne montre aucune erreur.

## Les règles de Lucas
- **Jamais le caractère coche (U+2713)** : une coche dessinée (`KaonaMotion.check()`).
- **Des sons sobres.** Lucas a refusé tous les clics « dessinés » (Clac, Tic, Touche, Point, Feutre, Bois, Velours). N'ajoute aucun son à la suite sans qu'il l'ait écouté et choisi.
- **Des notifications douces**, jamais criardes : `notify` par défaut.
- **Du verre translucide, minimaliste.** Des animations courtes, qui expliquent ce qui se passe, jamais décoratives au repos.
- **Les noms officiels exacts de la suite** (`SUITE.md` §3) dans les textes. Tous les textes visibles passent par l'i18n de l'appli (15 langues, `en` en repli, `ar` de droite à gauche).

## La version native (Swift, Kotlin)
**Les sons.** Utilise les fichiers de `sons-natifs/` tels quels.
- **iOS** :
  - charge-les une fois avec `AVAudioPlayer(contentsOf:)` puis `prepareToPlay()`, ou avec `AVAudioEngine` ;
  - session `AVAudioSession.Category.ambient`, pour suivre le bouton silencieux et ne jamais couper la musique de l'utilisateur ;
  - en `.caf` si tu préfères : `afconvert -f caff -d LEI16 hover.wav hover.caf`.
- **Android** :
  - `SoundPool` (`USAGE_ASSISTANCE_SONIFICATION`), chargé au démarrage ;
  - `play(id, v, v, 0, 0, 1f)` avec `v` = le volume de l'appli.
- **Mêmes règles qu'en web** :
  - un réglage « Interface sounds » et, en dessous, un interrupteur par type (sans « Hover » sur téléphone) : `sons.json` donne les types (`groupes`, et `groupe` pour chaque son) ; garde la liste des types coupés sous la même clé, `kaona:sons:off` (`UserDefaults`, `SharedPreferences`), en tableau de chaînes ;
  - `hover` espacé de 45 ms, et seulement avec un pointeur (pas au doigt) ;
  - le déclencheur de Kaona Lens accompagné d'un retour haptique léger (`UIImpactFeedbackGenerator(style: .light)`).
- **Les WAV contiennent déjà le volume par défaut (0,8)** et le niveau propre à chaque son : joue-les à 1. Leur crête reste sous 0,25.
- **Refaire les WAV** après une mise à jour du kit : `node render-sons.mjs` (Node 18+). Le script s'arrête en erreur si un son dépasse 0,9 en crête.

**Les animations : mêmes durées, mêmes courbes.**

| Brique | Durée | Courbe | Mouvement |
|---|---|---|---|
| swap | sortie 336 ms, entrée 420 ms (+60 ms de retard) | `cubic-bezier(0.22, 0.8, 0.22, 1)` | l'ancien : opacité 1 → 0, flou 0 → 6 px, monte de 0,45 em ; le nouveau : l'inverse, depuis 0,45 em plus bas |
| ring | 180 ms par graduation | `cubic-bezier(0.3, 1.5, 0.5, 1)` | la graduation allumée s'allonge (scaleY 1,55 depuis le bord extérieur) |
| check | 320 ms | `cubic-bezier(0.65, 0, 0.35, 1)` | le trait se trace de 0 à 100 % |
| shake | 420 ms | ease-out | x : 0, -12, +10, -7, +4, 0 px |
| invalid | 380 ms | ease-out | x : 0, -8, +7, -5, +3, 0 px ; bord rouge jusqu'à la saisie |
| valid | 1,4 s | | bord vert, sans mouvement |
| flash | 180 ms | | allumé, éteint à 40 ms, allumé à 80, éteint à 120, allumé à 160, la commande part à 180 |
| flip | 260 ms | `cubic-bezier(0.22, 0.8, 0.22, 1)` | chaque élément glisse de l'ancienne place à la nouvelle ; un nouveau arrive en fondu, de scale 0,96 à 1 |
| leave | 180 ms | ease-in | opacité 1 → 0, x 0 → -16 px |
| closeShrink | 200 ms | ease-in | scale 1 → 0,92, opacité 1 → 0 |
| openGrow | 220 ms | `cubic-bezier(0.2, 0.8, 0.2, 1)` | scale 0,96 → 1, opacité 0 → 1 |
| like (1.2) | 460 ms ; éclats 520 ms | ease-out | le cœur : scale 1 → 0,72 → 1,22 → 1 ; un anneau scale 0,4 → 1,5 en s'effaçant ; six points partent à 60° d'écart (0,85 × la taille du bouton) |
| flyTo (1.2) | 600 ms | `cubic-bezier(0.45, 0, 0.35, 1)` | une parabole (hauteur 30 px + 0,25 × la distance, 120 px au plus), scale 1 → taille de la cible ; la cible : `bump` |
| bump (1.2) | 420 ms | ease-out | scale 1 → 1,2 → 0,96 → 1 |
| counter (1.2) | monte 420 ms ; descend 320 ms ; rentre 220 ms | `cubic-bezier(0.3, 1.5, 0.5, 1)` / ease-out / ease-in | monte : y -0,3 em et scale 1,25 au tiers ; descend : scale 0,8 ; à zéro : scale 0 |
| playPause (1.2) | 260 ms ; onde 520 ms | `cubic-bezier(0.33, 1, 0.68, 1)` | chaque moitié du triangle devient une barre ; le bouton scale 0,92 ; l'onde scale 1 → 1,6, opacité 0,5 → 0 |
| volume (1.2) | couper / remettre 440 ms ; clic 200 ms ; bulle 900 ms | `cubic-bezier(0.22, 0.8, 0.22, 1)` | le plein (scaleX) et le bouton glissent ; les ondes s'éteignent (opacité, scale 0,6) en 180 ms |
| hud (1.2) | entrée 240 ms, reste 1,3 s | `cubic-bezier(0.22, 0.8, 0.22, 1)` | scale 0,94 → 1 et opacité ; seize pavés |
| pill (1.2) | 340 ms | `cubic-bezier(0.3, 1.25, 0.5, 1)` | de l'ancienne place (translate + scale) à la nouvelle, avec un léger dépassement |
| toggle (1.2) | 280 ms ; goutte 180 ms | `cubic-bezier(0.3, 1.4, 0.5, 1)` | appuyé : scaleX 1,3 depuis le bord ; le bouton rond file de l'autre côté |
| themeRipple (1.2) | cover 420 + 240 ms ; wave 700 ms | `cubic-bezier(0.6, 0, 0.2, 1)` / `cubic-bezier(0.2, 0.7, 0.3, 1)` | un disque scale 0 → 1 depuis le bouton, puis fondu ; l'onde : scale 0 → 1, opacité 0,55 → 0 |
| confirm (1.2) | reflet 1,1 s en boucle pendant le travail ; coche 320 ms ; retour 1,6 s après | ease-in-out | le reflet traverse le bouton ; le remplissage scaleX = progression ; fin : fond `--kaona-yes` + coche |
| cascade (1.2) | 260 ms, 35 ms d'écart, 12 au plus | ease-out | y +8 px → 0 et opacité |
| highlight (1.2) | 500 ms, 90 ms d'écart, 24 au plus | `cubic-bezier(0.3, 1, 0.4, 1)` | le trait du surligneur scaleX 0 → 1 depuis la gauche (la droite en arabe) |
| undoBar (1.2) | entrée 300 ms ; fil = le délai (5 s) ; sortie 200 ms | `cubic-bezier(0.22, 0.8, 0.22, 1)` | monte de 16 px ; le fil scaleX 1 → 0 |
| enterFolder (1.2) | entrer 380 ms ; Retour 340 ms | `cubic-bezier(0.3, 1.1, 0.4, 1)` | la vue scale (taille du dossier) → 1 depuis le dossier ; Retour : scale 1,2 → 1 |
| slide (1.2) | 300 ms | `cubic-bezier(0.2, 0.8, 0.2, 1)` | x (ou y) ±24 px → 0 et opacité |
| dissolve (1.2) | tiles 460 ms (+40 ms par tuile) ; sink 520 ms ; pop 320 ms | `cubic-bezier(0.4, 0, 0.6, 1)` / `cubic-bezier(0.5, 0, 0.75, 0)` / ease-in | tuiles : vers leur coin, rotation ±16°, scale 0,7 ; sink : y +26 px, scale 0,86 ; pop : scale 1,06 → 0,6 |
| toast (entrée) | 340 ms, opacité 200 ms | `cubic-bezier(0.22, 0.8, 0.22, 1)` | arrive de la droite (sa largeur + 24 px) ; part en 240 ms vers +28 px ; empilées : 8 px de bord visible, scale 1 - 0,05 × rang ; se replie 300 ms après le départ du pointeur ; tirée au-delà de 90 px (ou plus vite que 0,6 px/ms), elle part |

- **SwiftUI** :
  - les courbes : `.animation(.timingCurve(0.22, 0.8, 0.22, 1, duration: 0.42), value: titre)` ;
  - le flou : `.blur(radius:)` sur le texte seulement ;
  - le mouvement réduit : `@Environment(\.accessibilityReduceMotion)` → pas d'animation, le résultat tout de suite.
- **Compose** :
  - les courbes : `tween(420, easing = CubicBezierEasing(0.22f, 0.8f, 0.22f, 1f))` ;
  - le mouvement réduit : `Settings.Global.ANIMATOR_DURATION_SCALE` vaut 0 → pas d'animation.
- **La coche** est le chemin SVG `M5.5 12.5 L9.7 16.7 L18.5 7.3` dans un carré de 24, trait 2,4, bouts ronds. Elle se trace avec `trim(from: 0, to: p)` en SwiftUI, et `PathMeasure` en Compose.

**Les briques 1.2.0 en natif** (mêmes durées et courbes que le tableau ; le mouvement réduit coupe tout, comme en web) :

| Brique | SwiftUI (Kaona Lens, Kaona Flow iOS, Kaona Player iOS) | Compose (Kaona Flow Android, Kaona Player Android / Google TV) |
|---|---|---|
| like | le cœur `heart` / `heart.fill`, `.symbolEffect(.bounce, value:)` + un anneau en `overlay` (scale, opacité) ; haptique `.sensoryFeedback(.impact(weight: .light), trigger:)` | `animateFloatAsState` (spring) sur le scale de l'icône + un `Canvas` pour l'anneau ; `HapticFeedbackType.LongPress` léger |
| flyTo | une copie en `overlay` animée sur une parabole avec `keyframeAnimator` (ou `matchedGeometryEffect` vers la cible) | une copie dans un `Box` de premier plan, `Animatable` sur x / y (y = parabole), puis `bump` de la cible |
| counter, bump | `.contentTransition(.numericText(value:))` ; `bump` : `.scaleEffect` + `.animation(.spring)` | `AnimatedContent` (`slideInVertically` + `fadeIn`) ; `bump` : `animateFloatAsState` |
| playPause | `Image(systemName: enLecture ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace))` + l'onde en `overlay` | un `AnimatedVectorDrawable` (les deux moitiés du triangle → deux barres, les chemins du kit) |
| volume, hud | `Slider` natif + `speaker.wave.3.fill` avec `variableValue` ; le carré : un `overlay` `.ultraThinMaterial` | `Slider` Material 3 + l'icône ; le carré : une `Surface` translucide, `AnimatedVisibility` |
| pill | `matchedGeometryEffect(id:in:)` sur la pastille (ou le `Picker(.segmented)` natif, qui le fait déjà) | l'indicateur de `TabRow` (déjà animé), ou `animateDpAsState` sur x et largeur |
| toggle | le `Toggle` natif (il a déjà son geste) | le `Switch` Material 3 natif |
| confirm | `ProgressView` dans le bouton, puis la coche `trim` et la couleur `--kaona-yes` | `CircularProgressIndicator`, puis la coche `PathMeasure` |
| enterFolder, slide | `.navigationTransition(.zoom(sourceID:in:))` (iOS 18) ; `.transition(.push(from: .trailing))` | `SharedTransitionLayout` ; `AnimatedContent` + `slideInHorizontally` |
| dissolve | `.transition(.scale(scale: 0.6).combined(with: .opacity))` | `AnimatedVisibility(exit = scaleOut() + fadeOut())` |
| cascade, highlight, undoBar, themeRipple | **web seulement** : sur téléphone, les listes, la recherche système, la `Snackbar` / le toast natif et le thème système font déjà ces gestes | **web seulement** (Snackbar avec action « Annuler » pour `undoBar`) |

## Vérifié le 30 nov. 2026 (1.3.0)
- **`node verifier-motion.mjs --cdp=9631 --http=5631 --profile=E:/tmp/chrome-profiles/kit-1-3`** (Chrome 158 sans écran, `--mute-audio` : aucun son audible ; profil supprimé à la fin) : **250 gestes sur 250, 30 contrôles sur 30.**
- Les 49 gestes : les 45 de 1.2.0 (inchangés, tous verts) et les 4 du bloc de réglages (un type coupé puis rendu, l'interrupteur général coupé puis rendu), au vrai clic de souris, dans les cinq modes. Normal : 2 animations au geste (l'interrupteur), 0 en cours 2 s après, 0 rAF pendant et après ; les quatre garde-fous : 0 animation, l'état tout de suite ; console vide.
- L'état vérifié après chaque geste : la clé `kaona:sons:off`, `jouer()` muet pour le type coupé et sonore pour les autres, `jouerBrut()` qui passe outre, la liste des types cachée quand tout est coupé, la case « Couper les sons » de la démo qui suit (l'événement `'kaona-sons'`).
- Le cas « types coupés » (19 vérifications dans la page) : `jouer()` se tait pour chaque son d'un type coupé, ids français compris ; les autres types jouent ; la clé écrite par l'ancien code de Flow (avec `dict-start`) est lue tout de suite, ses ids propres sont gardés quand le kit écrit ; l'ancien filtre de Flow, rejoué tel quel, ne se pose plus (`jouer` et `jouerBrut` inchangés) ; `couperGroupe(id)` sans second argument ne fait que lire ; une liste abîmée ne coupe rien ; le général coupe aussi `jouerBrut()` ; l'événement part à chaque changement.
- Le bloc de réglages et ses options (13 vérifications) : un sous-ensemble de types dans l'ordre demandé puis les `extras` ; l'id quand un libellé manque ; le nom de l'interrupteur général = le titre seul ; `<label for>` relié ; un `extra` coupé rangé dans la clé sans effet sur `jouer()` ; un changement fait ailleurs suivi ; `destroy()` ; sans `KaonaMotion`, de vraies cases qui marchent pareil.
- Les réglages déjà enregistrés au chargement (les clés de Flow posées avant d'ouvrir la page) : le bloc s'ouvre tout coupé, liste cachée, « Hover » éteint, « Clicks » allumé ; rallumé, « Hover » reste éteint et `dict-start` est gardé.
- Dans Node : `KaonaSons.version === '1.1.0'`, chacun des 15 sons dans un type et un seul, `reglages()` sans DOM rend `null` ; `KaonaMotion.version === '1.3.0'`. L'API de `KaonaSons` 1.0.0 entière (10 fonctions) et les 6 nouvelles ; celle de `KaonaMotion` 1.1.0 et 1.2.0 entière.
- `kaona-sons-reglages.js` sans `requestAnimationFrame`, `setInterval`, `eval`, `innerHTML`, style en ligne ni gestionnaire en attribut. `node render-sons.mjs` refait des WAV identiques octet pour octet (seul `sons.json` change : les types).

## Vérifié le 27 nov. 2026 (1.2.0)
- **`node verifier-motion.mjs`** (Chrome 158 sans écran, `--mute-audio`, port CDP 9612, son propre serveur et son propre profil, supprimé à la fin) : **230 gestes sur 230, 18 contrôles sur 18.**

| Mode | Gestes | Animation au geste | En cours 2 s après | rAF (pendant / après) | Console |
|---|---|---|---|---|---|
| normal (`prefers-reduced-motion: no-preference` émulé) | 45 + le repos | 1 à 13 par geste (sauf `flash`, qui ne fait que des classes) | 0 partout | 0 / 0 | vide |
| `prefers-reduced-motion: reduce` émulé | 45 + le repos | 0 (le `toast` 1.1.0 : un fondu d'opacité de 160 ms, permis) | 0 | 0 / 0 | vide |
| `html.kaona-calm` | 45 + le repos | 0 | 0 | 0 / 0 | vide |
| `html.kaona-lite` | 45 + le repos | 0 | 0 | 0 / 0 | vide |
| `html[data-perf="low"]` | 45 + le repos | 0 | 0 | 0 / 0 | vide |

- Les 45 gestes : les 17 briques de 1.2.0 (32 gestes : aimer / retirer, la file, lecture, pause, suivant, couper, remettre, le volume au clavier et à la souris, le HUD, la recherche (deux frappes), l'interrupteur et la case habillée, la pastille, le thème, l'accent, Enregistrer, Exporter, l'envoi raté, le compteur (monter, rentrer à zéro, ressortir), le sursaut, entrer dans un dossier et Retour, la mosaïque, la corbeille, la bulle, Annuler, le délai de la barre) et les briques de 1.0 / 1.1 (13 gestes : `swap`, `check`, `flip`, `leave`, `flash`, `shake`, `invalid`, `closeShrink`, `openGrow`, `toast`, `ring`, `select` ouvert puis Échap). Chacun au vrai clic de souris (ou touche, frappe) par CDP, l'état final vérifié dans les cinq modes ; pour `confirm` et `undoBar`, les 2 s comptent depuis la fin du travail ou du délai.
- La page sous une CSP stricte (`script-src 'self'; style-src 'self'`) : aucune violation. Ouverte en `file://` : chargée, console vide.
- L'API : les 21 fonctions de 1.0 / 1.1 toujours là, les 22 de 1.2.0 présentes, `version === '1.2.0'` ; l'import en module ES dans Node (sans DOM) marche.
- Les fichiers du kit : aucun caractère coche (U+2713, U+2714, U+2705), aucun doré d'Uppwind, pas le mot banni par Lucas ; `kaona-motion.js` sans `requestAnimationFrame`, `setInterval`, `eval`, `:has(` ; `kaona-motion.css` sans `:has(` ni animation infinie.

## Vérifié le 26 nov. 2026 (1.0.0)
- `demo.html` passe dans un Chrome sans écran (son coupé) : 80 contrôles sur 80.
  - Chaque brique au vrai clic de souris, puis 2 s de repos : 0 animation en cours, 0 rAF.
  - Le même passage sans mouvement : le résultat tout de suite, 0 animation.
  - L'import en module ES, les 15 sons et leurs alias, le contexte audio endormi après 4 s.
  - La console est vide.
- Les WAV de `render-sons.mjs` ont été comparés au rendu de Chrome (`OfflineAudioContext`, compresseur chauffé) : au plus 1,3 dB d'écart en crête et 0,6 dB en RMS.
  - Le compresseur de Node est une approximation : la courbe et le rattrapage de Chrome, une enveloppe simple.
  - Plus forte crête : 0,245 (`drop`).
