:- module(test_node_events_node, []).

/*  The runtime's events (actors.pl, "Events") in a complete node: pids are
    global Id@Node, a send or exit to Id@ThisNode or to Name@ThisNode is
    reported once although the distribution layer delivers it with a second
    send/2 or exit/2, and a public goal can neither listen nor broadcast,
    in either sandbox mode, and so cannot turn the events on.
*/

:- use_module('../../../prolog/web_prolog/node.pl', []).
:- use_module('../../../prolog/web_prolog/actors.pl').
:- use_module('../../../prolog/web_prolog/node_sandbox.pl').
:- use_module('../../../prolog/web_prolog/public_goal_guard.pl').
:- use_module('../../../prolog/web_prolog/node_execution_context.pl').
:- use_module(library(broadcast)).
:- use_module(library(settings)).
:- use_module(library(lists)).
:- use_module(library(apply)).
:- use_module(library(plunit)).

:- op(200, xfx, @).
:- dynamic event_queue/1.

start_recording :-
    message_queue_create(Queue),
    assertz(event_queue(Queue)),
    listen(test_node_events_node, web_prolog(Event), record(Event)).

stop_recording :-
    unlisten(test_node_events_node),
    forall(retract(event_queue(Queue)), message_queue_destroy(Queue)).

record(Event) :-
    event_queue(Queue),
    thread_send_message(Queue, Event).

recorded(Events) :-
    event_queue(Queue),
    drain(Queue, Events).

drain(Queue, Events) :-
    (   thread_get_message(Queue, Event, [timeout(0)])
    ->  Events = [Event|Rest],
        drain(Queue, Rest)
    ;   Events = []
    ).

await_down(Pid, Reason) :-
    receive({ down(Pid, _, Reason0) -> Reason = Reason0 },
            [ timeout(5), on_timeout(throw(no_down(Pid))) ]).

forever :-
    receive({ never_sent -> true }).

global_pid(Pid) :-
    nonvar(Pid),
    Pid = Id@Node,
    integer(Id),
    atom(Node).

:- meta_predicate in_mode(+, 0).

in_mode(Mode, Goal) :-
    setup_call_cleanup(
        (setting(node:sandbox, Saved), set_setting(node:sandbox, Mode)),
        Goal,
        set_setting(node:sandbox, Saved)).

:- begin_tests(node_events_node, [ setup(start_recording),
                                   cleanup(stop_recording) ]).

test(pids_are_global) :-
    self(Me),
    spawn(receive({ ping -> true }), Pid, [monitor(true)]),
    Pid ! ping,
    await_down(Pid, _),
    recorded(Events),
    assertion(global_pid(Me)),
    assertion(global_pid(Pid)),
    assertion(memberchk(spawned(Me, Pid, _, _), Events)),
    assertion(memberchk(sent(Me, Pid, Pid, ping), Events)),
    assertion(memberchk(down(Pid, true), Events)).

test(a_send_to_id_at_this_node_is_one_event) :-
    self(Me),
    spawn(receive({ ping -> true }), Pid, [monitor(true)]),
    Pid = Id@Node,
    recorded(_),
    send(Id@Node, ping),
    await_down(Pid, _),
    recorded(Events),
    include([E]>>(E = sent(_, _, _, ping)), Events, Sends),
    assertion(Sends == [sent(Me, Pid, Pid, ping)]).

test(a_send_to_a_service_at_this_node_is_one_event) :-
    self(Me),
    spawn(receive({ ping -> true }), Pid, [monitor(true)]),
    Pid = _@Node,
    register_service(node_events_service, Pid),
    recorded(_),
    node_events_service@Node ! ping,
    await_down(Pid, _),
    recorded(Events),
    include([E]>>(E = sent(_, _, _, ping)), Events, Sends),
    assertion(Sends == [sent(Me, node_events_service@Node, unknown, ping)]).

test(an_exit_to_id_at_this_node_is_one_event) :-
    self(Me),
    spawn(forever, Pid, [monitor(true)]),
    recorded(_),
    exit(Pid, kill),
    await_down(Pid, Reason),
    assertion(Reason == kill),
    recorded(Events),
    include([E]>>(E = exit_sent(_, _, _)), Events, Exits),
    assertion(Exits == [exit_sent(Me, Pid, kill)]).

:- end_tests(node_events_node).

%  A public goal may not install a listener or broadcast.
public_goal(listen(test_node_events_probe, true)).
public_goal(listen(me, web_prolog(_), true)).
public_goal(broadcast(web_prolog(down(1@'http://forged.test', true)))).

:- begin_tests(node_events_sandbox).

test(refused, [forall((member(Mode, [blacklist, whitelist]), public_goal(Goal)))]) :-
    catch(in_mode(Mode,
              with_public_execution_profile(actor,
                  (sandbox_check_goal_in_module(actor, test_node_events_node, Goal),
                   rewrite_goal_if_needed(test_node_events_node, Goal, Safe),
                   call(test_node_events_node:Safe)))),
          error(permission_error(call, sandboxed, _), _),
          Refused = true),
    assertion(Refused == true),
    assertion(\+ actors:node_events_on),
    assertion(\+ broadcast:listener(test_node_events_probe, _, _, _)),
    assertion(\+ broadcast:listener(web_prolog(_), me, _, _)).

:- end_tests(node_events_sandbox).
