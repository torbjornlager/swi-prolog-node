# One isolated hour with the deep-indexing fix

19 December 2026 · 17:37:51–18:37:51 UTC · Native experimental branch cc385ed

The repeat verified all 72,000 remote actors. The three previous timeouts did not recur. Batch latency and process CPU time fell while memory use rose slightly.

## Matched configuration

The [previous isolated hour](READER_STACK_HOUR.md) and this repeat used byte-identical workload and launcher files. The new image used the [experimental build of the SWI-Prolog fix for issue 1671](DEEP_INDEX_1671.md). Both retained the ownership hashes, atom-slot fix, string transport, reader trimming, experimental relay trimming and shared ten-minute PID and reference quarantine. The engine change was the only intended runtime difference. No production service participated.

Each peer ran five two-actor batches per second for 18,000 batches in one container with external networking disabled. One actor in each batch used a PID reference and one used an independent monitor reference. Each exchanged five numbered ping/pong pairs with its sender. Both termination notifications were checked. Each batch time includes spawning and result collection and excludes pacing. The two processes communicated over loopback WebSockets.

## Timing and reliability

| Metric | Previous | With #1671 fix |
|---|---:|---:|
| Verified actor completions | 71,994 | 72,000 |
| Failed batches out of 36,000 | 3 | 0 |
| Median batch time (ms) | 36.39 | 25.44 |
| 95th percentile (ms) | 68.14 | 42.50 |
| 99th percentile (ms) | 110.90 | 61.14 |
| Slowest batch (ms) | 5,189.52 | 1,949.34 |
| Batches over 200 ms | 115 | 23 |
| Maximum lag at 75-batch checkpoints (s) | 7.510 | 0.013 |
| Mean CPU seconds per process during load | 901.99 | 655.62 |

Batches 9,891 and 9,892 took 25–27 ms on both peers. Both experienced their longest delay in batch 12,810, around minute 43. They recovered without a timeout. The schedule lag metric is sampled and misses some transient delays. Both senders finished within 12 ms of the hour. The workload exchanged 720,000 verified application messages in the repeat.

Both runs dropped every stale PID probe, including 7,200 early probes and 5,980 sent 610 scheduled seconds later. Each sender's counts matched its peer's observations. No live replacements, ordinary message drops or remaining monitors were observed. These probes cannot establish the probability of future reuse or delayed monitor notifications.

## Memory

MiB per process, averaged across the two peers. The mean weights elapsed intervals between samples. Peak is the mean of the process high-water marks. Final follows drain, forced collection and five idle seconds.

| Metric | Previous | With #1671 fix |
|---|---:|---:|
| Mean resident memory | 49.30 | 51.95 |
| Peak resident memory | 69.72 | 71.37 |
| Resident memory at 10 minutes | 44.70 | 49.88 |
| Resident memory at 30 minutes | 49.65 | 53.11 |
| Resident memory at 60 minutes | 55.44 | 56.46 |
| Final resident memory | 55.44 | 56.47 |
| Final atom space | 3.72 | 3.89 |
| Final estimated ID storage | 2.68 | 2.68 |
| Mean sampled reader stack capacity | 0.33 | 0.33 |
| Mean sampled relay stack capacity | 0.44 | 0.44 |

Each peer finished with 15,005 retired numbers and one permanent trie entry. The repeat recorded six reader trims and 377 extra relay trims across both peers. Resident memory increased by 6.58 MiB per process from minute 10 to minute 60. The hour does not establish a long-term plateau.

Median batch time fell 30.1%, the 95th percentile fell 37.6% and process CPU time fell 27.3%. Mean RSS rose 5.4% and final RSS rose 1.9%. This is one run per configuration. An earlier 35-minute replay on the old engine also avoided the minute-33 incident. The results support keeping the fix in the experimental build, but do not establish that it caused the timing improvements or eliminated the earlier slowdown.
