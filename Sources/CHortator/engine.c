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

/* ---- les jeux de samples USR1..3, ce que fait editor_sample.c sur la machine (absent du simulateur) */
/* les voix du jeu s'arrêtent au bloc suivant : ses zones n'ont plus de son. L'écriture vient après. */
void eng_sample_silence(uint32_t k)
{
    uint32_t i;
    usr_nz[k] = 0;
    for (i = 0; i < 16u; i++)
        usr_zone[k][i].n = 0;
    smp_user_gen++;
}
/* img : en-tête (512 octets) et données ; n 0 : vider. Vrai si la machine peut le jouer (ou s'il est vide). */
int eng_sample_write(uint32_t k, const uint8_t *img, uint32_t n)
{
    uint32_t base = SMP_USER_BASE + k * SMP_USER_SIZE, off;
    if (n > smp_user_size(k) || (k == 1u && var_blocked) || (k == 2u && lk_blocked)) {
        smp_user_scan(k);
        return 0;
    }
    for (off = 0; off < smp_user_size(k); off += 4096u)
        st_erase(base + off);
    if (n)
        st_prog(base, img, n);
    smp_user_scan(k);
    smp_slots_sync();
    ui.force = 1;
    return !n || usr_nz[k] != 0u;
}
/* la piste choisie joue le sample slot du jeu USR k : le modèle SAMPLE, son SET et son SLOT */
void eng_sample_assign(uint32_t k, uint32_t slot)
{
    uint32_t i;
    if ((uint32_t)TSEL->p[P_MODEL] % NMODELS != DM_SMPL) {     /* réglages neutres : le son tel qu'on l'a écouté */
        drum_set_model(TSEL, DM_SMPL);
        for (i = 0; i < 8u; i++)
            TSEL->p[P_E0 + i] = DMODELS[DM_SMPL].edit[i].def;
        senv_put(TSEL->p, 0);
    }
    TSEL->p[P_E4] = (int16_t)(SMP_NSETS + k);
    TSEL->p[P_E5] = (int16_t)SMP_SLOT_V(slot);
    TSEL->pre_ed = 1;
    motion_rebase(song.sel);
    ui_message("SAMPLE ON TRACK");
    ui.force = 1;
}
uint32_t eng_track(void) { return song.sel; }
