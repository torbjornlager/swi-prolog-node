/*  Tier T1: actors + isolation, with the composition glue.

    Loads layer 0 (actors) and layer 1 (isolation) and installs the
    hook_start_body glue exactly as the umbrella will (Phase 7), then
    verifies:

      - layer honesty: no toplevel/distribution/node modules, no legacy
        src/ modules, no websocket client;
      - per-actor module isolation and the src_text/src_list/
        src_uri/src_predicates options (adapted from the
        demonstrator's actor_tests.pl, pid-shape-agnostic);
      - the actor I/O prelude routing (writeln -> terminal_io_output);
      - canonical source options and spawn-time source preparation;
      - isolation hook contracts: prepare_module/3 extension and
        prepare_goal/3 rewriting.
*/

:- use_module('../../prolog/web_prolog/actors.pl').
:- use_module('../../prolog/web_prolog/isolation.pl').
:- use_module(library(plunit)).
:- use_module(test_layout).
:- use_module('spawn_options_tests.pl', []).

%  The composition glue: every local spawn prepares a private module.
%  This is the single transformation chain rule from the plan (§2.3):
%  one clause, defined by the composition layer, never interleaved.
actors:hook_start_body(Pid, Goal, Options, OnReady, OnPrepError, Runner,
                       isolation:spawn_body(Pid, Goal, Options,
                                            OnReady, OnPrepError, Runner)).

:- use_module(test_partition).

tier_test_units([ t1_isolation,
                spawn_options, spawn_source_options,
                t1_hooks,
                t1_io_inheritance,
                t1_load_options
              ]).

run_native :- run_partition(native).
run_integration :- run_partition(integration).
run_legacy_layout :- run_partition(legacy_layout).
run_partition(Class) :-
    layer_honesty, tier_test_units(Units),
    partition_test_specs(Units,Class,Selected), run_tests(Selected), ensure_mailbox_empty.

run_tier :-
    layer_honesty,
    tier_test_units(Units),
    run_tests(Units),
    ensure_mailbox_empty.

layer_honesty :-
    forall(member(M, [ toplevel_actors,
                       distribution,
                       node,
                       actor,                 % legacy src/actor.pl
                       actor_source,          % legacy src/actor_source.pl
                       source_loader,         % legacy src/source_loader.pl
                       node_controller,
                       remote_protocol,
                       pid_utils,
                       websocket
                     ]),
           (   current_module(M)
           ->  throw(layer_violation(module_loaded(M)))
           ;   true
           )).

ensure_mailbox_empty :-
    receive({
        Msg ->
            throw(error(unexpected_message_in_shell(Msg),
                       context(ensure_mailbox_empty/0,
                               'shell mailbox not empty after tests')))
    },[
        timeout(0)
    ]).

flush_shell_mailbox :-
    receive({
        _ ->
            flush_shell_mailbox
    },[
        timeout(0),
        on_timeout(true)
    ]).

actor_test_p(a). actor_test_p(b). actor_test_p(c).


:- begin_tests(t1_isolation, [
   setup(flush_shell_mailbox),
   cleanup(ensure_mailbox_empty)
]).

% Explicit imports keep later actor API imports from finding the host builtin.
test(successor_validates_both_supplied_arguments) :-
    isolation:prepare_actor_module(succ_validation_module,user,[]),
    catch(succ_validation_module:succ(1,1.5),E,true),
    assertion(nonvar(E)), assertion(E=error(type_error(integer,1.5),_)),
    catch(succ_validation_module:succ(1.5,V),E2,true),
    assertion(E2=error(type_error(integer,1.5),_)), assertion(var(V)),
    assertion(succ_validation_module:succ(2,3)),
    assertion(\+succ_validation_module:succ(_,0)).

% Goal failure must not be mistaken for an unclaimed startup hook. Wait
% for termination before checking the mailbox so both duplicate readiness
% notifications and repeated application effects are observable.
test(startup_runs_goal_once,
     [setup(flush_shell_mailbox), cleanup(flush_shell_mailbox),
      forall(member(Goal-Reason,
                    [false-false, true-true, sleep(0.01)-true,
                     throw(startup_test_error)-exception(startup_test_error)]))]) :-
   self(Self),
   spawn((send(Self, startup_test_effect), Goal), Pid,
         [monitor(true)]),
   receive({down(Pid, Pid, ActualReason) -> true},
           [timeout(5), on_timeout(fail)]),
   assertion(ActualReason == Reason),
   receive({startup_test_effect -> true},
           [timeout(1), on_timeout(fail)]),
   ensure_mailbox_empty.

test(src_list, Msg == ready) :-
   self(Self),
   spawn(run(Self), _Pid, [
       link(false),
       src_list([
           (run(Parent) :- send(Parent, ready))
       ])
   ]),
   receive({
       ready -> Msg = ready
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

% Required library behavior belongs below the node/sandbox layer.
test(required_library_without_node) :-
    self(Me),
    spawn(run(Me),P,[monitor(true),src_text(
      "eq7(X,X,X,X,X,X,X). run(Me):-maplist(eq7,[a],[a],[a],[a],[a],[a],[a]),countall(member(X,[a,b,a]),3),var(X),catch(maplist(7,[a]),error(type_error(callable,7),_),Caught=yes),Caught==yes,maplist(7,[]),send(Me,required_library_ok).")]),
    receive({required_library_ok -> true},[timeout(2),on_timeout(fail)]),
    receive({down(P,P,true) -> true},[timeout(2),on_timeout(fail)]).

test(required_library_export_contains_public_source) :-
    isolation:prepare_actor_module(library_source_export,user,
      [src_text("eq(X,X). run:-maplist(eq,[a],[a]).")]),
    isolation:load_options_text(library_source_export,[src_predicates([run/0,eq/2])],Text),
    assertion(\+sub_string(Text,_,_,_,"control_guard")),
    assertion(\+sub_string(Text,_,_,_,"library_call")),
    assertion(sub_string(Text,_,_,_,"maplist")).

test(required_library_copy_restores_source) :-
    self(Me),
    spawn(parent(Me),P,[monitor(true),src_text(
      "eq(X,X). worker(Me):-maplist(eq,[a],[a]),send(Me,library_copied). parent(Me):-spawn(worker(Me),P,[src_predicates([worker/1,eq/2]),monitor(true)]),receive({down(P,P,true)->true},[timeout(2),on_timeout(fail)]).")]),
    receive({library_copied -> true},[timeout(2),on_timeout(fail)]),
    receive({down(P,P,true) -> true},[timeout(2),on_timeout(fail)]).

test(src_text, Msg == hello_from_text) :-
   self(Self),
   spawn(run(Self), _Pid, [
       link(false),
       src_text("run(Parent) :- send(Parent, hello_from_text).")
   ]),
   receive({
       hello_from_text -> Msg = hello_from_text
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

% Several source options make one program, in option order: a predicate
% defined in more than one of them keeps all its clauses.
test(mixed_sources_keep_all_clauses_in_order, Items == [first, second, third]) :-
   self(Self),
   spawn((findall(X, order(X), Found), send(Self, order(Found))), _Pid, [
       link(false),
       src_text("order(first)."),
       src_list([order(second)]),
       src_text("order(third).")
   ]),
   receive({
       order(Items) -> true
   }, [
       timeout(2),
       on_timeout(fail)
   ]).

test(src_text_operator_directive_affects_following_terms,
     Term == likes(alice, bob)) :-
   self(Self),
   spawn(run(Self), _Pid, [
       link(false),
       src_text("
:- op(500, xfx, likes).
run(Parent) :-
    Term = (alice likes bob),
    send(Parent, term(Term)).
")
   ]),
   receive({ term(Term) -> true }, [timeout(1), on_timeout(fail)]).

test(src_predicates_bare_name_missing,
     [throws(error(type_error(predicate_indicator, source_test_k), _))]) :-
   spawn(true, _, [src_predicates([source_test_k])]).

test(src_predicates_bare_name_defined,
     [setup(assertz(user:source_test_k)),
      cleanup(abolish(user:source_test_k/0)),
      throws(error(type_error(predicate_indicator, source_test_k), _))]) :-
   spawn(user:true, _, [src_predicates([source_test_k])]).

test(src_predicates_zero_arity,
     [setup(assertz(user:source_test_k)),
      cleanup(abolish(user:source_test_k/0))]) :-
   self(Self),
   spawn(user:(source_test_k, send(Self, copied_zero_arity)), _,
         [link(false), src_predicates([source_test_k/0])]),
   receive({copied_zero_arity -> true}, [timeout(1), on_timeout(fail)]).

test(src_predicates, Value == a) :-
   self(Self),
   spawn(user:run(Self), _Pid, [
       link(false),
       src_predicates([actor_test_p/1]),
       src_list([
           (run(Parent) :-
               actor_test_p(V),
               send(Parent, value(V)),
               !)
       ])
   ]),
   receive({
       value(Value) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

test(load_uri_file_scheme, Msg == hello_from_file) :-
   self(Self),
   tmp_file_stream(text, File, Stream),
   format(Stream, "run(Parent) :- send(Parent, hello_from_file).~n", []),
   close(Stream),
   atom_concat('file://', File, URI),
   spawn(run(Self), _Pid, [
       link(false),
       src_uri(URI)
   ]),
   receive({
       hello_from_file -> Msg = hello_from_file
   }, [
       timeout(1),
       on_timeout(fail)
   ]),
   catch(delete_file(File), _, true).

%  Two actors load conflicting definitions of the same predicate; each
%  must see only its own, and nothing leaks into the caller's module.
test(private_databases_do_not_crosstalk, Values == [from_a, from_b]) :-
   self(Self),
   spawn(run(Self), _A, [
       link(false),
       src_list([ (secret(from_a)),
                   (run(Parent) :- secret(V), send(Parent, a(V))) ])
   ]),
   spawn(run(Self), _B, [
       link(false),
       src_list([ (secret(from_b)),
                   (run(Parent) :- secret(V), send(Parent, b(V))) ])
   ]),
   receive({ a(VA) -> true }, [timeout(1), on_timeout(fail)]),
   receive({ b(VB) -> true }, [timeout(1), on_timeout(fail)]),
   Values = [VA, VB],
   \+ current_predicate(user:secret/1).

test(io_prelude_routes_writeln, Data == hello_io_prelude) :-
   self(Self),
   message_queue_create(Queue),
   spawn(run, _Pid, [
       link(false),
       target(Queue),
       isolation_io(generated),
       src_text("run :- writeln(hello_io_prelude).")
   ]),
   (   thread_get_message(Queue, terminal_io_output(_, Data), [timeout(1)])
   ->  true
   ;   Data = timeout
   ),
   message_queue_destroy(Queue),
   send(Self, sync), receive({ sync -> true }).

test(precompiled_io_routes_writeln, Data == hello_precompiled_io) :-
   self(Self),
   message_queue_create(Queue),
   spawn(run, _Pid, [
       link(false),
       target(Queue),
       src_text("run :- writeln(hello_precompiled_io).")
   ]),
   (   thread_get_message(Queue, terminal_io_output(_, Data), [timeout(1)])
   ->  true
   ;   Data = timeout
   ),
   message_queue_destroy(Queue),
   send(Self, sync), receive({ sync -> true }).

test(precompiled_io_rejects_format_call_specifier,
     true(Error = error(permission_error(use, format_specifier, '~@'), _))) :-
   self(Self),
   spawn(run(Self), _Pid, [
       link(false),
       src_text("run(Parent) :- catch(format('~@', [true]), E, send(Parent, error(E))).")
   ]),
   receive({
       error(Error) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

test(precompiled_io_rejects_modified_format_call_specifiers,
     [forall(member(Format, ['~1@', '~0@', '~:@', '~10@', '~`x@', '~*:@']))]) :-
   self(Self),
   format(string(Source),
          "run(Parent) :- catch(format(~q, [true]), E, send(Parent, error(E))).",
          [Format]),
   spawn(run(Self), _Pid, [link(false), src_text(Source)]),
   receive({
       error(error(permission_error(use, format_specifier, '~@'), _)) -> true
   }, [timeout(1), on_timeout(fail)]).

test(precompiled_io_allows_escaped_tilde_before_at, Data == "~@") :-
   message_queue_create(Queue),
   spawn(run, _Pid, [
       link(false),
       target(Queue),
       src_text("run :- format('~~@', []).")
   ]),
   (   thread_get_message(Queue, terminal_io_output(_, Data), [timeout(1)])
   ->  true
   ;   Data = timeout
   ),
   message_queue_destroy(Queue).

test(generated_io_rejects_modified_format_call_specifier,
     true(Error = error(permission_error(use, format_specifier, '~@'), _))) :-
   self(Self),
   spawn(run(Self), _Pid, [
       link(false),
       isolation_io(generated),
       src_text("run(Parent) :- catch(format('~1@', [true]), E, send(Parent, error(E))).")
   ]),
   receive({
       error(Error) -> true
   }, [timeout(1), on_timeout(fail)]).

%  ~W reaches write_term/2 options, and portray_goal(G) calls G for every
%  subterm written: as dangerous as ~@.  probe/2 reports a call to the parent
%  instead of doing harm, so a regression shows up as a `called` message.
format_guard_probe_source(Body, Source) :-
   format(string(Source),
          "run(Parent) :- nb_setval(parent, Parent), catch((~w), E, send(Parent, error(E))).~n\c
           probe(_, _) :- nb_getval(parent, P), send(P, called).~n",
          [Body]).

format_guard_rejects(IoMode, Body, Error) :-
   self(Self),
   format_guard_probe_source(Body, Source),
   spawn(run(Self), _Pid, [link(false), isolation_io(IoMode), src_text(Source)]),
   receive({
       called -> Error = called;
       error(Error) -> true
   }, [timeout(1), on_timeout(fail)]).

test(io_rejects_portray_goal_reached_through_format,
     [forall(( member(IoMode, [precompiled, generated]),
               member(Body, [ "format('~W', [x, [portray_goal(probe)]])",
                              "format(\"~W\", [x, [quoted(true), portray_goal = probe]])",
                              "format(string(_), '~W', [x, [portray_goal(probe)]])",
                              "write_term(x, [portray_goal(probe)])",
                              "print_message(silent, format('~W', [x, [portray_goal(probe)]]))" ]))),
      true(Error = error(permission_error(use, write_option, _), _))]) :-
   format_guard_rejects(IoMode, Body, Error).

test(io_rejects_runtime_bound_call_specifier_in_format3,
     [forall(member(IoMode, [precompiled, generated])),
      true(Error = error(permission_error(use, format_specifier, '~@'), _))]) :-
   format_guard_rejects(IoMode,
       "atom_codes(F, [0'~, 0'@]), format(atom(_), F, [probe(x, y)])", Error).

test(io_allows_hook_free_write_options,
     [forall(member(IoMode, [precompiled, generated])), Data == "f('A')"]) :-
   message_queue_create(Queue),
   spawn(run, _Pid, [
       link(false),
       target(Queue),
       isolation_io(IoMode),
       src_text("run :- format('~W', [f('A'), [quoted(true), max_depth(5), portray(true)]]).")
   ]),
   (   thread_get_message(Queue, terminal_io_output(_, Data), [timeout(1)])
   ->  true
   ;   Data = timeout
   ),
   message_queue_destroy(Queue).

test(precompiled_io_preserves_meta_call_context, Value == local) :-
   self(Self),
   message_queue_create(Queue),
   spawn(run(Self), _Pid, [
       link(false),
       target(Queue),
       src_text("
run(Parent) :-
    time(local_value(Value)),
    send(Parent, value(Value)).
local_value(local).
")
   ]),
   receive({
       value(Value) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]),
   thread_get_message(Queue, terminal_io_output(_, timing_report(_)),
                      [timeout(1)]),
   message_queue_destroy(Queue).

test(private_source_can_override_precompiled_io, Msg == overridden) :-
   self(Self),
   spawn(run(Self), _Pid, [
       link(false),
       src_text("
writeln(Parent) :-
    send(Parent, overridden).
run(Parent) :-
    writeln(Parent).
")
   ]),
   receive({
       overridden -> Msg = overridden
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

test(consult_load_list_extends_private_db, Msg == extended) :-
   self(Self),
   spawn(run(Self), _Pid, [
       link(false),
       src_list([
           (run(Parent) :-
               isolation:consult_load_list([ (extra(extended)) ]),
               extra(V),
               send(Parent, V))
       ])
   ]),
   receive({
       extended -> Msg = extended
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

test(actor_exit_bypasses_application_catch_and_runs_cleanup) :-
   self(Self),
   setup_call_cleanup(
       spawn(run(Self), Pid, [
           link(false),
           monitor(true),
           src_text("
run(Parent) :-
    setup_call_cleanup(
        send(Parent, ready),
        catch(sleep(60), _, (send(Parent, application_recovered), repeat)),
        send(Parent, cleaned)).
")
       ]),
       ( receive({ ready -> true }, [timeout(1), on_timeout(fail)]),
         exit(Pid, killed_by_test),
         receive({ cleaned -> true }, [timeout(1), on_timeout(fail)]),
         receive({
             application_recovered -> throw(exit_was_caught);
             down(Pid, _, killed_by_test) -> true
         }, [timeout(1), on_timeout(fail)])
       ),
       catch(exit(Pid, test_cleanup), _, true)).

test(control_guard_preserves_variable_receive_head, Msg == hello) :-
   control_guard:rewrite_goal(test_t1_receive,
                              receive({Msg -> true}), GuardedReceive),
   self(Self),
   send(Self, hello),
   call(GuardedReceive).

test(control_guard_restores_variable_goal_without_recursing) :-
   control_guard:restore_goal(test_t1_restore, Goal, Restored),
   assertion(Goal == Restored).

test(actor_exit_bypasses_catch_inside_receive_body) :-
   self(Self),
   setup_call_cleanup(
       spawn(run(Self), Pid, [
           link(false),
           monitor(true),
           src_text("
run(Parent) :-
    send(Parent, receive_ready),
    setup_call_cleanup(
        true,
        receive({go ->
            catch((send(Parent, receive_body), sleep(60)),
                  _,
                  (send(Parent, receive_recovered), repeat))}),
        send(Parent, receive_cleaned)).
")
       ]),
       ( receive({ receive_ready -> true },
                 [timeout(1), on_timeout(fail)]),
         send(Pid, go),
         receive({ receive_body -> true },
                 [timeout(1), on_timeout(fail)]),
         exit(Pid, receive_kill),
         receive({ receive_cleaned -> true },
                 [timeout(1), on_timeout(fail)]),
         receive({
             receive_recovered -> throw(receive_exit_was_caught);
             down(Pid, _, receive_kill) -> true
         }, [timeout(1), on_timeout(fail)])
       ),
       catch(exit(Pid, test_cleanup), _, true)).

test(actor_exit_bypasses_catch_called_through_loaded_meta_predicate) :-
   self(Self),
   setup_call_cleanup(
       spawn(run(Self), Pid, [
           link(false),
           monitor(true),
           src_text("
run(Parent) :-
    setup_call_cleanup(
        send(Parent, meta_ready),
        maplist(call,
                [catch(sleep(60), _,
                       (send(Parent, meta_recovered), repeat))]),
        send(Parent, meta_cleaned)).
")
       ]),
       ( receive({ meta_ready -> true },
                 [timeout(1), on_timeout(fail)]),
         exit(Pid, meta_kill),
         receive({ meta_cleaned -> true },
                 [timeout(1), on_timeout(fail)]),
         receive({
             meta_recovered -> throw(meta_exit_was_caught);
             down(Pid, _, meta_kill) -> true
         }, [timeout(1), on_timeout(fail)])
       ),
       catch(exit(Pid, test_cleanup), _, true)).

test(src_uri_and_dynamic_assert_cannot_restore_exit_recovery) :-
   self(Self),
   setup_call_cleanup(
       ( tmp_file_stream(text, File, Stream),
         format(Stream, "~s", ["
run(Parent) :-
    assertz((dynamic_wait :-
        catch((send(Parent, dynamic_ready), sleep(60)),
              _,
              (send(Parent, dynamic_recovered), repeat)))),
    setup_call_cleanup(true, dynamic_wait, send(Parent, dynamic_cleaned)).
"]),
         close(Stream),
         atom_concat('file://', File, URI)
       ),
       setup_call_cleanup(
           spawn(run(Self), Pid, [
               link(false),
               monitor(true),
               src_uri(URI)
           ]),
           ( receive({ dynamic_ready -> true },
                     [timeout(1), on_timeout(fail)]),
             exit(Pid, dynamic_kill),
             receive({ dynamic_cleaned -> true },
                     [timeout(1), on_timeout(fail)]),
             receive({
                 dynamic_recovered -> throw(dynamic_exit_was_caught);
                 down(Pid, _, dynamic_kill) -> true
             }, [timeout(1), on_timeout(fail)])
           ),
           catch(exit(Pid, test_cleanup), _, true)),
       catch(delete_file(File), _, true)).

test(ordinary_exception_still_uses_application_recovery) :-
   self(Self),
   spawn(run(Self), Pid, [
       link(false),
       monitor(true),
       src_text("
run(Parent) :-
    catch(throw(application_error), application_error,
          send(Parent, recovered)).
")
   ]),
   receive({ recovered -> true }, [timeout(1), on_timeout(fail)]),
   receive({ down(Pid, _, true) -> true }, [timeout(1), on_timeout(fail)]).

:- end_tests(t1_isolation).


:- begin_tests(t1_hooks, [
   setup(flush_shell_mailbox),
   cleanup(ensure_mailbox_empty)
]).

:- dynamic t1_pm_active/0.
:- dynamic t1_pg_active/0.

%  Static hook clauses gated by dynamic flags (the pattern real layers
%  use, minus the flags).
isolation:prepare_module(Module, _GoalModule, _Options) :-
   t1_pm_active,
   Module:assertz(t1_marker(installed)).

isolation:prepare_goal(_Module, t1_goal_probe(Parent), actors:send(Parent, was_rewritten)) :-
   t1_pg_active.

t1_prepare_probe_goal(Parent) :-
   send(Parent, actor_started).

%  Probe the preparation-pass contract without modifying the actor module.
%  A source-free actor invokes this hook once; effective source loading
%  invokes it again during the post-load repair pass.
:- multifile actors:hook_spawn_option/3.
actors:hook_spawn_option(t1_prepare_probe, internal, error:must_be(nonvar)).

isolation:prepare_module(_Module, _GoalModule, Options) :-
   memberchk(t1_prepare_probe(Parent), Options),
   actors:send(Parent, prepare_called).

test(source_free_module_skips_post_load_repair,
     true(Extra == no_extra_prepare)) :-
   self(Self),
   spawn(t1_prepare_probe_goal(Self), _Pid, [
       link(false),
       t1_prepare_probe(Self)
   ]),
   receive({ prepare_called -> true }, [timeout(1), on_timeout(fail)]),
   receive({ actor_started -> true }, [timeout(1), on_timeout(fail)]),
   receive({
       prepare_called -> Extra = unexpected_extra_prepare
   }, [
       timeout(0),
       on_timeout(Extra = no_extra_prepare)
   ]).

test(explicit_source_retains_post_load_repair, Calls == two) :-
   self(Self),
   spawn(run(Self), _Pid, [
       link(false),
       t1_prepare_probe(Self),
       src_list([
           (run(Parent) :- send(Parent, actor_started))
       ])
   ]),
   receive({ prepare_called -> true }, [timeout(1), on_timeout(fail)]),
   receive({ prepare_called -> Calls = two }, [timeout(1), on_timeout(fail)]),
   receive({ actor_started -> true }, [timeout(1), on_timeout(fail)]).

test(generated_io_prelude_retains_post_load_repair, Calls == two) :-
   self(Self),
   spawn(t1_prepare_probe_goal(Self), _Pid, [
       link(false),
       isolation_io(generated),
       t1_prepare_probe(Self)
   ]),
   receive({ prepare_called -> true }, [timeout(1), on_timeout(fail)]),
   receive({ prepare_called -> Calls = two }, [timeout(1), on_timeout(fail)]),
   receive({ actor_started -> true }, [timeout(1), on_timeout(fail)]).

test(prepare_module_extends_actor_module, [
        true(Msg == installed),
        setup(assertz(t1_pm_active)),
        cleanup(retractall(t1_pm_active))
     ]) :-
   self(Self),
   spawn(run(Self), _Pid, [
       link(false),
       src_list([
           (run(Parent) :- t1_marker(V), send(Parent, V))
       ])
   ]),
   receive({
       installed -> Msg = installed
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

test(prepare_goal_rewrites_start_goal, [
        true(Msg == was_rewritten),
        setup(assertz(t1_pg_active)),
        cleanup(retractall(t1_pg_active))
     ]) :-
   self(Self),
   spawn(user:t1_goal_probe(Self), _Pid, [link(false)]),
   receive({
       was_rewritten -> Msg = was_rewritten
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

%  Default check: without the flags, the hooks are inert.
test(hooks_inert_without_clauses, Msg == plain) :-
   self(Self),
   spawn(run(Self), _Pid, [
       link(false),
       src_list([
           (run(Parent) :-
               (   current_predicate(t1_marker/1)
               ->  send(Parent, polluted)
               ;   send(Parent, plain)
               ))
       ])
   ]),
   receive({
       Msg -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

:- end_tests(t1_hooks).


                /*******************************
                *      I/O-TARGET MATRIX       *
                *******************************/

%  The demonstrator's actor_tests.pl per-builtin I/O-target inheritance
%  cases: a child spawned under with_io_target/2 must route each output
%  builtin through the inherited target as a terminal_output/2 message.
%  Ported verbatim (src_text needs isolation, so they belong here, not
%  in T0).  The shared_db/2 variants depend on node:set_node_shared_db/1
%  and live in T4 with the rest of the node surface.

:- begin_tests(t1_io_inheritance, [
   setup(flush_shell_mailbox),
   cleanup(ensure_mailbox_empty)
]).

test(spawned_child_inherits_io_target_for_writeln, Data == 'Alarm ringing!') :-
   self(Self),
   with_io_target(Self,
       spawn(alarm, Pid, [
           monitor(true),
           src_text("
alarm :-
    receive({
        ring ->
            writeln('Alarm ringing!');
        stop ->
            true
    }).
")
       ])),
   send(Pid, ring, [
       delay(0.05)
   ]),
   receive({
       terminal_output(Pid, Data) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]),
   receive({
       down(Pid, _, true) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

test(spawned_child_inherits_io_target_for_format, Data == "Alarm ringing!") :-
   self(Self),
   with_io_target(Self,
       spawn(alarm, Pid, [
           monitor(true),
           src_text("
alarm :-
    receive({
        ring ->
            format('Alarm ~w!', [ringing]);
        stop ->
            true
    }).
")
       ])),
   send(Pid, ring, [
       delay(0.05)
   ]),
   receive({
       terminal_output(Pid, Data) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]),
   receive({
       down(Pid, _, true) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

test(spawned_child_inherits_io_target_for_writeq, Data == "'Alarm ringing!'") :-
   self(Self),
   with_io_target(Self,
       spawn(alarm, Pid, [
           monitor(true),
           src_text("
alarm :-
    receive({
        ring ->
            writeq('Alarm ringing!');
        stop ->
            true
    }).
")
       ])),
   send(Pid, ring, [
       delay(0.05)
   ]),
   receive({
       terminal_output(Pid, Data) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]),
   receive({
       down(Pid, _, true) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

% nl/0 deliberately emits the atom newline so copied code is independent of
% the receiving module's double_quotes flag (actor_io_support/template).
test(spawned_child_inherits_io_target_for_nl, Data == '\n') :-
   self(Self),
   with_io_target(Self,
       spawn(alarm, Pid, [
           monitor(true),
           src_text("
alarm :-
    receive({
        ring ->
            nl;
        stop ->
            true
    }).
")
       ])),
   send(Pid, ring, [
       delay(0.05)
   ]),
   receive({
       terminal_output(Pid, Data) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]),
   receive({
       down(Pid, _, true) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

test(spawned_child_inherits_io_target_for_print, Data == "1+2") :-
   self(Self),
   with_io_target(Self,
       spawn(alarm, Pid, [
           monitor(true),
           src_text("
alarm :-
    receive({
        ring ->
            print(1+2);
        stop ->
            true
    }).
")
       ])),
   send(Pid, ring, [
       delay(0.05)
   ]),
   receive({
       terminal_output(Pid, Data) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]),
   receive({
       down(Pid, _, true) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

test(spawned_child_inherits_io_target_for_write_canonical, Data == "+(1,2)") :-
   self(Self),
   with_io_target(Self,
       spawn(alarm, Pid, [
           monitor(true),
           src_text("
alarm :-
    receive({
        ring ->
            write_canonical(1+2);
        stop ->
            true
    }).
")
       ])),
   send(Pid, ring, [
       delay(0.05)
   ]),
   receive({
       terminal_output(Pid, Data) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]),
   receive({
       down(Pid, _, true) -> true
   }, [
       timeout(1),
       on_timeout(fail)
   ]).

:- end_tests(t1_io_inheritance).


                /*******************************
                *      LOAD-OPTION SURFACE     *
                *******************************/

%  The remaining src_* / src_uri cases from the demonstrator's
%  actor_tests.pl: option aliases, cross-actor private-db isolation,
%  listing_private/1 targeting a selected actor, and the src_uri/1 URI
%  parsing variants (path, file://, shorthand, relative, and the
%  user-bang-operator independence of the loader).  Ported verbatim
%  except: actor:listing_private/1 -> listing_private/1 (isolation
%  reexports it) and the example-path resolver is anchored two levels
%  deeper than the demonstrator's (this file lives in tests/tiers/).

:- dynamic t1_tests_directory/1.
:- prolog_load_context(directory, T1Dir),
   retractall(t1_tests_directory(_)),
   asserta(t1_tests_directory(T1Dir)).

t1_actor_example_path(FileName, Path) :-
   atom_concat('examples/actors/',FileName,Relative),
   test_asset_file(Relative,File),
   absolute_file_name(File,Path,[access(read),file_errors(fail)]).

collect_from_messages(Count, Pairs) :-
   collect_from_messages(Count, [], Pairs).

collect_from_messages(0, Acc, Pairs) :-
   !,
   reverse(Acc, Pairs).
collect_from_messages(Count, Acc, Pairs) :-
   Count > 0,
   receive({
       from(Pid, Value) ->
           true
   }),
   Next is Count - 1,
   collect_from_messages(Next, [Pid-Value|Acc], Pairs).

wait_for_downs([]) :- !.
wait_for_downs(Pids) :-
   receive({
       down(Pid, _, true) ->
           true
   }),
   remove_pid(Pid, Pids, Rest),
   wait_for_downs(Rest).

remove_pid(Pid, [Pid|Rest], Rest) :- !.
remove_pid(Pid, [Other|Rest], [Other|Rest1]) :-
   remove_pid(Pid, Rest, Rest1),
   !.

:- begin_tests(t1_load_options, [
   setup(flush_shell_mailbox),
   cleanup(ensure_mailbox_empty)
]).

test(load_aliases_are_not_source_options) :-
   forall(member(Option, [load_text(x), load_uri(x), load_list([]),
                          load_predicates([])]),
          \+ canonical_source_option(Option, _)).

test(isolation_load_list, Sorted == [a,b]) :-
   self(Self),
   spawn(run(Self), PidA, [
       monitor(true),
       src_list([
           (run(Parent) :-
               self(Pid),
               id(Value),
               Parent ! from(Pid, Value)),
           id(a)
       ])
   ]),
   spawn(run(Self), PidB, [
       monitor(true),
       src_list([
           (run(Parent) :-
               self(Pid),
               id(Value),
               Parent ! from(Pid, Value)),
           id(b)
       ])
   ]),
   collect_from_messages(2, Pairs),
   memberchk(PidA-a, Pairs),
   memberchk(PidB-b, Pairs),
   findall(Value, member(_-Value, Pairs), Values),
   sort(Values, Sorted),
   wait_for_downs([PidA, PidB]).

test(listing_actor_private_by_pid_targets_selected_actor_db) :-
   setup_call_cleanup(
       (
           spawn(receive({stop -> true}), Pid1, [
               monitor(true),
               link(false),
               src_text("hello(a).")
           ]),
           spawn(receive({stop -> true}), Pid2, [
               monitor(true),
               link(false),
               src_text("goodbye(b).")
           ])
       ),
       (
           with_output_to(string(Output), listing_actor_private(Pid2)),
           sub_string(Output, _, _, _, "goodbye(b)."),
           \+ sub_string(Output, _, _, _, "hello(a).")
       ),
       (
           catch(send(Pid1, stop), _, true),
           catch(send(Pid2, stop), _, true),
           receive({down(Pid1, _, _) -> true}, [timeout(1), on_timeout(true)]),
           receive({down(Pid2, _, _) -> true}, [timeout(1), on_timeout(true)])
       )
   ),
   !.

test(load_uri_file_scheme_shorthand, Result == true) :-
   self(Self),
   setup_call_cleanup(
       ( tmp_file_stream(text, File, Stream),
         format(Stream, 'run(Parent) :- Parent ! ready.~n', []),
         close(Stream),
         sub_atom(File, 1, _, 0, TrimmedFile),
         atomic_list_concat(['file://', TrimmedFile], ShortFileURI)
       ),
       ( spawn(run(Self), Pid, [
             monitor(true),
             src_uri(ShortFileURI)
         ]),
         receive({
             ready -> true
         }, [
             timeout(1),
             on_timeout(fail)
         ]),
         receive({
             down(Pid, _, true) -> true
         }),
         Result = true
       ),
       catch(delete_file(File), _, true)
   ).

test(load_uri_file_scheme_relative, Result == true) :-
   self(Self),
   setup_call_cleanup(
       ( tmp_file_stream(text, File, Stream),
         format(Stream, 'run(Parent) :- Parent ! ready.~n', []),
         close(Stream),
         working_directory(Cwd, Cwd),
         relative_file_name(File, Cwd, RelFile),
         atomic_list_concat(['file://', RelFile], RelFileURI)
       ),
       ( spawn(run(Self), Pid, [
             monitor(true),
             src_uri(RelFileURI)
         ]),
         receive({
             ready -> true
         }, [
             timeout(1),
             on_timeout(fail)
         ]),
         receive({
             down(Pid, _, true) -> true
         }),
         Result = true
       ),
       catch(delete_file(File), _, true)
   ).

test(load_uri_with_node_localhost, Result == true) :-
   self(Self),
   setup_call_cleanup(
       ( tmp_file_stream(text, File, Stream),
         format(Stream, 'run(Parent) :- Parent ! ready.~n', []),
         close(Stream)
       ),
       ( spawn(run(Self), Pid, [
             monitor(true),
             node(localhost),
             src_uri(File)
         ]),
         receive({
             ready -> true
         }, [
             timeout(1),
             on_timeout(fail)
         ]),
         receive({
             down(Pid, _, true) -> true
         }),
         Result = true
       ),
       catch(delete_file(File), _, true)
   ).

test(load_uri_without_user_bang_operator, Result == true) :-
   self(Self),
   setup_call_cleanup(
       ( current_op(Pri, Type, !),
         t1_actor_example_path('04 count_server.pl', CountActorPath),
         op(0, xfx, !)
       ),
       ( spawn(count_server(0), Pid, [
             monitor(true),
             src_uri(CountActorPath)
         ]),
         send(Pid, count(Self)),
         receive({
             count(1) -> true
         }, [
             timeout(1),
             on_timeout(fail)
         ]),
         exit(Pid, kill),
         receive({
             down(Pid, _, kill) -> true
         }, [
             timeout(1),
             on_timeout(fail)
         ]),
         Result = true
       ),
       op(Pri, Type, !)
   ).

:- end_tests(t1_load_options).
