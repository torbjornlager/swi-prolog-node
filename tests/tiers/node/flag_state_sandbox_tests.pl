:- module(test_flag_state_sandbox, []).

/*  A public goal may not change a Prolog flag of the node. Blacklist mode
    refuses set_prolog_flag/2, and must refuse create_prolog_flag/3 too,
    which gives an existing writable flag a new value just the same (such as
    the calling thread's stack_limit, which the node sets for each actor).
    Whitelist mode refuses both through library(sandbox).
*/

:- use_module('../../../prolog/web_prolog/node.pl', []).
:- use_module('../../../prolog/web_prolog/node_sandbox.pl').
:- use_module('../../../prolog/web_prolog/public_goal_guard.pl').
:- use_module('../../../prolog/web_prolog/node_execution_context.pl').
:- use_module(library(settings)).
:- use_module(library(lists)).
:- use_module(library(plunit)).

:- meta_predicate in_mode(+, 0).

in_mode(Mode, Goal) :-
    setup_call_cleanup(
        (setting(node:sandbox, Saved), set_setting(node:sandbox, Mode)),
        Goal,
        set_setting(node:sandbox, Saved)).

flag_goal(create_prolog_flag(flag_state_probe, changed, [])).
flag_goal(create_prolog_flag(flag_state_probe, changed, [keep(false)])).
flag_goal((F = flag_state_probe, create_prolog_flag(F, changed, []))).
flag_goal(set_prolog_flag(flag_state_probe, changed)).

probe_value(Value) :-
    current_prolog_flag(flag_state_probe, Value).

:- begin_tests(flag_state_sandbox,
               [ setup(create_prolog_flag(flag_state_probe, unchanged, [type(atom)])),
                 cleanup(set_prolog_flag(flag_state_probe, unchanged))
               ]).

test(refused_before_it_runs,
     [forall((member(Mode, [blacklist, whitelist]), flag_goal(Goal)))]) :-
    catch((in_mode(Mode, sandbox_check_goal_in_module(actor, test_flag_state_sandbox, Goal)),
           R = accepted),
          error(permission_error(call, sandboxed, _), _),
          R = refused),
    assertion(R == refused).

test(refused_when_it_runs,
     [forall((member(Mode, [blacklist, whitelist]), flag_goal(Goal)))]) :-
    catch(in_mode(Mode,
              with_public_execution_profile(actor,
                  (sandbox_check_goal_in_module(actor, test_flag_state_sandbox, Goal),
                   rewrite_goal_if_needed(test_flag_state_sandbox, Goal, Safe),
                   call(test_flag_state_sandbox:Safe)))),
          error(permission_error(call, sandboxed, _), _),
          true),
    assertion(probe_value(unchanged)).

:- end_tests(flag_state_sandbox).
