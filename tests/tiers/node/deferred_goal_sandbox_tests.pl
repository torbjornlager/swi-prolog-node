:- module(test_deferred_goal_sandbox, []).

/*  Goals that keep a goal to run later, in another thread or outside the
    public goal guard, are refused in every sandbox mode: listen/2,3 (run by
    whoever broadcasts, such as the HTTP server on each request),
    prolog_listen/2,3, thread_at_exit/1, at_halt/1, on_signal/3 and engines.
    Without this, a public goal could leave behind code the sandbox refuses,
    and the node would run it unguarded. Broadcasting is refused too.
*/

:- use_module('../../../prolog/web_prolog/node.pl', []).
:- use_module('../../../prolog/web_prolog/node_sandbox.pl').
:- use_module('../../../prolog/web_prolog/public_goal_guard.pl').
:- use_module('../../../prolog/web_prolog/node_execution_context.pl').
:- use_module(library(broadcast), []).
:- use_module(library(lists)).
:- use_module(library(settings)).
:- use_module(library(plunit)).

:- meta_predicate in_mode(+, 0).

in_mode(Mode, Goal) :-
    setup_call_cleanup(
        (setting(node:sandbox, Saved), set_setting(node:sandbox, Mode)),
        Goal,
        set_setting(node:sandbox, Saved)).

%  What a public goal may not do, with a kept goal that is harmless here.
deferred(listen(deferred_probe, true)).
deferred(listen(me, deferred_probe, true)).
deferred(unlisten(me)).
deferred(unlisten(me, deferred_probe)).
deferred(unlisten(me, deferred_probe, true)).
deferred(listening(_, _, _)).
deferred(broadcast(deferred_probe)).
deferred(broadcast_request(deferred_probe)).
deferred(prolog_listen(thread_exit, [_]>>true)).
deferred(prolog_listen(thread_exit, [_]>>true, [])).
deferred(prolog_unlisten(thread_exit, _)).
deferred(thread_at_exit(true)).
deferred(at_halt(true)).
deferred(cancel_halt(no)).
deferred(on_signal(usr1, _, true)).
deferred(engine_create(x, true, _)).
deferred(engine_create(x, true, _, [])).

refused(Mode, Module, Goal) :-
    catch((in_mode(Mode, sandbox_check_goal_in_module(actor, Module, Goal)), R = accepted),
          error(permission_error(call, sandboxed, _), _),
          R = refused),
    R == refused.

%  As a public goal runs: rewritten by the guard, then called.
guarded(Mode, Module, Goal) :-
    in_mode(Mode,
        with_public_execution_profile(actor,
            (sandbox_check_goal_in_module(actor, Module, Goal),
             rewrite_goal_if_needed(Module, Goal, Safe),
             call(Module:Safe)))).

%  Blacklist mode refuses the goal when the guard sees it called; whitelist
%  mode refuses earlier any call it cannot see before the goal runs.
refused_at_run_time(Mode, Module, Goal) :-
    catch((guarded(Mode, Module, Goal), R = accepted),
          error(Formal, _),
          R = error(Formal)),
    (   Mode == blacklist
    ->  R = error(permission_error(call, sandboxed, _))
    ;   R == error(instantiation_error)
    ).

no_probe_listener :-
    \+ broadcast:listener(deferred_probe, _, _, _).

:- begin_tests(deferred_goal_sandbox).

test(refused_directly, [forall((member(Mode, [blacklist, whitelist]), deferred(Goal)))]) :-
    assertion(refused(Mode, test_deferred_goal_sandbox, Goal)).

test(refused_inside_control, [forall((member(Mode, [blacklist, whitelist]),
                                      member(Wrap, [conj, disj, neg, findall, forall, catch]))),
                              true(no_probe_listener)]) :-
    G = listen(deferred_probe, true),
    wrapped(Wrap, G, Goal),
    assertion(refused(Mode, test_deferred_goal_sandbox, Goal)).

test(refused_when_built_at_run_time, [forall(member(Mode, [blacklist, whitelist])),
                                      true(no_probe_listener)]) :-
    assertion(refused_at_run_time(Mode, test_deferred_goal_sandbox,
                                  (N = listen, G =.. [N, deferred_probe, true], call(G)))).

test(refused_through_call_n, [forall(member(Mode, [blacklist, whitelist])),
                              true(no_probe_listener)]) :-
    assertion(refused_at_run_time(Mode, test_deferred_goal_sandbox,
                                  (N = listen, call(N, deferred_probe, true)))).

%  Blacklist mode refuses every library-qualified goal; whitelist mode must
%  not let the library's own module make listen/2 count as the program's.
test(refused_when_qualified, [forall(member(Goal, [broadcast:listen(deferred_probe, true),
                                                   broadcast:broadcast(deferred_probe),
                                                   system:prolog_listen(thread_exit, [_]>>true),
                                                   system:thread_at_exit(true)]))]) :-
    assertion(refused(whitelist, test_deferred_goal_sandbox, Goal)).

%  A program's own listen/2 is its own business.
test(own_predicate_of_that_name) :-
    retractall(deferred_own_program:listen(_, _)),
    assertz(deferred_own_program:listen(_, _)),
    in_mode(blacklist, sandbox_check_goal_in_module(actor, deferred_own_program, listen(a, b))),
    retractall(deferred_own_program:listen(_, _)).

:- end_tests(deferred_goal_sandbox).

wrapped(conj, G, (true, G)).
wrapped(disj, G, (fail ; G)).
wrapped(neg, G, \+ G).
wrapped(findall, G, findall(x, G, _)).
wrapped(forall, G, forall(true, G)).
wrapped(catch, G, catch(G, _, true)).
