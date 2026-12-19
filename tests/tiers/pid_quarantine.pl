% Run in a fresh process. Expiry tests advance the entire process queue.
:- use_module('../../prolog/web_prolog/node.pl', []).
:- use_module(library(plunit)).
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
:- end_tests(pid_quarantine).
