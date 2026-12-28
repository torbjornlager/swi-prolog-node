# SWI-Prolog Web Prolog node

Native SWI-Prolog implementation of Web Prolog, extracted from
[trinity-demonstrator](https://github.com/torbjornlager/trinity-demonstrator).
The SWI pack is still named `web_prolog` (version 0.2.1). Existing
`library(web_prolog)`, selective layer imports and `load.pl` remain compatible.

This repository starts with a clean native-package snapshot. Earlier research,
review documents and investigation logs are not part of its Git ancestry.
The complete pre-extraction history remains in the original demonstrator and
in a separately verified private backup. See [provenance](docs/ORIGIN.md).

## Upgrading to 0.2.1

Repeated selective receives can skip saved messages whose structure rules
out a match. Guards still run for each applicable message. The public API
and wire protocol are unchanged.

Drain active sessions and start fresh SWI processes for upgrades and
rollbacks. The [saved queue](docs/ARCHITECTURE.md) changed shape, so
reloading `actors.pl` in a running process is unsafe.

## Load and test

SWI-Prolog **11.0.0 stable** is the verified runtime. See the
[upgrade verification](docs/SWI_PROLOG_11_UPGRADE.md) for compatibility details.
On engines providing `gc_code`, loading the isolation layer sets it to `module`
so temporary actor and source-validation modules can be reclaimed safely.

```sh
swipl load.pl
SWIPL=/path/to/verified/swipl ./tools/test.sh
```

The default runs LINT, TEXT, T0, T1_NATIVE, T2, T3_NATIVE, T4_NATIVE and T5 in fresh
processes. T5 starts temporary peers on fresh ports using the checksummed,
byte-identical historical server in [tests/fixtures](tests/fixtures/README.md).
It needs no historical Git tag, network fetch or existing n3/n5 process.
All original T5 interoperability assertions are preserved.

RELATION's `/call` endpoint serves advertised relations and the public
`node_setting/2` relation, including conjunctions. Introspection follows the
node's configured profile and built-in family policy. The profile's general
query and source-loading restrictions remain in force.

## External demonstrator assets

The native API works without a browser asset tree. To serve the existing
frontend and run its integration selections:

```sh
WP_ASSET_ROOT=/path/to/trinity-demonstrator \
WP_WASM_SOURCE_DIR=/path/to/assembled/browser-prolog \
SWIPL=/path/to/verified/swipl \
  ./tools/test.sh T1_INTEGRATION T3_INTEGRATION T4_INTEGRATION
```

The demonstrator's `tools/package_wasm_prolog.py` assembles the five browser
Prolog modules plus this package's `prolog/web_prolog/wasm/sxml_schema.pl`.
Its equivalence tool accepts `--native-root` and `--wasm-dir` and rejects schema
drift. Treat assembled schema files as generated copies of the selected native
revision, not independently maintained sources. Existing URLs are preserved.
The DTD and default shared database remain native package files.

`interpret_example/1` uses `WP_ASSET_ROOT/examples/statecharts` when configured;
unset configuration retains its original colocated path. Ordinary source
loading, sandboxing and URI resolution are unchanged. The browser suite and two
legacy colocated-layout assertions run in the original demonstrator checkout.

## Actor trace metrics

The read-only Prometheus endpoint `/metrics` reports four unlabelled gauges
across all nodes hosted in the same SWI-Prolog process.

| Gauge | What it counts |
| --- | --- |
| `web_prolog_trace_subscriptions` | Native toplevels subscribed to actor events |
| `web_prolog_trace_actor_memberships` | Actors participating in local, remote or browser traces |
| `web_prolog_trace_forwarded` | Active trace and peer pairs |
| `web_prolog_trace_remote_children` | Remote children still tracked for tracing |

One WebSocket can own several subscriptions. A SWI-WASM session can have
memberships without a native subscription. Forwarding entries may remain
after children exit until the owning toplevel closes. After disconnect,
allow time for peer cleanup and compare with the pre-test baseline.
Idle peer connections alone do not contribute to these gauges.

## Documentation and boundaries

The [runtime README](prolog/web_prolog/README.md) contains implementation details;
the shared language manual and tutorials remain in the demonstrator. Native
architecture/specification documents are retained under `docs/`; the layering
plan is historical design context, not a second language manual.

Separating this repository does not switch the demonstrator to a new native
dependency, migrate Docker/CI assembly, update installed engines or restart
live n3/n5. Those changes require separate integration work.

### Runtime-bound supervisor child specifications

Public supervisor admission inspects known child starts without binding unknown
specifications, option lists, entries or start goals. Unknown specification data
is deferred to execution rather than treated as an opaque executable variable.
After complete API normalisation, the behaviour invokes its registered node guard
before initial creation, nested supervisor startup or a dynamic start request.
The guard checks the selected child goals in their source modules under the
current public profile and sandbox policy. Existing per-child spawn/source checks
remain active. Malformed specifications retain the constructor's validation
errors, and guard checks preserve shared variables.

The optional behaviour-layer guard hook keeps node dependencies out of standalone
supervisor code. Known forbidden starts still fail during admission; runtime-bound
forbidden starts fail before any initial child is created or dynamic request is
sent. No public predicate, protocol or lifecycle policy is added. Blacklist mode
remains a curated prototype policy, not a complete security boundary.

`tests/tiers/node/supervisor_admission_tests.pl` covers nonbinding admission,
malformed/duplicate/nested data, sharing, private source and rejection under both
sandbox modes. It is included in `T4_NATIVE`. Full successful supervisor startup
in whitelist mode retains a separate pre-existing internal-startup restriction;
this batch does not exempt framework loops or claim complete whitelist support.
Verification, shared conformance and remaining findings are recorded in
[`docs/verification/runtime-supervisor-admission-2026-10-24/REPORT.md`](docs/verification/runtime-supervisor-admission-2026-10-24/REPORT.md).

This repair was evaluated as an explicit working-tree candidate over the unchanged
demonstrator dependency pin, using separate verified engines and disposable nodes.
The dependency pin, installed runtimes and live n3/n5 were not updated or restarted.
Promoting the source through a reviewed pin update remains a separate step.

### Nested spawn validation before source fetching

Public admission of plain `spawn/3` validates a ground option list with the
native runtime schema before inspecting or fetching its source. Unknown options,
invalid values (including later duplicates) and malformed lists cannot trigger a
URI fetch first. Recognised framework metadata retains its existing handling.

A proper option list containing variables is inspected without binding them;
source fetching is deferred until runtime option validation succeeds. Pending
source may supply a procedure that is not yet defined during admission. That
missing-procedure check is deferred, while known forbidden calls remain rejected.
The existing runtime profile and sandbox checks still check the loaded child goal
before activation. Source ordering, variable sharing, URI origin restrictions and
source-size limits remain active in both blacklist and whitelist modes.

This is a plain `spawn/3` admission repair, not a general change to wrapper option
schemas. Literal invalid options can still fail admission before the submitted
query executes; the corresponding runtime-bound validation error remains catchable
inside the query. Blacklist mode retains its prototype qualification above.
The [verification report](docs/verification/spawn-source-validation-2026-10-24/REPORT.md)
records regression and conformance results. The demonstrator pin, installed
runtimes and live n3/n5 remain unchanged.

### Strict Boolean language options

Boolean option values are the atoms `true` and `false`. Numbers (including
0/1), strings/character lists such as "true", and JSON wrapper terms are not
accepted as language Booleans. Asynchronous `toplevel_call/3` now validates every
`once/1` value before local or remote dispatch, including later duplicates,
without binding a pending value. The first valid setting still takes precedence;
query, template and callback handling are unchanged. Existing spawn, wrapper,
RPC and promise Boolean validators remain strict.

HTTP textual parameters and actual JSON Booleans are decoded at the transport
boundary; this is not permission to pass a string to a language option. Trace
and administration wire-field compatibility is unchanged. The repair is tested
using separate engines and does not update installed runtimes or restart n3/n5.

### Canonical URI inputs

URI values used internally for routing and fetching are atoms. Public URI inputs
retain supported text forms and are checked before source loading or dispatch;
unknown variables remain unbound. The author-directed 17 November contract
accepts atoms, string objects and proper character/code lists consistently.
The `Host:Port` compound shorthand is rejected before dispatch. This is
representation normalization, not a change to URI syntax, relative resolution,
source origin policy, redirects, TLS or permitted schemes. See the shared manual
for the common text forms. The bounded regression report is in
`docs/verification/uri-options-2026-10-24/REPORT.md`.

### Composed DCG execution guards

Public blacklist execution applies both sandbox and reserved-control guards.
For `phrase/2-3`, the control rewriter now preserves an existing sandbox DCG
closure for the same caller module. That closure already translates the original
grammar and sends its ordinary goal through sandbox checks and control rewriting;
wrapping it again would incorrectly check the internal helper as a foreign
module-qualified call. Foreign qualifications and crafted helper calls retain
their sandbox checks; the helper module is not broadly exempted.

Terminals, named/private and runtime-selected grammars retain list remainders,
sharing, alternatives and ordinary exceptions. Reserved controls still bypass
application recovery while cleanup runs. Copied-source restoration removes the
guards before the destination actor applies its own context. Double-quoted
terminals in Web Prolog source now use character lists: `"ab"` consumes `[a,b]`.
Explicit native SWI string values at host-library boundaries retain their
native character-code DCG behaviour.

Combined-path regressions are included in `tests/tiers/node/public_goal_guard_tests.pl`
and the native T4 tier. Historical verification and separate experimental findings are in
[`docs/verification/dcg-guard-composition-2026-10-25/REPAIR.md`](docs/verification/dcg-guard-composition-2026-10-25/REPAIR.md).
Blacklist mode remains a prototype policy rather than a complete security boundary.
The linked repair report records the earlier deployment scope.

The language character-list convention is independent of broader DCG standards
assessment. Sandbox checks, source isolation and reserved-control handling
continue to apply; selecting character-list literals is not a general ISO
conformance claim.

Assessment starting points are the [ISO Prolog working documents and DCG reference implementation](https://www.complang.tuwien.ac.at/ulrich/iso-prolog/)
and the [phrase/2-3 comparison cases](https://www.complang.tuwien.ac.at/ulrich/iso-prolog/phrase).
The comparison identifies tested implementation versions; its SWI 9.3.17 column
is not evidence about the current engine without rerunning the relevant cases.

### Portable character-list text

Double-quoted Web Prolog literals use character lists by default: `"abc"` is
`[a,b,c]`, `""` is `[]`, and supplementary Unicode characters remain single
character atoms. Public goal/option/input readers, private/copied/generated
source, statechart expressions and shared-database source (including reloads)
use the same convention. No environment switch is required.

Host implementation modules, JSON envelopes and native SWI libraries retain
native strings where their APIs require them; conversions at language
boundaries are explicit. Numeric code lists remain numeric lists. This changes
Web Prolog language defaults without changing the installed SWI engine globally.
The former `WP_EXPERIMENTAL_TEXT=portable-text-0.2` setting remains accepted for
existing launchers. The TEXT tier enforces the character-list contract.

The 25 October [configuration audit](docs/verification/portable-text-configuration-2026-10-25/REPORT.md),
[migration tests](docs/verification/portable-text-migration-2026-10-25/REPORT.md)
and [ISO assessment](docs/verification/iso-four-way-2026-10-25/REPORT.md) record
the earlier opt-in work and its historical scope. Character-list default
selection does not enable SWI's independent `iso` flag or claim general ISO
conformance.

### Computed cyclic answers and exceptions

Computed solution templates are checked before collection stores them. Cyclic
answers report `representation_error(cyclic_term)`; cyclic exceptions escaping
the query receive a finite error envelope before pending-error storage. Finite
answers, non-ground sharing and the existing pending-error paging rules remain
unchanged. This does not enable global occurs checking or restrict cycles used
inside a computation that returns a finite answer.
[Verification](docs/verification/cyclic-answer-rejection-2026-10-25/REPORT.md)
includes T2/T4 results and the separate Trealla exception-copying diagnostic.
The demonstrator dependency pin and deployed nodes were not updated.

### Earlier character-list adoption checkpoints

These historical 25 October checkpoints predate the package default above.
The [repaired-code checkpoint](docs/verification/portable-text-current-checkpoint-2026-10-25/REPORT.md)
confirms goal/source/shared-DB readers and RPC/promise controls on a temporary
character-list node. Three term-output mismatches and the model/Jev native-string
input guards remain explicit blockers. The regular n3 text mode is unchanged;
this check adds no deployment or complete migration claim.

The [term-output follow-up](docs/verification/portable-term-output-2026-10-25/REPORT.md)
resolves the character-list `write/1`/`writeln/1` mismatches in both prelude forms.
Both reading modes pass the focused and native regression checks. Prompt and
format text handling is unchanged; model/Jev boundaries still precede adoption
on regular n3. No running node or installed runtime was changed.

The demonstrator's [model/Jev follow-up](../trinity-demonstrator/docs/verification/model-jev-text-2026-10-25/REPORT.md)
now covers character-list prompts, explicit JSON conversions and selected-mode
application replies with local mocks. The actor and statechart examples pass
public WebSocket checks in both modes. Raw Jev provenance preserves JSON types.
This resolves those application guards in the candidate; it does not switch
regular n3 or establish complete portable-text adoption.

The subsequent authorised [local deployment checkpoint](../trinity-demonstrator/docs/verification/portable-text-live-restart-2026-10-25/REPORT.md)
restarted n3 with the repaired snapshot and character-list reading, and refreshed
n5 with its existing tested Trealla code. Public text and interoperability smoke
checks pass. Installed engines, package defaults and the dependency pin remain
unchanged; the known Trealla supplementary JSON-escape diagnostic stays separate.

The [committed adoption checkpoint](docs/verification/committed-adoption-2026-10-25/REPORT.md)
selects native revision `abbc56f3d5104bd6d40d2ed5f99fe6199d75c4a8` for the
demonstrator pin and strict commit-pinned local n3 startup. Both reader-mode
checks and native/integration tiers pass; local n3 explicitly selects chars.
Package defaults, installed engine and unresolved diagnostics remain separate.

### Native library callbacks

Actor modules provide `maplist/2–8`, `foldl/4–6` and `countall/2` through the
runtime library. Callback values are checked when invoked, preserving private
source lookup, prefix arguments, alternatives and exceptions. Empty iteration
does not inspect unused closures. Library scalar errors retain the original
culprit and use `type_error(callable, Value)`; ISO `call/N` is unchanged.
The control and blacklist bridges are restored to public calls during source
export and sandboxed reflection. Shared native qualification lives in
`trinity-conformance/cases/native-library-callbacks-0.1.json`.

### Supervisor activation and shutdown

Supervisor readiness and name publication follow initial child preparation.
A failed initial start reclaims provisional children and leaves no published
supervisor. Trusted framework continuations retain the prepared state and its
variable sharing; client start goals and source retain their sandbox checks.
Halt acknowledges after child shutdown, and a queued acknowledgement takes
precedence over the matching termination notice. Shared native qualification
lives in `trinity-conformance/cases/native-supervisor-lifecycle-0.1.json`.

Supervisor child labels in `child(Id, Options)` must be atoms. Creation and
terminate/delete/respawn validate them before effects, preserving the original
invalid culprit. `supervisor_count_children/2` counts supervisor and worker
subtypes from active records; stopped children can retain their specifications
without contributing to active counts. Shared cases are in
`trinity-conformance/cases/native-supervisor-id-counts-0.1.json`.

### Public admission metadata

`/node_info.admission` projects the public rate and concurrency settings also
available through `node_setting/2`, with `window_policy=fixed` and
`rate_identity=principal`. Existing node/2 options configure call, session-spawn
and WebSocket-command budgets independently. Factory defaults remain unchanged;
the shared public deployment selects 120 call entries and 120 session creations
per minute while retaining its existing concurrency and resource bounds.
See the [common admission contract](https://github.com/torbjornlager/trinity-conformance/blob/main/profiles/admission-0.1.md).

### Canonical node addresses and transport contexts

An empty root path is one node-URL spelling: `https://node/` canonicalizes to
`https://node`. Returned addresses, peer credentials and owner topology use
that identity. Duplicate canonical credential keys and conflicting dial
mappings fail closed. Schemes, hosts, ports, non-root paths, queries and
fragments retain their distinctions. Source and ordinary RPC URI text is
unchanged.

An explicit node URL retains a separate receiving transport context, even
when it points back to this server. An implicit local spawn retains the
caller’s client context. Ordinary names remain scoped to that context;
published services provide node-wide discovery. Conformance pack
`node-uri-io-0.2` checks address and context behavior separately.
