# Les sons fournis avec l'app

L'app contient un seul jeu de sons enregistrés, PERC (16 sons). Tout le reste est calculé en direct par le firmware (GPL v3).
Les 16 sons sont dans le domaine public (CC0 1.0) : on peut les copier, les modifier et les diffuser, y compris dans un morceau vendu.

| Sons | Origine | Licence |
| --- | --- | --- |
| Grosse caisse, caisse claire, charleys fermé et ouvert, clap, toms grave et aigu, rim, cloche, crash, ride | Hügelton Sample Pack, par Leo Kuroshita (Hügelton Instruments), synthétisés par `gen_waves.py` | CC0 1.0 depuis le 16 octobre 2026 |
| Tambourin, shaker, conga, claves, wood-block | VCSL, par Versilian Studios (Sam Gossner) | CC0 1.0 |

## Pourquoi `LICENSING.md` dit autre chose

Hortator drum-v1.0.1, copié ici sans modification, reprend un ancien texte de Felucca : les sons de `gen_waves.py` y sont « all rights reserved », avec des termes « à publier plus tard ».
L'auteur les a publiés le 16 octobre 2026, dans [Felucca, commit 5738617](https://github.com/hugelton/Felucca/commit/5738617968a22b5d4c0d3470cfcc95559052f446) : le script « and every sound it makes » sont versés au domaine public sous CC0 1.0.

## Vérifié le 31 décembre 2026

- Le `gen_waves.py` libéré et celui copié ici ne diffèrent que par la mention de licence et des commentaires. Leurs sons sont identiques, octet pour octet.
- Le jeu PERC entier, refait avec le script libéré, est identique à `Sources/CHortator/upstream/gen/felucca_samples.h`
  (SHA-256 : `63eb6fa50070d9bc2648a37b538306e7975cf57ce5866968e42378be83b9adc1`).

À refaire si on change de version du firmware.

Texte de la licence : <https://creativecommons.org/publicdomain/zero/1.0/>
