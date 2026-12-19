# WebSocket reader trimming under sustained actor traffic

19 December 2026 · 14:32:12–15:32:12 UTC · Native experimental branch

## What changed

The distributed WebSocket reader checks its own stack before each frame read. When local capacity exceeds 1.5 MiB and combined local, global and trail usage is below 25% of capacity, it calls trim_stacks. The shared policy module has no HTTP dependencies. The relay and HTTP idle policies are unchanged. A regression test creates a large stack during a simulated frame, checks that the reader shrinks it before receiving the next frame and verifies clean shutdown.

This repeats the [previous isolated hour](SHARED_QUARANTINE_ISOLATED.md) using the same engine, actor workload, atom-slot fix, experimental relay wrapper and shared quarantine. The new image overlays three Prolog files on the previous local image. The benchmark counts successful oversized checks on the reader. The [upstream fix for deep indexing](https://github.com/SWI-Prolog/swipl-devel/commit/cbac036f6ec8b84564c4cc1f2f519ee74fce5d1f) is a separate change. We retained the existing ownership workaround and engine to keep this comparison matched.

## Results

Two SWI peers used loopback WebSockets in one isolated container. Each scheduled five two-actor batches per second. Each batch used one PID monitor reference and one independent reference. Both workers exchanged five ping/pong pairs with the sender. Each receive had a four-second timeout. Memory readings are MiB per process. Mean RSS weights actual sample intervals, peak averages process high-water marks and final follows draining, forced collection and five idle seconds.

| Metric | Relay trimming | Relay and reader trimming |
|---|---:|---:|
| Mean RSS | 60.39 | 49.30 |
| Peak RSS | 86.88 | 69.72 |
| RSS at 10 minutes | 50.03 | 44.70 |
| RSS at 30 minutes | 62.72 | 49.65 |
| Final RSS | 71.01 | 55.44 |
| Mean sampled reader capacity | 4.93 | 0.33 |
| Mean sampled relay capacity | 0.42 | 0.44 |
| Final atom space | 3.96 | 3.72 |
| Estimated final ID storage | 2.55 | 2.68 |
| Verified actor completions | 72,000 | 71,994 |
| Failed batches out of 36,000 | 0 | 3 |
| Median batch time (ms) | 29.54 | 36.39 |
| 95th percentile (ms) | 44.23 | 68.14 |
| 99th percentile (ms) | 52.25 | 110.90 |
| Maximum batch time (ms) | 639.03 | 5,189.52 |
| Additional relay trims | 361 | 371 |
| Reader trims | 0 | 2 |

Mean, peak and final RSS were 18.4%, 19.8% and 21.9% lower respectively. Both readers previously retained 8.30 MiB each. In the repeat, neither exceeded 0.81 MiB at a checkpoint. Snapshots can miss brief expansions. Only the second reader triggered trims, both between the samples at 1,935 and 1,950 seconds. Memory already differed before the first trim. One pair of runs cannot attribute the full difference to the change.

## Reliability

Both senders slowed together around batch 9,891, approximately 33 minutes in. The first timed out waiting for a termination notification. The second timed out waiting for its first pong twice, in batches 9,891 and 9,892. Each failed batch left two completions unverified. Both senders caught up, and all 72,000 server-side spawn setups were recorded. No trim occurred during the error interval. The timing does not establish a cause. The higher median and tail latency warrant another controlled comparison before deployment.

In both runs, all 7,200 early and 5,980 late stale PID probes were observed and dropped. No probe found a live replacement. The late probes targeted the same addresses 610 scheduled seconds later with a 600-second minimum elapsed time. The ordinary drop counters were zero. Each peer ended with no live monitors, 15,000 retired numbers and one permanent trie entry. Delayed monitor notifications were outside this test.
