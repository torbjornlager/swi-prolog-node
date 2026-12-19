# Reader slowdown, SWI-Prolog issue 1671 and actor ownership

19 December 2026 · Local Linux arm64 experiments on codex/pid-quarantine

## 1. Investigating the minute-33 slowdown

The [reader experiment](READER_STACK_HOUR.md) showed three receive timeouts in batches 9,891 and 9,892. During the 75-batch sample containing the incident, the first process used 13.83 CPU seconds and the second used 4.34. Their respective medians over the first 35 minutes were 3.88 and 3.87. The first peer missed a termination notification deadline and the second missed two pong deadlines. Both saw increased latency. Neither triggered a reader trim during this interval.

Before changing SWI, we replayed 35 minutes on the original reader image. Two processes in one network-disabled container ran five batches per second each, with one independent and one PID monitor reference per batch. A separate observer sampled Linux thread CPU usage about every 250 ms, and the SWI samples included thread IDs and CPU. Additional instrumentation can change timing.

| Metric | Original first 35 minutes | Instrumented replay |
|---|---:|---:|
| Verified actor completions | 41,994 | 42,000 |
| Failed batches | 3 | 0 |
| CPU seconds for affected sample, peer 0 | 13.83 | 4.87 |
| CPU seconds for affected sample, peer 1 | 4.34 | 4.85 |
| Worst batch in either process (ms) | 5,189.52 | 1,384.67 |

The affected two batches took 27–46 ms in the replay. Both reader trims again occurred on the second peer. All 7,180 injected stale PID probes were dropped and no monitors remained. Among sampled busy threads, inbound HTTP workers handling WebSocket requests predominated. The observer did not capture the original event, and short-lived workers can evade sampling. The original CPU spike points to additional work on one peer. Neither its trigger nor a particular predicate could be established. The replay does not implicate the later engine patch.

## 2. Experimental SWI build

[Jan Wielemaker's commit](https://github.com/SWI-Prolog/swipl-devel/commit/cbac036f6ec8b84564c4cc1f2f519ee74fce5d1f) fixes [issue 1671](https://github.com/SWI-Prolog/swipl-devel/issues/1671) by propagating retractions and clause collection through deep indexes. The original local builder's installed SWI library matched the reader image byte for byte. The patch applied with zero fuzz to the 11.0.3 source tree containing the earlier atom-slot change. The test file applied with a one-line offset.

Run `tools/index_1671/build.sh` with the local `trinity-local:janbuilder` and `trinity-local:pid-reader` base images. The script downloads the pinned patch, checks its digest, builds the engine without network access, runs the upstream indexing suite and creates `trinity-local:pid-index`. No global installation is required. The SWI version string remains 11.0.3, so use the patch label or regression test to distinguish builds.

| Check | Previous reader engine | Patched engine |
|---|---:|---:|
| Upstream deep_retract regression | Failed with 1,800 extra clauses | Passed, below 300 |
| Extra global clauses after 9,000 nested removals | 9,000 | 72 |
| Final CPU ms per 1,000 paired lookups | 85.539 | 0.851 |

All 28 upstream JIT indexing tests passed. Global clause counts include unrelated activity. Small differences after collection do not directly count leaked rows.

## 3. Can direct ownership facts replace the workaround?

**Retain the ownership hashes.** The engine fix resolves the tested retention failure. It does not guarantee that SWI selects an efficient account index for every query shape. Older engines remain affected.

A disposable image replaced actor_owner_row/4 and its two hashes with direct actor_owner/2 facts and retractall/1. CPU-account storage was unchanged. Tests that injected hash collisions and inspected private indexes were adapted to exercise exact owner matching, denied foreign exits and cleanup using direct facts. On each variant, 20 quarantine tests, 127 core tests, 1,217 native tests and 19 integration tests passed, along with 12 accelerated churn cycles. The direct variant was confined to the comparison image.

Under 36,000 removals with three persistent facts, neither patched variant showed one-for-one clause accumulation. On the old engine the direct variant accumulated 8,953 extra global clauses after 9,000 removals. For a homogeneous integer-token control with 10,000 live owners, reported predicate size was 3,200,576 bytes for direct facts and 5,048,880 bytes with hashes. Predicate size does not measure total RSS.

The following table shows median CPU milliseconds per 1,000 account queries over three fresh processes with 10,000 owners. Each query enumerated the matching PID and verified that it was the unique expected result. The workload warmed both PID-only and account queries. All owners shared a node scope.

| Account representation | Hash candidates and exact matching | Direct facts |
|---|---:|---:|
| String | 1.242 | 0.991 |
| Anonymous atom token | 1.127 | 201.300 |
| Delegated atom token under one peer | 1.178 | 219.222 |
| Equal mix of these shapes | 1.205 | 47.685 |

For the anonymous and delegated cases, the direct variant's realised indexes included a selective PID index but lacked a selective token index. Repeating the check with the privilege field unbound gave 195.917 and 215.779 ms for direct storage versus 1.161 and 1.190 ms with hashes. The earlier homogeneous control supplied more account structure during PID warm-up and produced different indexes. The observed performance depends on the query pattern. These are isolated predicate measurements rather than end-to-end actor timings.

Hashes only select candidates. Exact matching of the original key and context still determines ownership. The experimental build retains that behaviour and the existing deployment configuration.
