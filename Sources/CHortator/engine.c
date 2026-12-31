/* SPDX-License-Identifier: GPL-3.0-only */
/* Le firmware Hortator d'origine, d'un seul tenant (comme son simulateur web), et ce que l'app doit y lire. */
#include "version.h"
#include "upstream/tests/sim_core.c"

/* bits 0..3 : projets A..D modifiés et pas enregistrés ; bit 4 : motif joué hors de tout projet */
uint32_t eng_unsaved(void)
{
    uint32_t s, m = 0;
    for (s = 0; s < 4u; s++)
        m |= slot_dirty(s) ? 1u << s : 0u;
    return proj_loaded() < 0 ? m | 16u : m;
}
int32_t eng_loaded(void) { return proj_loaded(); }
/* enregistre le projet chargé ; le firmware refuse pendant la lecture (STOP TO SAVE) */
void eng_save(void)
{
    if (proj_loaded() >= 0)
        project_save((uint32_t)proj_loaded());
}
const char *eng_version(void) { return FELUCCA_VERSION; }

/* ---- MIDI : l'app joue le rôle du port USB de la machine (CLK USB suit donc l'horloge reçue par le Mac) */
int eng_midi_room(void) { return MQ - (mi_w - mi_r) > 8u; }
/* age : depuis combien d'échantillons le message est arrivé. L'horodatage du firmware avance par demi-bloc (6 ms) ;
 * l'instant réel d'arrivée garde le tempo stable. Jamais dans le futur : midi_clock_advance compte sans signe. */
void eng_midi(uint32_t pkt, uint32_t age)
{
    uint32_t w = mi_w, ms;
    uint64_t at = sim_samples - (HALF_FRAMES - sim_pos);
    midi_in_event(pkt);
    if (mi_w == w)
        return;
    at = at > age ? at - age : 0;
    ms = (uint32_t)(at * 1000u / FS) + sim_ms_skew;
    if ((int32_t)(fm1_ms - ms) >= 0)
        midi_in_ms[w % MQ] = ms;
}
void eng_clock(int on) { song.g[G_CLOCK] = on ? 1 : 0; ui.force = 1; }
uint32_t eng_clock_source(void) { return (uint32_t)song.g[G_CLOCK]; }
uint32_t eng_bpm(void) { return (uint32_t)song.g[G_BPM]; }
