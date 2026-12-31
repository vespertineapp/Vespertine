#!/usr/bin/env python3
"""Prints the crash reports a test run left behind, so a test process that died shows where and why in the job's log.

    scripts/crash-reports.py MARKER_FILE [WAIT_SECONDS] [--pids PID_FILE]

Looks for reports of test processes (swiftpm-testing-helper, xctest, a *Tests bundle) written after MARKER_FILE was last
modified. With --pids, only reports of a process listed in PID_FILE (one ID a line), or started by one, count: on a Mac
that runs other jobs (or other checkouts) at the same time, their crashes are theirs. scripts/run-with-watchdog.sh lists
its command and every process it saw under it. The crash reporter writes a report a moment after the process dies, so with
WAIT_SECONDS it waits for one to show up (it stops waiting the moment one has) instead of finding nothing in a run that
crashed in its last second. A report still being written is read again until it is whole, within the same wait.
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
# Other folders instead, for scripts/test-run-with-watchdog.sh (separated by ":").
if os.environ.get("CRASH_REPORT_FOLDERS"):
    FOLDERS = os.environ["CRASH_REPORT_FOLDERS"].split(os.pathsep)
HOSTED = os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
TEST_PROCESS = re.compile(r"swiftpm-testing-helper|xctest|Tests")
FRAMES = 30


def body(text):
    """The JSON after an .ips report's header line, or None (not one, or not yet whole)."""
    try:
        return json.loads(text.split("\n", 1)[1])
    except (IndexError, ValueError):
        return None


def process_ids(text):
    """The process and its parent, from an .ips report or an old-style .crash one; None while it can't be read."""
    parsed = body(text)
    if parsed is not None:
        return {parsed.get("pid"), parsed.get("parentPid")} - {None}
    ids = re.findall(r"^(?:Process|Parent Process):.*\[(\d+)\]", text, re.MULTILINE)
    return {int(found) for found in ids} or None


def read(path):
    try:
        with open(path, errors="replace") as handle:
            return handle.read()
    except OSError:
        return ""


def new_reports(since, pids=None):
    """Reports written since `since`; with `pids`, only those of these processes or their children. A report that can't be
    read yet is left for the next look."""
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
                if os.stat(path).st_mtime <= since:
                    continue
            except OSError:
                continue
            if pids is not None:
                ids = process_ids(read(path))
                if ids is None or not ids & pids:
                    continue
            found.append(path)
    return sorted(found)


def summary(text):
    """The signal, the runtime's own words and the crashing thread of an .ips report (a header line, then JSON)."""
    report = body(text)
    if report is None:
        return ["(not a JSON report)"]
    lines = []
    lines.append(f"process: {report.get('procName')}  captured: {report.get('captureTime')}")
    lines.append(f"exception: {report.get('exception')}")
    lines.append(f"termination: {report.get('termination')}")
    if report.get("asi"):
        lines.append(f"what the runtime said: {json.dumps(report['asi'])}")
    images = report.get("usedImages", [])
    threads = report.get("threads", [])
    index = report.get("faultingThread")
    if isinstance(index, int) and index < len(threads):
        thread = threads[index]
        lines.append(f"crashing thread {index}: {thread.get('name') or thread.get('queue') or ''}")
        for frame in thread.get("frames", [])[:FRAMES]:
            image = images[frame["imageIndex"]].get("name") if frame.get("imageIndex", -1) < len(images) else "?"
            where = f" ({frame['sourceFile']}:{frame.get('sourceLine')})" if frame.get("sourceFile") else ""
            lines.append(f"  {image}  {frame.get('symbol', '?')} +{frame.get('symbolLocation', 0)}{where}")
    return lines


def main():
    args = sys.argv[1:]
    pids = None
    if "--pids" in args:
        at = args.index("--pids")
        with open(args[at + 1]) as handle:
            pids = {int(line) for line in handle.read().split() if line.isdigit()}
        del args[at:at + 2]
    marker = args[0]
    wait = float(args[1]) if len(args) > 1 else 0
    since = os.stat(marker).st_mtime
    deadline = time.monotonic() + wait
    reports = new_reports(since, pids)
    while not reports and time.monotonic() < deadline:
        time.sleep(1)
        reports = new_reports(since, pids)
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
        text = read(path)
        print(f"::error::A test process crashed: {os.path.basename(path)}")
        print("\n".join(summary(text)))
        if HOSTED:
            print(f"::group::The whole report, {os.path.basename(path)}")
            print(text)
            print("::endgroup::")


if __name__ == "__main__":
    main()
