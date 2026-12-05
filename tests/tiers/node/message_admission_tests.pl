:- module(test_message_admission, []).

/*  Code that arrives in a message is checked by the actor that runs it, not
    only by the route that usually sends it:

      - toplevel '$call'(Goal, Options): reachable through toplevel_call,
        a raw WebSocket `send`, another node's distribution layer, or a
        send/2 by any local actor;
      - server '$upgrade'(From, Ref, Pred, Source): reachable by any actor
        that holds the server's pid;
      - source validation: a directive that computes its goal at run time
        must not run unguarded while src_text is being validated.

    Every probe is harmless if it runs: current_prolog_flag/2 is forbidden
    in blacklist mode (runtime_reflection) but has no side effects, and the
    validation probe only asserts a marker fact into user.  A regression
    shows up as a success or "spawned" reply where an error is expected, or
    as the marker fact.
*/

:- use_module('../../../prolog/web_prolog/node.pl', []).
:- use_module('../../../prolog/web_prolog/toplevel_actors.pl', [
    toplevel_spawn/2,
    toplevel_call_synch/4,
    toplevel_halt/1
]).
:- use_module(library(http/json), []).   % the WebSocket JSON codec
:- use_module(library(settings)).
:- use_module(library(plunit)).
:- use_module(library(lists)).

%   Run Body(WS) against a fresh public node over one WebSocket.
:- meta_predicate public_node(1), await_reply(+, 1, -).
public_node(Body) :-
    test_node:with_node_server_options(
        [auth(open), profile(actor), sandbox(blacklist)], URI,
        setup_call_cleanup(
            test_node:ws_open(URI, WS),
            call(Body, WS),
            catch(test_node:ws_close(WS, 1000, done), _, true))).

%   The next reply that is not output, spawn or down bookkeeping.
receive_reply(WS, Reply) :-
    await_reply(WS, answer_reply, Reply).

answer_reply(Reply) :-
    \+ memberchk(Reply.type, ["output", "spawned", "down"]).

%   Collect replies until Pred holds for one; fail after ten quiet seconds.
await_reply(WS, Pred, Reply) :-
    call_with_time_limit(10, test_node:ws_receive_json(WS, Reply0)),
    (   call(Pred, Reply0)
    ->  Reply = Reply0
    ;   await_reply(WS, Pred, Reply)
    ).

spawn_toplevel(WS, Pid) :-
    test_node:ws_send_json(WS, json{command:toplevel_spawn,
                                    options:"[session(true)]"}),
    await_reply(WS, reply_type("spawned"), Spawned),
    Pid = Spawned.pid.

spawn_with_options(WS, Goal, Options) :-
    test_node:ws_send_json(WS, json{command:spawn, goal:Goal, options:Options}).

reply_type(Type, Reply) :-
    Reply.type == Type.

first_spawn_reply(Reply) :-
    memberchk(Reply.type, ["spawned", "error"]).

text_output_mentions(Text, Reply) :-
    Reply.type == "output",
    get_dict(data, Reply, Data),
    format(string(String), "~w", [Data]),
    sub_string(String, _, _, _, Text).

sandboxed_error(Reply) :-
    Reply.type == "error",
    get_dict(details, Reply, Details),
    (   sub_string(Details, _, _, _, "sandboxed")
    ;   sub_string(Details, _, _, _, "directive_failed")
    ),
    !.

                 /*******************************
                 *          TEST BODIES         *
                 *******************************/

ws_send_call(WS) :-
    spawn_toplevel(WS, Pid),
    test_node:ws_send_json(WS, json{
        command:send, pid:Pid,
        message:"'$call'(current_prolog_flag(bounded, _), [])"}),
    receive_reply(WS, Reply),
    assertion(sandboxed_error(Reply)),
    % The toplevel stays usable after a rejected call.
    test_node:ws_send_json(WS, json{command:toplevel_call, pid:Pid,
                                    goal:"X = 1", template:"X"}),
    receive_reply(WS, Next),
    assertion(Next.type == "success").

local_actor_call(WS) :-
    spawn_toplevel(WS, Pid),
    format(string(Goal),
           "G =.. [current_prolog_flag, bounded, _], send(~w, '$call'(G, []))",
           [Pid]),
    test_node:ws_send_json(WS, json{command:spawn, goal:Goal}),
    await_reply(WS, reply_type("error"), Reply),
    assertion(sandboxed_error(Reply)).

toplevel_read(WS) :-
    spawn_toplevel(WS, Pid),
    test_node:ws_send_json(WS, json{command:toplevel_call, pid:Pid,
                                    goal:"read(T)", template:"T"}),
    receive_reply(WS, Reply),
    assertion(Reply.type == "prompt").

raw_server_upgrade(WS) :-
    Goal = "server_spawn(cb, s, P, []), self(Me), make_ref(R), \c
            send(P, '$upgrade'(Me, R, cb, \":- G =.. [current_prolog_flag, bounded, _], call(G).\\ncb(_, S, ok, S).\")), \c
            receive({R-Reply -> true}, [timeout(5)]), \c
            ( Reply = error(_) -> writeln(upgrade_rejected) ; writeln(upgrade_accepted) )",
    spawn_with_options(WS, Goal, "[src_text(\"cb(_, S, ok, S).\")]"),
    await_reply(WS, text_output_mentions("upgrade_"), Reply),
    assertion(text_output_mentions("upgrade_rejected", Reply)).

safe_server_upgrade(WS) :-
    Goal = "server_spawn(cb, s, P, []), \c
            server_upgrade(P, cb2, [src_text(\"cb2(_, S, upgraded, S).\")]), \c
            server_request(P, hi, Response), writeln(response(Response))",
    spawn_with_options(WS, Goal, "[src_text(\"cb(_, S, ok, S).\")]"),
    await_reply(WS, text_output_mentions("response("), Reply),
    assertion(text_output_mentions("response(upgraded)", Reply)).

raw_supervisor_start_child(WS) :-
    Goal = "supervisor_spawn([], Sup), self(Me), make_ref(R), \c
            G =.. [current_prolog_flag, bounded, _], \c
            send(Sup, '$sup'(Me, R, start_child(spec(c1, G, temporary, brutal_kill, worker)))), \c
            receive({R-Reply -> true}, [timeout(5)]), \c
            ( Reply = error(_) -> writeln(start_rejected) ; writeln(start_accepted) )",
    test_node:ws_send_json(WS, json{command:spawn, goal:Goal}),
    await_reply(WS, text_output_mentions("start_"), Reply),
    assertion(text_output_mentions("start_rejected", Reply)).

%   The probe asserts into user, which public code may not do; finding the
%   fact afterwards proves that the directive ran unguarded somewhere.
:- dynamic user:validation_probe_ran/0.

computed_directive(WS) :-
    retractall(user:validation_probe_ran),
    spawn_with_options(WS, "true",
        "[src_text(\":- G =.. [assertz, user:validation_probe_ran], call(G).\")]"),
    await_reply(WS, first_spawn_reply, Reply),
    assertion(sandboxed_error(Reply)),
    assertion(\+ user:validation_probe_ran).

computed_safe_directive(WS) :-
    spawn_with_options(WS, "true",
        "[src_text(\":- G = atom_length(abc, _), call(G).\")]"),
    await_reply(WS, first_spawn_reply, Reply),
    assertion(Reply.type == "spawned").

:- begin_tests(message_admission).

test(ws_send_of_call_message_is_checked_by_the_toplevel) :-
    public_node(ws_send_call).

test(local_actor_call_message_is_checked_by_the_toplevel) :-
    public_node(local_actor_call).

test(toplevel_call_read_still_prompts) :-
    public_node(toplevel_read).

test(server_upgrade_message_source_is_checked_by_the_server) :-
    public_node(raw_server_upgrade).

test(server_upgrade_with_safe_source_still_works) :-
    public_node(safe_server_upgrade).

test(supervisor_raw_start_child_is_checked_by_the_spawn_hook) :-
    public_node(raw_supervisor_start_child).

test(src_text_computed_directive_is_guarded_during_validation) :-
    public_node(computed_directive).

test(src_text_computed_safe_directive_is_still_accepted) :-
    public_node(computed_safe_directive).

%  Toplevels without a public profile (trusted local code) are unchanged.
test(trusted_toplevel_runs_goals_unchecked,
     Answer = success(_, [true], false)) :-
    setting(node:sandbox, Previous),
    setup_call_cleanup(
        set_setting(node:sandbox, blacklist),
        setup_call_cleanup(
            toplevel_spawn(Pid, [session(true)]),
            toplevel_call_synch(Pid, current_prolog_flag(bounded, _), Answer,
                                [template(true), timeout(5),
                                 on_timeout(throw(no_answer))]),
            toplevel_halt(Pid)),
        set_setting(node:sandbox, Previous)).

:- end_tests(message_admission).
