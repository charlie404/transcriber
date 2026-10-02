# Licences des composants tiers

Ce dossier contient un fichier texte par composant que la version distribuée de Transcriber
contient, embarque ou télécharge. Chaque fichier donne la version, les titulaires des droits,
la licence, la source et l'usage dans Transcriber, puis le texte intégral de la licence, copié
depuis le fichier que publie le projet (seules les fins de ligne CRLF de deux crates ont été
ramenées à LF). Les fichiers sont en anglais parce qu'ils partent dans l'application, chez tous
les utilisateurs, comme `../Credits.rtf` que le panneau « À propos » affiche.

`THIRD-PARTY-NOTICES.md`, à la racine du dépôt, reprend les mêmes mentions pour qui lit les
sources.

## Index

| Fichier | Composant | Version | Licence | Présence dans la distribution |
|---|---|---|---|---|
| `FluidAudio.txt` | FluidAudio | 0.15.6 | Apache-2.0 | compilé dans l'application et la CLI |
| `fastcluster.txt` | fastcluster | 1.3.0 | BSD-2-Clause | compilé, dans FluidAudio |
| `VBx.txt` | VBx, réécrit en Swift | sans version publiée | Apache-2.0 | compilé, dans FluidAudio |
| `text-processing-rs.txt` | text-processing-rs | 0.3.0 | Apache-2.0, avec NOTICE | lié statiquement, dans FluidAudio |
| `NeMo-text-processing.txt` | NVIDIA NeMo Text Processing | commit `1f12635` | Apache-2.0 | grammaires incluses dans text-processing-rs |
| `Rust-crates.txt` | 29 crates Rust | `Cargo.lock` de text-processing-rs 0.3.0 | MIT, Apache-2.0 | lié statiquement |
| `Rust-standard-library.txt` | bibliothèque standard de Rust | 1.97.0 | MIT ou Apache-2.0, Unicode-3.0 | lié statiquement |
| `GRDB.txt` | GRDB.swift | 7.11.1 | MIT | compilé |
| `Sparkle.txt` | Sparkle | 2.10.0 | MIT, avec du code BSD-2-Clause et Zlib | `Sparkle.framework` embarqué |
| `FFmpeg.txt` | FFmpeg (`ffmpeg`, `ffprobe`) | 9.0.2 | LGPL-2.1-or-later | programmes dans `Contents/Resources/bin` |
| `Parakeet-models.txt` | Parakeet TDT 0.6B v3 et v2, TDT-CTC 110M, TDT-CTC 0.6B japonais | révision Hugging Face courante | CC-BY-4.0 | téléchargés à la demande |
| `pyannote-community-1.txt` | speaker-diarization-community-1 | révision Hugging Face courante | CC-BY-4.0 | téléchargé à la demande |
| `Silero-VAD.txt` | Silero VAD | 6.2.1 | MIT | téléchargé à la demande |
| `yt-dlp.txt` | yt-dlp | dernière version publiée | Unlicense, exécutable macOS sous GPLv3+ | téléchargé à la demande |

## Ce que chaque licence exige, et où c'est fait

Apache-2.0 demande de remettre une copie de la licence (§ 4a), de signaler les fichiers modifiés
(§ 4b) et de reproduire le fichier NOTICE quand il existe (§ 4d). Le texte figure dans chaque
fichier concerné. Seul text-processing-rs publie un NOTICE, reproduit dans
`text-processing-rs.txt`. Le seul fichier modifié de FluidAudio est `Package.swift`, qui le dit
dans un commentaire et ne part pas dans l'application.

MIT, BSD-2-Clause, Zlib et Unicode-3.0 demandent que la mention des droits et la licence
accompagnent le binaire, dans sa documentation. Les textes sont dans ces fichiers, livrés dans
`Contents/Resources/Licenses`.

La LGPL de FFmpeg demande de joindre la licence et de donner accès au code source complet
correspondant, au même endroit que le binaire. `FFmpeg.txt` porte la licence et l'adresse des
sources, `Credits.rtf` la phrase que la page légale de FFmpeg recommande pour la fenêtre « À
propos », et chaque publication sur la page des versions doit joindre l'archive
`ffmpeg-9.0.2.tar.xz` avec la ligne de configuration. FFmpeg est compilé sans `--enable-gpl` ni
`--enable-nonfree`.

Les modèles (CC-BY-4.0, MIT) ne sont pas redistribués par Transcriber : l'utilisateur les
télécharge chez FluidInference, qui les publie avec leur licence. L'attribution est donnée quand
même, dans la forme que demande CC-BY : auteur, licence et lien, mention de la conversion en Core
ML, absence de garantie.

yt-dlp n'est pas redistribué non plus et tourne comme un programme séparé. `yt-dlp.txt` dit la
licence réelle de l'exécutable téléchargé : l'Unlicense couvre le code de yt-dlp, mais
`yt-dlp_macos` embarque du code GPLv3+ et le projet le distribue sous GPLv3+.

## Livraison dans l'application

`../Credits.rtf` n'a besoin d'aucun réglage : XcodeGen range les fichiers d'extension inconnue
dans la phase de ressources, il arrive donc dans `Contents/Resources`, où le panneau « À propos »
d'AppKit le trouve seul.

Les fichiers `.txt` doivent arriver dans `Contents/Resources/Licenses`, sans ce README. Sans
réglage, XcodeGen aplatit le dossier dans `Contents/Resources`, README compris. Ce réglage de
`project.yml` a été vérifié sur un projet témoin, puis sur une copie de Transcriber compilée en
Release (XcodeGen 2.45.4, Xcode 27.0) : quatorze fichiers dans `Contents/Resources/Licenses`,
README absent, `Credits.rtf` dans `Contents/Resources`.

```yaml
targets:
  Transcriber:
    sources:
      - path: Transcriber
        excludes:
          - Resources/Licenses/**
      - path: Transcriber/Resources/Licenses
        includes:
          - "*.txt"
        buildPhase:
          copyFiles:
            destination: resources
            subpath: Licenses
```

## Données de FluidAudio retirées de la distribution

FluidAudio copie dans `FluidAudio_FluidAudio.bundle` le lexique de prononciation et les tables de
son synthétiseur LuxTTS, `luxtts_en_us_lexicon.tsv.zz` et `luxtts_en_us_g2p_aux.json`, récoltés
à partir d'eSpeak NG (GPL-3.0-or-later). Transcriber ne fait pas de synthèse vocale. Une phase de
script les retire de la copie faite dans l'application, avant la signature, sans toucher à
`Vendor/FluidAudio` :

```yaml
    postBuildScripts:
      - name: Exclude LuxTTS data
        basedOnDependencyAnalysis: false
        showEnvVars: false
        inputFiles:
          - $(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/FluidAudio_FluidAudio.bundle
        outputFiles:
          - $(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/FluidAudio_FluidAudio.bundle/Contents/Resources/luxtts_en_us_lexicon.tsv.zz
          - $(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/FluidAudio_FluidAudio.bundle/Contents/Resources/luxtts_en_us_g2p_aux.json
        script: |
          set -eu
          rm -f "$SCRIPT_OUTPUT_FILE_0" "$SCRIPT_OUTPUT_FILE_1"
```

Sur une copie de Transcriber compilée en Release, le paquet livré ne contient plus que son
`Info.plist`. Chaque déclaration a sa raison, mesurée sur un projet témoin (compilation,
recompilation, ressource modifiée, archive). L'entrée, le paquet copié, place la phase après la
copie. Les sorties sont les deux fichiers : le bac à sable des scripts
(`ENABLE_USER_SCRIPT_SANDBOXING`) n'autorise l'écriture, donc la suppression, que sur les sorties
déclarées ; sans elles, `rm` échoue avec « Operation not permitted » et la compilation s'arrête.
`basedOnDependencyAnalysis: false` relance la phase à chaque compilation, parce que l'étape de
copie remet les deux fichiers dès qu'elle recopie le paquet. Le paquet lui-même reste en place :
`Bundle.module` arrête le programme si le paquet manque, alors qu'avec le paquet vide de ces
fichiers, `LuxTtsG2p.init()` lève une erreur, et Transcriber ne l'appelle jamais.

## Mettre à jour

À chaque changement de version d'un composant :

1. Récupérer le texte de licence publié avec la nouvelle version (dépôt au tag, crate sur
   `static.crates.io`, fiche Hugging Face) et refaire le fichier correspondant.
2. Reporter la version dans ce fichier, dans `../Credits.rtf` et dans `THIRD-PARTY-NOTICES.md`.
3. Pour text-processing-rs, relever les crates réellement liées plutôt que celles du
   `Cargo.lock` : `lipo -thin arm64 libtext_processing_rs.a -output "$TMPDIR/tp.a"` puis
   `ar -t "$TMPDIR/tp.a"`, et la chaîne `rustc version` du même fichier pour la version de la
   bibliothèque standard.
4. Contrôler l'application produite :
   - `find Transcriber.app -name 'luxtts_*'` ne renvoie rien ;
   - `ls Transcriber.app/Contents/Resources/Licenses` liste les quatorze fichiers `.txt` ;
   - `textutil -convert txt -stdout Transcriber.app/Contents/Resources/Credits.rtf` affiche les
     crédits.
