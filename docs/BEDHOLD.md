# Bedhold in Vespertine 1.5

When the local TrueHD or DD+ object renderer loses a packet but the
channel mix is available, playback fades to that mix over the held
240 frames (5 ms at 48 kHz). The gain comes from the aligned samples
before the fault and stays fixed while the channel mix plays. The
receiver and system rendering paths do not use this recovery.

## Returning to objects

[SceneRecovery](../Packages/VespertineKit/Sources/VespertineAudio/SceneRecovery.swift)
counts attempts per decoding timeline. Three charged attempts cover
all faults, including checks that fail. Retries are automatic when a slot
is available. There is no new setting.

- The first check is a level test. Warm
  up for 6,144 frames, start at an intact restart and check at least
  6,624 pairs through the end of the packet. Require agreement within
  1.5 dB against the scaled channels, excluding LFE. A level failure
  ends that attempt. A quiet window plays on channels and waits for
  another restart in the same attempt. Silence against an active reference
  and a loud render over a quiet reference fail outright.
- A charge covers a success, a rejection, an interrupted attempt or
  a two-second timeout. A timeout refunds the slot if the last complete
  window was quiet. A refunded opening attempt leaves the initial rule
  in force. Concealed channel frames prevent a return.
- After a spent slot, keep the renderer idle until at least 41,856
  frames on channels. Then [TrueHD](../Packages/VespertineKit/Sources/VespertineAudio/TrueHDObjectDecoder.swift)
  can open on a valid major sync and [JOC](../Packages/VespertineKit/Sources/VespertineAudio/JOCDecoder.swift)
  on a complete six-block unit. Verify only after both the warm-up and
  48,000 frames from the last switch to channels. A hit during the wait
  costs nothing. A hit inside a check discards the whole candidate.
- Retry comparisons use at least 6,624 pairs, through the end of the
  packet. First compare every millisecond on its own, with the energy of
  all channels but LFE combined and LFE separate. Reject a difference
  over 12 dB above the noise floor, or a correlation below −0.9.
  Then judge the whole window. Reject a gap over 3 dB,
  correlation below −0.5 or normalized high-frequency distance above
  0.25. Above 1.5 dB or with candidate energy at or below the quiet floor,
  wait for another window. A marginal pass needs two consecutive passes.
  A pass is marginal within 10 dB of the floor, above 1 dB of level
  difference, below 0.5 correlation or above 0.10 distance. None of the
  checked samples count toward the next gain estimate. Measuring resumes
  with the next ordinary packet.
- Fade back over 240 frames. Retain a further 240 for a later loss.
  After the third charge, a new loss stays on channels. A new track or
  decoder restart gets a fresh history. Seeking by replay rebuilds the
  history up to the target. A short forward advance keeps the same
  timeline.

The signal path follows source frames at the playhead, even if the
decoder has read through several losses. It shows the interruption
from the end of the outgoing fade through the return fade. A selected
channel mix stays selected. A TrueHD seek that plays channels during
catch-up keeps the separate seek label.

## Offline checks

These measurements are from the version that introduced the three
attempts (`0a4da002`), before retries compared every millisecond and
the whole packet.

The comparison is with the earlier single-return version (`a9e9de3a`),
called main below. On short clips, **25 of 37** damaged copies returned,
at the same positions as main. All 37 outputs matched main bit for bit, totaling 1,896,616 full object frames (39.513 of 50 seconds).
The three clean short and three clean long renders also matched main.
The player matched the C retry output on all 52 timelines. Across 49
player returns, the raw accepted candidates and all full object samples
after the fades matched the clean render. A level check alone cannot
detect every incorrect render.

We repeated each fixture to 180 seconds. All nine damaged tracks had
five packet faults. Main returned once on each. Full object time
includes the opening and excludes both fades. Loudness differences
use 18 consecutive ten-second windows against the clean render.

| Damage | Layout | Returns | Object seconds, main → retry | Mean absolute LU, main → retry | Peak absolute LU, main → retry |
| --- | --- | ---: | ---: | ---: | ---: |
| Spaced | TrueHD | 3 | 53.650 → 130.408 | 0.065461 → 0.026019 | 0.093222 → 0.094171 |
| Spaced | DD+ 7.1.4 | 3 | 53.712 → 130.620 | 0.433575 → 0.170985 | 0.617570 → 0.617521 |
| Spaced | DD+ 9.1.6 | 3 | 53.712 → 130.460 | 0.263668 → 0.105071 | 0.379234 → 0.379383 |
| Clustered | TrueHD | 3 | 53.650 → 164.629 | 0.065461 → 0.008046 | 0.093222 → 0.094305 |
| Clustered | DD+ 7.1.4 | 3 | 53.712 → 164.988 | 0.433575 → 0.052650 | 0.617570 → 0.617219 |
| Clustered | DD+ 9.1.6 | 3 | 53.712 → 164.668 | 0.263668 → 0.035766 | 0.379234 → 0.379243 |
| Interrupted | TrueHD | 2 | 53.298 → 91.283 | 0.065638 → 0.046297 | 0.093216 → 0.093866 |
| Interrupted | DD+ 7.1.4 | 2 | 53.424 → 91.270 | 0.436168 → 0.306722 | 0.617263 → 0.617476 |
| Interrupted | DD+ 9.1.6 | 2 | 53.424 → 91.110 | 0.262716 → 0.184338 | 0.379118 → 0.379438 |

The spaced plan flipped the low bit of the last byte of packets at 8%, 30%, 52%, 74%
and 93% of the packet count, rounding down. The clustered plan moved
the 52% hit to 250 ms (TrueHD) or 256 ms (DD+) after the 30% hit.
The interrupted plan moved the last hit into the opening check, at
packet 17,762 or 459 respectively. This discarded 3,200 TrueHD pairs
or 3,072 DD+ pairs. The check consumed one of the three slots.

## Renderer cost on the spaced tracks

We measured thread CPU in the player packet loops, including renderer
open, replacement and push while channels played. The rate
uses each run's own time from loss to return marker or end.
Refill includes those calls, packet reads, routing, copies, checking
and instrumentation. The columns overlap.

| Layout | Codec CPU ms on channels, main → retry | Extra ms per track | Extra CPU ms per second on channels | Refill CPU ms per track second, main → retry |
| --- | ---: | ---: | ---: | ---: |
| TrueHD | 5.086 → 6.541 | +1.454 | +0.092 | 16.060 → 10.407 |
| DD+ 7.1.4 | 20.464 → 72.250 | +51.786 | +1.302 | 20.366 → 45.664 |
| DD+ 9.1.6 | 22.476 → 91.648 | +69.171 | +1.673 | 23.220 → 51.983 |

In the final build, the longest timed object codec call on channels
took 2.612 ms elapsed. The longest refill took 12.396 ms elapsed.
The table compares one pass per build on a shared Mac. Timings vary
with load. This test used repeated fixtures and no audio device.
It gives no latency bound or evidence of audibility.

[Recovery tests](../Packages/VespertineKit/Tests/VespertineAudioTests/SceneRecoveryTests.swift)
cover verification, cooldown, repeated faults, seeking and a simulated
gapless join. The [long tests](../Packages/VespertineKit/Tests/VespertineAudioTests/SceneLongTests.swift)
check the intervals after each return. The Bedhold repository contains
the comparison harness in `bench/vespertine` and the packet plans and
reproduction commands in `docs/measurements.md`.
