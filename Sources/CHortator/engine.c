/* SPDX-License-Identifier: GPL-3.0-only */
/* Le firmware Hortator d'origine, d'un seul tenant (comme son simulateur web), et ce que l'app doit y lire. */
#include "version.h"
/* Le firmware n'envoie en MIDI que les touches et l'horloge ; ses pas, jamais. Ces macros doublent l'appel où une voix
 * démarre (ou glisse), sans toucher à ses sources : elles ne prennent que sur un appel, pas sur le champ du même nom.
 * Et l'appel sans argument de keyboard_block / midi_block, pas leur définition (void), dit d'où vient une frappe. */
struct track;
static struct track *eng_hit(struct track *t, const void *voice, int glide);
static void eng_keys_begin(void), eng_keys_end(void), eng_midi_begin(void), eng_midi_end(void);
#define trigger(t, v) trigger(eng_hit((t), (v), 0), (v))
#define glide(t, v) glide(eng_hit((t), (v), 1), (v))
#define keyboard_block(x) KB_##x
#define KB_void keyboard_block_(void)
#define KB_ (eng_keys_begin(), keyboard_block_(), eng_keys_end())
#define midi_block(x) MB_##x
#define MB_void midi_block_(void)
#define MB_ (eng_midi_begin(), midi_block_(), eng_midi_end())
/* Les pistes séparées. Le firmware sait les donner à l'USB (10 CH), mono et en 16 bits ; on prend sa place à ces deux
 * points, avec toute la précision et le PAN. Le dernier argument distingue l'appel (n) de la définition (uint32_t n),
 * qui garde un nom à elle et ne sert plus. */
#include <stdint.h>
static void eng_tap(uint32_t n, uint32_t k, const int32_t *b, int32_t lvl), eng_tap_wet(uint32_t n, const int32_t *w);
#define usb8_track_tap(k, b, l, n) TT_##n, k, b, l)
#define TT_uint32_t usb8_track_tap_(uint32_t
#define TT_n eng_tap(n
#define usb8_wet_tap(w, n) WT_##n, w)
#define WT_uint32_t usb8_wet_tap_(uint32_t
#define WT_n eng_tap_wet(n
#include "upstream/tests/sim_core.c"
#undef usb8_track_tap
#undef usb8_wet_tap
#undef trigger
#undef glide
#undef keyboard_block
#undef midi_block
#include "include/CHortator.h"
#include "out.h"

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

/* ---- la sortie MIDI. Une piste a au plus une note ouverte. L'heure est celle de l'échantillon où la frappe s'entend. */
static struct { uint8_t on, ch, note, key; uint32_t left; } mn[NTRK];     /* key : la touche qui la tient + 1 ; left : sinon, sa durée */
static eng_out_t mo_list[256];
static uint32_t mo_n, mo_mode, mo_phase, mo_new;       /* mo_phase : 1 touches, 2 MIDI reçu ; mo_new : pistes frappées par les touches */

static void mn_put(uint64_t at, uint32_t pkt)
{
    uint32_t i;
    if (mo_n == sizeof mo_list / sizeof *mo_list)
        return;
    /* dans l'ordre du temps ; à égalité l'horloge passe devant (Start avant la première note) */
    for (i = mo_n; i && (mo_list[i - 1u].at > at || (mo_list[i - 1u].at == at && (pkt & 15u) == 15u && (mo_list[i - 1u].packet & 15u) != 15u)); i--)
        mo_list[i] = mo_list[i - 1u];
    mo_list[i] = (eng_out_t){at, pkt};
    mo_n++;
}
static uint64_t mn_now(void) { return sim_samples + (felucca_dbg.in_audio ? mout.blk : 0u); }
static void mn_off(uint32_t k)
{
    if (mn[k].on)
        mn_put(mn_now(), 0x08u | (0x80u | mn[k].ch) << 8 | (uint32_t)mn[k].note << 16);
    mn[k].on = 0;
}
static struct track *eng_hit(struct track *t, const void *voice, int glide)
{
    uint32_t k = (uint32_t)(t - trk), old = 0, vel = ((const dvoice_t *)voice)->vel;
    int gated;
    if (t < trk || t >= trk + NTRK || !felucca_dbg.in_audio)       /* l'aperçu à l'écran, l'essai d'un preset */
        return t;
    if (mo_phase == 2u || trk_silent(t)) {                         /* le MIDI reçu ne repart pas : pas de boucle */
        mn_off(k);
        return t;
    }
    gated = trk_model(t)->gate != 0;
    if (glide && mn[k].on)
        old = 0x08u | (0x80u | mn[k].ch) << 8 | (uint32_t)mn[k].note << 16;
    else
        mn_off(k);
    mn[k].ch = (uint8_t)(mo_mode || gated ? k : drum_ch());
    mn[k].note = (uint8_t)(mo_mode || gated ? clamp(60 + t->nt, 0, 127) : t->p[P_NOTE] & 127);
    mn[k].on = 1;
    mn[k].key = 0;
    mn[k].left = div_period((uint32_t)t->p[P_SDIV], 0) / 2u;       /* un demi-pas ; la frappe suivante coupe avant */
    mn_put(mn_now(), 0x09u | (0x90u | mn[k].ch) << 8 | (uint32_t)mn[k].note << 16 | (vel ? vel & 127u : 1u) << 24);
    if (old && ((old >> 16) & 127u) != mn[k].note)                 /* glissé : la nouvelle d'abord, puis la fin de l'ancienne */
        mn_put(mn_now(), old);
    if (mo_phase == 1u)
        mo_new |= 1u << k;
    return t;
}
/* ---- les pistes séparées : T1..T8, puis le retour des effets (chorus, delay, réverbe). Au niveau du mix, avant le limiteur. */
static float tap[ENG_STEMS][2][ENG_TAP];
static uint64_t tap_at;
static uint32_t tap_seen, tap_usb;
static void tap_begin(void)
{
    uint32_t k;
    tap_at = mn_now();
    tap_seen = 1;
    for (k = 0; k < ENG_STEMS; k++) {
        memset(&tap[k][0][tap_at % ENG_TAP], 0, CTL * sizeof(float));
        memset(&tap[k][1][tap_at % ENG_TAP], 0, CTL * sizeof(float));
    }
    tap_usb = usb10;            /* ouvre les deux points, jusqu'au second, à la fin du même bloc */
    usb10 = 1;
}
static float tap_gain(void)     /* le MASTER du mix, puis Q15 -> la sortie (OUT_SHIFT) */
{
    return (float)(fx_usb_fixed ? MASTER_FULL : (int32_t)song.master_q12) * (1.0f / 4096.0f / 65536.0f);
}
static void eng_tap(uint32_t n, uint32_t k, const int32_t *b, int32_t lvl)
{
    int32_t pan = trk[k].p[P_PAN], gl = 4096 - (pan > 0 ? pan * 64 : 0), gr = 4096 + (pan < 0 ? pan * 64 : 0);
    float g = tap_gain() / 4096.0f, *l = &tap[k][0][tap_at % ENG_TAP], *r = &tap[k][1][tap_at % ENG_TAP];
    uint32_t i;
    for (i = 0; i < n; i++) {
        int32_t x = clamp(((b[i] >> 2) * lvl) >> 10, -524287, 524287);      /* le x de mix_part */
        l[i] = (float)x * (float)gl * g;
        r[i] = (float)x * (float)gr * g;
    }
}
static void eng_tap_wet(uint32_t n, const int32_t *w)
{
    float g = tap_gain(), *l = &tap[NTRK][0][tap_at % ENG_TAP], *r = &tap[NTRK][1][tap_at % ENG_TAP];
    static float tap_dc[ENG_STEMS][2];
    uint32_t i, k, s;
    for (i = 0; i < n; i++) {
        l[i] = ((float)w[i] + (dpp.side ? (float)dly_side[i] : 0.0f)) * g;
        r[i] = (float)w[i] * g;
    }
    usb10 = (uint8_t)tap_usb;
    /* le filtre anti-continu du mix (dc_block) est linéaire : passé sur chaque piste, leur somme le refait */
    for (k = 0; k < ENG_STEMS; k++)
        for (s = 0; s < 2u; s++) {
            float dc = tap_dc[k][s], *o = &tap[k][s][tap_at % ENG_TAP];
            for (i = 0; i < n; i++) {
                dc += (o[i] - dc) * (1.0f / 4096.0f);
                o[i] -= dc;
            }
            tap_dc[k][s] = dc > 1e-9f || dc < -1e-9f ? dc : 0.0f;
        }
}
const float *eng_stem(uint32_t k, uint32_t side) { return tap[k][side]; }

/* au début de chaque bloc : les notes finies au bloc d'avant */
static void eng_keys_begin(void)
{
    uint32_t k;
    tap_begin();
    for (k = 0; k < NTRK; k++) {
        const dvoice_t *v = &trk[k].v[0];
        if (!mn[k].on)
            continue;
        if (trk_model(&trk[k])->gate) {                            /* ACID : sa vraie durée, liaisons comprises */
            if (!v->active || !(v->x[2] & 1))
                mn_off(k);
        } else if (mn[k].key) {
            if (!((fm1_in.notes >> (mn[k].key - 1u)) & 1u))
                mn_off(k);
        } else if (mn[k].left <= CTL)
            mn_off(k);
        else
            mn[k].left -= CTL;
    }
    mo_phase = 1;
    mo_new = 0;
}
static void eng_keys_end(void)
{
    uint32_t k;
    for (k = 0; k < NTRK; k++)
        if ((mo_new >> k) & 1u)
            mn[k].key = (uint8_t)(song.seq_mode == 3u ? (kz.trk == k ? kz.key : 0u) : KEY_TRK_KEY[k] + 1u);
    mo_phase = 0;
}
static void eng_midi_begin(void) { mo_phase = 2; }
static void eng_midi_end(void) { mo_phase = 0; }
/* après chaque demi-tampon : l'horloge que le firmware a programmée (GLO SYNC), ramenée à l'échantillon */
static void eng_half(void)
{
    if (!tap_seen)              /* SAFE START : le firmware se tait, rien n'est passé par ici */
        memset(tap, 0, sizeof tap);
    tap_seen = 0;
    while (mout.r != mout.w) {
        uint32_t i = mout.r++ % MOUT_Q;
        uint64_t off = (((uint64_t)(mout.due[i] - mout.t0) << 16) + MOUT_TPS_Q16 / 2u) / MOUT_TPS_Q16;
        if (song.g[G_SYNC])
            mn_put(sim_samples - HALF_FRAMES + (off > HALF_FRAMES ? off - HALF_FRAMES : 0u), 0x0Fu | (uint32_t)mout.st[i] << 8);
    }
}
uint32_t eng_out(eng_out_t *o)
{
    uint32_t n = mo_n;
    sim_half_hook = eng_half;
    memcpy(o, mo_list, n * sizeof *o);
    mo_n = 0;
    return n;
}
uint64_t eng_position(void) { return sim_samples - (HALF_FRAMES - sim_pos); }     /* le prochain échantillon qui sortira */
void eng_out_mode(uint32_t m)
{
    uint32_t k;
    for (k = 0; k < NTRK; k++)
        mn_off(k);
    mo_mode = m;
}
void eng_send_clock(int on) { song.g[G_SYNC] = on ? 1 : 0; ui.force = 1; }
uint32_t eng_sends_clock(void) { return (uint32_t)song.g[G_SYNC] & 1u; }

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
    TSEL->p[P_SPLAY] = 0;                   /* KEY : c'est SLOT qui choisit, pas la note du pas */
    TSEL->p[P_E4] = (int16_t)(SMP_NSETS + k);
    TSEL->p[P_E5] = (int16_t)SMP_SLOT_V(slot);
    TSEL->pre_ed = 1;
    motion_rebase(song.sel);
    ui_message("SAMPLE ON TRACK");
    ui.force = 1;
}
uint32_t eng_track(void) { return song.sel; }

/* ---- une boucle découpée, rejouée par la piste choisie : PLAY CHOP, un pas par tranche, MICRO pour l'écart au pas.
 * Ce que la piste avait est gardé, pour une annulation. */
static struct {
    uint32_t ok, k, var;
    int32_t loaded;
    int16_t p[P_COUNT];
    step_t step[NSTEP];
    uint16_t pre;
    uint8_t pre_ed;
    lk_bank_t bank;
} loop_was;

int eng_loop(uint32_t set, uint32_t len, const int8_t *chop, const int8_t *micro)
{
    uint32_t k = song.sel, i;
    track_t *t = TSEL;
    if (chain_busy() || !len || len > NSTEP)
        return 0;
    lock_release(k);
    motion_restore(k);
    loop_was.ok = 1;
    loop_was.k = k;
    loop_was.var = var_cur;
    loop_was.loaded = proj_loaded();
    for (i = 0; i < P_COUNT; i++)
        loop_was.p[i] = *motion_slot(t, i);
    memcpy(loop_was.step, t->step, sizeof loop_was.step);
    loop_was.pre = t->pre;
    loop_was.pre_ed = t->pre_ed;
    loop_was.bank = mo.b;
    lock_clear_track(k);
    motion_clear(k);
    eng_sample_assign(set, 0);
    t->p[P_SPLAY] = 1;
    t->p[P_SCUT] = 1;
    t->p[P_SRC] = 0;
    t->p[P_SDIV] = 2;                       /* 1/16 */
    t->p[P_SSWING] = 0;
    t->p[P_SLEN] = (int16_t)len;
    memset(t->step, 0, sizeof t->step);
    for (i = 0; i < len; i++)
        if (chop[i] >= 0) {
            t->step[i].on = 1;
            t->step[i].nt = chop[i];
            t->step[i].micro = (int8_t)clamp(micro[i], -MICRO_MAX, MICRO_MAX);
        }
    motion_rebase(k);
    return 1;
}
/* refusé si le projet ou la variation a changé depuis */
int eng_loop_undo(void)
{
    uint32_t k = loop_was.k, i;
    track_t *t = &trk[k];
    if (!loop_was.ok || chain_busy() || loop_was.loaded != proj_loaded() || loop_was.var != var_cur)
        return 0;
    loop_was.ok = 0;
    lock_release(k);
    motion_restore(k);
    drum_cut(t);
    for (i = 0; i < P_COUNT; i++)
        *motion_slot(t, i) = loop_was.p[i];
    t->model = (uint8_t)t->p[P_MODEL];
    memcpy(t->step, loop_was.step, sizeof t->step);
    t->pre = loop_was.pre;
    t->pre_ed = loop_was.pre_ed;
    lk_clear_track(&mo.b, k, LK_MOTION);
    lk_clear_track(&mo.b, k, LK_LOCK);
    for (i = 0; i < loop_was.bank.count; i++)
        if ((uint32_t)(loop_was.bank.key[i] >> 13) == k)
            lk_put(&mo.b, loop_was.bank.key[i], loop_was.bank.val[i], lk_is_lock(&loop_was.bank, i));
    mo.b.on = (uint8_t)((mo.b.on & ~(1u << k)) | (loop_was.bank.on & (1u << k)));
    motion_rebase(k);
    ui_message("UNDONE");
    ui.force = 1;
    return 1;
}

/* ---- un projet entier hors de la machine : son enregistrement, ses verrous et mouvements, ses variations, tels que
 * l'éditeur web les sauvegarde (toujours ramenés à l'emplacement A, pour qu'un même contenu donne les mêmes octets) */
static struct { project_t rec; lk_bank_t lk; var_bank_t var; } prj, prj_was;

static int prj_busy(void) { return chain_busy() || cue.q_slot || cue.q_var || cue.now || cue.out || ui_locked(); }
/* la table d'origine : quels jeux USR (bits 0..2) ce projet fait jouer */
static uint32_t prj_sets(const project_t *q, const lk_bank_t *b)
{
    uint32_t k, i, m = 0;
    for (k = 0; k < NTRK; k++) {
        const int16_t *p = q->t[k].p;
        if ((uint32_t)p[P_MODEL] % NMODELS == DM_SMPL && p[P_E4] >= (int)SMP_NSETS && p[P_E4] < (int)SMP_NSETS + 3)
            m |= 1u << (p[P_E4] - (int)SMP_NSETS);
        if (p[P_LSET] >= (int)SMP_NSETS && p[P_LSET] < (int)SMP_NSETS + 3)
            m |= 1u << (p[P_LSET] - (int)SMP_NSETS);
    }
    for (i = 0; i < b->count && i < LK_MAX; i++) {
        uint32_t id = b->key[i] & 127u, t = b->key[i] >> 13;
        int v = b->val[i] - (int)SMP_NSETS;
        if (v >= 0 && v < 3 && (id == P_LSET || (id == P_E4 && (uint32_t)q->t[t].p[P_MODEL] % NMODELS == DM_SMPL)))
            m |= 1u << v;
    }
    return m;
}
/* prj scellé pour l'emplacement s */
static void prj_seal(uint32_t s)
{
    if (prj.rec.lk_n)
        lk_seal(&prj.lk, s);
    else {
        memset(&prj.lk, 0, sizeof prj.lk);
        lk_seal(&prj.lk, s);
    }
    prj.rec.lk_link = proj_link(&prj.lk);
    if (prj.rec.var_len) {
        prj.var.slot = (uint8_t)s;
        prj.rec.var_link = var_link_of(&prj.var);
    } else
        prj.rec.var_link = 0;
    prj.rec.sum = proj_sum(&prj.rec);
}
/* l'emplacement s tel qu'on l'entend, modifications non enregistrées comprises ; la machine n'en est pas changée.
 * n : les trois tailles. 1 fait, -1 refusé, -2 occupée, -3 emplacement vide */
int eng_project_read(uint32_t s, uint8_t *rec, uint8_t *lk, uint8_t *var, uint32_t n[3])
{
    const var_bank_t *b = 0;
    int r = 0, live;
    uint8_t pd = proj_dirty, vd = var_dirty;
    s &= 3u;
    if (prj_busy())
        return -2;
    if (!proj_ok(&proj_slot[s]))
        return -3;
    live = (int32_t)s == proj_loaded();
    if (live) {
        prj_was.rec = proj_slot[s];
        prj_was.lk = lk_slot[s];
        prj_was.var = var_buf[var_play];
        r = proj_writeback_g(1);
    }
    if (!r) {
        prj.rec = proj_slot[s];
        prj.lk = lk_slot[s];
        memset(&prj.var, 0, sizeof prj.var);
        if (prj.rec.var_len) {
            b = var_who[var_play] == s + 1u ? &var_buf[var_play] : var_who[var_play ^ 1u] == s + 1u ? &var_buf[var_play ^ 1u] : proj_var_flash(s);
            if (b)
                memcpy(&prj.var, b, prj.rec.var_len);
            else
                prj.rec.var_len = 0;
        }
    }
    if (live) {
        proj_slot[s] = prj_was.rec;
        lk_slot[s] = prj_was.lk;
        var_buf[var_play] = prj_was.var;
        proj_dirty = pd;
        var_dirty = vd;
    }
    if (r)
        return -1;
    prj_seal(0);
    n[0] = sizeof prj.rec;
    n[1] = prj.rec.lk_n ? sizeof prj.lk : 0u;
    n[2] = prj.rec.var_len;
    memcpy(rec, &prj.rec, n[0]);
    memcpy(lk, &prj.lk, n[1]);
    memcpy(var, &prj.var, n[2]);
    return 1;
}
/* les contrôles que fait la machine en recevant un projet de l'éditeur web (editor_backup.c edb_valid) ; ne lit aucun état */
static int prj_valid(const project_t *q, uint32_t n, const lk_bank_t *b, uint32_t nl, const var_bank_t *v, uint32_t nv)
{
    if (n != sizeof *q || (q->magic != PROJ_MAGIC && q->magic != PROJ_MAGIC_VF) || q->size != n || q->sum != proj_sum(q) ||
        (nl && nl != sizeof *b) || nv > VAR_BYTES || (nv && nv < 8u))
        return 0;
    return !q->lk_n == !nl && !q->var_len == !nv &&
           (!nl || (b->slot < 4u && lk_valid(b, b->slot) && b->count == q->lk_n && proj_link(b) == q->lk_link)) &&
           (!nv || (v->slot < 4u && q->var_len == nv && var_valid(v, v->slot, nv) && var_link_of(v) == q->var_link));
}
static void prj_load(uint32_t s)
{
    if ((int32_t)s == proj_loaded())
        proj_load(s, 1);
    else if (!slot_dirty(s))                /* un LOAD jetterait ses modifications : la machine demanderait */
        proj_load_from(s);
}
/* dans l'emplacement s, puis load (-1 : rien) est chargé. n[0] = 0 : l'emplacement est vidé.
 * 1 fait et chargé, 2 rangé seulement, -1 refusé (rien n'est changé), -2 occupée ou en lecture, -4 mémoire */
int eng_project_write(uint32_t s, const uint8_t *rec, const uint8_t *lk, const uint8_t *var, const uint32_t n[3], int32_t load)
{
    uint32_t c;
    s &= 3u;
    if (transport_busy() || prj_busy())
        return -2;
    if (var_blocked || lk_blocked)
        return -4;
    if (n[0] > sizeof prj.rec || n[1] > sizeof prj.lk || n[2] > sizeof prj.var)
        return -1;
    memset(&prj, 0, sizeof prj);
    memcpy(&prj.rec, rec, n[0]);
    memcpy(&prj.lk, lk, n[1]);
    memcpy(&prj.var, var, n[2]);
    if (n[0] && !prj_valid(&prj.rec, n[0], &prj.lk, n[1], &prj.var, n[2]))
        return -1;
    cue_cancel();
    if (n[0]) {
        prj_seal(s);
        if ((prj.rec.var_len && var_write(s, &prj.var)) || st_save(OBJ_LOCKS0 + s, &prj.lk, sizeof prj.lk) ||
            st_save(OBJ_PROJECT0 + s, &prj.rec, sizeof prj.rec)) {
            project_discard(s);
            return -4;
        }
    } else
        for (c = 0; c < 2u; c++)
            st_erase(st_sector(OBJ_PROJECT0 + s, c));
    project_discard(s);                     /* la mémoire vive de s : ce que la flash a maintenant */
    if ((int32_t)s == proj_loaded())        /* il jouait : son contenu neuf d'abord, sinon le départ vers un autre y recopierait l'ancien */
        proj_load(s, 1);
    if (load >= 0 && load < 4 && load != proj_loaded())
        prj_load((uint32_t)load);
    ui.force = 1;
    if (load < 0 || proj_loaded() != load)
        return 2;
    lastp.set = 1;                          /* le prochain allumage le chargera, comme après un SAVE */
    lastp.slot = (uint8_t)load;
    settings_save();
    return 1;
}
/* ce qu'on peut en dire sans le charger ; appelable de n'importe quel fil */
int eng_project_info(const uint8_t *rec, const uint8_t *lk, const uint8_t *var, const uint32_t n[3], hm_info_t *o)
{
    static const lk_bank_t none;
    const project_t *q = (const project_t *)rec;
    const lk_bank_t *b = n[1] ? (const lk_bank_t *)lk : &none;
    const var_bank_t *v = (const var_bank_t *)var;
    uint32_t k, i;
    memset(o, 0, sizeof *o);
    if (!prj_valid(q, n[0], b, n[1], v, n[2]))
        return 0;
    proj_name_get(o->name, q->name);
    o->bpm = (uint32_t)q->g[G_BPM];
    o->sets = prj_sets(q, b);
    o->variations = 1u + (n[2] ? (uint32_t)__builtin_popcount(var_mask(v)) : 0u);
    for (i = 0; i < b->count; i++)
        o->locks += lk_is_lock(b, i) != 0;
    for (k = 0; k < NTRK; k++) {
        strncpy(o->model[k], DMODELS[(uint32_t)q->t[k].p[P_MODEL] % NMODELS].name, 7);
        for (i = 0; i < 16u; i++)
            o->steps[k] |= q->t[k].step[i].on ? 1u << i : 0u;
    }
    return 1;
}
/* les mêmes, à la piste choisie près */
int eng_project_same(const uint8_t *a, const uint8_t *b)
{
    uint32_t i, sel = __builtin_offsetof(project_t, sel), sum = __builtin_offsetof(project_t, sum);
    for (i = 0; i < sum; i++)
        if (a[i] != b[i] && i != sel)
            return 0;
    return 1;
}
void eng_slots(hm_slot_t o[4])
{
    uint32_t s, live;
    for (s = 0; s < 4u; s++) {
        live = (int32_t)s == proj_loaded();
        o[s].filled = proj_slot[s].magic == PROJ_MAGIC;
        proj_name_get(o[s].name, live ? chain.name : o[s].filled ? proj_slot[s].name : "");
        o[s].bpm = !o[s].filled ? 0u : (uint32_t)(live ? song.g[G_BPM] : proj_slot[s].g[G_BPM]);
        o[s].sets = o[s].filled ? prj_sets(&proj_slot[s], &lk_slot[s]) : 0u;
    }
}

/* ---- les pas des huit pistes, lus et écrits comme le font l'écran STEP et l'éditeur web */
void eng_pattern(hm_pattern_t *o)
{
    uint32_t k, i;
    for (k = 0; k < NTRK; k++) {
        const track_t *t = &trk[k];
        hm_track_t *q = &o->track[k];
        uint32_t m = (uint32_t)t->p[P_MODEL] % NMODELS;
        strncpy(q->model, DMODELS[m].name, 7);
        q->model[7] = 0;
        q->kind = DMODELS[m].gate ? HM_ACID : m != DM_SMPL ? HM_PLAIN : t->p[P_SPLAY] == 1 ? HM_CHOP : HM_SMPL;
        q->grids = (uint8_t)view_src(t);
        q->length = (uint8_t)view_len(t);
        q->division = (uint8_t)t->p[P_SDIV];
        q->position = (uint8_t)(view_idx(t) % NSTEP);
        q->new_note = new_step_nt(t);
        q->muted = t->p[P_MUTE] != 0;
        q->solo = (song.solo >> k) & 1u;
        q->mute_waiting = (song.mute_q >> k) & 1u;
        for (i = 0; i < NSTEP; i++) {
            step_t s = {0};
            if (!q->grids || i < q->length)
                s = view_step(t, i);
            q->step[i] = (hm_step_t){s.on, s.acc, s.slide, s.tie, false, s.rat, s.cond, s.nt, s.micro};
        }
    }
    for (i = 0; i < mo.b.count && i < LK_MAX; i++)
        if (lk_is_lock(&mo.b, i) && (uint32_t)(mo.b.key[i] >> 13) < NTRK)
            o->track[mo.b.key[i] >> 13].step[(mo.b.key[i] >> 7) & 63u].locked = true;
    memcpy(o->name, chain.name, sizeof o->name < sizeof chain.name ? sizeof o->name : sizeof chain.name);
    o->name[12] = 0;
    o->loaded = proj_loaded();
    o->variation = var_cur;
    o->variations = (uint8_t)(o->loaded >= 0 ? slot_var_mask((uint32_t)o->loaded) : 1u);
    o->queued = cue.q_slot ? 0u : cue.q_var;
    o->song = chain_busy() != 0;
    o->playing = song.playing != 0;
}
/* ce que l'app croyait modifier est-il encore là ? */
static int pat_ok(uint32_t k, uint32_t var, int32_t loaded)
{
    return k < NTRK && !song_lock() && !ui_locked() && var == var_cur && loaded == proj_loaded();
}
void eng_step(uint32_t k, uint32_t i, hm_step_t s, uint32_t var, int32_t loaded)
{
    step_t x = {0};
    if (!pat_ok(k, var, loaded) || view_src(&trk[k]) || i >= (uint32_t)trk[k].p[P_SLEN])
        return;
    x.on = s.on;
    x.acc = s.acc;
    x.slide = s.slide;
    x.tie = s.tie;
    x.rat = s.rat & 3u;
    x.cond = (uint8_t)(s.cond < COND_MAX ? s.cond : COND_MAX);
    x.nt = (int8_t)clamp(s.nt, NT_MIN, NT_MAX);
    x.micro = (int8_t)clamp(s.micro, -MICRO_MAX, MICRO_MAX);
    trk[k].step[i] = x;
    ui.force = 1;
}
void eng_length(uint32_t k, uint32_t n, uint32_t var, int32_t loaded)
{
    if (!pat_ok(k, var, loaded) || view_src(&trk[k]))
        return;
    trk[k].p[P_SLEN] = (int16_t)clamp((int32_t)n, 1, NSTEP);
    bank_fix();
    ui.force = 1;
}
void eng_division(uint32_t k, uint32_t d, uint32_t var, int32_t loaded)
{
    if (!pat_ok(k, var, loaded))
        return;
    trk[k].p[P_SDIV] = (int16_t)clamp((int32_t)d, 0, TP[P_SDIV].max);
    ui.force = 1;
}
void eng_select(uint32_t k) { track_select(k); }
void eng_mute(uint32_t k) { track_mute_toggle(k); ui.force = 1; }
void eng_solo(uint32_t k) { track_solo_toggle(k); ui.force = 1; }
void eng_variation(uint32_t v) { if (!ui_locked()) cue_var(v); ui.force = 1; }

/* un nom, deux verrous de pas, une variation 2 différente, encore à l'antenne */
void eng_test_fill(void)
{
    uint32_t i;
    name_set(chain.name, "ESSAI");
    lock_set(0, 0, P_LEVEL, 3);
    lock_set(3, 2, P_PAN, 40);
    cue_var(1);
    for (i = 0; i < 16u; i += 3u)
        trk[4].step[i].on ^= 1;
}
void eng_test_mute(uint32_t k) { trk[k & 7u].p[P_MUTE] ^= 1; }
void eng_test_bpm(uint32_t b) { song.g[G_BPM] = (int16_t)b; }
void eng_test_track(uint32_t k, uint32_t acid, uint32_t grids)
{
    uint32_t m = 0;
    while (acid && !DMODELS[m].gate)
        m++;
    if (acid)
        drum_set_model(&trk[k & 7u], m);
    trk[k & 7u].p[P_SRC] = (int16_t)grids;
}
