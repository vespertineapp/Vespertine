#!/bin/zsh
# Exercise scripts/run-with-watchdog.sh with small commands in place of swift test, and crash reports written to a folder
# of the test's own (CRASH_REPORT_FOLDERS) instead of the machine's.
set -euo pipefail
zmodload zsh/datetime
watchdog="${0:A:h}/run-with-watchdog.sh"
work=$(mktemp -d)
work=${work:A}
trap 'rm -rf "$work"' EXIT
export CRASH_REPORT_FOLDERS="$work/reports"
mkdir -p "$CRASH_REPORT_FOLDERS"
out="$work/out"
checks=0

fail() {
  print -u2 -- "run-with-watchdog: $1"
  print -u2 -- "--- its output:"
  cat "$out" >&2
  exit 1
}

# Runs the watchdog with its output to $out; sets $code and $took (seconds).
run() {
  local start=$EPOCHREALTIME
  code=0
  bash "$watchdog" "$@" > "$out" 2>&1 || code=$?
  took=$(( EPOCHREALTIME - start ))
  checks=$((checks + 1))
}

# A crash report as macOS writes it: a header line, then JSON. $1 file name, $2 the process, $3 its parent.
report() {
  print -r -- '{"app_name":"swiftpm-testing-helper","bug_type":"309","name":"swiftpm-testing-helper"}' > "$1"
  print -r -- '{"pid":'$2',"parentPid":'$3',"procName":"swiftpm-testing-helper","parentProc":"swift-test",
"captureTime":"now","exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},
"termination":{"namespace":"SIGNAL","indicator":"Trace/BPT trap: 5"},"faultingThread":0,
"threads":[{"queue":"AVAudioPlayerNodeImpl.CompletionHandlerQueue","frames":[
{"imageIndex":0,"symbol":"dispatch_assert_queue_not","symbolLocation":188},
{"imageIndex":1,"symbol":"Pump.deinit","symbolLocation":180,"sourceFile":"PhonePlayer.swift","sourceLine":1030}]}],
"usedImages":[{"name":"libdispatch.dylib"},{"name":"VespertinePhonePlayerTests"}]}' >> "$1"
}

# A run that passes: its status, all of its output, and no time added to it.
run 60 sh -c 'echo one; echo two'
[[ $code == 0 ]] || fail "a passing run ended with $code"
[[ "$(<"$out")" == $'one\ntwo' ]] || fail "a passing run's output changed"
# The quickest of five: a busy machine can make any one of them slow, a watchdog that polls makes all of them slow.
best=$took
for attempt in 1 2 3 4; do
  run 60 sh -c 'echo one; echo two'
  if (( took < best )); then best=$took; fi
done
(( best < 0.8 )) || fail "a passing run took $best s at best"

# The command's status is kept, and a failure that isn't a crash (its run said how it ended) waits for no report.
WATCHDOG_REPORT_WAIT=30 run 60 sh -c 'echo "✘ Test run with 2 tests failed"; exit 3'
[[ $code == 3 ]] || fail "exit 3 became $code"
(( took < 3 )) || fail "an ordinary failure waited $took s for a crash report"
grep -q 'No crash report' "$out" || fail "an ordinary failure didn't say there was no crash report"

# Everything printed is passed on before the watchdog ends, even a burst at the very end. Read the moment it returns.
for attempt in 1 2 3 4 5; do
  run 60 sh -c 'seq 1 200000; echo "error: Exited with unexpected signal code 5"; exit 0'
  [[ "$(tail -n 1 "$out")" == "error: Exited with unexpected signal code 5" ]] || fail "the last line was lost (attempt $attempt)"
  [[ $(wc -l < "$out") -eq 200001 ]] || fail "lines were lost (attempt $attempt)"
done

# A test process that died: its report (written a moment later, as ReportCrash does) is printed, short, and only its own.
# Another job's report (another process, another parent) and an older one of this run's processes are not.
report "$CRASH_REPORT_FOLDERS/swiftpm-testing-helper-older.ips" 4242 4242
touch -t 202001010000 "$CRASH_REPORT_FOLDERS/swiftpm-testing-helper-older.ips"
cat > "$work/dies" <<SCRIPT
#!/bin/zsh
echo "◇ Test run started."
other="$CRASH_REPORT_FOLDERS/swiftpm-testing-helper-other-job.ips"
mine="$CRASH_REPORT_FOLDERS/swiftpm-testing-helper-this-run.ips"
# The helper is this process's child; the report names this process as its parent.
( sleep 2; source "$work/report-fn"; report "\$other" 1 1; report "\$mine" 99999 \$\$ ) > /dev/null 2>&1 &
echo "error: Exited with unexpected signal code 5"
exit 1
SCRIPT
chmod +x "$work/dies"
functions report > "$work/report-fn"
WATCHDOG_REPORT_WAIT=15 run 60 "$work/dies"
[[ $code == 1 ]] || fail "a crashed run ended with $code"
grep -q 'A test process crashed: swiftpm-testing-helper-this-run.ips' "$out" || fail "the run's own report wasn't printed"
grep -q 'SIGTRAP' "$out" || fail "the report's signal wasn't printed"
grep -q 'crashing thread 0: AVAudioPlayerNodeImpl.CompletionHandlerQueue' "$out" || fail "the crashing thread wasn't named"
grep -q 'Pump.deinit +180 (PhonePlayer.swift:1030)' "$out" || fail "the crashing thread's frames weren't printed"
if grep -q 'other-job\|older' "$out"; then fail "a report that isn't this run's was printed"; fi
(( took >= 1.5 && took < 10 )) || fail "waited $took s for a report written 2 s after the crash"

# A crash with no report at all: the wait is bounded.
WATCHDOG_REPORT_WAIT=2 run 60 sh -c 'echo "error: Exited with unexpected signal code 11"; exit 1'
[[ $code == 1 ]] || fail "a crash without a report ended with $code"
grep -q 'No crash report' "$out" || fail "a crash without a report didn't say so"
(( took >= 1.5 && took < 5 )) || fail "a crash without a report took $took s"

# Over the limit: stopped, and the run fails.
WATCHDOG_QUIET=0 WATCHDOG_REPORT_WAIT=0 run 2 sleep 30
[[ $code == 1 ]] || fail "a run over the limit ended with $code"
grep -q 'Still running after 2 s' "$out" || fail "a run over the limit didn't say so"
(( took < 8 )) || fail "a run over a 2 s limit took $took s"

# A quiet spell is reported and the run goes on to its own end.
WATCHDOG_QUIET=1 run 60 sh -c 'sleep 3; echo done'
[[ $code == 0 ]] || fail "a quiet run ended with $code"
grep -q 'Nothing printed for 1 s' "$out" || fail "the quiet spell wasn't reported"
[[ "$(tail -n 1 "$out")" == done ]] || fail "a quiet run's output was cut"

# Something the command left behind that still holds the output doesn't hold the step.
run 60 sh -c 'sleep 14 & echo left'
[[ $code == 0 ]] || fail "a run that left a process behind ended with $code"
grep -q '^left$' "$out" || fail "the output before the process was left behind was lost"
(( took < 12 )) || fail "a process left behind held the watchdog for $took s"

print -- "$checks watchdog checks passed"
