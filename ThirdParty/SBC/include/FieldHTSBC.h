#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct FieldHTSBC FieldHTSBC;
FieldHTSBC *fieldht_sbc_create(void);
void fieldht_sbc_destroy(FieldHTSBC *codec);
void fieldht_sbc_reset_encoder(FieldHTSBC *codec, int digital);
void fieldht_sbc_reset_decoder(FieldHTSBC *codec);
/* Exactly 128 mono PCM samples in, one 32 kHz / bitpool 18 SBC frame out. */
size_t fieldht_sbc_encode(FieldHTSBC *codec, const int16_t *samples, uint8_t *output, size_t capacity);
/* Returns PCM sample count; consumed is zero on malformed/unsupported input. */
size_t fieldht_sbc_decode(FieldHTSBC *codec, const uint8_t *input, size_t length,
                         int16_t *samples, size_t capacity, size_t *consumed);
