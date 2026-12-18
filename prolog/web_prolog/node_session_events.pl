:- module(node_session_events, [trace_counts/4, subscribe/2, disconnect/1, peer_principal/3,
    browser_peer/1, close_browser/2, validate_peer_fields/2, with_remote_spawn/4, wrap_start/3, incoming/5, close_remote/3]).

/** <module> Opt-in actor events for one WebSocket toplevel

The trace key is independent of the execution lineage (which can serve
multiple roots). Only a configured pair of mutually credentialed peers
exchanges keys. The home node alone maps a key back to a browser queue.
A remote branch reports back through the socket that spawned it.
For a SWI-WASM toplevel, each node reports its local children directly
on the owning browser connection. Only the digest crosses the peer link.
*/

:- use_module(actors, []).
:- use_module(node_lifetime, []).
:- use_module(node_runtime_state, [current_node_url/1, current_node_value/2]).
:- use_module(node_auth, [principal_has_capability/2]).
:- use_module(library(aggregate), [aggregate_all/3]).
:- use_module(library(crypto)).
:- use_module(library(time)).

:- dynamic self_spawn/4, trace_clock/4.
:- dynamic member_of/3, home/3, forwarded/2, remote_child/3.
% member_of(CanonicalPid, local(Key), branch(Key) or wasm(Digest, Root), owning transport queue).
% home(Key, CanonicalRoot, BrowserQueue). forwarded(Key, PeerURL).
:- thread_local spawning/4, starting/5.
:- meta_predicate with_remote_spawn(+, +, +, 0).
:- multifile actors:hook_observing/0, actors:hook_observe/1, actors:hook_pid_retired/1.
:- multifile distribution:hook_self_spawn/3, distribution:hook_peer_command/3, distribution:hook_peer_event/2,
             distribution:hook_remote_actor/1, distribution:hook_remote_down/3,
             distribution:hook_peer_closed/1.

%!  trace_counts(-Subscriptions, -Memberships, -Forwarded, -Children) is det.
%
%   One process-wide view of the live registries, including concurrent
%   peer disconnects. Browser-owned actors have memberships but no home
%   subscription here. Never export trace keys, actor IDs or queues.
trace_counts(Subscriptions, Memberships, Forwarded, Children) :-
    snapshot((
        aggregate_all(count, home(_, _, _), Subscriptions),
        aggregate_all(count, member_of(_, _, _), Memberships),
        aggregate_all(count, forwarded(_, _), Forwarded),
        aggregate_all(count, remote_child(_, _, _), Children)
    )).

subscribe(Pid, Queue) :-
    actors:canonical_pid(Pid, Root),
    crypto_n_random_bytes(24, Bytes), hex_bytes(Hex, Bytes), atom_string(Hex, Key),
    with_mutex(session_events,
        ( node_lifetime:connection_owns(Queue, Root),
          assertz(home(Key, Root, Queue)),
          assertz(member_of(Root, local(Key), Queue)) )).

disconnect(Queue) :-
    forall(home(_, Root, Queue), retire(Root)),
    with_mutex(session_events,
        ( clear_members(_, Queue), retractall(remote_child(_, _, Queue)) )).

actors:hook_observing :- node_session_events:starting(_, _, _, _, _).
actors:hook_observing :- node_session_events:member_of(_, _, _).
actors:hook_observe(Event) :- node_session_events:observe(Event).
actors:hook_pid_retired(Pid) :- node_session_events:retire(Pid).

% Under session_events. A browser trace can have distinct owning queues.
clear_members(Trace, Queue) :-
    retractall(member_of(_, Trace, Queue)),
    retractall(trace_clock(Trace, Queue, _, _)).

remove_member(Pid) :-
    forall(retract(member_of(Pid, Trace, Queue)),
           ( member_of(_, Trace, Queue) -> true
           ; retractall(trace_clock(Trace, Queue, _, _)) )).

retire(Pid) :-
    (   member_of(Pid, _, _)
    ->  with_mutex(session_events,
            ( remove_member(Pid),
              ( retract(home(Key, Pid, _))
              -> clear_members(local(Key), _), retractall(remote_child(_, local(Key), _))
              ;  true )
            )),
        ( nonvar(Key), retract(forwarded(Key, Peer))
        -> catch(call_with_time_limit(1, distribution:notify_existing_peer(Peer,
                    json{command:actor_trace_close, actor_trace:Key})), _, true)
        ; true )
    ;   true
    ).

% Header-based internal transport privileges alone never authorize tracing.
peer_principal(Request, Principal, Tagged) :-
    (   is_dict(Principal), principal_has_capability(Principal, internal_transport),
        trace_peer(Peer, Stored), atom_string(Peer, Principal.id),
        memberchk(authorization(Header), Request),
        split_string(Header, " \t", " \t", [Scheme, Presented]),
        string_lower(Scheme, "bearer"),
        node_owner_tag:secure_eq_text(Presented, Stored)
    ->  Tagged = Principal.put(trace_peer, Peer)
    ;   Tagged = Principal
    ).

trace_peer(Peer, Stored) :-
    current_node_value(actor_trace_peer, Peer), Peer \== none,
    current_node_value(peer_transport_tokens, Out), memberchk(Peer-_, Out),
    current_node_value(static_bearer_tokens, In), atom_string(Peer, Id),
    member(token(Id, Stored, Caps), In), memberchk(internal_transport, Caps).

validate_peer_fields(Dict, Principal) :-
    (   get_dict(actor_trace, Dict, _)
    ->  require_peer(Principal, _)
    ;   true
    ).

require_peer(Principal, Peer) :-
    (   is_dict(Principal), get_dict(trace_peer, Principal, Peer)
    ->  true
    ;   throw(error(permission_error(use, actor_trace, peer), _))
    ).

% A one-use correlation for an explicit spawn back on this node. Keep
% the parent and trace in memory; never accept either from the wire.
distribution:hook_self_spawn(Node, Ticket, Ref) :-
    node_session_events:self_ticket(Node, Ticket, Ref).

self_ticket(Node, Ticket, Ref) :-
    current_node_url(Node), actors:event_self(Parent),
    member_of(Parent, Trace, Queue),
    crypto_n_random_bytes(24, Bytes), hex_bytes(Hex, Bytes), atom_string(Hex, Ticket),
    assertz(self_spawn(Ticket, Parent, Trace, Queue), Ref).

distribution:hook_peer_command(Node, Dict, Out) :-
    node_session_events:decorate(Node, Dict, Out).
distribution:hook_peer_event(Node, Dict) :-
    node_session_events:forward(Node, Dict).

% Only the successful remote spawn path associates a remote PID with a
% trace. A monitor on a guessed or unrelated remote PID confers no access.
distribution:hook_remote_actor(Pid) :- node_session_events:remember_child(Pid).
distribution:hook_remote_down(Pid, Entries, Reason) :-
    node_session_events:report_monitors(Pid, Entries, Reason).
distribution:hook_peer_closed(Node) :-
    retractall(node_session_events:remote_child('@'(_, Node), _, _)).

remember_child(Pid) :-
    Pid = '@'(_, Peer), ( current_node_url(Peer) -> true ; trace_peer(Peer, _) ),
    actors:event_self(Actor),
    with_mutex(session_events,
        ( member_of(Actor, Trace, Queue), Trace \= wasm(_, _),
          assertz(remote_child(Pid, Trace, Queue)) )).

report_monitors(Pid, Entries, Reason) :-
    retract(remote_child(Pid, Trace, _)),
    forall((member(monitor(Watcher, _), Entries), member_of(Watcher, Trace, Queue)),
           ignore(emit(Trace, Queue, Pid, Watcher, down, Reason))).

% Browser groups occupy a separate namespace from native toplevel trees.
% A browser can label its own new children only. A peer can attest a send,
% but cannot subscribe to this queue or join a native session with this key.
browser_peer(Peer) :- trace_peer(Peer, _), !.

browser_group(Dict, wasm(Digest, Root)) :-
    get_dict(browser_trace, Dict, Meta), is_dict(Meta),
    get_dict(root, Meta, Root), integer(Root), between(1000000000, 9999999999, Root),
    get_dict(secret, Meta, Secret), string(Secret), string_length(Secret, 64),
    string_codes(Secret, Codes), maplist(hex_digit, Codes),
    crypto_data_hash(Secret, Digest, [algorithm(sha256)]).

hex_digit(C) :- code_type(C, xdigit(_)).

close_browser(Dict, Queue) :-
    browser_group(Dict, Trace),
    with_mutex(session_events, clear_members(Trace, Queue)).

spawn_source(Dict, Principal, Queue, Trace, Parent) :-
    (   get_dict(self_spawn_ticket, Dict, Ticket)
    ->  string(Ticket), retract(self_spawn(Ticket, Parent, Trace, Owner)),
        member_of(Parent, Trace, Owner)
    ;   get_dict(browser_trace, Dict, _)
    ->  node_ws:ws_browser_pid_scope(Queue), browser_peer(_),
        browser_group(Dict, Trace), Trace = wasm(_, Root),
        ( get_dict(parent, Dict.browser_trace, Id), integer(Id), between(1000000000, 9999999999, Id)
        -> Parent = '@'(Id, localhost)
        ;  Parent = '@'(Root, localhost)
        )
    ;   source(Dict, Principal, Trace, Parent), Trace \= wasm(_, _)
    ).

% Decorate the command of an actual sending actor only. Never copy a key
% from a goal, a browser command, an actor option or a transit message.
decorate(Node, Dict, Out) :-
    get_dict(command, Dict, Command), memberchk(Command, [spawn,send,exit]),
    get_dict(lineage, Dict, _),
    actors:event_self(Actor), member_of(Actor, Trace, Queue),
    trace_peer(Node, _), actors:pid_local(Actor, Id), number_string(Id, From),
    (   Trace = wasm(Digest, Root)
    ->  memberchk(Command, [send,exit]),
        Meta = json{browser:Root, digest:Digest}
    ;   native_meta(Trace, Node, Command, Meta)
    ),
    local_stamp(Trace, Queue, Sent),
    Out = Dict.put(actor_trace, Meta.put(_{from:From, sent:Sent})).

native_meta(Trace, Node, Command, json{key:Key, returning:Returning}) :-
    (   Trace = local(Key)
    ->  Returning = false,
        with_mutex(session_events,
            ( home(Key, _, _),
              ( forwarded(Key, Node) -> true
              ; Command == spawn, assertz(forwarded(Key, Node)) ) ))
    ;   Trace = branch(Key), Returning = true
    ).

% The caller authenticates the peer at upgrade and preserves the owning
% queue in the normal lifetime context. A return hop can only join a live
% root on this node. There is no forwarding to a third node.
source(Dict, Principal, Trace, '@'(Id, Peer)) :-
    get_dict(actor_trace, Dict, Meta), is_dict(Meta),
    require_peer(Principal, Peer), get_dict(lineage, Dict, _),
    get_dict(sent, Meta, Sent), number(Sent),
    get_dict(from, Meta, From), string(From), number_string(Id, From), integer(Id), Id > 0,
    source_trace(Meta, Peer, Trace).

source_trace(Meta, _, wasm(Digest, Root)) :-
    get_dict(browser, Meta, Root), integer(Root), Root > 0,
    get_dict(digest, Meta, Text), string(Text), string_length(Text, 64),
    atom_string(Digest, Text).
source_trace(Meta, Peer, Trace) :-
    get_dict(key, Meta, Key), string(Key), string_length(Key, 48),
    get_dict(returning, Meta, Return),
    ( Return == true -> forwarded(Key, Peer), home(Key, _, _), Trace = local(Key)
    ; Return == false, Trace = branch(Key) ).

with_remote_spawn(Dict, Principal, Queue, Goal) :-
    (   spawn_source(Dict, Principal, Queue, Trace, Parent)
    ->  ( Trace = branch(_), get_dict(actor_trace, Dict, Meta)
        -> Anchor = peer(Meta.sent)
        ;  Anchor = local ),
        setup_call_cleanup(asserta(spawning(Trace, Parent, Queue, Anchor), Ref), Goal, erase(Ref))
    ;   call(Goal)
    ).

% The child may send or even exit before the spawn reply. Transfer its
% parentage during bootstrap, before executing any user instructions.
wrap_start(Pid, Goal, Wrapped) :-
    (   spawning(Trace, Parent, Queue, Anchor)
    ->  Wrapped = node_session_events:start(Pid, Trace, Parent, Queue, Anchor, Goal)
    ;   Wrapped = Goal
    ).

start(Pid, Trace, Parent, Queue, Anchor, Goal) :-
    actors:canonical_pid(Pid, Global),
    asserta(starting(Global, Trace, Parent, Queue, Anchor)),
    call(Goal).

close_remote(Dict, Queue, Principal) :-
    require_peer(Principal, _),
    get_dict(actor_trace, Dict, Key), string(Key),
    with_mutex(session_events,
        ( clear_members(branch(Key), Queue), retractall(remote_child(_, branch(Key), Queue)) )).

% Cross-node sends are recorded at the destination, once, only when its
% local actor belongs to the SAME trace as the authenticated sender.
incoming(Dict, Principal, Pid, Kind, Value) :-
    (   integer(Pid), source(Dict, Principal, Trace, From),
        actors:canonical_pid(Pid, To), member_of(To, Trace, Queue)
    ->  ignore(peer_event(Trace, Queue, From, To, Kind, Value, Dict.actor_trace.sent))
    ;   true
    ).

observe(spawned(Parent0, Pid, Goal, _)) :-
    ground(Parent0), ground(Pid),
    (   retract(starting(Pid, Trace, Parent, Queue, Anchor))
    ->  node_lifetime:connection_owns(Queue, Pid),
        with_mutex(session_events,
            ( (Trace = local(Key) -> home(Key, _, _) ; true),
              assertz(member_of(Pid, Trace, Queue)) ))
    ;   Anchor = local, Parent = Parent0, member_of(Parent, Trace, Queue),
        node_lifetime:connection_owns(Queue, Pid),
        with_mutex(session_events,
            ( member_of(Parent, Trace, Queue), assertz(member_of(Pid, Trace, Queue)) ))
    ),
    strip_module(Goal, _, Plain), functor(Plain, Functor, _),
    ( Functor == ',' -> Name = actor ; Name = Functor ),
    ( Anchor = peer(Sent)
    -> peer_event(Trace, Queue, Parent, Pid, spawn, Name, Sent)
    ;  emit(Trace, Queue, Parent, Pid, spawn, Name)
    ).
observe(sent(system, _, To, down(Dead, _, Reason))) :-
    % A self-routed spawn also has a controller monitor. Its delivery
    % hook reports the notification, including fast exits before registration.
    !, \+ remote_child(Dead, _, _), pair(Dead, To, down, Reason).
observe(sent(From, _, To, Message)) :- pair(From, To, send, Message).
observe(exit_sent(From, To, Reason)) :-
    ground(To), actors:canonical_pid(To, Target), pair(From, Target, exit, Reason).
observe(down(Pid, Reason)) :- pair(Pid, Pid, exited, Reason).
observe(registered(Name, Pid)) :- pair(Pid, Pid, registered, Name).

pair(From, To, Kind, Value) :-
    ground(From), ground(To),
    member_of(From, Trace, Queue), member_of(To, Trace, _),
    emit(Trace, Queue, From, To, Kind, Value).

endpoint('@'(Id, Node), Text, Node) :-
    integer(Id), atom(Node), number_string(Id, Text).

emit(Trace, Queue, From, To, Kind, Value) :-
    local_stamp(Trace, Queue, Time),
    emit_at(Trace, Queue, From, To, Kind, Value, Time).

% Merge before delivery so a reply always sorts later. Native branches
% share their home clock and preserve the original send time. Browser
% children are spawned independently on each node: use the merged stamp
% there so the first incoming message cannot precede the local spawn.
peer_event(Trace, Queue, From, To, Kind, Value, Sent) :-
    get_time(Now),
    trace_stamp(Trace, Queue, Now, peer(Sent), Merged),
    ( Trace = wasm(_, _) -> Time = Merged ; Time = Sent ),
    emit_at(Trace, Queue, From, To, Kind, Value, Time).

local_stamp(Trace, Queue, Time) :-
    get_time(Now),
    trace_stamp(Trace, Queue, Now, local, Time).

% One clock per live trace and owning queue. A remote branch measures
% elapsed time from the home node's spawn command. Local events advance
% by at least one microsecond, even across a clock correction or tie.
trace_stamp(Trace, Queue, Now, Source, Stamp) :-
    with_mutex(session_events,
        ( member_of(_, Trace, Queue),
          ( retract(trace_clock(Trace, Queue, Offset, Last))
          -> Floor is Last + 0.000001
          ;  ( Trace = branch(_), Source = peer(Start)
             -> Offset is Start - Now
             ;  Offset = 0 ),
             Floor is Now + Offset ),
          ( Source = peer(Sent) -> Candidate = Sent ; Candidate is Now + Offset ),
          Next is max(Candidate, Floor),
          assertz(trace_clock(Trace, Queue, Offset, Next)),
          Stamp = Next )).

emit_at(Trace, Queue, From, To, Kind, Value, Time) :-
    endpoint(From, F, FN), endpoint(To, T, TN),
    Options = [quoted(true), portray(false), attributes(ignore), max_depth(6), cycles(true)],
    (   write_length(Value, _, [max_length(160)|Options])
    ->  term_string(Value, Text, Options)
    ;   Text = "…"
    ),
    Event = json{time:Time, from:F, to:T, from_node:FN, to_node:TN, kind:Kind, text:Text},
    (   Trace = local(Key)
    ->  browser(Key, Event)
    ;   Trace = wasm(_, Root)
    ->  enqueue(Queue, Event.put(_{type:browser_actor_event, session:Root}))
    ;   Trace = branch(Key),
        enqueue(Queue, Event.put(_{type:peer_actor_event, key:Key}))
    ).

% Rebuild the public frame from an allowlist. No key or transport metadata
% ever reaches the browser, even for an authenticated peer.
forward(Peer, Dict) :-
    get_dict(key, Dict, Key), string(Key), forwarded(Key, Peer),
    current_node_url(Self),
    get_dict(from_node, Dict, FN), get_dict(to_node, Dict, TN),
    atom_string(Peer, Remote), atom_string(Self, Local),
    memberchk(FN, [Local, Remote]), TN == Remote,
    get_dict(from, Dict, F), get_dict(to, Dict, T),
    string(F), string(T), string_length(F, FL), FL =< 40, string_length(T, TL), TL =< 40,
    get_dict(kind, Dict, Kind), memberchk(Kind, ["spawn","send","exit","exited","down","registered"]),
    get_dict(text, Dict, Text), string(Text), string_length(Text, Len), Len =< 160,
    get_dict(time, Dict, Time), number(Time),
    browser(Key, json{time:Time, from:F, to:T, from_node:FN, to_node:TN, kind:Kind, text:Text}).

browser(Key, Event) :-
    home(Key, Root, Queue), actors:pid_local(Root, R), number_string(R, Session),
    enqueue(Queue, Event.put(_{type:actor_event, session:Session})).

enqueue(Queue, Frame) :-
    catch(( message_queue_property(Queue, size(Size)), Size < 128,
            thread_send_message(Queue, '$session_event'(Frame), [timeout(0)]) ),
          error(existence_error(message_queue, _), _), fail).
