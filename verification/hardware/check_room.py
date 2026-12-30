#!/usr/bin/env python3
"""Read-only consistency check for an original Vespertine measurement folder.

Does not open Core Audio. Passing verifies the saved evidence, not acoustic accuracy.
SPDX-License-Identifier: GPL-3.0-or-later
"""
import argparse
import csv
import hashlib
import json
import math
from pathlib import Path
import sys


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            checksum.update(block)
    return checksum.hexdigest()


def check(root, physical=False):
    def file(name):
        path = root / name
        require(Path(name).name == name and not path.is_symlink() and path.is_file(),
                f"Missing or unsafe measurement file {name!r}")
        return path

    def read(name):
        return json.loads(file(name).read_text(encoding="utf-8"))

    status = read("status.json")
    require(status["phase"] == "finished" and not status["issues"], "Measurement incomplete or has issues")
    simulated = status["simulated"]
    require(type(simulated) is bool and not (physical and simulated), "Physical run required")
    session = read("session.json")
    profile = read("room-profile.json")
    require(profile["sessionID"] == session["id"], "Profile belongs to another run")
    require(not physical or profile["deviceUID"] != "sim-out", "Simulated output")
    for key in ("deviceUID", "layout", "channelMap"):
        require(profile[key] == session[key], f"Profile differs from session in {key}")
    cal = digest(file("microphone-calibration.txt"))
    require(profile["calibrationSHA256"] == session["mic"]["calibrationSHA256"] == cal,
            "Calibration checksum mismatch")
    entries = session["channelMap"]["entries"]
    outputs = {item["speaker"]: item["output"] for item in entries}
    require(outputs and len(entries) == len(outputs) == len(set(outputs.values()))
            and min(outputs.values()) >= 0, "Missing or ambiguous output mapping")
    seen, positions, channels = set(), set(), set()
    for capture in session["captures"]:
        if capture["quality"] != "accepted":
            continue
        speaker, pos = capture["speaker"], capture["position"]
        require(speaker in outputs and isinstance(pos, int) and pos >= 0, "Unexpected capture")
        require((speaker, pos) not in seen, "Duplicate accepted capture")
        seen.add((speaker, pos))
        positions.add(pos)
        wav = file(capture["recording"])
        meta = read(wav.stem + ".json")
        require(wav.suffix == ".wav" and meta["file"] == wav.name, "Wrong audio sidecar")
        require(digest(wav) == meta["sha256"] == capture["recordingSHA256"], f"Changed recording {wav.name}")
        require(meta["frames"] > 0 and meta["sampleRate"] == capture["sampleRate"] > 0, "Invalid audio format")
        require(outputs[speaker] == meta["outputChannel"], f"Output mismatch for {speaker}")
        channels.add(meta["inputChannel"])
        with file(f"response-p{pos + 1}-{speaker}.csv").open(encoding="utf-8", newline="") as stream:
            last = 0
            rows = 0
            for row in csv.DictReader(stream):
                freq, raw, correction, calibrated, normalized = (float(row[key]) for key in
                    ("frequency_hz", "raw_db", "mic_compensation_db", "calibrated_db", "calibrated_normalised_db"))
                require(math.isfinite(freq) and freq > last and math.isfinite(normalized)
                        and abs(raw + correction - calibrated) < 0.00021, f"Bad response for {speaker} at {freq} Hz")
                rows += 1
                last = freq
            require(rows >= 2, "Empty response")
    require(positions == set(range(len(positions))) and len(channels) == 1, "Missing position or changed input channel")
    require(len(seen) == len(outputs) * len(positions), "Incomplete speaker coverage")
    fields = ["measured", "positionCurves"]
    if len(outputs) > 1:
        fields.append("alignment")
    for key in fields:
        pairs = profile[key]
        require(len(pairs) == 2 * len(outputs) and set(pairs[::2]) == set(outputs), f"Incomplete {key}")
    for curves in profile["positionCurves"][1::2]:
        require(len(curves) == len(positions), "Incomplete position curves")
    for curve in profile["measured"][1::2]:
        hz, db = curve["frequencies"], curve["db"]
        require(len(hz) == len(db) >= 2 and all(math.isfinite(v) for v in hz + db)
                and hz[0] > 0 and all(a < b for a, b in zip(hz, hz[1:])), "Invalid mean curve")
    mode = "SIMULATED" if simulated else "DEVICE"
    spots = "position" if len(positions) == 1 else "positions"
    return f"{mode} · {len(outputs)} speakers · {len(positions)} {spots} · {len(seen)} accepted sweeps · input {channels.pop() + 1}"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--physical", action="store_true", help="reject runs flagged as simulated")
    args = parser.parse_args()
    try:
        print(check(args.folder, args.physical))
    except (ValueError, OSError, KeyError, TypeError, IndexError, csv.Error) as exc:
        sys.exit(f"Room check failed: {exc}")
