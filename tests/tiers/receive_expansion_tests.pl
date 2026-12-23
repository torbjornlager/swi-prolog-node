:- module(test_receive_expansion, []).
:- use_module('../../prolog/web_prolog/actors.pl').
:- use_module(library(plunit)).

% Use normal compiled clauses, outside the test harness's meta-calls.
% A lost tail call costs one retained frame per iteration. Allow small
% platform-dependent differences in the entry and exit frames.
stack_loop(0, _, End) :- !, statistics(localused, End).
stack_loop(N, Kind, End) :-
    M is N-1,
    ( Kind == timeout ->
        receive({never -> fail}, [timeout(0),on_timeout(stack_loop(M,Kind,End))])
    ; self(Me), Me ! tick(N),
      ( Kind == plain ->
          receive({tick(N) -> stack_loop(M,Kind,End)})
      ; Kind == guarded ->
          receive({tick(I) if I>0 -> stack_loop(M,Kind,End)})
      ; Kind == guarded_timed ->
          receive({tick(I) if I>0 -> stack_loop(M,Kind,End)},
                  [timeout(1),on_timeout(fail)])
      ; Kind == deferred ->
          receive({never -> fail}, [timeout(0)]),
          receive({tick(N) -> stack_loop(M,Kind,End)})
      ; receive({skip -> fail ; tick(I) -> I=N, stack_loop(M,Kind,End)},
                [timeout(1),on_timeout(fail)])
      )
    ).

dynamic_receive(Block) :- receive(Block).
dynamic_options(Options) :- receive({absent -> fail}, Options).
cut_scope(first) :- receive({cut_test -> !, fail}).
cut_scope(second).

% A private guard checks caller-module resolution. Its first binding must
% survive into the body, while its second solution must never be tried.
eligible(N, Value) :- N > 5, member(Value, [first,second]).

guarded_choice(expanded, Result) :-
    receive({bid(N) if eligible(N, Value) -> Result=N-Value},
            [timeout(0),on_timeout(fail)]).
guarded_choice(interpreted, Result) :-
    Block = {bid(N) if eligible(N, Value) -> Result=N-Value},
    receive(Block, [timeout(0),on_timeout(fail)]).

:- begin_tests(receive_expansion).

test(guard_selection, [forall(member(Path,[expanded,interpreted]))]) :-
    self(P), P ! bid(2), P ! bid(7), P ! bid(8),
    findall(Result, guarded_choice(Path,Result), Results),
    assertion(Results == [7-first]),
    receive({bid(A) -> true},[timeout(0),on_timeout(fail)]),
    receive({bid(B) -> true},[timeout(0),on_timeout(fail)]),
    assertion(A-B == 2-8).


test(bounded_stack, [condition(current_prolog_flag(last_call_optimisation,true)),
                     forall(member(Kind,[plain,timed,deferred,timeout,guarded,guarded_timed]))]) :-
    statistics(localused, Start),
    stack_loop(1000, Kind, End),
    assertion(End < Start+4096).

test(dynamic_block) :-
    self(P), P ! value(42),
    dynamic_receive({value(X) -> Y is X+1}),
    assertion(Y == 43).

test(dynamic_options) :-
    dynamic_options([timeout(0),on_timeout(X=ok)]),
    assertion(X == ok).

test(local_cut) :-
    self(P), P ! cut_test,
    cut_scope(Result),
    assertion(Result == second).

test(timeout_binding_and_backtracking) :-
    findall(X, receive({absent -> fail},
                       [timeout(0),on_timeout(member(X,[a,b]))]), Values),
    assertion(Values == [a,b]).

test(nested_receives) :-
    self(P), P ! other(b), P ! wanted(a),
    receive({wanted(A) -> receive({other(B) -> Pair=A-B})}),
    assertion(Pair == a-b).

:- end_tests(receive_expansion).
