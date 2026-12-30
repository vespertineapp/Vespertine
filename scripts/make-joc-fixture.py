# SPDX-License-Identifier: GPL-3.0-or-later
"""Generate a 7.1.4 or 9.1.6 E-AC-3 JOC routing check with jocforge 1.3.0."""
import argparse
import math
import pathlib
import struct
import subprocess
import tempfile

# Six independent probes in sequence. Keep a gap to measure leakage and timing.
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("output", type=pathlib.Path)
parser.add_argument("--wide", action="store_true", help="probe the 9.1.6 wides and middle heights")
args = parser.parse_args()
probes = [12, 13, 14, 15, 9, 10] if args.wide else [2, 8, 11, 4, 7, 3]
order = "FL,FR,FC,LFE,BL,BR,SL,SR,TFL,TFR,TBL,TBR"
if args.wide:
    order += ",WL,WR,TML,TMR"
channels = len(order.split(","))
with tempfile.TemporaryDirectory() as work:
    path = pathlib.Path(work) / "probes.pcm"
    with path.open("wb") as out:
        for c in probes:
            for i in range(6144):
                sample = [0.] * channels
                if 512 <= i < 4608:
                    hz = 46.875 if c == 3 else 937.5
                    sample[c] = 0.1 * math.sin(math.tau * i * hz / 48000)
                out.write(struct.pack(f"<{channels}f", *sample))
    subprocess.run(["jocforge", "encode-pcm", str(path), str(args.output.absolute()),
                    "--input-format", "f32le", "--sample-rate", "48000", "--channel-layout", "9.1.6" if args.wide else "7.1.4",
                    "--channel-order", order, "--joc-layout", "idx3", "--data-rate", "1024",
                    "--custom-dialnorm", "-24", "--line-mode-drc-profile", "none",
                    "--rf-mode-drc-profile", "none"], check=True)
