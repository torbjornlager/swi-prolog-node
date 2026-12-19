# PID quarantine experiment, 19 December 2026

> Historical results below cover the earlier allocators. The [current native design](CROSS_NODE_ARCHITECTURE.md) shares a ten-minute quarantine between PIDs and ten-digit monitor references.

The local branch `codex/pid-quarantine` starts with quarantine at `a9db68b`.
Commit `003b154` changes the monitor allocator and `da7e970` changes wire text.
Both changes are experimental. The runtime dependency and production images
remain unchanged.

## Monitor allocation

Explicit monitor/2 calls and both WebSocket spawn paths now allocate from
one process-wide sequence with 128 fresh random bits per reference. The
allocator retains a counter. It needs no registry of completed references.
Existing live monitor rows, delivery, demonitor and mailbox flushing retain
their jobs. A stale down event with an old explicit reference cannot match
a later allocation from that sequence. PID-only events remain subject to
address reuse after quarantine.

The Prolog reference is a large integer. JSON clients must preserve the
decimal string as received. The existing JSON encoder already converts wide
integers to decimal strings. The separate make_ref/1, promise and namespace
allocators have not changed. These can still grow with use.

The same 36,000-operation controls that retained 36,000 entries before the
change each finished with zero new permanent entries after the change.
Both explicit monitor/demonitor and the WebSocket bare-spawn options builder
were tested in fresh processes. The empty trie occupied 160 bytes in both.
Independent request and PID controls also left the permanent trie empty.

## Atom promotion

The experiment keeps transient JSON frames, serialized sends, spawn goals
and options in SWI strings on the transport path. Applications continue to
receive parsed Prolog terms. The writer shares the atom serializer's quoting,
variable naming and portable-term checks. User atom values are preserved.

A producer sent 100,000 distinct values across a thread boundary in batches
of 1,000. After atom GC all four controls had 6,006 live atoms. The slot
high-water mark and SWI atom-space counter differed substantially.

| Engine and representation | Highest slot | Atom bytes |
|---|---:|---:|
| SWI 11.0.3, atoms | 106,432 | 6,515,010 |
| SWI 11.0.3, strings | 6,400 | 518,466 |
| Patched SWI, atoms | 28,416 | 1,795,962 |
| Patched SWI, strings | 6,400 | 518,010 |

A second control passed 10,000 serialized ping frames through a thread
queue and parsed every frame. The highest slot decreased from 19,008 to
9,920 and atom space from 1,744,563 to 957,875 bytes. Both ended with
6,763 live atoms. This control deliberately sends whole frames across a
thread boundary. The distributed benchmark below exercises the actual
actor transport.

The engine comparison uses the existing local 11.0.3 build with the
[upstream atom-slot fix](https://github.com/SWI-Prolog/swipl-devel/commit/47959a7dc6d7b2bc2ffc1b4fdad05905e7118a85).
Only the isolated comparison images use that build.

## Four-way distributed comparison

Each build ran two SWI processes in its own Docker container, with external
networking disabled. Peers exchanged loopback WebSocket messages in both
directions. Each launched two remote actors per batch, sent five numbered
pings to each before awaiting replies, and checked both exit notifications.
The target was eight batches per second per peer for three minutes. Each
sender also probed one recently retired address per second. A barrier kept
all peers connected until the last sender finished. A two-second drain
preceded forced collection and a five-second idle interval. The test is
shorter than the ten-minute quarantine and measures allocation and
transport, not expiry or production stale-message frequency.

All four builds completed 5,760 remote actors and 57,600 application
messages each. Each of the eight nodes retained only one permanent ID,
consistent with the connection namespace. No live monitors remained after
draining. All 1,440 deliberate early probes went undelivered. There were
no failed batches or other undelivered messages.

| Configuration | Highest slot | Atom MiB | RSS MiB |
|---|---:|---:|---:|
| Monitor change | 76,000 | 6.73 | 55.05 |
| Monitor change and strings | 56,192 | 3.76 | 45.65 |
| Monitor change and patched SWI | 41,248 | 3.61 | 34.80 |
| Monitor change, strings and patched SWI | 38,016 | 3.75 | 38.68 |

Figures are the mean of two nodes after collection and idle wait. On stock
SWI, string transport reduced the slot high-water mark by 26% and measured
atom space by 44%. Slot capacity grows in steps. SWI atom space includes
additional data and is distinct from process RSS. The combined build had
the lowest high-water mark. The patched engine alone had the lowest mean
RSS. One short run with two peers per configuration cannot establish a
stable RSS improvement. For example, final RSS for the two monitor-only
peers ranged from 43.8 to 66.3 MiB.

## Verification

The final branch passed 126 standalone actor tests, 13 quarantine and wire
tests, 1,213 native definitions and 19 integration tests on the stock SWI
image. An earlier monitor-only native process stalled at shutdown after
reporting the last passing test. Its rerun and the final branch exited
cleanly. The upstream engine variant was benchmarked separately. No global
SWI patch or production configuration change is included.

Run the focused suite in a fresh process. It simulates expired reservations.

```sh
swipl -q -f none -s tests/tiers/pid_quarantine.pl -g 'run_tests(pid_quarantine)' -t halt
```
