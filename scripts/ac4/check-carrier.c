// SPDX-License-Identifier: GPL-3.0-or-later
// Check the shipped carrier against an independent MP4 packet index on stdin.
// Scope: untrimmed 48 kHz IMS with 2048 samples per AU (frame rate index 13).
#include "VespertineAC4.h"
#include <stdio.h>

static int32_t read_at(void *file, uint64_t at, uint8_t *dst, int32_t count) {
    if (at > INT64_MAX || fseeko(file, (off_t)at, SEEK_SET)) return -1;
    return (int32_t)fread(dst, 1, count, file);
}

static bool check(FILE *file, uint64_t length, int factor) {
    VAC4CarrierInfo info = {0};
    VAC4Carrier *carrier = vac4_carrier_open(file, read_at, length, false, factor == 1 ? 1 : 4, &info);
    if (!carrier) return false;
    int frames = factor * 2048;
    int16_t words[16384];
    uint8_t original[8192];
    uint64_t count = 0;
    bool success = false;
    if (info.factor != (unsigned)factor || info.baseRate != 48000) goto done;
    char line[256];
    while (fgets(line, sizeof(line), stdin)) {
        unsigned size;
        unsigned long long offset;
        int end = 0;
        // ffprobe may append a comma for an empty side-data section.
        if (sscanf(line, "%u,%llu%n", &size, &offset, &end) != 2) goto done;
        if (line[end] == ',') ++end;
        if (line[end] != '\n' && line[end] != 0) goto done;
        if (!size || size > sizeof(original) || size + 20 > (unsigned)frames * 4 ||
            read_at(file, offset, original, (int32_t)size) != (int32_t)size) goto done;
        if (vac4_carrier_read(carrier, words, frames) != frames ||
            (uint16_t)words[0] != 0xf872 || words[1] != 0x4e1f ||
            words[2] != (factor == 1 ? 0xd18 : 0xd38) ||
            (uint16_t)words[3] != (size + 4) * (factor == 1 ? 8 : 1) ||
            (uint16_t)words[4] != 0xac40 || (uint16_t)words[5] != size) goto done;
        // Include the odd final byte and every zero in the gap to the next burst.
        for (unsigned i = 0; i < (unsigned)frames * 4 - 12; ++i) {
            uint8_t got = (uint8_t)((uint16_t)words[6 + i / 2] >> (i % 2 ? 0 : 8));
            if (got != (i < size ? original[i] : 0)) goto done;
        }
        count++;
    }
    success = !ferror(stdin) && count && info.length == count * frames &&
              vac4_carrier_read(carrier, words, 1) == 0;
done:
    vac4_carrier_close(carrier);
    fprintf(stderr, "%s %d kHz, %llu complete bursts verified\n",
            success ? "PASS" : "FAIL", 48 * factor, (unsigned long long)count);
    return success;
}

int main(int argc, char **argv) {
    if (argc != 3 || (argv[2][0] != '1' && argv[2][0] != '4') || argv[2][1]) return 2;
    FILE *file = fopen(argv[1], "rb");
    if (!file || fseeko(file, 0, SEEK_END)) return 2;
    off_t length = ftello(file);
    bool ok = length > 0 && check(file, (uint64_t)length, argv[2][0] - '0');
    fclose(file);
    return ok ? 0 : 1;
}
