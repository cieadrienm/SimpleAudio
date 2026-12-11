Changelog
=========

The version is `VERSION` in `Scripts/bundle.sh`; each release is tagged `vX.Y.Z` in git.

À venir
-------

- **Robustesse `SimpleUpdater`, packaging & `UpdateSheet` (Passe 4)** :
  - Suppression du deadlock de tube > 64 Ko et du risque de crash `try? proc.run()` suivi de `waitUntilExit()` dans `SimpleUpdater` (drainage stderr avant `waitUntilExit()`, stdout redirigé vers `FileHandle.nullDevice`).
  - Élimination du risque d’imbrication `lproj` lors d’un build incrémental dans `Scripts/bundle.sh`.
  - Ajout de la fermeture `Esc` (`.cancelAction`), des libellés d’accessibilité (`.accessibilityLabel`) et des chiffres tabulaires dans `UpdateSheet`.
- **Fiabilité moteur, DSP & longévité (Passe 3)** :
  - Lecture en boucle sans coupure ni fuite au-delà de `loopEnd` (`RenderPlan.renderLoopAware` découpant le buffer audio à l’échantillon près), et suppression de l’allocation/filtrage par échantillon dans le callback temps réel.
  - Export asynchrone hors fil principal dans `ExportSheet` avec barre de progression, annulation (`Task.cancel()`) et transmission du nombre de canaux / normalisation pour les Stems.
  - Correction de l’export natif Core Audio FLAC (`interleaved: false`), respect de la résolution binaire en CAF (16/24/32f), écriture PCM par blocs de 65 536 échantillons, et drainage concurrent stderr + timeout/annulation pour le repli `ffmpeg` (zéro deadlock de tube 64 Ko).
  - Filtre de pondération K ITU-R BS.1770-4 exact à toutes fréquences d’échantillonnage (44,1 / 48 / 96 kHz via transformée bilinéaire), bornage des régions de silence à `fileDuration` et protection `NaN`/`±Inf` sur `nearestZeroCrossing` et `AudioClip` (y compris fondus chevauchants au décodage JSON).
  - Durcissement `MIDIFileCodec` : arrêt sur fin de piste (`0x2F`), priorité du dernier changement de tempo à même tick, support exact de la division temporelle SMPTE, gestion des octets System Common (`0xF1`–`0xF6`) et protection contre les débordements VLQ.
  - Cache `PCMStore` borné par budget mémoire LRU (512 Mo) + purge au changement de projet (`retainOnly`), annulation propre dans `WaveformCache`, et libération du moniteur clavier `NSEvent` + animations `CADisplayLink` à la fermeture.
- **Ergonomie, lisibilité & accessibilité (Passe 3)** :
  - Règle temporelle à deux niveaux : les capsules de marqueurs ne masquent plus les repères temps/mesures (`0:02 · M2`, `M3`…).
  - Chiffres tabulaires (`.monospacedDigit()`) généralisés sur toutes les valeurs numériques, formatage homogène des fréquences (`48 000 Hz`), libellés d’accessibilité (`.accessibilityLabel`) et états de survol sur tous les boutons icônes et réglages.
  - Fenêtre *À propos* : date de build propre hors bundle et boutons de pied de page sans troncature (`Mises à jour…`).

- **Corrections moteur & édition** :
  - Prise en compte réelle du panoramique individuel de chaque clip (`AudioClip.pan`) dans le moteur temps réel (`RenderPlan`) et lors de l’export hors-ligne.
  - Prise en compte de `playbackRate` et des cibles personnalisées `targetPeakDB` / `targetLUFS` dans `AudioExporter.renderMixdown`.
  - Correction du rognage à la souris sur les clips inversés (`reversed`) et de la suppression sur plage avec plusieurs clips chevauchants (`deleteRange`).
  - Correction de `Couper` (`⌘X`) sur une plage vide afin de ne pas supprimer la sélection lorsque le presse-papiers contient une copie précédente.
  - Correction de la numérotation musicale des mesures sur la règle (`M2`, `M2.3`, `M3`… par plancher au lieu d’un arrondi provoquant des doublons).
  - Raccordement effectif du retour OSC UDP (`sendFeedbackIfEnabled`, ~30 Hz) lorsque l’option est activée dans Réglages.
  - Garde-fou clavier complet : aucune interception lorsque la feuille de mises à jour ou une fenêtre secondaire (Réglages) est active, et ajout du raccourci `⌘.` (Stop).
- **Durcissement & mise en page compacte (Passe 2)** :
  - Remplacement de `CommandGroup(replacing: .pasteboard)` par `CommandGroup(after: .pasteboard)` + actions AppKit `cut`/`copy`/`paste`/`selectAll` sur `TimelineView` afin de préserver les raccourcis `⌘X`/`⌘C`/`⌘V`/`⌘A` natifs dans tous les champs texte.
  - Mise à jour atomique dans `SimpleUpdater` (`$STAGED` + `$BACKUP` avec restauration en cas d’échec, variables d’environnement sans interpolation shell) et comparaison SemVer 2.0 avec pré-versions (`1.0.0 > 1.0.0-beta.1`).
  - Sécurisation `NaN`/`±Inf` dans `OSCArgument`, `AudioPCMData.sample(at:)` et `Waveform.values(at:window:)`, et ajout des timeouts 5 s (`SO_RCVTIMEO`/`SO_SNDTIMEO`), boucles `EINTR` et validation JSON dans `HTTPServer`.
  - Adaptation responsive de la barre d’outils `TransportView` (`ViewThatFits`) pour un affichage sans débordement en fenêtre compacte `1024×680` (`--view compact`).
- **Interface & conformité famille Simple** :
  - Fenêtre *À propos* harmonisée (section *Points forts*, lien cliquable `cie Adrien M (adrien-m.net)`, mention GPL v3+ et zéro télémétrie, badge `↑ MAJ` ambre, date de build).
  - Barre d’état alignée (`? aide`, `⌘/ raccourcis`, version, puis `↑ MAJ`), réglages réordonnés avec note de confidentialité explicite, repères `L`/`R` sur le vumètre stéréo, info-bulles complètes avec raccourcis, et formulation impersonnelle + typographie française dans l’Aide, les Raccourcis et les Mises à jour.
  - Drapeaux CLI `--help` bilingue et `--snapshot <png> --view <main|about|help|shortcuts|settings|export|welcome>`.

0.9.0 — 2026-10-20
------------------

Première version numérotée.

- Éditeur audio multipiste natif macOS ultra-léger (~3,4 Mo), dans la lignée visuelle de Montage et OSCScore.
- Formes d’onde Peak + RMS multi-résolution accélérées par vDSP, affichage stéréo L/R séparé et minimap globale interactive.
- Montage non destructif : découpe (B / S), sélection de plage temporelle (I / O ou ⇧-glisser), copier-coller, rognage, glissement source (⌥-glisser) et 4 courbes de fondu (Cosinus, Linéaire, Exponentiel, Logarithmique).
- Touche `Z` pour basculer entre la vue d’ensemble du projet entier et un zoom centré sur la tête de lecture (ou la plage sélectionnée).
- Moteur de lecture temps réel `AVAudioEngine` sans allocation sur le thread audio, normalisation Peak (-0.1 dBFS) et EBU R128 (-14 LUFS), élagage des silences et inversion du sens de lecture.
- Export multi-format (WAV 16/24/32-bit float, AIFF, CAF, M4A AAC, ALAC, FLAC, MP3) et export par pistes séparées (stems).
- Contrôle temps réel par OSC (UDP `:9110`), API HTTP locale (`127.0.0.1:17910/v1`) et serveur MCP intégré (`simpleaudio-mcp`).
- Fenêtres natives À propos, Aide (⌘?) et Raccourcis clavier (⌘/).
