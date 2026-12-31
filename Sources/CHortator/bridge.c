/* SPDX-License-Identifier: GPL-3.0-only */
/* Entre l'app et le firmware. Le fil audio n'attend jamais : il essaie le verrou, et recommence au bloc suivant. */
#include "CHortator.h"
#include "out.h"
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <string.h>

void sim_init(int fresh);
uint32_t sim_render(uint32_t frames);
void sim_btn(uint32_t label, int down);
void sim_key(uint32_t n, int down);
void sim_enc(uint32_t role, int32_t steps);
void sim_master(uint32_t v);
uint32_t sim_leds(void), sim_key_leds(void), sim_playing(void);
uint16_t *sim_fb(void);
float *sim_audio(void);
uint8_t *sim_flash(void);
uint32_t *sim_flash_dirty(void);
void sim_flash_clean(void);
uint32_t eng_unsaved(void);
int32_t eng_loaded(void);
void eng_save(void);
const char *eng_version(void);
int eng_midi_room(void);
void eng_midi(uint32_t pkt, uint32_t age);
void eng_clock(int on);
uint32_t eng_clock_source(void), eng_bpm(void), eng_track(void);
void eng_sample_silence(uint32_t k);
int eng_sample_write(uint32_t k, const uint8_t *img, uint32_t n);
void eng_sample_assign(uint32_t k, uint32_t slot);
int eng_loop(uint32_t set, uint32_t len, const int8_t *chop, const int8_t *micro);
int eng_loop_undo(void);
int eng_project_read(uint32_t s, uint8_t *rec, uint8_t *lk, uint8_t *var, uint32_t n[3]);
int eng_project_write(uint32_t s, const uint8_t *rec, const uint8_t *lk, const uint8_t *var, const uint32_t n[3], int32_t load);
int eng_project_info(const uint8_t *rec, const uint8_t *lk, const uint8_t *var, const uint32_t n[3], hm_info_t *o);
int eng_project_same(const uint8_t *a, const uint8_t *b);
void eng_slots(hm_slot_t o[4]);
void eng_pattern(hm_pattern_t *o);
void eng_step(uint32_t k, uint32_t i, hm_step_t s, uint32_t var, int32_t loaded);
void eng_length(uint32_t k, uint32_t n, uint32_t var, int32_t loaded);
void eng_division(uint32_t k, uint32_t d, uint32_t var, int32_t loaded);
void eng_select(uint32_t k), eng_mute(uint32_t k), eng_solo(uint32_t k), eng_variation(uint32_t v);

/* ---- la file des gestes : plusieurs fils écrivent (sous verrou), le fil audio lit */
enum { EV_BTN, EV_KEY, EV_ENC, EV_MASTER, EV_SAVE, EV_MIDI, EV_CLOCK, EV_RECORD, EV_SAMPLE, EV_ASSIGN, EV_LOOP, EV_UNLOOP, EV_READ, EV_WRITE,
       EV_STEP, EV_LENGTH, EV_DIVISION, EV_SELECT, EV_MUTE, EV_SOLO, EV_VAR, EV_OUTMODE, EV_SYNC };
typedef struct { uint32_t kind, id; int32_t value; uint64_t time; } event_t;
#define EVENTS 1024u
static event_t ev[EVENTS];
static _Atomic uint32_t ev_w, ev_r;
static os_unfair_lock ev_lock = OS_UNFAIR_LOCK_INIT;

static void push_at(uint32_t kind, uint32_t id, int32_t value, uint64_t time)
{
    os_unfair_lock_lock(&ev_lock);
    uint32_t w = atomic_load_explicit(&ev_w, memory_order_relaxed);
    if (w - atomic_load_explicit(&ev_r, memory_order_acquire) < EVENTS) {
        ev[w % EVENTS] = (event_t){kind, id, value, time};
        atomic_store_explicit(&ev_w, w + 1u, memory_order_release);
    }
    os_unfair_lock_unlock(&ev_lock);
}

static void push(uint32_t kind, uint32_t id, int32_t value) { push_at(kind, id, value, 0); }

/* l'heure mach du premier échantillon du bloc, ramenée au moment où il est calculé (sans l'avance de la carte son) */
static double samples_per_tick, lead;
static uint64_t block_time;
static _Atomic uint32_t midi_seen;

static void block_starts(uint64_t host)
{
    uint64_t now = mach_absolute_time();
    if (!samples_per_tick) {
        mach_timebase_info_data_t t;
        mach_timebase_info(&t);
        samples_per_tick = (double)t.numer / t.denom * 44100e-9;
    }
    if (!host) {
        block_time = now;
        return;
    }
    double d = (double)(int64_t)(host - now), off = d - lead;
    lead = off * samples_per_tick > 4410 || off * samples_per_tick < -4410 ? d : lead + off * 0.01;   /* autre carte : on repart */
    block_time = host - (int64_t)lead;
}
static uint32_t age_of(uint64_t t, uint32_t done)
{
    double a = ((double)(int64_t)(block_time - t)) * samples_per_tick + done;
    return a <= 0 ? 0 : a > 22050 ? 22050 : (uint32_t)a;
}

/* ---- la sortie MIDI : un anneau, vidé par un fil de l'app */
#define OUTS 1024u
static hm_out_t outs[OUTS];
static _Atomic uint32_t outs_w, outs_r, midi_sent;
static semaphore_t outs_ready;
/* l'heure où sort le premier échantillon du bloc. Celle de la carte son tremble un peu : on la suit doucement */
static double out_time;
static uint64_t out_pos;
static void out_starts(uint64_t host)
{
    uint64_t pos = eng_position();
    double h = (double)(host ? host : mach_absolute_time()), guess = out_time + (double)(pos - out_pos) / samples_per_tick, off = h - guess;
    out_time = !out_time || off * samples_per_tick > 1323 || off * samples_per_tick < -1323 ? h : guess + off * 0.02;    /* 30 ms : on repart */
    out_pos = pos;
}
static void send_out(void)
{
    static eng_out_t e[256];
    uint32_t n = eng_out(e), i, w = atomic_load_explicit(&outs_w, memory_order_relaxed);
    if (!n)
        return;
    for (i = 0; i < n && w - atomic_load_explicit(&outs_r, memory_order_acquire) < OUTS; i++, w++) {
        outs[w % OUTS] = (hm_out_t){(uint64_t)(out_time + (double)(int64_t)(e[i].at - out_pos) / samples_per_tick), e[i].packet};
        if ((e[i].packet & 15u) == 9u)
            atomic_fetch_add_explicit(&midi_sent, 1u, memory_order_relaxed);
    }
    atomic_store_explicit(&outs_w, w, memory_order_release);
    if (outs_ready)
        semaphore_signal(outs_ready);
}
uint32_t hm_out_read(hm_out_t *o, uint32_t max)
{
    uint32_t r = atomic_load_explicit(&outs_r, memory_order_relaxed), n = atomic_load_explicit(&outs_w, memory_order_acquire) - r, i;
    n = n < max ? n : max;
    for (i = 0; i < n; i++)
        o[i] = outs[(r + i) % OUTS];
    atomic_store_explicit(&outs_r, r + n, memory_order_release);
    return n;
}
void hm_out_wait(uint32_t us)
{
    if (outs_ready)
        semaphore_timedwait(outs_ready, (mach_timespec_t){us / 1000000u, (int)(us % 1000000u) * 1000});
}

/* ---- l'enregistrement */
#define REC_FRAMES (1u << 19)
static float rec_ring[2u * REC_FRAMES], stem_ring[ENG_STEMS][2u * REC_FRAMES];
static _Atomic uint32_t rec_w, rec_r, rec_done, rec_lost;
static uint32_t rec_sent;       /* sous rec_lock */
static os_unfair_lock rec_lock = OS_UNFAIR_LOCK_INIT;
static enum { REC_OFF, REC_ARMED, REC_ON } rec;         /* fil audio */

static void rec_block(const float *a, uint32_t n, uint64_t pos)
{
    uint32_t i = 0, w, k, j;
    if (rec == REC_OFF)
        return;
    if (rec == REC_ARMED) {
        if (!sim_playing())     /* en lecture on part tout de suite, même sur un silence : la mesure est gardée */
            while (i < n && a[2u * i] < 1e-4f && a[2u * i] > -1e-4f && a[2u * i + 1u] < 1e-4f && a[2u * i + 1u] > -1e-4f)
                i++;
        if (i == n)
            return;
        rec = REC_ON;
    }
    w = atomic_load_explicit(&rec_w, memory_order_relaxed);
    if (REC_FRAMES - (w - atomic_load_explicit(&rec_r, memory_order_acquire)) < n - i) {
        atomic_fetch_add_explicit(&rec_lost, n - i, memory_order_relaxed);
        return;
    }
    for (k = 0; k < ENG_STEMS; k++) {
        const float *l = eng_stem(k, 0), *r = eng_stem(k, 1);
        for (j = i; j < n; j++) {
            uint32_t to = 2u * ((w + j - i) % REC_FRAMES), from = (uint32_t)((pos + j) % ENG_TAP);
            stem_ring[k][to] = l[from];
            stem_ring[k][to + 1u] = r[from];
        }
    }
    for (; i < n; i++, w++) {
        rec_ring[2u * (w % REC_FRAMES)] = a[2u * i];
        rec_ring[2u * (w % REC_FRAMES) + 1u] = a[2u * i + 1u];
    }
    atomic_store_explicit(&rec_w, w, memory_order_release);
}
uint32_t hm_record(bool on)
{
    os_unfair_lock_lock(&rec_lock);
    uint32_t id = ++rec_sent;
    if (on) {                   /* l'ancien enregistrement est fini : le lecteur repart de zéro */
        atomic_store(&rec_r, atomic_load(&rec_w));
        atomic_store(&rec_lost, 0);
    }
    push(EV_RECORD, id, on);
    os_unfair_lock_unlock(&rec_lock);
    return id;
}
uint32_t hm_record_done(void) { return atomic_load_explicit(&rec_done, memory_order_acquire); }
uint32_t hm_record_lost(void) { return atomic_load_explicit(&rec_lost, memory_order_relaxed); }
uint32_t hm_record_ready(void) { return atomic_load_explicit(&rec_w, memory_order_acquire) - atomic_load_explicit(&rec_r, memory_order_relaxed); }
void hm_record_stem(uint32_t k, float *out, uint32_t frames)
{
    uint32_t r = atomic_load_explicit(&rec_r, memory_order_relaxed), i;
    for (i = 0; k < ENG_STEMS && i < frames; i++) {
        out[2u * i] = stem_ring[k][2u * ((r + i) % REC_FRAMES)];
        out[2u * i + 1u] = stem_ring[k][2u * ((r + i) % REC_FRAMES) + 1u];
    }
}
uint32_t hm_record_read(float *out, uint32_t frames)
{
    uint32_t r = atomic_load_explicit(&rec_r, memory_order_relaxed), n = atomic_load_explicit(&rec_w, memory_order_acquire) - r, i;
    n = n < frames ? n : frames;
    for (i = 0; i < n; i++) {
        out[2u * i] = rec_ring[2u * ((r + i) % REC_FRAMES)];
        out[2u * i + 1u] = rec_ring[2u * ((r + i) % REC_FRAMES) + 1u];
    }
    atomic_store_explicit(&rec_r, r + n, memory_order_release);
    return n;
}

/* ---- les samples : l'image attend ici ; le fil audio fait taire le jeu, laisse passer deux demi-blocs, puis écrit */
static uint8_t smp_image[HM_SAMPLE];
static uint32_t smp_k, smp_n, smp_wait;         /* smp_wait : fil audio */
static _Atomic int smp_result = 1;
static os_unfair_lock smp_lock = OS_UNFAIR_LOCK_INIT;

bool hm_sample_write(uint32_t k, const uint8_t *image, uint32_t n)
{
    os_unfair_lock_lock(&smp_lock);
    bool ok = k < 3u && n <= HM_SAMPLE && atomic_load_explicit(&smp_result, memory_order_acquire) != 0;
    if (ok) {
        smp_k = k;
        smp_n = n;
        if (n)
            memcpy(smp_image, image, n);
        atomic_store_explicit(&smp_result, 0, memory_order_release);
        push(EV_SAMPLE, k, 0);
    }
    os_unfair_lock_unlock(&smp_lock);
    return ok;
}
int hm_sample_result(void) { return atomic_load_explicit(&smp_result, memory_order_acquire); }
void hm_sample_assign(uint32_t k, uint32_t slot) { if (k < 3u && slot < 16u) push(EV_ASSIGN, k, (int32_t)slot); }
static int8_t loop_chop[64], loop_micro[64];
static _Atomic int loop_result = 1;
static bool loop_push(uint32_t kind, uint32_t k, uint32_t n, const int8_t *chop, const int8_t *micro)
{
    os_unfair_lock_lock(&smp_lock);
    bool ok = atomic_load_explicit(&loop_result, memory_order_acquire) != 0;
    if (ok) {
        if (n) {
            memcpy(loop_chop, chop, n);
            memcpy(loop_micro, micro, n);
        }
        atomic_store_explicit(&loop_result, 0, memory_order_release);
        push(kind, k, (int32_t)n);
    }
    os_unfair_lock_unlock(&smp_lock);
    return ok;
}
bool hm_loop_write(uint32_t k, uint32_t n, const int8_t *chop, const int8_t *micro)
{
    return k < 3u && n && n <= 64u && loop_push(EV_LOOP, k, n, chop, micro);
}
bool hm_loop_undo(void) { return loop_push(EV_UNLOOP, 0, 0, 0, 0); }
int hm_loop_result(void) { return atomic_load_explicit(&loop_result, memory_order_acquire); }
/* ---- un projet : les trois blocs attendent ici */
static uint32_t prj_rec[HM_RECORD / 4], prj_lk[HM_LOCKS / 4], prj_var[HM_VARS / 4], prj_n[3];
static _Atomic int prj_result = 1;
bool hm_project_read(uint32_t slot)
{
    os_unfair_lock_lock(&smp_lock);
    bool ok = slot < 4u && atomic_load_explicit(&prj_result, memory_order_acquire) != 0;
    if (ok) {
        atomic_store_explicit(&prj_result, 0, memory_order_release);
        push(EV_READ, slot, 0);
    }
    os_unfair_lock_unlock(&smp_lock);
    return ok;
}
void hm_project_take(uint8_t *record, uint8_t *locks, uint8_t *vars, uint32_t n[3])
{
    memcpy(record, prj_rec, prj_n[0]);
    memcpy(locks, prj_lk, prj_n[1]);
    memcpy(vars, prj_var, prj_n[2]);
    memcpy(n, prj_n, sizeof prj_n);
}
bool hm_project_write(uint32_t slot, const uint8_t *record, const uint8_t *locks, const uint8_t *vars, const uint32_t n[3], int32_t load)
{
    os_unfair_lock_lock(&smp_lock);
    bool ok = slot < 4u && n[0] <= HM_RECORD && n[1] <= HM_LOCKS && n[2] <= HM_VARS && atomic_load_explicit(&prj_result, memory_order_acquire) != 0;
    if (ok) {
        memcpy(prj_rec, record, n[0]);
        memcpy(prj_lk, locks, n[1]);
        memcpy(prj_var, vars, n[2]);
        memcpy(prj_n, n, sizeof prj_n);
        atomic_store_explicit(&prj_result, 0, memory_order_release);
        push(EV_WRITE, slot, load);
    }
    os_unfair_lock_unlock(&smp_lock);
    return ok;
}
int hm_project_result(void) { return atomic_load_explicit(&prj_result, memory_order_acquire); }
bool hm_project_info(const uint8_t *record, const uint8_t *locks, const uint8_t *vars, const uint32_t n[3], hm_info_t *info)
{
    uint32_t r[HM_RECORD / 4] = {0}, l[HM_LOCKS / 4] = {0}, v[HM_VARS / 4] = {0};     /* alignés */
    if (n[0] != HM_RECORD || n[1] > HM_LOCKS || n[2] > HM_VARS)
        return false;
    memcpy(r, record, n[0]);
    memcpy(l, locks, n[1]);
    memcpy(v, vars, n[2]);
    return eng_project_info((const uint8_t *)r, (const uint8_t *)l, (const uint8_t *)v, n, info) != 0;
}
bool hm_project_same(const uint8_t *a, const uint8_t *b) { return eng_project_same(a, b) != 0; }

static void sample_step(uint32_t n)
{
    if (!smp_wait)
        return;
    smp_wait = smp_wait > n ? smp_wait - n : 0;
    if (!smp_wait)
        atomic_store_explicit(&smp_result, eng_sample_write(smp_k, smp_image, smp_n) ? 1 : -1, memory_order_release);
}

/* le motif visé voyage avec chaque écriture : bits 16..18 la variation, 19..21 l'emplacement + 1 */
static int32_t ctx(const hm_pattern_t *p) { return (int32_t)((p->variation & 7u) << 16 | (uint32_t)((p->loaded + 1) & 7) << 19); }
static uint32_t ctx_var(int32_t v) { return ((uint32_t)v >> 16) & 7u; }
static int32_t ctx_slot(int32_t v) { return (int32_t)(((uint32_t)v >> 19) & 7u) - 1; }

static void take_events(uint32_t done)
{
    uint32_t r = atomic_load_explicit(&ev_r, memory_order_relaxed), w = atomic_load_explicit(&ev_w, memory_order_acquire);
    uint32_t btn = 0, key = 0;      /* touchés dans ce passage */
    for (; r != w; r++) {
        event_t e = ev[r % EVENTS];
        /* deux gestes sur la même touche : le second attend, sinon le firmware ne verrait pas le premier */
        if ((e.kind == EV_BTN && (btn >> e.id) & 1u) || (e.kind == EV_KEY && (key >> e.id) & 1u))
            break;
        if (e.kind == EV_MIDI && !eng_midi_room())
            break;                  /* le firmware jette tout quand son tampon déborde : le reste attend */
        switch (e.kind) {
        case EV_BTN: sim_btn(e.id, e.value); btn |= 1u << e.id; break;
        case EV_KEY: sim_key(e.id, e.value); key |= 1u << e.id; break;
        case EV_ENC: sim_enc(e.id, e.value); break;
        case EV_MASTER: sim_master((uint32_t)e.value); break;
        case EV_SAVE: eng_save(); break;
        case EV_MIDI: eng_midi(e.id, age_of(e.time, done)); break;
        case EV_RECORD:
            rec = e.value ? REC_ARMED : REC_OFF;
            atomic_store_explicit(&rec_done, e.id, memory_order_release);
            break;
        case EV_SAMPLE: eng_sample_silence(e.id); smp_wait = 1024; break;
        case EV_ASSIGN: eng_sample_assign(e.id, (uint32_t)e.value); break;
        case EV_LOOP: atomic_store_explicit(&loop_result, eng_loop(e.id, (uint32_t)e.value, loop_chop, loop_micro) ? 1 : -1, memory_order_release); break;
        case EV_UNLOOP: atomic_store_explicit(&loop_result, eng_loop_undo() ? 1 : -1, memory_order_release); break;
        case EV_READ: atomic_store_explicit(&prj_result, eng_project_read(e.id, (uint8_t *)prj_rec, (uint8_t *)prj_lk, (uint8_t *)prj_var, prj_n), memory_order_release); break;
        case EV_WRITE: atomic_store_explicit(&prj_result, eng_project_write(e.id, (uint8_t *)prj_rec, (uint8_t *)prj_lk, (uint8_t *)prj_var, prj_n, e.value), memory_order_release); break;
        case EV_STEP:
            eng_step(e.id & 7u, (e.id >> 3) & 63u, (hm_step_t){(e.id >> 9) & 1u, (e.id >> 10) & 1u, (e.id >> 11) & 1u, (e.id >> 12) & 1u, false,
                     (uint8_t)((e.id >> 13) & 3u), (uint8_t)((e.id >> 15) & 63u), (int8_t)(e.value & 255), (int8_t)((e.value >> 8) & 255)}, ctx_var(e.value), ctx_slot(e.value));
            break;
        case EV_LENGTH: eng_length(e.id, (uint32_t)e.value & 255u, ctx_var(e.value), ctx_slot(e.value)); break;
        case EV_DIVISION: eng_division(e.id, (uint32_t)e.value & 255u, ctx_var(e.value), ctx_slot(e.value)); break;
        case EV_SELECT: eng_select(e.id); break;
        case EV_MUTE: eng_mute(e.id); break;
        case EV_SOLO: eng_solo(e.id); break;
        case EV_VAR: eng_variation(e.id); break;
        case EV_OUTMODE: eng_out_mode(e.id); break;
        case EV_SYNC: eng_send_clock(e.value); break;
        case EV_CLOCK: eng_clock(e.value); break;
        }
    }
    atomic_store_explicit(&ev_r, r, memory_order_release);
}

void hm_button(uint32_t b, bool down) { if (b < 14u) push(EV_BTN, b, down); }
void hm_key(uint32_t k, bool down) { if (k < 27u) push(EV_KEY, k, down); }
void hm_encoder(uint32_t e, int32_t steps) { if (e < 7u && steps) push(EV_ENC, e, steps); }
void hm_master(uint32_t v) { push(EV_MASTER, 0, (int32_t)(v > 1023u ? 1023u : v)); }
void hm_out_mode(uint32_t m) { push(EV_OUTMODE, m, 0); }
void hm_send_clock(bool on) { push(EV_SYNC, 0, on); }
void hm_follow_clock(bool on) { push(EV_CLOCK, 0, on); }
void hm_midi(uint32_t pkt, uint64_t t)
{
    if ((pkt & 15u) != 15u)
        atomic_fetch_add_explicit(&midi_seen, 1u, memory_order_relaxed);
    push_at(EV_MIDI, pkt, 0, t);
}
void hm_step(const hm_pattern_t *seen, uint32_t k, uint32_t i, hm_step_t s)
{
    if (k < 8u && i < 64u)
        push(EV_STEP, k | i << 3 | (uint32_t)s.on << 9 | (uint32_t)s.acc << 10 | (uint32_t)s.slide << 11 | (uint32_t)s.tie << 12 | (s.rat & 3u) << 13 | (s.cond & 63u) << 15,
             (int32_t)((uint8_t)s.nt | (uint32_t)(uint8_t)s.micro << 8) | ctx(seen));
}
void hm_length(const hm_pattern_t *seen, uint32_t k, uint32_t n) { if (k < 8u && n && n <= 64u) push(EV_LENGTH, k, (int32_t)n | ctx(seen)); }
void hm_division(const hm_pattern_t *seen, uint32_t k, uint32_t d) { if (k < 8u && d < 10u) push(EV_DIVISION, k, (int32_t)d | ctx(seen)); }
void hm_select(uint32_t k) { if (k < 8u) push(EV_SELECT, k, 0); }
void hm_mute(uint32_t k) { if (k < 8u) push(EV_MUTE, k, 0); }
void hm_solo(uint32_t k) { if (k < 8u) push(EV_SOLO, k, 0); }
void hm_variation(uint32_t v) { if (v < 8u) push(EV_VAR, v, 0); }
void hm_save(void) { push(EV_SAVE, 0, 0); }

/* ---- ce que l'app lit : des copies, refaites après chaque image du firmware */
#define SECTOR 4096u
#define SECTORS (HM_FLASH / SECTOR)
static os_unfair_lock out_lock = OS_UNFAIR_LOCK_INIT;
static uint16_t out_fb[HM_LCD * HM_LCD];
static uint8_t out_flash[HM_FLASH];
static bool out_flash_new;
static hm_state_t out;
static hm_slot_t out_slots[4];
static hm_pattern_t out_pattern;
static float peak_l, peak_r, now_l, now_r;
static bool fresh_frame;
static uint32_t frame_no, unsaved_in, unsaved;

static void publish(void)       /* sous out_lock */
{
    uint32_t *dirty = sim_flash_dirty(), s, any = 0;
    if (memcmp(out_fb, sim_fb(), sizeof out_fb)) {
        memcpy(out_fb, sim_fb(), sizeof out_fb);
        frame_no++;
    }
    for (s = 0; s < SECTORS; s++)
        if ((dirty[s / 32u] >> (s % 32u)) & 1u) {
            memcpy(out_flash + s * SECTOR, sim_flash() + s * SECTOR, SECTOR);
            any = 1;
        }
    if (any) {
        sim_flash_clean();
        out_flash_new = true;
        unsaved_in = 0;
    }
    if (!unsaved_in) {          /* une somme de tout le projet : quelques fois par seconde suffisent */
        unsaved = eng_unsaved();
        eng_slots(out_slots);
        unsaved_in = 16;
    }
    unsaved_in--;
    eng_pattern(&out_pattern);
    out = (hm_state_t){sim_leds(), sim_key_leds(), unsaved, eng_loaded(), frame_no, sim_playing() != 0, eng_clock_source(), eng_bpm(), eng_track(), 0, 0, eng_sends_clock() != 0};
}

void hm_boot(const uint8_t *flash)
{
    static eng_out_t none[256];
    if (!outs_ready)
        semaphore_create(mach_task_self(), &outs_ready, SYNC_POLICY_FIFO, 0);
    if (flash) {
        memcpy(sim_flash(), flash, HM_FLASH);
        sim_flash_clean();
    }
    eng_out(none);              /* branche aussi l'horloge */
    sim_init(!flash);
    if (!flash)     /* l'installation des démos laisse un projet D vidé en mémoire vive : on rallume depuis la flash */
        sim_init(0);
    os_unfair_lock_lock(&out_lock);
    memcpy(out_flash, sim_flash(), HM_FLASH);
    unsaved_in = 0;
    publish();
    out_flash_new = !flash;
    os_unfair_lock_unlock(&out_lock);
}

void hm_render(float *left, float *right, uint32_t frames, uint64_t host_time)
{
    uint32_t done = 0;
    block_starts(host_time);
    out_starts(host_time);
    while (frames) {
        uint32_t n = frames < 128u ? frames : 128u, i;
        const float *a;
        uint64_t pos;
        take_events(done);
        done += n;
        pos = eng_position();
        fresh_frame |= sim_render(n) != 0;
        send_out();
        a = sim_audio();
        rec_block(a, n, pos);
        sample_step(n);
        for (i = 0; i < n; i++) {
            float l = a[2u * i], r = a[2u * i + 1u];
            left[i] = l;
            if (right)
                right[i] = r;
            l = l < 0 ? -l : l;
            r = r < 0 ? -r : r;
            now_l = l > now_l ? l : now_l;
            now_r = r > now_r ? r : now_r;
        }
        left += n;
        if (right)
            right += n;
        frames -= n;
        if (os_unfair_lock_trylock(&out_lock)) {
            peak_l = now_l > peak_l ? now_l : peak_l;
            peak_r = now_r > peak_r ? now_r : peak_r;
            now_l = now_r = 0;
            if (fresh_frame)
                publish();
            fresh_frame = false;
            os_unfair_lock_unlock(&out_lock);
        }
    }
}

hm_state_t hm_state(void)
{
    os_unfair_lock_lock(&out_lock);
    hm_state_t s = out;
    os_unfair_lock_unlock(&out_lock);
    s.midi_sent = atomic_load_explicit(&midi_sent, memory_order_relaxed);
    s.midi_seen = atomic_load_explicit(&midi_seen, memory_order_relaxed);
    return s;
}
void hm_slots(hm_slot_t slots[4])
{
    os_unfair_lock_lock(&out_lock);
    memcpy(slots, out_slots, sizeof out_slots);
    os_unfair_lock_unlock(&out_lock);
}
void hm_pattern(hm_pattern_t *p)
{
    os_unfair_lock_lock(&out_lock);
    *p = out_pattern;
    os_unfair_lock_unlock(&out_lock);
}
void hm_screen(uint16_t *rgb565)
{
    os_unfair_lock_lock(&out_lock);
    memcpy(rgb565, out_fb, sizeof out_fb);
    os_unfair_lock_unlock(&out_lock);
}
void hm_take_peaks(float *l, float *r)
{
    os_unfair_lock_lock(&out_lock);
    *l = peak_l;
    *r = peak_r;
    peak_l = peak_r = 0;
    os_unfair_lock_unlock(&out_lock);
}
void hm_sample_read(uint32_t k, uint8_t *image)
{
    os_unfair_lock_lock(&out_lock);
    memcpy(image, out_flash + 0xA0000u + (k % 3u) * HM_SAMPLE, HM_SAMPLE);
    os_unfair_lock_unlock(&out_lock);
}
bool hm_take_flash(uint8_t *flash)
{
    os_unfair_lock_lock(&out_lock);
    bool n = out_flash_new;
    if (n)
        memcpy(flash, out_flash, HM_FLASH);
    out_flash_new = false;
    os_unfair_lock_unlock(&out_lock);
    return n;
}
const char *hm_version(void) { return eng_version(); }
