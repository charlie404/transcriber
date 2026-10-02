# Mentions des composants tiers

© 2026 Noobgang. Transcriber fonctionne sur le Mac : les enregistrements y sont transcrits et
leurs voix séparées sur l'appareil même.

Ce fichier reprend, pour qui lit les sources, les mentions que l'application affiche dans sa
fenêtre « À propos » (`Transcriber/Resources/Credits.rtf`). Les textes intégraux des licences
sont dans `Transcriber/Resources/Licenses/`, livrés dans `Contents/Resources/Licenses` ; l'index
de ce dossier dit ce que chaque licence exige et où c'est fait.

## Logiciels livrés dans l'application

| Composant | Version | Titulaires des droits | Licence | Texte complet |
|---|---|---|---|---|
| FluidAudio | 0.15.6 | FluidInference Team (le fichier de licence ne porte pas de ligne de copyright, `CITATION.cff` nomme l'équipe) | Apache-2.0 | `FluidAudio.txt` |
| fastcluster, dans FluidAudio | 1.3.0 | © 2011 Daniel Müllner jusqu'à la version 1.1.23, © Google Inc. depuis la 1.1.24 | BSD-2-Clause | `fastcluster.txt` |
| VBx, réécrit en Swift dans FluidAudio | sans version publiée | Copyright 2021-2024 BUT Speech@FIT ; `VBx.py` amont : Copyright 2021 Lukas Burget, Mireia Diez | Apache-2.0 | `VBx.txt` |
| text-processing-rs (`NemoTextProcessing.xcframework`) | 0.3.0 | Copyright 2026 FluidInference | Apache-2.0, avec NOTICE | `text-processing-rs.txt` |
| NVIDIA NeMo Text Processing, grammaires compilées | commit `1f1263579fe57ba7ed783cad3dddee710fcc5064` | Copyright (c) NVIDIA CORPORATION & AFFILIATES | Apache-2.0 | `NeMo-text-processing.txt` |
| 29 crates Rust liées dans text-processing-rs | `Cargo.lock` de text-processing-rs 0.3.0 | par crate, voir le fichier | MIT, Apache-2.0 | `Rust-crates.txt` |
| Bibliothèque standard de Rust | 1.97.0 | Copyright (c) The Rust Project Contributors ; Unicode, Inc. pour `unicode_data.rs` | MIT ou Apache-2.0 ; Unicode-3.0 | `Rust-standard-library.txt` |
| GRDB.swift | 7.11.1 | Copyright (C) 2015-2025 Gwendal Roué ; code repris de Rails, Copyright (c) 2005-2019 David Heinemeier Hansson ; code repris de Swift, Apple Inc. et les auteurs du projet Swift | MIT ; Apache-2.0 avec exception pour les parties issues de Swift | `GRDB.txt` |
| Sparkle | 2.10.0 | Andy Matuschak, Elgato Systems GmbH, Kornel Lesiński, Mayur Pawashe, C.W. Betts, Petroules Corporation, Big Nerd Ranch ; bsdiff : Colin Percival ; sais-lite : Yuta Mori ; Ed25519 : Orson Peters ; `SUSignatureVerifier.m` : Mark Hamlin | MIT, BSD-2-Clause, Zlib | `Sparkle.txt` |
| FFmpeg (`ffmpeg`, `ffprobe`) | 9.0.2 | Copyright (c) 2000-2026 the FFmpeg developers | LGPL-2.1-or-later | `FFmpeg.txt` |

FluidAudio décrit dans ses commentaires une partie de son code comme portée d'autres projets, ou
comme en reproduisant le comportement. Ce code est compilé dans Transcriber même là où
Transcriber ne l'appelle pas : NVIDIA NeMo (Apache-2.0), FunASR (MIT, Copyright (c) 2025
FunASR), pyannote.audio (MIT, Copyright (c) 2020 CNRS), Supertonic (MIT, Copyright (c) 2025
Supertone Inc.), StyleTTS 2 (MIT, Copyright (c) 2023 Aaron (Yinghao) Li), jieba (MIT,
Copyright (c) 2013 Sun Junyi), misaki, ZipVoice, kokoro-coreml et mobius (Apache-2.0). Les
mentions MIT de ces projets figurent dans `FluidAudio.txt`. Le phonémiseur du synthétiseur
LuxTTS reproduit, selon la documentation de FluidAudio, la sortie d'eSpeak NG
(GPL-3.0-or-later), à partir de données récoltées dans eSpeak NG.

Ces données, `luxtts_en_us_lexicon.tsv.zz` et `luxtts_en_us_g2p_aux.json`, sont retirées du paquet
de l'application par une phase de script, avant la signature. Transcriber ne fait pas de synthèse
vocale.

FFmpeg est compilé sans `--enable-gpl` ni `--enable-nonfree`, sans autre bibliothèque que celles
de macOS, et lancé comme programme séparé. Le code source complet de la version livrée, avec la ligne de
configuration, accompagne chaque publication sur
https://github.com/charlie404/transcriber-releases/releases. La fenêtre « À propos » porte la
phrase que recommande la page légale de FFmpeg : « This software uses libraries from the FFmpeg
project under the LGPLv2.1 ». FFmpeg est une marque de Fabrice Bellard.

## Modèles téléchargés à la demande

Transcriber ne contient aucun modèle. Il télécharge, quand l'utilisateur installe un modèle ou
s'en sert pour la première fois, les conversions Core ML que FluidInference publie sur Hugging
Face, puis les exécute sur le Mac sans les modifier. FluidInference est l'auteur des
conversions : ce sont des versions modifiées des originaux, fournies telles quelles, sans
garantie.

| Modèle | Auteur | Licence | Conversion Core ML | Texte complet |
|---|---|---|---|---|
| [Parakeet TDT 0.6B v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) | NVIDIA | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | [FluidInference/parakeet-tdt-0.6b-v3-coreml](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml) | `Parakeet-models.txt` |
| [Parakeet TDT 0.6B v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) | NVIDIA | CC BY 4.0 | [FluidInference/parakeet-tdt-0.6b-v2-coreml](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml) | `Parakeet-models.txt` |
| [Parakeet TDT-CTC 110M](https://huggingface.co/nvidia/parakeet-tdt_ctc-110m) | NVIDIA | CC BY 4.0 | [FluidInference/parakeet-tdt-ctc-110m-coreml](https://huggingface.co/FluidInference/parakeet-tdt-ctc-110m-coreml), puis au chargement du modèle, sauf si les téléchargements sont désactivés, le spectrogramme, l'encodeur et la tête CTC de [FluidInference/parakeet-ctc-110m-coreml](https://huggingface.co/FluidInference/parakeet-ctc-110m-coreml) | `Parakeet-models.txt` |
| [Parakeet TDT-CTC 0.6B japonais](https://huggingface.co/nvidia/parakeet-tdt_ctc-0.6b-ja), par son identifiant dans la CLI | NVIDIA | CC BY 4.0 | [FluidInference/parakeet-0.6b-ja-coreml](https://huggingface.co/FluidInference/parakeet-0.6b-ja-coreml) | `Parakeet-models.txt` |
| [speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) | pyannote ; modèle d'empreinte WeSpeaker ; paramètres PLDA de Brno University of Technology / BUT Speech@FIT | CC BY 4.0, périmètre défini par le `NOTICE.md` de la conversion | [FluidInference/speaker-diarization-coreml](https://huggingface.co/FluidInference/speaker-diarization-coreml) | `pyannote-community-1.txt` |
| [Silero VAD](https://github.com/snakers4/silero-vad) 6.2.1 | Copyright (c) 2020-present Silero Team | MIT | [FluidInference/silero-vad-coreml](https://huggingface.co/FluidInference/silero-vad-coreml) | `Silero-VAD.txt` |

Les cinq fichiers de diarisation que Transcriber télécharge (`Segmentation.mlmodelc`,
`FBank.mlmodelc`, `Embedding.mlmodelc`, `PldaRho.mlmodelc`, `plda-parameters.json`) entrent tous
dans le périmètre CC BY 4.0 que fixe le `NOTICE.md` de FluidInference. FluidAudio rapatrie aussi
les fichiers JSON de la racine du dépôt (`config.json`, `provenance.json` et
`xvector-transform.json`, ce dernier compris dans le même périmètre). Aucun des fichiers anciens
que le `NOTICE.md` exclut de ce périmètre n'est téléchargé. Ce `NOTICE.md` et les citations
demandées (Plaquet et Bredin 2023, Wang et al. 2023, Landini et al. 2022) sont reproduits dans
`pyannote-community-1.txt`.

## Outil téléchargé à la demande

[yt-dlp](https://github.com/yt-dlp/yt-dlp) n'est pas livré avec l'application. Quand
l'utilisateur l'installe, Transcriber télécharge l'exécutable `yt-dlp_macos` publié par le
projet, vérifie son empreinte SHA-256 contre la liste publiée avec la version, le range dans
l'espace de travail et le lance comme programme séparé. Le code de yt-dlp est sous Unlicense ;
selon le README du projet, ses exécutables PyInstaller, dont `yt-dlp_macos`, embarquent du code
GPLv3+ et l'ensemble est distribué sous GPLv3+.

## Composants sans mention requise

Les frameworks d'Apple, le moteur d'exécution Swift, SQLite (`/usr/lib/libsqlite3.dylib`, utilisé
par GRDB) et zlib (`/usr/lib/libz.1.dylib`, utilisé par FFmpeg) viennent du système et ne sont
pas embarqués. Le code de libc++ instancié dans `FastClusterWrapper.cpp` et les fonctions de
compiler-rt que l'éditeur de liens ajoute au programme (`__isPlatformVersionAtLeast`, par exemple)
sont publiés par le projet LLVM sous Apache-2.0 avec l'exception LLVM, qui dispense de mention les
portions incorporées au code objet par la compilation.
