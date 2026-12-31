/* SPDX-License-Identifier: GPL-3.0-only */
#pragma once
#include <stdint.h>
#include <stdbool.h>

/* Le firmware tourne dans le fil audio (hm_render). Le reste de l'app lui parle par une file, et lit des copies. */

enum { HM_LCD = 240, HM_FLASH = 0x100000, HM_SAMPLE = 0x14000 };

/* L'ordre des boutons et encodeurs est celui de panel.c. */
enum { HB_FX, HB_SCL, HB_ENV, HB_LFO, HB_EDIT, HB_GLO, HB_HOME, HB_SAVE, HB_ARP, HB_SEQ, HB_PLAY, HB_REC, HB_OCTDN, HB_OCTUP };
enum { HE_SELECT, HE_ALGO, HE_PRESET, HE_K1, HE_K2, HE_K3, HE_K4 };

typedef struct {
    uint32_t leds, key_leds;    /* un bit par bouton, un bit par touche */
    uint32_t unsaved;           /* bits 0..3 : projets A..D à enregistrer ; 4 : motif hors projet */
    int32_t loaded;             /* projet chargé, -1 aucun */
    uint32_t frame;             /* change à chaque nouvelle image de l'écran */
    bool playing;
    uint32_t clock;             /* 0 : son propre tempo ; 1 : suit l'horloge MIDI du Mac */
    uint32_t bpm;
    uint32_t track;             /* la piste choisie, 0..7 */
    uint32_t midi_seen;         /* messages MIDI reçus depuis l'ouverture (hors horloge) */
    uint32_t midi_sent;         /* notes envoyées */
    bool sends_clock;           /* GLO SYNC : l'horloge part avec les notes */
} hm_state_t;

void hm_boot(const uint8_t *flash);     /* avant hm_render ; NULL : première fois, projets de démo */
void hm_render(float *left, float *right, uint32_t frames, uint64_t host_time);     /* un seul fil à la fois ; right peut être NULL ;
                                           host_time : quand ce bloc sera entendu (mach), 0 inconnu */

void hm_button(uint32_t button, bool down);
void hm_key(uint32_t key, bool down);
void hm_encoder(uint32_t encoder, int32_t steps);
void hm_master(uint32_t value);         /* 0..1023 */
void hm_save(void);
void hm_midi(uint32_t usb_packet, uint64_t host_time);      /* un paquet USB-MIDI, et son heure d'arrivée (mach) */
void hm_follow_clock(bool on);

/* La sortie MIDI : chaque frappe entendue, sauf celles que du MIDI reçu a jouées, et l'horloge si on la demande. */
typedef struct { uint64_t time; uint32_t packet; } hm_out_t;       /* time (mach) : quand cette frappe s'entendra */
enum { HM_OUT_DRUMS, HM_OUT_TRACKS };   /* une note par piste sur le canal batterie, ACID sur le sien ; ou un canal par piste, en hauteur */
void hm_out_mode(uint32_t mode);
void hm_send_clock(bool on);
uint32_t hm_out_read(hm_out_t *out, uint32_t max);     /* un seul lecteur */
void hm_out_wait(uint32_t microseconds);                /* rend la main dès qu'un message est prêt */

/* L'enregistrement : le fil audio remplit un anneau de 12 s, un autre fil le vide. */
uint32_t hm_record(bool on);            /* armer (attend le premier son ou PLAY) ou arrêter ; rend le numéro de l'ordre */
uint32_t hm_record_done(void);          /* le dernier ordre exécuté par le fil audio */
uint32_t hm_record_read(float *stereo, uint32_t frames);        /* un seul lecteur */
#define HM_STEMS 9                      /* huit pistes, puis le retour des effets : leur somme est le mix avant son limiteur */
uint32_t hm_record_ready(void);         /* trames en attente */
void hm_record_stem(uint32_t k, float *stereo, uint32_t frames);     /* au plus hm_record_ready() ; avant le hm_record_read des mêmes trames */
uint32_t hm_record_lost(void);          /* trames perdues depuis l'armement, faute de lecteur */

/* Les jeux de samples USR1..3 (k 0..2), images identiques à celles de la flash. */
bool hm_sample_write(uint32_t k, const uint8_t *image, uint32_t n);     /* n 0 : vider ; faux : une écriture est déjà en cours */
int hm_sample_result(void);             /* 0 en cours, 1 fait, -1 refusé par la machine */
void hm_sample_read(uint32_t k, uint8_t *image);        /* HM_SAMPLE octets */
void hm_sample_assign(uint32_t k, uint32_t slot);       /* sur la piste choisie */
/* La piste choisie rejoue une boucle découpée : pas i (1/16) -> case chop[i] (-1 : rien), décalée de micro[i] centièmes de pas. */
bool hm_loop_write(uint32_t k, uint32_t steps, const int8_t *chop, const int8_t *micro);
bool hm_loop_undo(void);                /* rend à la piste ce qu'elle jouait */
int hm_loop_result(void);               /* 0 en cours, 1 fait, -1 refusé */

/* Un projet entier, par emplacement (0..3) : trois blocs d'octets, au format de l'éditeur web d'origine. */
enum { HM_RECORD = 3840, HM_LOCKS = 3208, HM_VARS = 3584 };
typedef struct {
    char name[13];
    uint32_t bpm, sets, variations, locks;      /* sets : un bit par jeu USR qu'il fait jouer */
    char model[8][8];
    uint16_t steps[8];                          /* les 16 premiers pas de chaque piste */
} hm_info_t;
typedef struct { char name[13]; bool filled; uint32_t bpm, sets; } hm_slot_t;
bool hm_project_read(uint32_t slot);            /* tel qu'on l'entend, modifications comprises ; puis attendre hm_project_result */
void hm_project_take(uint8_t *record, uint8_t *locks, uint8_t *vars, uint32_t n[3]);
/* le range dans slot, puis charge l'emplacement load (-1 : rien) ; n[0] = 0 vide slot. La machine doit être à l'arrêt. */
bool hm_project_write(uint32_t slot, const uint8_t *record, const uint8_t *locks, const uint8_t *vars, const uint32_t n[3], int32_t load);
int hm_project_result(void);    /* 0 en cours ; 1 fait ; 2 rangé, pas chargé ; -1 refusé ; -2 occupée ou en lecture ; -3 vide ; -4 mémoire */
bool hm_project_info(const uint8_t *record, const uint8_t *locks, const uint8_t *vars, const uint32_t n[3], hm_info_t *info);   /* faux : abîmé */
bool hm_project_same(const uint8_t *record, const uint8_t *other);      /* HM_RECORD octets ; la piste choisie ne compte pas */
void hm_slots(hm_slot_t slots[4]);

/* Les pas des huit pistes, tels que la machine les montre (une piste qui suit Grids : le motif de Grids). */
typedef struct {
    bool on, acc, slide, tie, locked;           /* locked : des verrous de réglage sont posés sur ce pas */
    uint8_t rat, cond;                          /* frappes - 1 ; probabilité, codes de la machine (0 : 100 %) */
    int8_t nt, micro;                           /* demi-tons depuis do 4 ; centièmes de pas, -50..50 */
} hm_step_t;
enum { HM_PLAIN, HM_ACID, HM_SMPL, HM_CHOP };   /* ce que veut dire la note, et si la piste se lie */
typedef struct {
    char model[8];
    uint8_t kind, grids, length, division, position;    /* grids : 1..3, ses pas ne s'éditent pas ; position : le pas joué */
    int8_t new_note;                            /* celle d'un pas qu'on allume */
    bool muted, solo, mute_waiting;
    hm_step_t step[64];
} hm_track_t;
typedef struct {
    hm_track_t track[8];
    char name[13];
    int32_t loaded;                             /* le motif lu : à redonner tel quel à chaque écriture */
    uint8_t variation, variations, queued;      /* 0..7 ; un bit par variation remplie ; queued : 1..8, 0 aucune */
    bool song, playing;                         /* song : une SONG joue, rien ne s'édite */
} hm_pattern_t;
void hm_pattern(hm_pattern_t *p);
void hm_step(const hm_pattern_t *seen, uint32_t track, uint32_t step, hm_step_t value);   /* sans effet si le projet ou la variation a changé */
void hm_length(const hm_pattern_t *seen, uint32_t track, uint32_t length);        /* 1..64 */
void hm_division(const hm_pattern_t *seen, uint32_t track, uint32_t division);    /* 0..9 : 1/4 1/8 1/16 1/32 8T 16T 1/2 1/1 2BAR 4BAR */
void hm_select(uint32_t track);
void hm_mute(uint32_t track);                   /* bascule, tout de suite ou à la mesure selon le réglage de la machine */
void hm_solo(uint32_t track);
void hm_variation(uint32_t v);                  /* en lecture : au début de la mesure ; deux fois : au pas suivant */

hm_state_t hm_state(void);
void hm_screen(uint16_t *rgb565);       /* 240 x 240 */
void hm_take_peaks(float *left, float *right);  /* le plus fort depuis le dernier appel */
bool hm_take_flash(uint8_t *flash);     /* vrai si la mémoire a changé depuis le dernier appel : elle est copiée */
const char *hm_version(void);

/* pour les vérifications seulement, sans fil audio en marche */
void eng_test_mute(uint32_t track);     /* bascule */
void eng_test_fill(void);
void eng_test_bpm(uint32_t bpm);
void eng_test_track(uint32_t track, uint32_t acid, uint32_t grids);
