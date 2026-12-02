# FFmpeg embarqué

`bin/ffmpeg` et `bin/ffprobe` sont FFmpeg 9.0.2, compilés par `Scripts/build_ffmpeg.sh` pour être
copiés dans `Contents/Resources/bin` de Transcriber.app. Ils sont redistribuables sous LGPL v2.1
ou ultérieure, compilés pour arm64 avec macOS 14.0 comme système minimum, et liés statiquement
aux bibliothèques de FFmpeg : leurs seules dépendances sont `/usr/lib/libSystem.B.dylib` et
`/usr/lib/libz.1.dylib`, toutes deux fournies par macOS.

Contenu du dossier :

- `bin/ffmpeg`, `bin/ffprobe` : exécutables réduits par `strip`, signés ad hoc par l'éditeur de
  liens ;
- `COPYING.LGPLv2.1` : texte de la licence, copié tel quel depuis l'archive source (SHA-256
  `246041b6ecf9bc32d718a62c57877c78b5eb397b6467e74ed7ae2626ab189c30`) ;
- les sources dont sont issus les deux exécutables, `source/ffmpeg-9.0.2.tar.xz` et sa signature
  `.asc`, telles que publiées par ffmpeg.org (SHA-256 épinglé dans `Scripts/build_ffmpeg.sh`). Le
  dépôt public distribue les binaires, il porte donc aussi leurs sources au même endroit ;
- `README.md` : ce fichier.

## Version et provenance

FFmpeg 9.0.2 « Lei » a été publiée le 2026-09-18. La page https://ffmpeg.org/download.html la
présente comme la dernière version stable de la branche 9.0, coupée de la branche de
développement le 2026-06-26. Bibliothèques : libavutil 61.1.102, libavcodec 63.1.102,
libavformat 63.1.102, libavfilter 12.1.102, libswresample 7.1.102.

| Élément | Valeur |
|---|---|
| Archive | https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz (12 040 788 octets) |
| Signature | https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz.asc |
| Clé de publication | « FFmpeg release signing key », https://ffmpeg.org/ffmpeg-devel.asc |
| Empreinte de la clé | `FCF9 86EA 15E6 E293 A564 4F10 B432 2F04 D676 58D8` |
| SHA-256 de l'archive | `8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e` |

ffmpeg.org ne publie pas d'empreinte SHA-256. Celle-ci a été calculée le 2026-10-02 sur l'archive
dont la signature venait d'être vérifiée avec la clé ci-dessus, dont l'empreinte est publiée dans
la section « Release Verification » de la page de téléchargement. L'archive porte aussi une
signature post-quantique (`.pq.asc`) que GnuPG ne sait pas vérifier ; elle n'a pas été contrôlée.

## Binaires produits

| Fichier | Taille | SHA-256 |
|---|---|---|
| `bin/ffmpeg` | 5 874 824 octets | `38517773b0cecd8e44ccee9a0dd781719926f784d5818df2baf6a196e0623837` |
| `bin/ffprobe` | 5 636 232 octets | `dbbb349c03d202d4aced2f892d9552f58eaae297decaba215f0865b04503e527` |

Chaîne d'outils : Apple clang 21.0.0 (clang-2100.3.34.2), ld-27037.1, SDK macOS 27.0, sur un Mac
arm64 sous macOS 27.0. Trois constructions dans trois dossiers de travail différents, avec 10 ou
4 compilations parallèles, dont une dans un environnement vidé (`env -i`, `PATH=/usr/bin:/bin`,
sans gpg), ont donné ces mêmes binaires octet pour octet. Une autre version de Xcode produit
d'autres empreintes : la reproductibilité vaut pour une chaîne d'outils donnée.

## Ligne de configuration

Telle que `ffmpeg -version` l'affiche :

```
--disable-autodetect --disable-everything --disable-network --disable-doc --disable-ffplay --disable-avdevice --disable-swscale --disable-checkasm --disable-faan --disable-debug --enable-static --disable-shared --enable-pthreads --enable-zlib --arch=aarch64 --target-os=darwin --cc=clang --extra-cflags='-arch arm64 -mmacosx-version-min=14.0' --extra-ldflags='-arch arm64 -mmacosx-version-min=14.0 -Wl,-dead_strip -Wl,-dead_strip_dylibs' --enable-demuxer='matroska,mov,avi,asf,flv,ogg,mpegts,mpegps,mxf,rm,dv,wav,w64,aiff,caf,au,mp3,aac,loas,ac3,eac3,dts,dtshd,truehd,mlp,flac,wv,ape,tta,tak,shorten,mpc,mpc8,dsf,iff,amr,act,dss,qcp,gsm,g722,g723_1,g729,ilbc,oma,nistsphere,spdif,s337m,mpegvideo,h264,hevc,m4v' --enable-decoder='aac,aac_fixed,aac_latm,ac3,ac3_fixed,acelp_kelvin,alac,als,amrnb,amrwb,apac,ape,aptx,aptx_hd,atrac1,atrac3,atrac3al,atrac3p,atrac3pal,atrac9,binkaudio_dct,binkaudio_rdft,bmv_audio,bonk,comfortnoise,cook,dca,dfpwm,dolby_e,dsd_lsbf,dsd_lsbf_planar,dsd_msbf,dsd_msbf_planar,dsicinaudio,dss_sp,dst,dvaudio,eac3,eightsvx_exp,eightsvx_fib,evrc,fastaudio,ffwavesynth,flac,ftr,g723_1,g728,g729,gsm,gsm_ms,hca,hcom,iac,ilbc,imc,interplay_acm,mace3,mace6,metasound,misc4,mlp,mp1,mp1float,mp2,mp2float,mp3,mp3adu,mp3adufloat,mp3float,mp3on4,mp3on4float,mpc7,mpc8,msnsiren,nellymoser,on2avc,opus,osq,paf_audio,qcelp,qdm2,qdmc,qoa,ra_144,ra_288,ralf,rka,s302m,sbc,shorten,sipr,siren,smackaud,speex,tak,truehd,truespeech,tta,twinvq,vmdaudio,vorbis,wavarc,wavpack,wmalossless,wmapro,wmav1,wmav2,wmavoice,ws_snd1,xma1,xma2,pcm_alaw,pcm_bluray,pcm_dvd,pcm_f16le,pcm_f24le,pcm_f32be,pcm_f32le,pcm_f64be,pcm_f64le,pcm_lxf,pcm_mulaw,pcm_s16be,pcm_s16be_planar,pcm_s16le,pcm_s16le_planar,pcm_s24be,pcm_s24daud,pcm_s24le,pcm_s24le_planar,pcm_s32be,pcm_s32le,pcm_s32le_planar,pcm_s64be,pcm_s64le,pcm_s8,pcm_s8_planar,pcm_sga,pcm_u16be,pcm_u16le,pcm_u24be,pcm_u24le,pcm_u32be,pcm_u32le,pcm_u8,pcm_vidc,cbd2_dpcm,derf_dpcm,gremlin_dpcm,interplay_dpcm,roq_dpcm,sdx2_dpcm,sol_dpcm,wady_dpcm,xan_dpcm,adpcm_4xm,adpcm_adx,adpcm_afc,adpcm_agm,adpcm_aica,adpcm_argo,adpcm_ct,adpcm_dtk,adpcm_ea,adpcm_ea_maxis_xa,adpcm_ea_r1,adpcm_ea_r2,adpcm_ea_r3,adpcm_ea_xas,adpcm_g722,adpcm_g726,adpcm_g726le,adpcm_ima_acorn,adpcm_ima_alp,adpcm_ima_amv,adpcm_ima_apc,adpcm_ima_apm,adpcm_ima_cunning,adpcm_ima_dat4,adpcm_ima_dk3,adpcm_ima_dk4,adpcm_ima_ea_eacs,adpcm_ima_ea_sead,adpcm_ima_iss,adpcm_ima_moflex,adpcm_ima_mtf,adpcm_ima_oki,adpcm_ima_qt,adpcm_ima_rad,adpcm_ima_smjpeg,adpcm_ima_ssi,adpcm_ima_wav,adpcm_ima_ws,adpcm_ima_xbox,adpcm_ms,adpcm_mtaf,adpcm_psx,adpcm_sanyo,adpcm_sbpro_2,adpcm_sbpro_3,adpcm_sbpro_4,adpcm_swf,adpcm_thp,adpcm_thp_le,adpcm_vima,adpcm_xa,adpcm_xmd,adpcm_yamaha,adpcm_zork' --enable-parser='aac,aac_latm,ac3,adx,amr,cook,dca,dolby_e,dvaudio,flac,ftr,g723_1,g729,gsm,misc4,mlp,mpegaudio,opus,sbc,sipr,tak,vorbis,xma,h264,hevc,mpegvideo,mpeg4video,vc1' --enable-encoder='pcm_s16le,aac' --enable-muxer='wav,mov,mp4,ipod,matroska,webm' --enable-filter='aresample,aformat,anull,atrim' --enable-bsf='aac_adtstoasc,setts,extract_extradata' --enable-protocol='file,pipe'
```

## Reconstruire

```bash
Scripts/build_ffmpeg.sh
```

Il faut Xcode ou les Command Line Tools (SDK macOS) et curl ; gpg et gpgv (`brew install gnupg`)
servent à vérifier la signature. Sans eux, le script contrôle l'empreinte épinglée et le signale ;
`REQUIRE_GPG=1` en fait une erreur. `WORK_DIR` (par défaut `build/ffmpeg`, ignoré par git),
`OUT_DIR` (par défaut `Vendor/FFmpeg/bin`) et `JOBS` changent les dossiers et le parallélisme.
Comptez une quarantaine de secondes sur dix cœurs.

Le script s'arrête si l'une de ces conditions n'est pas remplie : empreinte de l'archive, et sa
signature quand gpg est présent ; aucun avertissement de configure hormis l'absence de
pkg-config ; licence annoncée « LGPL version 2.1 or later » et `CONFIG_GPL`, `CONFIG_NONFREE`,
`CONFIG_VERSION3` nuls ; aucun symbole du code repris de libjpeg dans les exécutables ;
architecture arm64 ; dépendances limitées à `/usr/lib` et `/System/Library` ; macOS 14.0
minimum ; texte de `ffmpeg -L` et configuration embarquée sans option de licence interdite.

Changer de version : vérifier la signature de la nouvelle archive, remplacer `FFMPEG_VERSION` et
`FFMPEG_SHA256`, relancer, puis reprendre ce fichier (empreintes, ligne de configuration).

## Ce qui est compilé, et pourquoi

L'application appelle ffprobe et ffmpeg depuis `FFmpegTool` :

```
ffprobe -v quiet -print_format json -show_format -show_streams -select_streams a <source>
ffmpeg -nostdin -hide_banner -loglevel error -i <source> -map 0:a:<piste> -vn -ac <voies> -ar 16000 -c:a pcm_s16le -f wav <destination>
```

`StreamImporter` lance yt-dlp avec `--no-playlist -x --audio-format m4a --newline
--ffmpeg-location <dossier de ffmpeg>`, et yt-dlp cherche ffmpeg et ffprobe dans ce dossier. Le
code de yt-dlp 2026.08.19 (`postprocessor/ffmpeg.py`) exécute alors `ffmpeg -bsfs` pour lire la
version et la présence de `setts`, `ffprobe -show_streams` et `ffprobe -show_format -show_streams
-print_format json`, puis selon le cas : recopie de l'AAC en M4A (`-vn -acodec copy -bsf:a
aac_adtstoasc`), réencodage en AAC des autres codecs (`-vn -acodec aac -q:a 2.05`), réparations
sans réencodage (`-map 0 -dn -ignore_unknown -c copy`, avec `-f mp4` pour un DASH M4A ou un HLS
rangé en MP4). Chaque sortie reçoit `-movflags +faststart`.

D'où ces composants, détaillés et justifiés dans le script :

- 52 démultiplexeurs : conteneurs vidéo (Matroska et WebM, MOV et MP4, AVI, ASF, FLV, Ogg,
  MPEG-TS, MPEG-PS, MXF, RealMedia, DV), fichiers audio courants, formats sans perte, formats de
  dictaphones et de téléphonie, et quatre démultiplexeurs de vidéo brute dont le démultiplexeur
  MPEG-PS a besoin pour reconnaître ses flux vidéo ;
- 209 décodeurs : tous les décodeurs audio natifs, sauf les neuf que configure réserve aux
  compilations GPL ; aucun décodeur vidéo ;
- 28 analyseurs (23 audio, 5 vidéo pour lire les dimensions d'image sans décoder) ;
- 2 encodeurs (`pcm_s16le`, `aac`), 6 multiplexeurs (`wav`, `mov`, `mp4`, `ipod`, `matroska`,
  `webm`), 12 filtres, 5 filtres de flux (3 demandés, 2 entraînés par les multiplexeurs MOV et
  Matroska) et les protocoles `file` et `pipe`. Des 12 filtres, 4 sont demandés (`aresample`,
  `aformat`, `anull`, `atrim`) ; les 8 autres (`crop`, `format`, `hflip`, `null`, `rotate`,
  `transpose`, `trim`, `vflip`) sont imposés par la ligne `ffmpeg_select` de configure dès que
  l'outil `ffmpeg` est compilé.

Sont désactivés : le réseau, libavdevice, libswscale, ffplay, la documentation, toute
bibliothèque détectée automatiquement (AudioToolbox, VideoToolbox, SecureTransport, iconv…) et
les informations de débogage.

## Limites connues

Aucun protocole réseau : si yt-dlp confie lui-même un téléchargement à ffmpeg (flux en direct HLS
ou DASH, option `--downloader ffmpeg`), l'appel échoue. Les arguments de l'application ne le
demandent pas, et les médias à la demande (fichier direct, HLS, DASH) passent par le téléchargeur
interne de yt-dlp.

Aucun décodeur vidéo et aucun encodeur hormis AAC et PCM : une option de yt-dlp qui réencode la
vidéo ou convertit une miniature (`--embed-thumbnail`, `--convert-thumbnails`, `--recode-video`)
échoue. L'application ne les passe pas, mais elle ne passe pas non plus `--ignore-config` : un
fichier de configuration personnel de yt-dlp qui les active ferait échouer l'import.

Formats audio sans décodeur dans cette compilation : AC-4, MPEG-H 3D Audio et LC3 (FFmpeg n'en a
pas de décodeur natif), codec2 (bibliothèque externe), ainsi que les formats de jeux et de
consoles dont le démultiplexeur n'est pas compilé.

## Licence et obligations de distribution

FFmpeg est distribué sous LGPL v2.1 ou ultérieure ; quelques parties optionnelles sont sous GPL et
ne sont compilées qu'avec `--enable-gpl` (`LICENSE.md` de l'archive). Cette compilation n'en
contient aucune : configure annonce « License: LGPL version 2.1 or later », `ffmpeg -L` affiche
la LGPL v2.1 ou ultérieure, et les neuf décodeurs marqués `lgpl_gpl` dans configure, compilés
seulement avec `--enable-gpl`, sont exclus. `LICENSE.md` exige de créditer l'Independent JPEG
Group quand on ne distribue que des exécutables contenant `jfdctfst.c`, `jfdctint_template.c` ou
`jrevdct.c` ; aucun de ces fichiers n'est lié dans les binaires, ce que le script vérifie à chaque
construction.

`LICENSE.md` ajoute que « some other files have MIT/X11/BSD-style licenses ». Plusieurs de ces
fichiers sont liés dans les deux exécutables : leurs symboles figurent dans `ffmpeg_g` et
`ffprobe_g` (relevé par `nm`, croisé avec les fichiers de dépendances `.d` du compilateur) :

- licence MIT : le démultiplexeur Ogg (`libavformat/oggdec.c`, `oggdec.h`, `oggparseogm.c`,
  `oggparsespeex.c`, `oggparsetheora.c`, `oggparsevorbis.c`), le décodeur Nellymoser
  (`libavcodec/nellymoser.c`, `nellymoser.h`, `nellymoserdec.c`) et `libavutil/avsscanf.c`, repris
  de musl ;
- licence BSD à trois clauses : le décodeur Speex (`libavcodec/speexdec.c`, `speexdata.h`, Xiph.org
  Foundation et autres), le décodeur iLBC (`libavcodec/ilbcdec.c`, `ilbcdata.h`, auteurs du projet
  WebRTC), le code en virgule fixe de MIPS Technologies (`libavutil/fixed_dsp.c`, `fixed_dsp.h`,
  `softfloat_tables.h`, `libavcodec/aacsbr_fixed.c`, `ac3dec_fixed.c`) et `libavutil/uuid.c`
  (Theodore Ts'o) ;
- licence de type ISC : le décodeur Interplay ACM (`libavcodec/interplayacm.c`).

Ces trois licences exigent que l'avis de droit d'auteur, les conditions et la clause de
non-garantie accompagnent aussi la forme binaire : « shall be included in all copies or
substantial portions of the Software » (MIT), « Redistributions in binary form must reproduce the
above copyright notice, this list of conditions and the following disclaimer in the documentation
and/or other materials provided with the distribution » (BSD), « appear in all copies » (ISC). Le
texte exact de chaque en-tête doit donc figurer dans l'avis de FFmpeg livré avec l'application, à
côté de la LGPL. Deux autres fichiers portent un avis permissif sans rien imposer ici : le code
repris de dav1d dans `libavcodec/aom_film_grain_template.c` n'est pas lié (seules les fonctions
LGPL de `aom_film_grain.c` le sont), et la licence Boost de `av_bessel_i0`
(`libavutil/mathematics.c`) dispense expressément le code objet. Retirer ou ajouter un composant
change cette liste : elle se refait de la même façon.

Transcriber lance ffmpeg et ffprobe comme des programmes distincts et ne se lie à aucune
bibliothèque de FFmpeg. Les deux exécutables, eux, contiennent ces bibliothèques : ce sont des
œuvres fondées sur la bibliothèque au sens de l'article 0 de la LGPL v2.1. L'article 2 précise que
la simple agrégation d'une autre œuvre avec la bibliothèque sur un même support de distribution
ne place pas cette autre œuvre sous la licence.

Distribuer les binaires impose, d'après `COPYING.LGPLv2.1` :

1. de conserver les mentions de droit d'auteur et d'absence de garantie, et de fournir une copie
   de la licence avec les binaires (article 1, que l'article 4 applique à la forme exécutable) ;
2. de les accompagner du code source complet correspondant (article 4), qui comprend selon
   l'article 0 « the scripts used to control compilation and installation of the library ». Quand
   la distribution consiste à offrir l'accès à un emplacement, offrir l'accès aux sources depuis
   le même emplacement suffit.

La liste de contrôle de https://ffmpeg.org/legal.html ajoute, entre autres : publier les sources
même sans modification, et exactement celles des binaires ; joindre un `changes.diff` en cas de
modification ; expliquer la compilation (ligne de configuration) dans un fichier texte à la racine
des sources ; héberger les sources sur le même serveur que le binaire ; écrire sur chaque page qui
propose le téléchargement « This software uses code of FFmpeg licensed under the LGPLv2.1 and its
source can be downloaded here » avec le lien vers les sources ; mentionner « This software uses
libraries from the FFmpeg project under the LGPLv2.1 » dans la fenêtre « À propos » ; mentionner
FFmpeg et la LGPL v2.1 dans le contrat de licence, sans interdire la rétro-ingénierie ; ne pas
écorcher le nom FFmpeg ni renommer ses binaires de façon trompeuse. Le point sur la liaison
dynamique concerne les programmes liés aux bibliothèques, ce qui n'est pas le cas ici.

Mise en œuvre proposée pour Transcriber :

1. Dans le bundle, `COPYING.LGPLv2.1` et un avis court (FFmpeg 9.0.2, « Copyright (c) 2000-2026
   the FFmpeg developers », LGPL v2.1 ou ultérieure, adresse des sources), suivi des avis MIT, BSD
   et ISC des fichiers listés plus haut, recopiés de leurs en-têtes, dans le dossier des licences
   de l'application (`Contents/Resources/Licenses/`).
2. Dans l'application, la phrase de la fenêtre « À propos » citée ci-dessus, traduite avec le
   reste de l'interface.
3. Sur chaque version publiée dans https://github.com/charlie404/transcriber-releases/releases,
   endroit d'où Sparkle et la page de téléchargement servent l'application, joindre l'archive
   `ffmpeg-9.0.2.tar.xz` telle que publiée par ffmpeg.org avec sa signature `.asc`,
   `Scripts/build_ffmpeg.sh` et ce `README.md`, qui porte la ligne de configuration. Les joindre à
   chaque version, même quand FFmpeg n'a pas changé, garde les sources au même endroit que chaque
   binaire encore téléchargeable. Le script imprime en fin de construction le chemin de ces
   fichiers.
4. Dans les notes de version et le README de ce dépôt public, la phrase de la page de
   téléchargement citée ci-dessus, avec le lien vers la version.
5. Les sources ne sont pas modifiées : il n'y a pas de `changes.diff` à joindre tant qu'aucun
   correctif n'est appliqué. Pour suivre la liste de contrôle à la lettre sur le fichier
   d'explication à la racine des sources, une archive des sources décompressées augmentée de ce
   `README.md` peut remplacer l'archive d'origine ; garder celle-ci a l'avantage que sa signature
   reste vérifiable.

La même page légale rappelle que certains formats peuvent être couverts par des brevets selon les
pays ; ce point relève de l'éditeur et n'est pas tranché ici.

## Intégration dans l'application

`FFmpegTool.executableURL` cherche `ffmpeg` dans `Contents/MacOS`, puis dans
`Contents/Resources/bin`. yt-dlp reçoit le dossier de ffmpeg et y cherche aussi ffprobe : les deux
exécutables doivent rester côte à côte.

Pour la notarisation, chaque exécutable doit porter la signature Developer ID de l'équipe
7WQ87W86NJ avec le runtime durci et un horodatage, apposée avant celle de l'application :

```bash
codesign --force --options runtime --timestamp --sign "$IDENTITE_DEVELOPER_ID" ffmpeg ffprobe
```

Aucun droit (entitlement) n'est nécessaire : les deux binaires signés avec `--options runtime`
sondent et décodent normalement. Le projet Xcode étant généré, la copie et la signature se
déclarent dans `project.yml`.
