#include "FieldHTSBC.h"
#include "sbc_encoder.h"
#include "oi_codec_sbc.h"
#include <stdlib.h>

struct FieldHTSBC {
    SBC_ENC_PARAMS encoder;
    OI_CODEC_SBC_DECODER_CONTEXT decoder;
    OI_CODEC_SBC_CODEC_DATA_MONO decoder_data;
};

void fieldht_sbc_reset_decoder(FieldHTSBC *codec) {
    OI_CODEC_SBC_DecoderReset(&codec->decoder, codec->decoder_data.data,
                             sizeof(codec->decoder_data), 1, 1, 0);
}

void fieldht_sbc_reset_encoder(FieldHTSBC *codec, int digital) {
    memset(&codec->encoder, 0, sizeof(codec->encoder));
    codec->encoder.s16SamplingFreq = SBC_sf32000;
    codec->encoder.s16ChannelMode = SBC_MONO;
    codec->encoder.s16NumOfSubBands = 8;
    codec->encoder.s16NumOfBlocks = 16;
    codec->encoder.s16AllocationMethod = digital ? SBC_SNR : SBC_LOUDNESS;
    codec->encoder.u16BitRate = 88;
    SBC_Encoder_Init(&codec->encoder);
    codec->encoder.s16BitPool = 18;
}

FieldHTSBC *fieldht_sbc_create(void) {
    FieldHTSBC *codec = calloc(1, sizeof(*codec));
    if (codec) {
        fieldht_sbc_reset_encoder(codec, 0);
        fieldht_sbc_reset_decoder(codec);
    }
    return codec;
}

void fieldht_sbc_destroy(FieldHTSBC *codec) { free(codec); }

size_t fieldht_sbc_encode(FieldHTSBC *codec, const int16_t *samples, uint8_t *output, size_t capacity) {
    if (!codec || !samples || !output || capacity < 44) return 0;
    int16_t input[128];
    memcpy(input, samples, sizeof(input));
    return SBC_Encode(&codec->encoder, input, output);
}

size_t fieldht_sbc_decode(FieldHTSBC *codec, const uint8_t *input, size_t length,
                         int16_t *samples, size_t capacity, size_t *consumed) {
    *consumed = 0;
    /* Only accept the radio's standard 32 kHz mono SBC stream. */
    if (!codec || length < 4 || capacity < 128 || length > UINT32_MAX ||
        input[0] != 0x9c || (input[1] >> 6) != 1 || ((input[1] >> 2) & 3) != 0) return 0;
    const uint8_t *cursor = input;
    uint32_t remaining = (uint32_t)length;
    uint32_t pcm_bytes = 256;
    if (OI_CODEC_SBC_DecodeFrame(&codec->decoder, &cursor, &remaining, samples, &pcm_bytes) != OI_OK) return 0;
    *consumed = length - remaining;
    return pcm_bytes / sizeof(int16_t);
}
