# Where memory grows during shared quarantine

19 December 2026 · Native experimental branch at 53ab63d · SWI-Prolog 11.0.3 on Linux arm64

## One hour of distributed actors

Each of two processes per configuration spawned ten remote actors per second over loopback WebSockets. The mixed configuration alternated between a PID reference and an independent ten-digit reference. The other configuration used the PID throughout. Each process completed 36,000 remote actors. These are means per process during load. Each cell shows minute 10 → minute 60.

| Metric | PID reference | Mixed references |
|---|---:|---:|
| Resident memory (MiB) | 53.89 → 75.94 | 58.78 → 83.50 |
| ID storage estimate (MiB) | 1.99 → 1.99 | 2.55 → 2.55 |
| Atom space (MiB) | 7.07 → 25.07 | 7.25 → 25.10 |
| Highest atom slot | 93,312 → 444,192 | 92,768 → 443,808 |
| Reported atoms | 20,550 → 15,992 | 19,587 → 15,511 |
| Global clauses minus live quarantine rows | 11,854 → 11,163 | 13,002 → 12,203 |
| glibc mapped allocations (MiB) | 17.77 → 19.71 | 20.64 → 27.52 |

The clearest continuing trend is expansion of the atom table. After the final collection, atom space remained near 24.82 MiB for both workloads even though only about 12,880 atoms remained. The highest slot rose by about 11.7 slots per actor over the final 50 minutes. Total RSS, SWI space counters, stack capacity and allocator mappings measure overlapping things. Their changes cannot be added or used to assign an exact fraction of resident pages to atoms.

## Isolating atom allocation

The same mixed-monitor runtime ran on stock SWI and the local build containing the [upstream atom-slot change](https://github.com/SWI-Prolog/swipl-devel/commit/47959a7dc6d7b2bc2ffc1b4fdad05905e7118a85). Only the engine installation was overlaid in a disposable image. At a matched 18,000 completed remote actors per process over ten minutes, all four processes had 45,000 quarantine entries and no batch errors.

| Mean per process | Stock | Atom-slot control |
|---|---:|---:|
| Highest atom slot | 229,472 | 40,608 |
| Reported atoms | 20,620 | 20,615 |
| Atom space (MiB) | 13.11 | 4.30 |
| ID storage estimate (MiB) | 8.52 | 8.52 |
| glibc mapped allocations (MiB) | 21.72 | 38.73 |
| RSS (MiB) | 75.28 | 89.39 |

The change reduced measured atom space by 67%. RSS was higher in this pair. Mapped allocations varied by 17 MiB between the builds. This comparison supports the slot-reuse explanation and does not establish lower RSS. The full diagnostic ran for 15 minutes. A stock sender timed out waiting for a pong in batch 9,391, after the ten-minute sample. The comparison above excludes the affected interval. Concurrent diagnostic loads shared this host. The cause of the timeout is unresolved.

For context, stock SWI recorded 53,998 verified completions out of 54,000 attempted. The alternative engine verified all 54,000. After draining and collection, both averaged 12,898.5 reported atoms. The stock slot high-water mark reached 333,376 and the alternative remained at 40,608. Final atom space was 24.83 versus 3.60 MiB. Final RSS was 75.27 versus 81.62 MiB. No live monitors remained.

In a separate two-minute stock control each peer exchanged 24,000 application messages. Reusing the worker pair for ten batches reduced spawns per process from 2,400 to 240. The final highest slot fell from 51,328 to 24,000, and atom space from 3.71 to 2.23 MiB. This associates much of the activity with the spawn and teardown path, including source handling and monitoring. It does not isolate a particular site.

## Checking deep indexing

[SWI-Prolog issue 1671](https://github.com/SWI-Prolog/swipl-devel/issues/1671) describes erased clauses that survive collection in a nested list index. The actor ownership workaround in node_lifetime.pl predates these runs. It queries actor_owner_row/4 by flat hashes, then checks the original terms.

In three fresh stock processes, each test kept three facts and added and removed nine facts per cycle for 1,000 cycles. The nested control gained exactly 9,000 global clauses. The flat control gained nine. The branch ownership code fluctuated with collection, returning to 42 above baseline at cycle 600 and ending 654 above baseline. Its 1,000 lookup loops took 1.27 ms initially and 0.86 ms at the end. The nested control went from 2.29 to 83.39 ms. Timing is illustrative.

Distributed snapshots showed a top-level numeric index on retired_id/2. Some monitor tables did form deeper indexes on compound PIDs. The observed inner indexes used a numeric key with list=false. A separate monitor/3 churn control with 36,000 removals finished 18 global clauses above baseline with three live facts. The specific nested list-index failure was absent in this control.

Four fresh distributed processes each accumulated 6,000 entries. After load, advancing only the expiry sweep by 601 seconds and collecting clauses reduced the live queue to zero and the global clause count by 6,000 per process on average in each pair. The hour-long samples also lack the one-retained-clause-per-operation signature. These checks cover the sampled access patterns. Other index shapes remain possible.

## WebSocket relay capacity

In a separate three-minute stock run, per-thread samples identified the WebSocket relay as a source of large steps in allocated stack capacity. The baseline relays reached 8.15 MiB combined local, global and trail capacity while using at most 0.12 MiB at sample times. Wrapping three dispatch operations in once/1 did not prevent the growth. A relay in that diagnostic reached 32.15 MiB. Samples can miss transient peaks.

The existing node_worker_stacks:relay_get_message/2 waits for 250 ms of quiet before trimming an oversized, lightly used stack. Sustained traffic can prevent the quiet interval. A disposable two-minute control sampled before the relay waited for each message. Both variants recorded about 8 MiB peak local capacity and just 1,360 bytes maximum local usage at those boundaries. A diagnostic wrapper used the existing oversized check and trimmed on the relay thread before waiting when local capacity crossed 1.5 MiB. It trimmed 10 and 24 times respectively over 2,881 waits per process.

| Two peers per variant | Existing idle trim | Additional boundary trim |
|---|---:|---:|
| Mean load RSS (MiB per process) | 48.23 | 38.36 |
| RSS after idle (MiB per process) | 45.06 | 41.68 |
| Highest sampled relay capacity (MiB) | 8.15 | 0.30 |
| Completed spawns per process | 1,440 | 1,440 |

These are single short comparisons. The boundary measurements catch growth that 15-second snapshots miss. The source of the transient stack expansion and how much the allocator keeps after a trim remain unresolved. An exploratory attempt to trim other threads failed after sampling and was excluded. The relay comparison performed every trim on its own thread.

## Implications

The quarantine stayed bounded at fixed throughput. Atom-slot reuse is the best-supported explanation for the steady table growth. Relay stack capacity is a separate contributor to variable RSS. To evaluate an implementation change, repeat the engine and relay controls independently and together under sustained traffic, measuring latency and throughput as well as memory. Keep the existing ownership workaround. No runtime, engine or deployment change is part of this report.
