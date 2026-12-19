% Run in a fresh process. Expiry tests advance the entire process queue.
:- use_module('../../prolog/web_prolog/node.pl', []).
:- use_module(library(plunit)).
:- use_module(library(http/json), [atom_json_dict/3]).
:- use_module(library(prolog_wrap)).
:- begin_tests(pid_quarantine).

reserve(P) :-
    actors:issued_id_trie(T),
    actors:reserve_number(pid, T, P).

test(boundary) :-
    actors:allocate_number(pid, P),
    assertion(\+ reserve(P)),
    get_time(Start),
    actors:retire_number(P,pid),
    actors:retired_id(P, Deadline),
    assertion(Deadline >= Start + 600),
    actors:expire_ids(Deadline - 0.001),
    assertion(\+ reserve(P)),
    actors:expire_ids(Deadline),
    reserve(P),
    actors:retire_number(P,pid).

test(live_then_retired) :-
    actors:spawn(sleep(30), Global, []),
    pid_utils:pid_local(Global, P),
    setup_call_cleanup(true,
        ( assertion(actors:pid_thread(P,_)),
          assertion(actors:active_number(P,pid)),
          assertion(\+ reserve(P)) ),
        actors:exit(Global, kill)),
    call_with_time_limit(3, (repeat, (actors:retired_id(P,_) -> ! ; sleep(0.001), fail))),
    assertion(\+ actors:active_number(P,pid)),
    assertion(\+ reserve(P)).

test(recycle_real_actor_after_expiry) :-
    actors:spawn(true, Old, []),
    pid_utils:pid_local(Old, Id),
    call_with_time_limit(3, (repeat, (actors:retired_id(Id,D) -> ! ; sleep(0.001), fail))),
    actors:expire_ids(D),
    setup_call_cleanup(
        wrap_predicate(actors:random_actor_id(X), reuse_test, _, (X=Id)),
        call_with_time_limit(3, actors:spawn(sleep(30), New, [])),
        unwrap_predicate(actors:random_actor_id(_), reuse_test)),
    setup_call_cleanup(true,
        ( assertion(Old == New), assertion(actors:pid_thread(Id,_)) ),
        actors:exit(New, kill)),
    call_with_time_limit(3, (repeat, (actors:retired_id(Id,_) -> ! ; sleep(0.001), fail))).

test(failed_before_creation) :-
    aggregate_all(count,actors:active_number(_,pid),Before),
    \+ actors:spawn(true, invalid_pid, []),
    aggregate_all(count,actors:active_number(_,pid),After),
    assertion(Before == After).

test(non_pid_lifetimes) :-
    actors:make_ref(R),
    actors:issued_id_trie(T),
    trie_property(T,value_count(N)),
    distribution:request_token(A), distribution:request_token(B),
    assertion(string(A)), assertion(A \== B),
    actors:expire_ids(1.0e20),
    assertion(\+ reserve(R)),
    assertion(trie_property(T,value_count(N))).

test(concurrent) :-
    numlist(1,2000,Jobs),
    concurrent_maplist(mint,Jobs,Ids),
    sort(Ids,Unique),
    assertion(same_length(Unique,Ids)),
    forall(member(I,Ids),actors:retire_number(I,pid)),
    forall(member(I,Ids), assertion(actors:retired_id(I,_))).

mint(_, Id) :- actors:allocate_number(pid,Id).

test(monitor_churn) :-
    actors:self(Me),
    actors:issued_id_trie(T), trie_property(T,value_count(N)),
    forall(between(1,1000,_),
           ( actors:monitor(Me,R), actors:demonitor(R,[flush]),
             assertion(\+ actors:monitor(Me,_,R)) )),
    assertion(trie_property(T,value_count(N))).

test(monitor_concurrent_wire_identity) :-
    numlist(1,2000,Jobs),
    concurrent_maplist(mint_monitor,Jobs,Refs),
    sort(Refs,Unique), assertion(same_length(Unique,Refs)),
    forall(member(R,Refs),
           ( assertion(between(1000000000,9999999999,R)),
             node_response:json_monitor_reference(R,S),
             assertion(S==R), assertion(actors:retired_id(R,_)) )).

mint_monitor(_,R) :-
    actors:allocate_number(monitor(test,target),R),
    actors:retire_monitor(test,target,R).

test(ws_spawn_refs) :-
    actors:issued_id_trie(T), trie_property(T,value_count(N)),
    node_ws:ws_build_bare_options(test,[],Bare),
    node_ws:ws_build_toplevel_options(test,[],Top),
    forall(member(Opts,[Bare,Top]),
           ( memberchk(fresh_monitor_target(test),Opts),
             actors:install_preconfigured_monitor(ws_test,Opts),
             actors:monitor(test,ws_test,R), integer(R),
             actors:discard_monitors(test,ws_test,_),
             assertion(actors:retired_id(R,_)) )),
    assertion(trie_property(T,value_count(N))).

test(shared_expiry_and_live_exclusion) :-
    actors:self(Me),
    actors:monitor(Me,R),
    assertion(\+ reserve(R)),
    actors:expire_ids(1.0e20),
    assertion(\+ reserve(R)),
    actors:demonitor(R),
    actors:retired_id(R,D),
    actors:expire_ids(D-0.01), assertion(\+ reserve(R)),
    actors:expire_ids(D), reserve(R),
    actors:issued_id_trie(T),
    assertion(\+ actors:reserve_number(monitor(test,target),T,R)),
    actors:retire_number(R,pid),
    assertion(\+ actors:reserve_number(monitor(test,target),T,R)),
    actors:retired_id(R,D2),actors:expire_ids(D2),
    actors:reserve_number(monitor(test,target),T,R),
    actors:retire_monitor(test,target,R).

test(missing_target_retires_ref) :-
    actors:monitor(1234567890,R),
    actors:receive({down(_,R,no_process) -> true},[timeout(2),on_timeout(fail)]),
    assertion(actors:retired_id(R,_)).

test(watcher_exit_releases_ref) :-
    actors:self(Me),
    actors:spawn((actors:monitor(Me,R),actors:send(Me,watching(R))),Pid,[monitor(true)]),
    actors:receive({watching(Ref) -> true},[timeout(2),on_timeout(fail)]),
    actors:receive({down(Pid,Pid,true) -> true},[timeout(2),on_timeout(fail)]),
    assertion(actors:retired_id(Ref,_)),assertion(\+ actors:monitor(Pid,Me,Ref)).

test(spawn_down_retires_ref) :-
    actors:spawn(true,Pid,[monitor(Ref)]),
    assertion(between(1000000000,9999999999,Ref)),
    pid_utils:pid_local(Pid,Id), assertion(Id\==Ref),
    actors:receive({down(Pid,Ref,true) -> true},[timeout(2),on_timeout(fail)]),
    assertion(actors:retired_id(Ref,_)).

test(late_down_cannot_match_new_monitor) :-
    actors:self(Me),
    actors:monitor(Me,Old), actors:demonitor(Old),
    setup_call_cleanup(actors:monitor(Me,New),
        ( assertion(Old\==New), actors:demonitor(Old,[flush]),
          assertion(actors:monitor(Me,Me,New)) ),
        actors:demonitor(New,[flush])).


test(interrupted_start) :-
    setup_call_cleanup(
        wrap_predicate(actors:spawn_thread_options(_), failed_start, _,
            ( actors:self(Me), actors:monitor(Me,Child,R), integer(R),
              nb_setval(failed_pair, Child-R), throw(injected) )),
        catch(actors:spawn(true,_,[link(true),monitor(_)]), injected, Caught=true),
        unwrap_predicate(actors:spawn_thread_options(_), failed_start)),
    assertion(Caught==true),
    nb_getval(failed_pair,Pid-Ref), nb_delete(failed_pair),
    assertion(\+actors:link(_,Pid)),
    assertion(\+actors:monitor(_,Pid,Ref)),
    assertion(\+actors:active_number(Ref,_)),
    assertion(actors:retired_id(Ref,_)).

test(disconnected_monitor) :-
    actors:self(Self), Node='http://localhost:49987', Pid='@'(1234567890,Node),
    distribution:install_remote_spawn_monitor(Self,Pid,[monitor(R)]),
    distribution:remote_ws_connection_closed(Node),
    actors:receive({down(Pid,R,connection_closed) -> true},[timeout(2),on_timeout(fail)]),
    assertion(actors:retired_id(R,_)),
    assertion(\+actors:monitor(Self,Pid,R)),
    assertion(\+node_controller:remote_monitor_(Self,Pid,R)).

test(cancel_spawn_monitor) :-
    setup_call_cleanup(
        actors:spawn(sleep(30),Pid,[monitor(R),link(false)]),
        ( actors:demonitor(R,[flush]), assertion(actors:retired_id(R,_)),
          assertion(\+actors:monitor(_,Pid,R)) ),
        actors:exit(Pid,kill)).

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
