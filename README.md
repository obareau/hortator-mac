# Hortator pour Mac

La boîte à rythmes [Hortator](https://github.com/deadactive/hortator) (firmware du M-VAVE FM-1, par DEADACTIVE) en app macOS native.
Portage non officiel, sans lien avec DEADACTIVE, Hügelton Instruments ni M-VAVE. Le firmware d'origine est compilé tel quel : mêmes sons, mêmes écrans, mêmes projets.

![La machine](docs/hortator.png)

macOS 12.3 ou plus récent. Aucune dépendance, aucune page web : AppKit, Core Audio et le C d'origine.

## Installer

Télécharger le zip de la [dernière version](https://github.com/obareau/hortator-mac/releases/latest), le décompresser et glisser **Hortator.app** dans Applications. Apple Silicon ou Intel.

L'app est signée « ad hoc », sans notarisation Apple : macOS bloque la première ouverture. Essayer de l'ouvrir une fois, puis aller dans Réglages Système → Confidentialité et sécurité → **Ouvrir quand même**. Sous macOS 12 à 14, clic droit → **Ouvrir** suffit.

## Jouer

| Geste | Effet |
| --- | --- |
| Clic, ou les touches affichées sur la machine | jouer, appuyer ; tenir pour les fonctions « tenir » |
| Glisser vers le haut ou le bas, molette, flèches haut et bas | tourner le bouton |
| Clic droit | garder un bouton enfoncé, pour les combinaisons ; un clic le relâche |
| Espace, Entrée, Échap | PLAY, REC, HOME |
| ⌘S | enregistrer le projet en cours (à l'arrêt, comme sur la machine) |
| IN et OUT, sur la façade | choisir ce qui joue la machine en MIDI, et ce qu'elle joue |
| SORTIE, sur la façade ou dans le menu | choisir la carte son ; le choix est gardé, et le son sort sur ses voies 1 et 2 |
| ⌘L | les pas en grand, et retour |
| ⌘K | montrer ou cacher les repères du clavier |

Survoler une commande affiche ce qu'elle fait. Le [manuel d'origine](https://github.com/deadactive/hortator#readme) vaut pour tout le reste.

Au premier lancement, quatre projets de démonstration occupent les emplacements A à D.
Tout est gardé dans `~/Library/Application Support/Hortator/memoire.bin`, l'image de la mémoire flash de la machine.

## Les pas en grand

![Les pas](docs/pas.png)

La languette **LES PAS EN GRAND** (ou ⌘L) retourne la machine : au dos, les huit pistes et leurs pas, modifiables pendant la lecture. Le clavier joue toujours la machine.

- **Clic** : allumer ou éteindre un pas. **Glisser** : peindre toute une ligne. **Clic droit** ou majuscule-clic : accent. **⌘Z** annule, un geste à la fois.
- Les touches du haut choisissent ce que la souris règle : **NOTE**, **CHANCE** (probabilité, 1-SHOT, 1/2 à 8/8, FILL) et **ROULÉ** (1 à 4 frappes) se tirent en hauteur, **DÉCALÉ** de côté ; **LIÉ** fait glisser ou tenir les notes d'une piste ACID. Clic droit : valeur d'origine.
- Lire une touche : hauteur orange, la chance ; bandeau crème, l'accent ; fentes, les frappes ; trait crème en bas, le décalage ; point crème, des réglages verrouillés sur ce pas.
- La **poignée crème** au bout d'une piste règle sa longueur, de 1 à 64 pas ; à côté du nom, M coupe, S isole, et la durée du pas se choisit. Clic droit sur le nom : copier, coller, vider (sans les verrous de réglage).
- En bas : PLAY, les huit variations, et la page de pas affichée, ou les 64 d'un coup.

Une piste qui suit Grids se montre sans se modifier ; pendant une SONG, rien ne se modifie, comme sur la machine.

## Garder ses projets

![Les projets](docs/projets.png)

La machine tient quatre projets. L'onglet **PROJETS** en garde autant qu'on veut, un fichier `.hortator` chacun, dans `~/Musique/Hortator/Projets`.

- **GARDER** (ou ⇧⌘S) écrit le projet tel qu'on l'entend, modifications comprises, avec les samples USR qu'il utilise.
- **Double-clic** sur une disquette : l'ouvrir dans l'emplacement choisi. La **glisser** sur A, B, C ou D l'ouvre là. Un fichier se glisse aussi depuis le Finder, ou s'y ouvre d'un double-clic.
- L'app prévient avant de remplacer un projet qui n'est gardé nulle part, ou des samples différents : les jeux USR sont communs aux quatre emplacements. **⌘Z** rend l'emplacement et les samples d'avant.
- Point orange : le projet chargé. Anneau : des modifications pas encore enregistrées sur la machine.

Le fichier est celui de l'éditeur web de Hortator (`hortator-project`), avec les samples en plus. Un `.json` de cet éditeur s'ouvre aussi. Les presets utilisateur n'y sont pas : le projet garde les réglages de chaque piste, pas la banque.

## Enregistrer une prise

La touche **PRISE**, sous la machine (ou ⌘R), écrit ce que joue la machine dans un WAV stéréo 24 bits à 44,1 kHz, rangé dans `~/Musique/Hortator`.
Elle attend le premier son ou PLAY : la prise commence net, sans blanc à couper. Un second appui l'arrête.

Les prises se rangent à côté : un clic les écoute, un glisser les envoie dans Logic ou le Finder, un clic droit les renomme ou les met à la corbeille.
Le son est pris à la sortie de la machine, donc après son bouton MASTER. Quitter en pleine prise la garde.

### Piste par piste

L'inverseur **MIX / PISTES** sous la touche (ou ⇧⌘R) se règle avant la prise. Sur PISTES, la prise garde son mix et range à côté, dans un dossier « … pistes », un WAV stéréo par piste entendue et un pour les effets partagés (chorus, delay, réverbe).
Tous commencent au même échantillon et ont la même longueur. Sur l'étagère, le petit tiroir noir de la prise les contient : le glisser les envoie tous d'un coup, le reste de l'étiquette ne donne que le mix.

Chaque piste est prise après ses propres effets, sa coupure, son LEVEL et son PAN. Remises ensemble à niveau égal, elles refont le mix, sauf ce que la machine n'applique qu'à la somme : limiteur et saturation de sortie, SPEAKER EQ, effets PERFORM et métronome.
Une piste sans limiteur peut dépasser le maximum d'un WAV avec MASTER à fond : l'app le dit, il suffit de baisser MASTER.

## Ses propres samples

L'onglet **SAMPLES**, sous la machine, ouvre les trois jeux USR1 à USR3 du firmware, de 16 sons chacun.
Glisser des fichiers (WAV, AIFF, MP3, M4A…) n'importe où sur la fenêtre les ajoute au jeu affiché ; sur une cartouche, à ce jeu-là ; un seul fichier sur une case pleine la remplace. Une prise se glisse aussi, en passant par l'onglet.

- **Clic** : écouter le son tel que la machine le joue. **Double-clic** : le mettre sur la piste choisie. **Clic droit** : renommer, déplacer, alléger, retirer. **⌘Z** annule.
- Chaque son est passé en mono, ses silences coupés, son volume poussé au maximum, puis codé en 4 bits comme sur la machine.
- La place est celle du FM-1 : 80 Ko pour USR1, 48 Ko pour USR2 et USR3, soit environ 3,6 s et 2,2 s en pleine qualité. Un lot trop gros est ramené à 32, 22, 16 ou 11 kHz ; déposer les sons d'un même kit ensemble les répartit au mieux.

### Découper une boucle

![L'établi](docs/etabli.png)

Un seul fichier déposé, d'au moins une seconde et avec plusieurs coups, s'ouvre sur l'établi (sinon : clic droit sur une case, « Découper… »).

- **COUPS** coupe sur les frappes, le bouton rond règle la sensibilité ; **TEMPS** coupe à chaque 1/4, 1/8 ou 1/16 ; **ÉGAL** fait 2 à 16 tranches.
- Sur l'onde : un clic écoute une tranche, un glisser déplace une coupe, un double-clic en ajoute ou en enlève une.
- Le tempo est trouvé tout seul. S'il est au double ou à la moitié : ÷2 et ×2.
- **RANGER** met une tranche par case. **REJOUER** les range et remplace le motif de la piste choisie par la boucle (modèle SAMPL, PLAY sur CHOP), écarts à la grille compris. ⌘Z rend le motif et le jeu d'avant. **ENTIER** ne découpe pas.
- Un jeu contient 16 tranches : d'une boucle plus longue, seules les premières entrent, et le motif s'arrête à la mesure. Le tempo du projet n'est pas changé.

Les jeux sont communs aux quatre projets. Sur la machine : modèle SAMPL, SET sur USR1 à USR3, puis SLOT.

## MIDI

Deux prises sur la façade, **IN** et **OUT** (ou le menu MIDI). Chacune s'allume à chaque message. Un port virtuel « Hortator » est toujours ouvert dans les deux sens, pour les autres apps.

### Recevoir

**IN** choisit l'entrée : toutes, une seule, ou aucune.

- **Notes** : canal 10 par défaut, une note par piste (NOTE de chaque piste, à partir de 36 pour la grosse caisse). GLO > SYSTEM > ROUT change la règle : `SEL` joue la piste choisie en hauteur, `TRACK` donne un canal par piste, de 1 à 8.
- **Horloge** : « Suivre l'horloge MIDI » dans le même menu, ou GLO > CLK sur `USB`. Ce réglage appartient au projet. Si plusieurs appareils envoient une horloge, le premier garde la main.
- **MIDI LEARN** : tenir GLO et toucher sol 4 (la touche `:` en AZERTY), relâcher, tourner un réglage de la machine, puis bouger la commande du contrôleur. OCT+ termine.

### Envoyer

**OUT** choisit l'appareil à piloter ; sans choix, seul le port virtuel « Hortator » envoie (dans Logic : une piste MIDI externe, entrée « Hortator »).
Part tout ce qu'on entend : pas, touches, Grids, roulés. Une piste coupée se tait aussi en MIDI. Les notes jouées par du MIDI reçu ne repartent pas, pour ne pas boucler.

- **Batterie** : une note par piste (son réglage NOTE) sur le canal 10 ; une piste ACID joue ses vraies notes sur le canal de son numéro.
- **Un canal par piste** : pistes 1 à 8 sur les canaux 1 à 8, do 4 pour un pas sans note, la hauteur du pas sinon.
- **Durées** : celles d'ACID sont les vraies, glissés et tenus compris (un glissé enchaîne les deux notes sans trou). Ailleurs, un demi-pas, ou le temps que la touche est tenue.
- **Envoyer aussi l'horloge** : Start, 24 tops par temps, Stop. C'est GLO > SYNC sur la machine ; ce réglage appartient au projet.

Chaque message porte l'heure où la frappe sort de la carte son. Pour jouer seulement les synthés, baisser le LEVEL des pistes ou MASTER.
Envoyer vers un bus IAC l'enlève de « Toutes les entrées », sinon chaque frappe reviendrait.

## Pas encore là

Bluetooth et audio USB de la vraie machine.

## Construire

```bash
bash build_app.sh --install
```

Les Command Line Tools suffisent. Vérification sans fenêtre ni son : `build/Hortator.app/Contents/MacOS/Hortator --selftest` ; `--selftest-sorties` ouvre chaque carte son, en muet ; `--selftest-midi` fait un aller-retour par CoreMIDI, en muet ; `--selftest-midi-sortie` compare les notes envoyées au son, à l'échantillon près, puis mesure leur arrivée ; `--selftest-prises` compare une prise à la sortie, échantillon par échantillon, et la somme des pistes au mix ; `--selftest-samples` importe des sons fabriqués et les fait jouer par le firmware ; `--selftest-decoupe` découpe une boucle connue et vérifie que la machine la rejoue à la milliseconde ; `--selftest-projets` garde, ouvre et annule, et compare le son à l'échantillon près ; `--selftest-pas` édite les pas à la souris (simulée) et les relit dans la machine.
Essai muet : `HORTATOR_MUTE=1` ; autre dossier de mémoire : `HORTATOR_SUPPORT=<dossier>`.

- `Sources/CHortator/upstream/` : copie non modifiée du firmware (voir `ORIGINE.txt`) et ses tables générées. Pour changer de version : `bash scripts/maj_amont.sh drum-vX.Y.Z`.
- `Sources/CHortator/engine.c`, `bridge.c` : le pont. Le firmware vit dans le fil audio, l'app lui parle par une file et lit des copies.
- `Sources/Hortator/` : l'app.

## Licence et modifications

Version modifiée de Hortator, faite en décembre 2026 : le firmware est intact, l'app Mac autour est nouvelle.

GPL v3 (`LICENSE`), comme Hortator et [Felucca](https://github.com/hugelton/Felucca) de Leo Kuroshita, dont il est issu.
Les autres composants sont listés dans `Sources/CHortator/upstream/LICENSING.md`.

Les sons du jeu PERC sont libres (CC0 1.0) : l'origine et la preuve sont dans [`SONS.md`](SONS.md). La mention « all rights reserved » de `LICENSING.md` est antérieure à leur libération par l'auteur ; ce fichier est une copie, laissée telle quelle.
La photo de la façade d'origine n'est pas reprise : la machine est redessinée.
