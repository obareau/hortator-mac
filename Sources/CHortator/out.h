/* SPDX-License-Identifier: GPL-3.0-only */
#pragma once
#include <stdint.h>
typedef struct { uint64_t at; uint32_t packet; } eng_out_t;        /* at : le numéro de l'échantillon où il s'entend */
uint32_t eng_out(eng_out_t *o);         /* au plus 256, dans l'ordre */
uint64_t eng_position(void);
void eng_out_mode(uint32_t m);
void eng_send_clock(int on);
uint32_t eng_sends_clock(void);

#define ENG_STEMS 9u            /* huit pistes, puis les effets */
#define ENG_TAP 1024u           /* un anneau, rangé au numéro de l'échantillon */
const float *eng_stem(uint32_t k, uint32_t side);
