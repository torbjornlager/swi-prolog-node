% Run in a fresh process. Expiry tests advance the entire process queue.
:- use_module('../../prolog/web_prolog/node.pl', []).
:- use_module(library(plunit)).
:- use_module(library(http/json), [atom_json_dict/3]).
:- use_module(library(prolog_wrap)).
:- begin_tests(pid_quarantine).

reserve(P) :-
    distribution:issued_id_trie(T),
    distribution:reserve_number(pid, T, P).

test(boundary) :-
    distribution:allocate_number(pid, P),
    assertion(\+ reserve(P)),
    get_time(Start),
    distribution:finish_pid(P),
    distribution:retired_pid(P, Deadline),
    assertion(Deadline >= Start + 600),
    distribution:expire_pids(Deadline - 0.001),
    assertion(\+ reserve(P)),
    distribution:expire_pids(Deadline),
    reserve(P),
    distribution:finish_pid(P).

test(live_then_retired) :-
    actors:spawn(sleep(30), Global, []),
    pid_utils:pid_local(Global, P),
    setup_call_cleanup(true,
        ( assertion(actors:pid_thread(P,_)),
          assertion(distribution:reserved_pid(P)),
          assertion(\+ reserve(P)) ),
        actors:exit(Global, kill)),
    call_with_time_limit(3, (repeat, (distribution:retired_pid(P,_) -> ! ; sleep(0.001), fail))),
    assertion(\+ distribution:reserved_pid(P)),
    assertion(\+ reserve(P)).

test(recycle_real_actor_after_expiry) :-
    actors:spawn(true, Old, []),
    pid_utils:pid_local(Old, Id),
    call_with_time_limit(3, (repeat, (distribution:retired_pid(Id,D) -> ! ; sleep(0.001), fail))),
    distribution:expire_pids(D),
    setup_call_cleanup(
        wrap_predicate(distribution:random_actor_id(X), reuse_test, _, (X=Id)),
        call_with_time_limit(3, actors:spawn(sleep(30), New, [])),
        unwrap_predicate(distribution:random_actor_id(_), reuse_test)),
    setup_call_cleanup(true,
        ( assertion(Old == New), assertion(actors:pid_thread(Id,_)) ),
        actors:exit(New, kill)),
    call_with_time_limit(3, (repeat, (distribution:retired_pid(Id,_) -> ! ; sleep(0.001), fail))).

test(failed_before_creation) :-
    aggregate_all(count,distribution:reserved_pid(_),Before),
    \+ actors:spawn(true, invalid_pid, []),
    aggregate_all(count,distribution:reserved_pid(_),After),
    assertion(Before == After).

test(non_pid_lifetimes) :-
    actors:make_ref(R),
    distribution:issued_id_trie(T),
    trie_property(T,value_count(N)),
    distribution:request_token(A), distribution:request_token(B),
    assertion(string(A)), assertion(A \== B),
    distribution:expire_pids(1.0e20),
    assertion(\+ reserve(R)),
    assertion(trie_property(T,value_count(N))).

test(concurrent) :-
    numlist(1,2000,Jobs),
    concurrent_maplist(mint,Jobs,Ids),
    sort(Ids,Unique),
    assertion(same_length(Unique,Ids)),
    maplist(distribution:finish_pid,Ids),
    forall(member(I,Ids), assertion(distribution:retired_pid(I,_))).

mint(_, Id) :- distribution:allocate_number(pid,Id).

test(monitor_churn) :-
    actors:self(Me),
    distribution:issued_id_trie(T), trie_property(T,value_count(N)),
    forall(between(1,1000,_),
           ( actors:monitor(Me,R), actors:demonitor(R,[flush]),
             assertion(\+ actors:monitor(Me,_,R)) )),
    assertion(trie_property(T,value_count(N))).

test(monitor_concurrent_wire_identity) :-
    numlist(1,2000,Jobs),
    concurrent_maplist(mint_monitor,Jobs,Refs),
    sort(Refs,Unique), assertion(same_length(Unique,Refs)),
    forall(member(R,Refs),
           ( assertion(R>9007199254740991),
             node_response:json_monitor_reference(R,S),
             assertion(string(S)), assertion(number_string(R,S)) )).

mint_monitor(_,R) :- actors:monitor_reference(R).

test(ws_spawn_refs) :-
    distribution:issued_id_trie(T), trie_property(T,value_count(N)),
    node_ws:ws_build_bare_options(test,[],Bare),
    node_ws:ws_build_toplevel_options(test,[],Top),
    memberchk(monitor_ref(A),Bare), memberchk(monitor_ref(B),Top),
    assertion(A\==B), assertion(A>9999999999), assertion(B>9999999999),
    assertion(trie_property(T,value_count(N))).

test(late_down_cannot_match_new_monitor) :-
    actors:self(Me),
    actors:monitor(Me,Old), actors:demonitor(Old),
    setup_call_cleanup(actors:monitor(Me,New),
        ( assertion(Old\==New), actors:demonitor(Old,[flush]),
          assertion(actors:monitor(Me,Me,New)) ),
        actors:demonitor(New,[flush])).


test(wire_string_matches_atom) :-
    Term = payload('å 🚀', 'quoted '' value', X, [X,42], 100000000000000000000),
    remote_protocol:term_to_wire_atom(Term, Atom),
    remote_protocol:term_to_wire_string(Term, Text),
    assertion(string(Text)), assertion(atom_string(Atom,Text)),
    node_ws:ws_read_term(message,Text,Decoded),
    assertion(Decoded =@= Term).

test(wire_string_rejects_cycles, [throws(error(type_error(transportable_term,_),_))]) :-
    X = cycle(X), remote_protocol:term_to_wire_string(X,_).

test(json_frame_preserves_wire_text) :-
    remote_protocol:term_to_wire_string(ping('å', 42),Text),
    atom_json_dict(Frame, json{message:Text}, [as(string)]),
    assertion(string(Frame)), atom_json_dict(Frame,Dict,[]),
    node_ws:ws_wire_field(Dict,message,Wire),
    assertion(Wire==Text),
    node_ws:ws_read_term(message,Wire,ping('å',42)).

:- end_tests(pid_quarantine).
