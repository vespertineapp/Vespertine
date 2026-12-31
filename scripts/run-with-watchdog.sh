#!/bin/bash
# Runs a test command; if it is still running after the limit (seconds), prints the stacks of the test processes, stops
# them and fails, so a hung test shows where it is stuck instead of only running into the job's timeout.
#   scripts/run-with-watchdog.sh 600 swift test --package-path Packages/VespertineKit -c release
# A run can also stall for minutes and then go on (the threads the tests share all held by one of them), which the limit
# never sees. So when the command prints nothing for WATCHDOG_QUIET seconds (120 unless set, 0 turns it off), the stacks
# are printed then too, once for each quiet spell, and the run goes on.
# Only the command's own process tree is sampled and stopped, by process ID: other test runs on the same machine (a second
# checkout, another job on a shared runner) are left alone.
# Exits with the command's own status, once everything it printed has been passed on: the output goes through a pipe the
# script waits on, so the last lines (swift's "Exited with unexpected signal code" for a test process that died) can't be
# lost when the step ends. When the command fails, the crash reports of the test processes it started are printed
# (scripts/crash-reports.py; only reports of processes this command started, never another job's). After a run that looks
# like a crash (a signal, or no "Test run with" line) it waits up to WATCHDOG_REPORT_WAIT seconds (30 unless set) for the
# crash reporter to write one. A run that passes waits for nothing.
set -u
limit=$1; shift
quiet=${WATCHDOG_QUIET:-120}
report_wait=${WATCHDOG_REPORT_WAIT:-30}
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d -t watchdog)
output="$work/output"; pipe="$work/pipe"; seen="$work/pids"; began="$work/began"; expired="$work/expired"
trap 'rm -f "$output" "$pipe" "$seen" "$began" "$expired"; rmdir "$work" 2>/dev/null' EXIT
: > "$output"; : > "$seen"; touch "$began"
mkfifo "$pipe"
tee "$output" < "$pipe" &
teepid=$!
"$@" > "$pipe" 2>&1 &
pid=$!
echo "$pid" >> "$seen"

# The process IDs below $1, children first.
descendants() {
    local child
    for child in $(pgrep -P "$1" 2>/dev/null); do
        descendants "$child"
        echo "$child"
    done
}

# Prints the stacks of the test processes under the command.
stacks() {
    local p command
    for p in $(descendants "$pid"); do
        command=$(ps -o command= -p "$p" 2>/dev/null)
        case "$command" in
            *swiftpm-testing-helper*|*xctest*)
                echo "=== $p: $command"
                sample "$p" 3 -file "/tmp/sample-$p.txt" >/dev/null 2>&1 && cat "/tmp/sample-$p.txt" ;;
        esac
    done
}

# Beside the command: notes its processes (whose crash reports are this run's), prints stacks after a quiet spell and
# stops the command at the limit. The script itself only waits for the command, so a run that ends goes on at once.
watch() {
    local i size=0 now silent=0 sampled=false
    for ((i = 0; i < limit; i++)); do
        descendants "$pid" >> "$seen"
        sleep 1
        kill -0 "$pid" 2>/dev/null || return 0
        now=$(stat -f %z "$output" 2>/dev/null || echo 0)
        if [ "$now" != "$size" ]; then size=$now; silent=0; sampled=false; continue; fi
        silent=$((silent + 1))
        if [ "$quiet" -gt 0 ] && [ "$silent" -ge "$quiet" ] && ! $sampled; then
            sampled=true
            echo "::warning::Nothing printed for ${quiet} s (${i} s into the run). Stacks of the test processes follow; the run goes on."
            stacks
        fi
    done
    touch "$expired"
    echo "::error::Still running after ${limit} s. Stacks of the test processes follow."
    stacks
    local tree
    tree=$(descendants "$pid")
    for p in $tree "$pid"; do kill "$p" 2>/dev/null; done
    sleep 2
    for p in $tree "$pid"; do kill -9 "$p" 2>/dev/null; done
}
watch &
watcher=$!
# Not one of this shell's jobs any more: for a job that is killed, the shell itself prints "Terminated: 15" when it notices,
# sometimes after the command's last line and even though its wait is silent.
disown "$watcher"

wait "$pid"
status=$?
# The watcher and its sleep, by process ID. The watcher first: left alive when its sleep is stopped, it can still print
# "Terminated: 15" after the command's last line.
for p in "$watcher" $(descendants "$watcher"); do kill "$p" 2>/dev/null; done
gone_by=$((SECONDS + 5))
while kill -0 "$watcher" 2>/dev/null && [ "$SECONDS" -lt "$gone_by" ]; do sleep 0.02; done
# Everything the command printed, passed on before this script ends. Bounded: a process the command left behind that still
# holds the output would otherwise hold the step.
drained_by=$((SECONDS + 10))
while kill -0 "$teepid" 2>/dev/null && [ "$SECONDS" -lt "$drained_by" ]; do sleep 0.05; done
if kill -0 "$teepid" 2>/dev/null; then
    echo "::warning::Something the command started still holds its output; going on without the rest of it."
    kill "$teepid" 2>/dev/null
fi
wait "$teepid" 2>/dev/null

if [ -e "$expired" ]; then exit 1; fi
if [ "$status" != 0 ]; then
    wait_for=0
    if [ "$status" -gt 128 ] || grep -q 'unexpected signal code' "$output" || ! grep -q 'Test run with' "$output"; then
        wait_for=$report_wait
    fi
    python3 -I "$here/crash-reports.py" "$began" "$wait_for" --pids "$seen"
fi
exit "$status"
