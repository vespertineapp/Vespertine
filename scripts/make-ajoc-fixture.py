# SPDX-License-Identifier: GPL-3.0-or-later
"""Create a short A-JOC routing test. Requires iclforge 0.14.0b1 and numpy."""
from pathlib import Path
from iclforge import ac4
import numpy as np
import sys

# Seven fixed objects, one moving from centre to top rear right, and a 47 Hz LFE.
points = [(0, 0, 0), (1, 0, 1), (0, 1, 0), (1, .5, 0), (.5, 0, 0), (1, 0, 0), (1, 1, 0), (0, 0, 1)]
objects = [ac4.ObjectConfig(properties=ac4.ObjectProperties(x=x, y=y, z=z))
           for x, y, z in points]
objects.append(ac4.ObjectConfig(lfe=True))
cfg = ac4.EncoderConfig(bitrate_kbps=256, experimental=ac4.Experimental(objects=True),
                        objects=ac4.ObjectsConfig(objects=objects, downmix_signals=5))
enc = ac4.Encoder.create(cfg)
samples = np.arange(2048 * 12) / 48000
frequencies = [562.5, 1687.5, 2812.5, 4687.5, 6187.5, 3562.5, 8437.5, 937.5, 47]
signal = np.array([.06 * np.sin(2 * np.pi * hz * samples) for hz in frequencies], dtype=np.float32)
move = ac4.ObjectMetadataUpdate(object=4, sample=10240, ramp_samples=1024,
                                properties=ac4.ObjectProperties(x=1, y=1, z=1))
frames = list(enc.encode(signal, updates=[move])) + enc.flush()
Path(sys.argv[1]).write_bytes(b"".join(b"\xac\x40" + len(f.data).to_bytes(2, "big") + f.data for f in frames))
