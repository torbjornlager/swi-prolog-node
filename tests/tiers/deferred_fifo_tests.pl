:- module(test_deferred_fifo, []).
:- use_module('../../prolog/web_prolog/actors.pl').
:- use_module(library(plunit)).

queue_all(List) :-
    self(P),
    forall(member(M,List), P ! M),
    receive({never -> fail}, [timeout(0)]).

drain :- receive({_ -> drain}, [timeout(0)]).
even_item(item(N)) :- 0 is N mod 2.
take_current :- receive({first -> true},[timeout(0),on_timeout(fail)]).
actor_probe(Parent) :-
    findall(M,actors:deferred(M),Initial),
    queue_all([private]),
    Parent ! initial(Initial).

% Compile dynamic blocks without expanding the selector at the call site.
poll_block(Block) :- receive(Block, [timeout(0),on_timeout(fail)]).
miss_wanted :- receive({item(wanted,_) -> fail}, [timeout(0)]).
take_wanted(V) :- receive({item(wanted,V) -> true}, [timeout(0),on_timeout(fail)]).

replace_tail :-
    receive({item(other,old) -> true}, [timeout(0),on_timeout(fail)]),
    queue_all([item(wanted,new)]).

count_hit(X) :-
    nb_getval(visited,N), M is N+1, nb_setval(visited,M),
    M == 4, X == b.

steal_once :-
    ( nb_getval(stole,false)
    -> nb_setval(stole,true), take_wanted(first)
    ;  true
    ).

:- begin_tests(deferred_fifo, [setup(drain),cleanup(drain)]).

test(endpoints_middle_and_reuse) :-
    queue_all([a,b,c,d,e]),
    receive({c -> true},[timeout(0),on_timeout(fail)]),
    receive({a -> true},[timeout(0),on_timeout(fail)]),
    receive({e -> true},[timeout(0),on_timeout(fail)]),
    queue_all([f,g]),
    garbage_collect,
    findall(X,actors:deferred(X),Xs),
    assertion(Xs == [b,d,f,g]),
    drain, queue_all([a,a,a]),
    findall(X,actors:deferred(X),Ys),
    assertion(Ys == [a,a,a]), drain.

test(discard_during_enumeration) :-
    findall(item(I),between(1,1000,I),Items),
    queue_all(Items),
    actors:discard_deferred(test_deferred_fifo:even_item),
    findall(X,actors:deferred(X),Xs),
    exclude(even_item, Items, Expected),
    assertion(Xs == Expected), drain.

test(rejected_guard_cannot_mutate_mailbox) :-
    queue_all([pair(V,V)]),
    receive({M if (nb_setarg(1,M,changed),fail) -> fail},[timeout(0)]),
    receive({pair(A,B) -> true},[timeout(0),on_timeout(fail)]),
    assertion(var(A)), assertion(A==B).

test(nested_consumption_does_not_remove_successor) :-
    queue_all([first,second,third]),
    receive({first if take_current -> fail ; second -> true},
            [timeout(0),on_timeout(fail)]),
    findall(X,actors:deferred(X),Xs),
    assertion(Xs == [third]), drain.

test(thread_lifetime) :-
    self(P), queue_all([parent_only]),
    forall(between(1,8,_),
           ( spawn(test_deferred_fifo:actor_probe(P),Pid,[monitor(true)]),
             receive({initial(L) -> assertion(L==[])},[timeout(2),on_timeout(fail)]),
             receive({down(Pid,_,true) -> true},[timeout(2),on_timeout(fail)])
           )),
    findall(X,actors:deferred(X),Xs),
    assertion(Xs == [parent_only]), drain.

test(structural_miss_then_changed_key, [setup(drain),cleanup(drain)]) :-
    queue_all([keep(1),item(other,2),item(1,3),item(1,4,5)]),
    miss_wanted, miss_wanted, garbage_collect,
    poll_block({item(1,J) -> true}), assertion(J==3),
    receive({item(other,V) -> true}, [timeout(0),on_timeout(fail)]),
    assertion(V==2),
    receive({item(1,4,5) -> true}, [timeout(0),on_timeout(fail)]),
    findall(M,actors:deferred(M),Rest), assertion(Rest==[keep(1)]).

test(head_is_always_retested, [setup(drain),cleanup(drain)]) :-
    queue_all([item(wanted,head),item(other,2),item(other,3)]),
    receive({item(wanted,_) if fail -> fail}, [timeout(0)]),
    take_wanted(head).

test(appended_match_survives_old_tail_removal, [setup(drain),cleanup(drain)]) :-
    queue_all([keep(1),item(other,2),item(other,old)]),
    miss_wanted, miss_wanted,
    replace_tail, take_wanted(new),
    findall(M,actors:deferred(M),Rest), assertion(Rest==[keep(1),item(other,2)]).

test(nested_append_respects_scan_limit, [setup(drain),cleanup(drain)]) :-
    queue_all([item(wanted,head),keep(2),item(other,old)]),
    receive({item(wanted,_) if fail -> fail}, [timeout(0)]),
    receive({item(wanted,K) if (K==head -> replace_tail,fail ; true) -> fail},
            [timeout(0)]),
    take_wanted(head), take_wanted(new),
    findall(M,actors:deferred(M),Rest), assertion(Rest==[keep(2)]).

test(recheck_guard_in_order, [setup(drain),cleanup(drain)]) :-
    queue_all([noise(1),noise(2),item(wanted,a),item(wanted,b)]),
    nb_setval(visited,0),
    receive({item(wanted,A) if count_hit(A) -> fail}, [timeout(0)]),
    receive({item(wanted,B) if count_hit(B) -> true}, [timeout(0),on_timeout(fail)]),
    assertion(B==b), nb_getval(visited,4), take_wanted(a).

test(stolen_match_unwinds_bindings, [setup(drain),cleanup(drain)]) :-
    queue_all([noise(1),noise(2),item(wanted,first),item(wanted,second)]),
    nb_setval(stole,false),
    receive({item(wanted,V) if steal_once -> true}, [timeout(0),on_timeout(fail)]),
    assertion(V==second),
    findall(M,actors:deferred(M),Rest), assertion(Rest==[noise(1),noise(2)]).

test(control_exception_keeps_candidate, [setup(drain),cleanup(drain)]) :-
    queue_all([noise(1),noise(2),item(wanted,x)]),
    catch(receive({item(wanted,_) if throw('$abort_goal') -> fail},
                  [timeout(0)]), Error, true),
    assertion(Error=='$abort_goal'), take_wanted(x).

test(open_messages_sharing_and_attributed_pattern, [setup(drain),cleanup(drain)]) :-
    queue_all([keep(1),keep(2),item(S,S),item(wanted,4),item(wanted,5)]),
    freeze(X, X==5),
    receive({item(wanted,X) -> true}, [timeout(0),on_timeout(fail)]),
    assertion(X==5), take_wanted(4),
    receive({item(A,B) -> true}, [timeout(0),on_timeout(fail)]),
    assertion(var(A)), assertion(A==B), assertion(var(S)).

test(alternatives_and_body_commitment, [setup(drain),cleanup(drain)]) :-
    queue_all([keep(1),keep(2),item(other,x)]),
    miss_wanted,
    self(P), P ! item(wanted,new),
    findall(X, receive({item(wanted,_) -> fail ; item(other,_) -> member(X,[a,b])},
                       [timeout(0)]), Xs),
    assertion(Xs==[a,b]), take_wanted(new).

test(clear_and_reuse, [setup(drain),cleanup(drain)]) :-
    queue_all([keep(1),item(other,2),item(other,3)]),
    miss_wanted, actors:discard_deferred(=(item(other,2))),
    miss_wanted, drain,
    queue_all([keep(4),item(wanted,5)]), take_wanted(5).

:- end_tests(deferred_fifo).
