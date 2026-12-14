:- module(test_node_events, []).

/*  The runtime's events (actors.pl, "Events"): web_prolog(Event) published
    with library(broadcast) while something listens for web_prolog(_).

    A listener here copies each event to a plain message queue, never to an
    actor's mailbox.  Events are published before what they report takes
    effect, so once the test has seen an actor's down/3 message, every
    event of that actor is in the queue.
*/

:- use_module('../../prolog/web_prolog/actors.pl').
:- use_module(library(broadcast)).
:- use_module(library(lists)).
:- use_module(library(apply)).
:- use_module(library(plunit)).
:- use_module(library(time), [call_with_time_limit/2]).

:- dynamic event_queue/1.
:- dynamic listener_mode/1.
:- dynamic warned/1.

start_recording :-
    start_listening.

start_listening :-
    message_queue_create(Queue),
    assertz(event_queue(Queue)),
    listen(test_node_events, web_prolog(Event), record(Event)).

stop_recording :-
    unlisten(test_node_events),
    forall(retract(event_queue(Queue)), message_queue_destroy(Queue)),
    retractall(listener_mode(_)),
    retractall(warned(_)).

record(Event) :-
    event_queue(Queue),
    thread_send_message(Queue, Event),
    forall(listener_mode(Mode), misbehave(Mode, Event)).

%  What a listener might do wrong, or do that is allowed.
misbehave(throw, sent(_, _, _, hi(_))) :-
    throw(error(listener_probe, _)).
misbehave(fail, sent(_, _, _, hi(_))) :-
    fail.
misbehave(bind, sent(_, _, _, hi(X))) :-
    X = bound.
misbehave(inspect, down(_, _)) :-
    actors(_),
    whereis(no_such_name, _).
misbehave(slow(Pid), sent(Pid, _, _, slow)) :-
    sleep(2).

:- multifile user:message_hook/3.

user:message_hook(web_prolog_event_listener(PI, Error), warning, _) :-
    test_node_events:event_queue(_),
    assertz(test_node_events:warned(PI-Error)).

recorded(Events) :-
    event_queue(Queue),
    drain(Queue, Events).

drain(Queue, Events) :-
    (   thread_get_message(Queue, Event, [timeout(0)])
    ->  Events = [Event|Rest],
        drain(Queue, Rest)
    ;   Events = []
    ).

%  The recorded events that mention Pid, in order.
about(Pid, Events) :-
    recorded(All),
    include(mentions(Pid), All, Events).

mentions(Pid, Event) :-
    sub_term(Sub, Event),
    Sub == Pid,
    !.

await_down(Pid, Reason) :-
    receive({ down(Pid, _, Reason0) -> Reason = Reason0 },
            [ timeout(5), on_timeout(throw(no_down(Pid))) ]).

forever :-
    receive({ never_sent -> true }).

:- begin_tests(node_events, [ setup(start_recording),
                              cleanup(stop_recording) ]).

test(lifecycle) :-
    self(Me),
    spawn(receive({ ping -> true }), Pid, [monitor(true)]),
    Pid ! ping,
    await_down(Pid, Reason),
    assertion(Reason == true),
    about(Pid, Events),
    Expected = [ spawned(Me, Pid, _Goal, Options),
                 sent(Me, Pid, Pid, ping),
                 down(Pid, true),
                 sent(system, Me, Me, down(Pid, _Ref, true)) ],
    assertion(Events = Expected),
    Events = Expected,
    assertion(Options == [monitor(true)]).

test(spawned_before_the_goal_runs) :-
    self(Me),
    spawn(Me ! hello, Pid, [monitor(true)]),
    receive({ hello -> true }),
    await_down(Pid, _),
    about(Pid, [First, Second|_]),
    assertion(First = spawned(Me, Pid, _, _)),
    assertion(Second == sent(Pid, Me, Me, hello)).

test(internal_spawn_options_are_left_out) :-
    spawn_with_name(true, Pid, [monitor(true), link(false)], [name(events_named)]),
    await_down(Pid, _),
    about(Pid, [spawned(_, Pid, _, Options)|_]),
    msort(Options, Sorted),
    assertion(Sorted == [link(false), monitor(true)]).

test(a_send_to_a_name_is_one_event) :-
    self(Me),
    spawn(receive({ hi -> receive({ stop -> true }) }), Pid, [monitor(true)]),
    register(events_echo, Pid),
    events_echo ! hi,
    unregister(events_echo),
    register(events_echo2, Pid),
    Pid ! stop,
    await_down(Pid, _),
    about(Pid, Events),
    include([E]>>(E = sent(_, _, _, hi)), Events, Sends),
    assertion(Sends == [sent(Me, events_echo, Pid, hi)]),
    assertion(subsequence([ registered(events_echo, Pid),
                            sent(Me, events_echo, Pid, hi),
                            unregistered(events_echo, Pid),
                            registered(events_echo2, Pid),
                            unregistered(events_echo2, Pid),
                            down(Pid, true) ], Events)).

test(a_spawn_name_is_registered) :-
    spawn_with_name(receive({ stop -> true }), Pid, [monitor(true)],
                    [name(events_spawn_named)]),
    Pid ! stop,
    await_down(Pid, _),
    about(Pid, Events),
    assertion(subsequence([ spawned(_, Pid, _, _),
                            registered(events_spawn_named, Pid),
                            unregistered(events_spawn_named, Pid),
                            down(Pid, true) ], Events)).

test(exit_signal) :-
    self(Me),
    spawn(forever, Pid, [monitor(true)]),
    exit(Pid, kill),
    await_down(Pid, Reason),
    assertion(Reason == kill),
    about(Pid, Events),
    assertion(subsequence([ exit_sent(Me, Pid, kill), down(Pid, kill) ],
                          Events)),
    include([E]>>(E = exit_sent(_, _, _)), Events, Exits),
    assertion(length(Exits, 1)).

test(a_linked_child_is_killed_by_its_parent) :-
    self(Me),
    spawn(( spawn(forever, Child, [link(true)]),
            Me ! child(Child),
            receive({ go -> true }) ),
          Parent, [link(false)]),
    receive({ child(Child) -> true }),
    monitor(Child, _),
    Parent ! go,
    await_down(Child, kill),
    about(Child, Events),
    assertion(subsequence([ spawned(Parent, Child, _, _),
                            exit_sent(Parent, Child, kill),
                            down(Child, kill) ], Events)).

test(undelivered) :-
    self(Me),
    spawn(true, Pid, [monitor(true)]),
    await_down(Pid, _),
    recorded(_),
    Pid ! late,
    about(Pid, Events),
    assertion(Events == [ sent(Me, Pid, Pid, late),
                          undelivered(Me, Pid, late) ]).

test(a_thread_that_is_no_actor) :-
    spawn(receive({ from_thread -> true }), Pid, [monitor(true)]),
    thread_create(Pid ! from_thread, Thread, []),
    thread_join(Thread, Status),
    assertion(Status == true),
    await_down(Pid, _),
    about(Pid, Events),
    assertion(memberchk(sent(none, Pid, Pid, from_thread), Events)).

test(a_listener_cannot_change_what_actors_do,
     [ forall(member(Mode, [throw, fail, bind])) ]) :-
    retractall(test_node_events:warned(_)),
    assertz(test_node_events:listener_mode(Mode)),
    self(Me),
    spawn(receive({ hi(X) -> Me ! got(X) }), Pid, [monitor(true)]),
    Pid ! hi(_),
    receive({ got(Y) -> true }, [timeout(5)]),
    assertion(var(Y)),
    await_down(Pid, Reason),
    assertion(Reason == true),
    retract(test_node_events:listener_mode(Mode)),
    (   Mode == throw
    ->  assertion(test_node_events:warned(sent/4-error(listener_probe, _)))
    ;   assertion(\+ test_node_events:warned(_))
    ).

test(a_listener_may_inspect_the_registry_at_down) :-
    assertz(test_node_events:listener_mode(inspect)),
    spawn(true, Pid, [monitor(true)]),
    await_down(Pid, Reason),
    retract(test_node_events:listener_mode(inspect)),
    assertion(Reason == true).

test(an_actor_stops_while_a_listener_runs) :-
    self(Me),
    spawn(( receive({ go -> true }), Me ! slow, forever ), Pid,
          [monitor(true)]),
    assertz(test_node_events:listener_mode(slow(Pid))),
    Pid ! go,
    sleep(0.2),
    exit(Pid, kill),
    await_down(Pid, Reason),
    retractall(test_node_events:listener_mode(_)),
    assertion(Reason == kill).

test(a_time_limit_expires_while_a_listener_runs) :-
    self(Me),
    spawn(( receive({ go -> true }),
            catch(call_with_time_limit(0.2, Me ! slow),
                  time_limit_exceeded,
                  Me ! timed_out) ),
          Pid, [monitor(true)]),
    assertz(test_node_events:listener_mode(slow(Pid))),
    Pid ! go,
    receive({ timed_out -> Result = timed_out ;
              slow -> Result = slow },
            [ timeout(1.5), on_timeout(Result = no_answer) ]),
    await_down(Pid, _),
    retractall(test_node_events:listener_mode(_)),
    assertion(Result == timed_out).

:- end_tests(node_events).

:- begin_tests(node_events_off).

test(nothing_without_a_listener) :-
    assertion(\+ actors:node_events_on),
    listen(test_node_events, other_events(_), true),
    call_cleanup(assertion(\+ actors:node_events_on),
                 unlisten(test_node_events)).

%   A thread that was running before the listener was installed (an HTTP
%   worker, say) and the actors it spawns publish events too.
test(a_thread_from_before_the_listener) :-
    message_queue_create(Go),
    thread_self(Me),
    thread_create(( thread_get_message(Go, go),
                    spawn(receive({ ping -> true }), Pid, [monitor(true)]),
                    send(Pid, ping),
                    receive({ down(Pid, _, _) -> true }, [timeout(5)]),
                    thread_send_message(Me, spawned(Pid)) ),
                  Thread, []),
    start_listening,
    call_cleanup(
        ( thread_send_message(Go, go),
          thread_get_message(Me, spawned(Pid), [timeout(5)]),
          thread_join(Thread, Status),
          about(Pid, Events) ),
        ( stop_recording, message_queue_destroy(Go) )),
    assertion(Status == true),
    assertion(subsequence([ spawned(none, Pid, _, _),
                            sent(none, Pid, Pid, ping),
                            down(Pid, true) ], Events)).

:- end_tests(node_events_off).

%  Expected occurs in Events in this order, not necessarily adjacent.
subsequence([], _).
subsequence([X|Xs], [Y|Ys]) :-
    (   X = Y
    ->  subsequence(Xs, Ys)
    ;   subsequence([X|Xs], Ys)
    ).
