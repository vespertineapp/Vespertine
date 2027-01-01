#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Run Vespertine's production route and worker on Linux or macOS."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def check():
    root = Path(__file__).resolve().parents[1]
    decoder = root.parent / 'ac4-decoder'
    if not (decoder / 'include/cac4.h').is_file():
        sys.exit('Check out Stageweft in ../ac4-decoder beside Vespertine.')
    kit = root / 'Packages/VespertineKit'
    fixture = kit / 'Tests/VespertineAudioTests/Fixtures/Formats/ajoc-move.ac4'
    (root / 'build').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root / 'build') as folder:
        work = Path(folder)
        env = os.environ.copy()
        if tables := env.get('VESPERTINE_STAGEWEFT_TABLES'):
            # Resolve before switching to the temporary package. The bit
            # writers need the matching symbol names in tables.json.
            source = Path(tables).resolve()
            env['VESPERTINE_STAGEWEFT_TABLES'] = str(source)
            directory = work / 'etsi-player/.build'
            directory.mkdir(parents=True)
            for name in ['books', 'qmf', 'aspx', 'acpl', 'metadata', 'ajoc', 'oamd', 'isf', 'tables.json']:
                if not (source / name).is_file():
                    sys.exit(f'Missing {source / name}. Supply the complete output of tools/books.py.')
                (directory / name).symlink_to(source / name)
            subprocess.run([sys.executable, '-B', decoder / 'spectral-tests/player_signals.py'],
                           cwd=directory.parent, check=True)
        else:
            directory = work / 'offline-player/.build'
            subprocess.run([sys.executable, '-B', decoder / 'tests/offline_player.py', work], check=True)
        # Force the two C entry points used by the shipped decoder into the
        # same executable. A symbol clash must fail the link or the run.
        legacy = work / 'Sources/VespertineAC4'
        (legacy / 'include').mkdir(parents=True)
        header = kit / 'Sources/CVespertineDTS/include/VespertineAC4.h'
        (legacy / 'include/VespertineAC4.h').write_text(header.read_text() + '\nint linked_probe(void);\n')
        (legacy / 'probe.c').write_text("""
#include "VespertineAC4.h"
#include <stdlib.h>
int linked_probe(void) { return 1; }
void vac4_close(VAC4Decoder *h) { abort(); }
bool vac4_seek(VAC4Decoder *h, uint64_t position) { abort(); }
""")
        test = work / 'Sources/Probe'
        test.mkdir()
        client = work / 'Sources/Client'
        (client / 'include').mkdir(parents=True)
        (client / 'include/Client.h').write_text('int check_client(void);\n')
        (client / 'client.c').write_text("""
#include <vespertine_ac4.h>
int check_client(void) {
    vac4_close(NULL);
    return vac4_seek(NULL, 0) == VAC4_INVALID;
}
""")
        shutil.copy(kit / 'Sources/VespertineAudio/StageweftPlayback.swift', test)
        shutil.copy(root / 'scripts/ac4/StageweftCheck.swift', test)
        (work / 'Package.swift').write_text(f"""// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Probe", platforms: [.macOS(.v14)],
    dependencies: [.package(path: {json.dumps(str(decoder))})],
    targets: [.target(name: "VespertineAC4"),
        .target(name: "Client", dependencies: [.product(name: "CAC4", package: "ac4-decoder")]),
        .executableTarget(name: "Probe", dependencies: [
            "Client", "VespertineAC4", .product(name: "Stageweft", package: "ac4-decoder"),
            .product(name: "VespertineAC4", package: "ac4-decoder", moduleAliases: ["VespertineAC4": "StageweftCompatibility"])])])
""")
        subprocess.run(['swift', 'run', '-j', '2', 'Probe', directory, fixture],
                       cwd=work, env=env, check=True)


if __name__ == '__main__':
    check()
