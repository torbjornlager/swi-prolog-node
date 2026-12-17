:- module(node_session_events, [subscribe/2, disconnect/1]).

/** <module> Local actor events for an opted-in WebSocket toplevel

The server supplies the root and queue. A principal, socket, actor name or
client-supplied PID alone is never sufficient. Only local children observed
at startup enter the tree. Retire after monitor events have been emitted.
*/

:- use_module(actors, []).
:- use_module(node_lifetime, []).

:- dynamic member_of/3.  % canonical PID, canonical toplevel PID, relay queue
:- multifile actors:hook_observing/0, actors:hook_observe/1, actors:hook_pid_retired/1.

subscribe(Pid, Queue) :-
    actors:canonical_pid(Pid, Root),
    with_mutex(session_events,
        ( node_lifetime:connection_owns(Queue, Root),
          assertz(member_of(Root, Root, Queue)) )).

disconnect(Queue) :-
    with_mutex(session_events, retractall(member_of(_, _, Queue))).

actors:hook_observing :- node_session_events:member_of(_, _, _).
actors:hook_observe(Event) :- node_session_events:observe(Event).
actors:hook_pid_retired(Pid) :- node_session_events:retire(Pid).

retire(Pid) :-
    (   member_of(Pid, _, _)
    ->  with_mutex(session_events,
            ( retractall(member_of(_, Pid, _)), retractall(member_of(Pid, _, _)) ))
    ;   true
    ).

observe(spawned(Parent, Pid, Goal, _)) :-
    ground(Parent), ground(Pid),
    member_of(Parent, Root, Queue),
    node_lifetime:connection_owns(Queue, Pid),
    with_mutex(session_events,
        ( member_of(Parent, Root, Queue), assertz(member_of(Pid, Root, Queue)) )),
    strip_module(Goal, _, Plain),
    functor(Plain, Name, _),
    emit(Root, Queue, Parent, Pid, spawn, Name).
observe(sent(system, _, To, down(Dead, _, Reason))) :-
    !, pair(Dead, To, down, Reason).
observe(sent(From, _, To, Message)) :- pair(From, To, send, Message).
observe(exit_sent(From, To, Reason)) :-
    ground(To), actors:canonical_pid(To, Target), pair(From, Target, exit, Reason).
observe(down(Pid, Reason)) :- pair(Pid, Pid, exited, Reason).
observe(registered(Name, Pid)) :- pair(Pid, Pid, registered, Name).

pair(From, To, Kind, Value) :-
    ground(From), ground(To),
    member_of(From, Root, Queue),
    member_of(To, Root, Queue),
    emit(Root, Queue, From, To, Kind, Value).

% Never hold up an actor on a slow client or invoke user portray hooks.
emit(Root, Queue, From, To, Kind, Value) :-
    message_queue_property(Queue, size(Size)), Size < 128,
    actors:pid_local(Root, R), actors:pid_local(From, F), actors:pid_local(To, T),
    number_string(R, Session), number_string(F, Sender), number_string(T, Receiver),
    Options = [quoted(true), portray(false), attributes(ignore), max_depth(6), cycles(true)],
    (   write_length(Value, _, [max_length(160)|Options])
    ->  term_string(Value, Text, Options)
    ;   Text = "…"
    ),
    Frame = json{type:actor_event, session:Session, from:Sender, to:Receiver,
                 kind:Kind, text:Text},
    thread_send_message(Queue, '$session_event'(Frame), [timeout(0)]).
