# SPDX-License-Identifier: GPL-3.0-or-later
"""Generate a 7.1.4 E-AC-3 JOC routing check with jocforge 1.3.0."""
import math
import pathlib
import struct
import subprocess
import sys
import tempfile

# Six independent probes in sequence. Keep a gap to measure leakage and timing.
order = "FL,FR,FC,LFE,BL,BR,SL,SR,TFL,TFR,TBL,TBR"
with tempfile.TemporaryDirectory() as work:
    path = pathlib.Path(work) / "probes.pcm"
    with path.open("wb") as out:
        for c in [2, 8, 11, 4, 7, 3]:
            for i in range(6144):
                sample = [0.] * 12
                if 512 <= i < 4608:
                    hz = 46.875 if c == 3 else 937.5
                    sample[c] = 0.1 * math.sin(math.tau * i * hz / 48000)
                out.write(struct.pack("<12f", *sample))
    subprocess.run(["jocforge", "encode-pcm", str(path), str(pathlib.Path(sys.argv[1]).absolute()),
                    "--input-format", "f32le", "--sample-rate", "48000", "--channel-layout", "7.1.4",
                    "--channel-order", order, "--joc-layout", "idx3", "--data-rate", "1024",
                    "--custom-dialnorm", "-24", "--line-mode-drc-profile", "none",
                    "--rf-mode-drc-profile", "none"], check=True)
