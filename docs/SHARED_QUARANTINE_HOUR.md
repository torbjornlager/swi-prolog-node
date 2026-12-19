# One hour with atom-slot reuse and relay trimming

19 December 2026 · Native experimental branch ded6322 · 11:20:56–12:20:56 UTC

The combination had the lowest mean and peak RSS. The atom-slot change accounted for the clearest sustained improvement. Extra relay trimming alone had a modest mean benefit and a higher final RSS in this run.

## Memory

All sizes are MiB per process, averaged across two peers. The mean weights elapsed time between load samples using linear interpolation. Peak averages the process high-water marks. Final follows drain, forced collection and five idle seconds.

| Configuration | Mean RSS | Peak RSS | RSS at 60 min | Final RSS | Final atom space | Mean sampled relay capacity |
|---|---:|---:|---:|---:|---:|---:|
| Baseline | 59.70 | 97.73 | 72.96 | 70.93 | 24.80 | 5.01 |
| Atom fix | 50.26 | 81.88 | 52.74 | 51.45 | 3.61 | 4.64 |
| Relay trim | 58.29 | 92.59 | 79.55 | 79.42 | 24.75 | 0.43 |
| Both | 47.45 | 66.39 | 51.53 | 51.62 | 3.60 | 0.43 |

Against baseline, the combination reduced mean RSS by 20.5% and peak RSS by 32.1%. Against the atom fix alone, the combination reduced mean RSS by 5.6% and peak RSS by 18.9%, with similar final RSS. The relay-only pair had individual peaks of 82.03 and 103.16 MiB. Its larger peer finished with 34.65 MiB in glibc mapped allocations versus 20.64 MiB in the other peer. These counters and SWI space counters overlap RSS.

The atom fix kept the mean highest atom slot at 43,552 alone and 42,400 with trimming. Stock SWI reached 446,784 and 445,728 respectively without and with trimming. Every peer finished with one permanent namespace entry, about 15,000 quarantined numbers and zero live monitors.

## Throughput and reliability

| Configuration | Verified actors | Failed batches | Median ms | p95 ms | p99 ms | Extra trims | Early drops | Late drops |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Baseline | 71,998 | 1 | 87.91 | 360.74 | 614.01 | 0 | 7,200 | 4,214 |
| Atom fix | 71,996 | 2 | 89.15 | 358.83 | 615.08 | 0 | 7,199 | 4,217 |
| Relay trim | 71,996 | 2 | 89.40 | 353.97 | 605.10 | 396 | 7,199 | 4,154 |
| Both | 71,998 | 1 | 90.35 | 358.42 | 599.20 | 339 | 7,199 | 4,189 |

All pairs reached 36,000 two-actor batches within 0.02 seconds of the scheduled hour. Batch times include failed attempts and exclude pacing. Six batches timed out on the first pong of the first worker, leaving twelve completions unverified. Four errors clustered around batches 1,159–1,165 and two at 6,845–6,846. All configurations experienced shared slowdowns, with up to 97.6 seconds of lag at a sample. The harness caught up by running batches without pacing delays. The cause remains unresolved. No ordinary message drops were recorded by the instrumented paths.

The harness attempts one early probe per five batches and a second 610 scheduled seconds later if at least 600 actual seconds have passed. Three early probes were skipped after failures. The elapsed-time guard and missing cohorts reduced late probes from a nominal 23,920 to 16,774. All 45,571 probes sent matched peer observations and drops. Four late probes still found retirement rows. Cleanup is lazy, so a row can persist past expiry. No probe observed a live replacement. These tests cover stale PID addresses and do not measure delayed monitor notifications or prove future safety.

## Method and limits

Each pair ran two SWI-Prolog processes over loopback WebSockets in its own network-disabled Docker container with a 1 GiB limit. All four containers ran simultaneously on one host. Each peer targeted five batches per second. Each batch launched one remote actor with monitor(Ref) and one with monitor(true), sent five numbered pings to each, and checked replies and both down messages. Measurements were taken every 75 batches.

The stock engine was SWI 11.0.3. The second image used the existing local build with the [atom-slot change](https://github.com/SWI-Prolog/swipl-devel/commit/47959a7dc6d7b2bc2ffc1b4fdad05905e7118a85). Both retained idle trimming. In the two extra-trim groups, an experiment wrapper checked local stack capacity before each relay queue wait. Above 1.5 MiB it called trim_stacks on the relay thread if the existing oversized predicate confirmed low utilisation. The wrapper was confined to the experiment.

One run per configuration cannot separate all effects of host contention and allocator variability. The combination is the leading candidate for another isolated validation, especially for peak memory. Investigate the correlated slowdowns before considering deployment.
