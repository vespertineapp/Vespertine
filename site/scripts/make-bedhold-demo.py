# Makes the data behind the timeline on /technology/bedhold/ from Bedhold's own four-second demo, measured the way
# the project's plot script measures it (examples/plot.py): RMS of each channel every 480 frames (10 ms), in dBFS.
#   In a Bedhold checkout:  make -j 4 demo          (writes build/demo/scene.wav, bed.wav and out.wav)
#   Here:                   python3 scripts/make-bedhold-demo.py <bedhold>/build/demo
# Writes src/data/bedhold-demo.json, and public/technology/bedhold-demo.m4a (out.wav as AAC, if macOS afconvert is
# present; the page's player is optional and never plays by itself). Standard library only.
from math import atan2, log10, pi
from pathlib import Path
from struct import iter_unpack
import json
import shutil
import subprocess
import sys
import wave

RATE = 48000
STEP = RATE // 100


def read(path):
    with wave.open(str(path), 'rb') as w:
        if w.getparams()[:4] != (2, 2, RATE, 4 * RATE):
            sys.exit(f'{path}: expected the demo\'s four seconds of 48 kHz 16-bit stereo')
        return list(iter_unpack('<hh', w.readframes(4 * RATE)))


def main(demo):
    out = read(demo / 'out.wav')
    left, right, place = [], [], []
    for i in range(0, len(out), STEP):
        block = out[i:i + STEP]
        pl = sum(s[0] ** 2 for s in block) / STEP
        pr = sum(s[1] ** 2 for s in block) / STEP
        left.append(round(10 * log10(pl / 32768 ** 2), 2))
        right.append(round(10 * log10(pr / 32768 ** 2), 2))
        # Where the sound sits between the two speakers: 0 left, 0.5 centre, 1 right (equal-power pan angle).
        place.append(round(atan2(pr ** 0.5, pl ** 0.5) / (pi / 2), 3))
    data = {
        'source': 'Bedhold make demo, build/demo/out.wav (examples/demo.py, examples/bedhold-wav.c)',
        'rate': RATE, 'step': STEP, 'seconds': 4, 'fault': 1.0, 'back': 3.0, 'fadeMs': 5,
        'left': left, 'right': right, 'place': place,
    }
    here = Path(__file__).resolve().parent.parent
    (here / 'src/data/bedhold-demo.json').write_text(json.dumps(data, separators=(',', ':')) + '\n')
    m4a = here / 'public/technology/bedhold-demo.m4a'
    if shutil.which('afconvert'):
        m4a.parent.mkdir(parents=True, exist_ok=True)
        m4a.unlink(missing_ok=True)
        subprocess.run(['afconvert', '-f', 'm4af', '-d', 'aac', '-b', '128000', str(demo / 'out.wav'), str(m4a)], check=True)
    print(f'{len(left)} windows; left {min(left)}..{max(left)} dBFS, right {min(right)}..{max(right)} dBFS')


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__ if __doc__ else 'usage: make-bedhold-demo.py <bedhold>/build/demo')
    main(Path(sys.argv[1]))
