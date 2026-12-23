#!/usr/bin/env python3
"""Prints the crash reports a test run left behind, so a test process that died shows where and why in the job's log.

    scripts/crash-reports.py MARKER_FILE [WAIT_SECONDS]

Looks for reports of test processes (swiftpm-testing-helper, xctest, a *Tests bundle) written after MARKER_FILE was last
modified. The crash reporter writes a report a moment after the process dies, so with WAIT_SECONDS it waits for one to
show up (it stops waiting the moment one has) instead of finding nothing in a run that crashed in its last second.
Prints, for each: the signal, what the runtime said about the failure, the crashing thread's top frames, and the whole
report in a log group, on GitHub's own runners only: a report names the machine's folders and users, which a job log
anyone can read must not carry from a runner that is somebody's own computer. When there is none it says so and lists
the folders it looked in (also only there). Exits 0 either way.
"""
import json
import os
import re
import sys
import time

FOLDERS = [os.path.expanduser("~/Library/Logs/DiagnosticReports"), "/Library/Logs/DiagnosticReports"]
HOSTED = os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
TEST_PROCESS = re.compile(r"swiftpm-testing-helper|xctest|Tests")
FRAMES = 30


def new_reports(since):
    found = []
    for folder in FOLDERS:
        try:
            names = os.listdir(folder)
        except OSError:
            continue
        for name in names:
            if not name.endswith((".ips", ".crash")) or not TEST_PROCESS.search(name):
                continue
            path = os.path.join(folder, name)
            try:
                if os.stat(path).st_mtime > since:
                    found.append(path)
            except OSError:
                pass
    return sorted(found)


def summary(text):
    """The signal, the runtime's own words and the crashing thread of an .ips report (a header line, then JSON)."""
    try:
        body = json.loads(text.split("\n", 1)[1])
    except (IndexError, ValueError):
        return ["(not a JSON report)"]
    lines = []
    lines.append(f"process: {body.get('procName')}  captured: {body.get('captureTime')}")
    lines.append(f"exception: {body.get('exception')}")
    lines.append(f"termination: {body.get('termination')}")
    if body.get("asi"):
        lines.append(f"what the runtime said: {json.dumps(body['asi'])}")
    images = body.get("usedImages", [])
    threads = body.get("threads", [])
    index = body.get("faultingThread")
    if isinstance(index, int) and index < len(threads):
        thread = threads[index]
        lines.append(f"crashing thread {index}: {thread.get('name') or thread.get('queue') or ''}")
        for frame in thread.get("frames", [])[:FRAMES]:
            image = images[frame["imageIndex"]].get("name") if frame.get("imageIndex", -1) < len(images) else "?"
            where = f" ({frame['sourceFile']}:{frame.get('sourceLine')})" if frame.get("sourceFile") else ""
            lines.append(f"  {image}  {frame.get('symbol', '?')} +{frame.get('symbolLocation', 0)}{where}")
    return lines


def main():
    marker = sys.argv[1]
    wait = float(sys.argv[2]) if len(sys.argv) > 2 else 0
    since = os.stat(marker).st_mtime
    deadline = time.monotonic() + wait
    reports = new_reports(since)
    while not reports and time.monotonic() < deadline:
        time.sleep(1)
        reports = new_reports(since)
    if not reports:
        print("::warning::No crash report of a test process was written after the run began.")
        for folder in FOLDERS if HOSTED else []:
            print(f"{folder}:")
            try:
                for name in sorted(os.listdir(folder))[-20:]:
                    print(f"  {name}")
            except OSError as error:
                print(f"  ({error.strerror})")
        return
    for path in reports:
        with open(path, errors="replace") as handle:
            text = handle.read()
        print(f"::error::A test process crashed: {os.path.basename(path)}")
        print("\n".join(summary(text)))
        if HOSTED:
            print(f"::group::The whole report, {os.path.basename(path)}")
            print(text)
            print("::endgroup::")


if __name__ == "__main__":
    main()
