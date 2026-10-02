# Site de téléchargement

Pages statiques servies par GitHub Pages depuis la racine de la branche `main` du dépôt public
`charlie404/transcriber-releases`, à l'adresse https://charlie404.github.io/transcriber-releases/.
Aucun script, aucun cookie, aucune ressource venue d'un autre domaine : polices, images et
feuille de style sont servies depuis le site lui-même.

## Contenu

| Fichier | Rôle |
|---|---|
| `index.html` | Accueil en français : téléchargement, fonctions, configuration, premier lancement, confidentialité, signalement, mention FFmpeg |
| `en/index.html` | Accueil en anglais, même contenu |
| `privacy.html`, `en/privacy.html` | Politique de confidentialité, en vigueur le 2 octobre 2026 |
| `style.css` | Feuille unique des quatre pages, mode sombre compris |
| `fonts/` | Inter 4.1 (`Inter-Regular.woff2`, `InterDisplay-SemiBold.woff2`, `InterDisplay-Bold.woff2`) et sa licence `LICENSE.txt`, convertis en WOFF2 par `woff2_compress` depuis les fichiers TTF de `Design/Web/fonts` (1,2 Mo ramenés à 426 Ko) |
| `favicon.ico`, `favicon-32.png`, `apple-touch-icon.png` | Icônes du navigateur et d'iOS, copiées de `Design/Web` |
| `icon-512.png` | Icône posée à la place de la capture d'écran tant qu'elle n'existe pas |
| `og-image.png`, `og-image-en.png` | Images de partage (Open Graph, cartes sociales), française et anglaise |

`appcast.xml`, le flux Sparkle, vit à la même racine du dépôt public mais n'est pas ici :
`Scripts/release.sh` le produit et RELEASING.md décrit sa publication.

Choix à connaître avant de modifier une page :

- Les liens internes visent `index.html` explicitement (`en/index.html`, `../index.html`), pour
  que les pages s'ouvrent aussi bien depuis le disque que sur GitHub Pages ; la balise
  `canonical` et les balises `hreflang` donnent les adresses sans `index.html`.
- Les icônes sont désignées par un chemin relatif. Le `/favicon.ico` de `Design/Web/README.md`
  viserait `https://charlie404.github.io/favicon.ico`, hors du site, puisque celui-ci est servi
  sous `/transcriber-releases/`.
- Chaque page porte une politique de sécurité de contenu (`Content-Security-Policy`) qui
  n'autorise que les feuilles de style, polices et images du site, et aucun script. Une
  ressource ajoutée depuis un autre domaine est bloquée par le navigateur, qui le signale dans
  sa console.
- La phrase demandée par ffmpeg.org/legal.html figure sur les deux pages d'accueil, les seules
  d'où l'on télécharge l'application. Elle reste en anglais sur les deux, avec sa traduction
  dessous sur la page française. Une page nouvelle qui proposerait le téléchargement doit la
  reprendre.

## Publier

Depuis la racine de ce dépôt, `<clone>` étant le clone local de `transcriber-releases` :

```bash
git -C <clone> pull
rsync -av --exclude README.md --exclude appcast.xml Site/ <clone>/
git -C <clone> status
```

`rsync` sans `--delete` ne retire rien du clone. Les deux exclusions protègent le `README.md`
du dépôt public, qui porte la mention de FFmpeg, et le flux `appcast.xml` : ce fichier-ci ne
doit pas remplacer le premier, et le second ne se publie qu'après l'envoi du DMG (RELEASING.md,
étape 7). `git status` ne doit montrer que des fichiers du site ; si `README.md`, `appcast.xml`
ou `.nojekyll` y apparaissent comme modifiés ou supprimés, ne pas committer.

```bash
git -C <clone> add index.html privacy.html style.css en fonts \
    favicon.ico favicon-32.png apple-touch-icon.png icon-512.png og-image.png og-image-en.png
git -C <clone> commit -m "Download site"
git -C <clone> push
```

Ajouter aussi `screenshot-fr.png` et `en/screenshot-en.png` dès qu'ils existent.

## Remplacer l'emplacement de capture

Chaque page d'accueil réserve sous l'accroche une `figure` qui montre pour l'instant
`icon-512.png` sur un fond dégradé. Un commentaire HTML dans la figure donne le fichier attendu
et sa largeur conseillée, 2000 px : la figure s'affiche sur 1000 points au plus, et la capture
est prise en 2x.

1. Prendre une fenêtre seule, sans ombre, comme pour l'image de partage
   (`Design/Web/README.md`) : `screencapture -o -l <identifiant de la fenêtre> capture.png`.
2. Ramener la capture à 2000 px de large, puis la poser en `Site/screenshot-fr.png` pour la
   page française et en `Site/en/screenshot-en.png` pour la page anglaise.
3. Dans `index.html`, remplacer la figure par :

   ```html
   <figure class="shot">
     <img src="screenshot-fr.png" width="2000" height="<hauteur réelle>" alt="<ce que montre la capture>">
   </figure>
   ```

   et dans `en/index.html`, de même avec `src="screenshot-en.png"` et un texte `alt` en anglais.
   Retirer la classe `shot--placeholder` suffit à passer du gabarit de l'icône à celui de la
   capture : le fond dégradé reste, la capture s'y pose avec un coin arrondi et une ombre. Les
   attributs `width` et `height` doivent porter la taille réelle du fichier, sans quoi la page
   saute au chargement de l'image.
4. Regénérer les images de partage avec la même capture, puis les recopier ici :

   ```bash
   python3 Design/Web/build.py --capture fr=capture-fr.png --capture en=capture-en.png
   cp Design/Web/og-image.png Design/Web/og-image-en.png Site/
   ```

## Vérifier après publication

Une fois GitHub Pages redéployé après le `push` :

```bash
for page in "" en/ privacy.html en/privacy.html style.css fonts/Inter-Regular.woff2 \
    og-image.png og-image-en.png favicon.ico appcast.xml; do
  printf '%s ' "$page"
  curl -s -o /dev/null -w '%{http_code}\n' "https://charlie404.github.io/transcriber-releases/$page"
done
curl -s https://charlie404.github.io/transcriber-releases/appcast.xml | grep '<sparkle:version>'
curl -sIL https://github.com/charlie404/transcriber-releases/releases/latest | grep -i '^location'
```

Chaque ligne de la boucle doit finir par 200. La deuxième commande doit montrer le numéro de
build de la dernière version, preuve que la copie n'a pas touché au flux. La dernière doit
mener à `releases/tag/vX.Y` : c'est la page où arrive le bouton de téléchargement, et elle doit
porter le DMG et les sources de FFmpeg.

Dans un navigateur, sur les quatre pages :

- le bouton de téléchargement et le lien « here » de la mention FFmpeg mènent à la dernière
  release ;
- la bascule de langue mène à la page équivalente de l'autre langue ;
- l'onglet Réseau des outils de développement ne montre que des requêtes vers
  `charlie404.github.io`, et la console aucune erreur de politique de sécurité de contenu ;
- en passant le système en mode sombre, les pages suivent ;
- à 360 px de large (mode responsive des outils de développement), aucune barre de défilement
  horizontale.

Enfin, coller l'adresse de chaque page d'accueil dans une application qui affiche l'aperçu des
liens : l'aperçu doit montrer `og-image.png` pour la page française et `og-image-en.png` pour la
page anglaise.

## D'où viennent les faits

Chaque chiffre et chaque fonction des pages se vérifie dans ce dépôt. À revoir quand la source
change :

| Fait | Source |
|---|---|
| Accroche et promesse | `COPY` dans `Design/Web/build.py` |
| Mac à puce Apple, macOS 14 | `deploymentTarget` et `ARCHS` dans `project.yml` |
| Fonctions, formats, exports, langues de l'interface, mesures | `README.md` |
| Modèles et tailles (483 Mo, 22 Mo), révision figée et SHA-256 | `TranscriberCore/Sources/TranscriberCore/Engines/ModelManifest.swift`, `ModelCatalog.swift` |
| Les 25 langues et leur précision | `multilingualCoverage` dans `ModelCatalog.swift` |
| Moteurs d'analyse proposés | `ExternalIntelligence.Provider`, `LocalIntelligence.Availability` |
| Accès réseau, déclencheurs, réglages | `TranscriberCore/Sources/TranscriberCore/Support/NetworkDisclosure.swift` et ses traductions |
| Requête de Sparkle, cache, préférences | `Vendor/Sparkle/README.md`, section « Ce que Sparkle envoie et écrit » |
| Espace de travail et ses dossiers | `TranscriberCore/Sources/TranscriberCore/Support/Workspace.swift` |
| Autorisations et leurs messages | `Transcriber/Transcriber.entitlements`, `project.yml`, `Transcriber/InfoPlist.xcstrings` |
| Mention FFmpeg | `RELEASING.md`, section « Dépôt public et GitHub Pages » |
