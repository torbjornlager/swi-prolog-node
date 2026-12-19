# Combined actor configuration in isolation

19 December 2026 · 12:26:22–13:26:22 UTC · Experimental branch at 8541e53

The isolated pair verified all 72,000 remote actors. The earlier correlated slowdowns did not recur. Resident memory rose in steps, then held near 71 MiB per process for the last half hour.

## Matched comparison

The concurrent column is the combined pair from the [four-configuration hour](SHARED_QUARANTINE_HOUR.md). Both runs used the same Docker image, unchanged Prolog benchmark and identical pacing. The repeat launched only this pair and reduced the Python pool and drain barrier to two participants. It retained the atom-slot fix, extra trimming before relay queue waits and shared ten-minute quarantine. Production was untouched.

Two SWI processes exchanged WebSocket traffic over loopback in a network-disabled container with a 1 GiB limit. Each peer scheduled five two-actor batches per second. Every batch used one PID reference and one independent reference. Each actor exchanged five ping and pong pairs before the sender verified its termination.

| Outcome | Concurrent | Isolated |
|---|---:|---:|
| Verified actors | 71,998 | 72,000 |
| Failed batches out of 36,000 | 1 | 0 |
| Median batch time (ms) | 90.35 | 29.54 |
| 95th percentile (ms) | 358.42 | 44.23 |
| 99th percentile (ms) | 599.20 | 52.25 |
| Slowest batch (ms) | 18,241.69 | 639.03 |
| Batches over 200 ms | 7,241 | 50 |
| Maximum sampled schedule lag (s) | 84.334 | 0.016 |
| Extra relay trims | 339 | 361 |
| Early probes dropped / sent | 7,199 / 7,199 | 7,200 / 7,200 |
| Late probes dropped / sent | 4,189 / 4,189 | 5,980 / 5,980 |
| Live replacement matches | 0 | 0 |

Batch timing includes failures and excludes pacing. Samples are taken every 75 batches. Both isolated senders completed 18,000 batches each within 0.01 seconds of schedule at the hour. The difference is consistent with host contention in the earlier run. The experiment cannot identify which competing activity caused it.

Late probes targeted the same retired PID after 610 scheduled seconds, subject to a 600-second elapsed-time guard. No probes were skipped in isolation. Both peers agreed on sends, observations and drops. No ordinary message drops or remaining live monitors were recorded. This tests PID reuse under this workload. Delayed monitor notifications were not injected.

## Memory per process

All sizes are MiB. Mean RSS integrates adjacent samples over elapsed time. Peak averages the two process high-water marks. Final follows drain, forced collection and five idle seconds.

| Measurement | Concurrent | Isolated |
|---|---:|---:|
| Mean RSS | 47.45 | 60.39 |
| Peak RSS | 66.39 | 86.88 |
| RSS at 60 minutes | 51.53 | 71.00 |
| Final RSS | 51.62 | 71.01 |
| Final atom space | 3.60 | 3.96 |
| Final estimated ID storage | 2.68 | 2.55 |
| Mean sampled relay stack capacity | 0.43 | 0.42 |
| Mean sampled reader stack capacity | 0.33 | 4.93 |

Each isolated peer ended with 15,000 retired numbers and one permanent trie entry. The mean highest atom slot was 41,824 compared with 42,400 previously.

Reader and relay threads are separate. At minute 21 on the first peer and minute 30.25 on the second, sampled reader stack capacity rose to 8.30 MiB alongside increases in RSS and allocator mappings. Both readers retained that capacity at the final sample while using just 0.17 and 0.18 MiB. The concurrent readers ended at 0.33 MiB capacity each. From minute 30.25 to the end of load, the isolated pair's mean RSS ranged from 70.03 to 71.22 MiB.

These observations implicate reader stack expansion as a contributor. Stack capacity and mapped bytes overlap RSS and do not account precisely for the entire difference. The next controlled comparison should instrument the reader around frame processing and evaluate safe trimming on that thread, holding the relay and atom settings constant. A single hour cannot establish long-term memory stability.
