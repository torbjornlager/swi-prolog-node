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

:- end_tests(deferred_fifo).
