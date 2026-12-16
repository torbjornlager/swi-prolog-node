% Per-interpreter inspection metadata. All output uses the actor's normal
% trace channel so routing and PID attribution remain unchanged.
:- module(statechart_inspection, [
    configure/2, reset/0, emit/1, snapshot/0, block/1, declare_term/3,
    register_transition/2, transition_index/3
]).

:- use_module(control_guard, []).

:- thread_local enabled/0, owner/2, block_owner/1, previous/1, handler/3.

configure(Trace, Inspect) :-
    retractall(enabled),
    ( Trace == true, Inspect == true -> assertz(enabled) ; true ).

reset :-
    retractall(owner(_, _)),
    retractall(block_owner(_)),
    retractall(previous(_)),
    retractall(handler(_, _, _)).

emit(Event) :-
    ( enabled -> observe(statechart_actor:emit_trace(Event)) ; true ).

observe(Goal) :-
    catch(ignore(Goal), Error, control_guard:rethrow_reserved(Error)).

register_transition(State, Ref) :-
    ( enabled
    -> aggregate_all(count, handler(State, _, _), Index),
       assertz(handler(State, Index, Ref))
    ;  true
    ).

transition_index(State, Ref, Index) :-
    ( handler(State, I, Ref) -> Index = I ; Index = none ).

block(State) :-
    ( enabled -> assertz(block_owner(State)) ; true ).

% Register before loading. Existing supplemental predicates must not become
% visible just because a chart repeats their dynamic declaration.
declare_term(State, Module, Term) :-
    ( enabled -> observe(register_term(Term, State, Module)) ; true ).

register_term((:- Directive), State, Module) :- !,
    nonvar(Directive), Directive = dynamic(Spec), ground(Spec),
    declare_local(Spec, State, Module).
register_term(Term, State, Module) :-
    ( Term = (Head :- _) -> true ; Head = Term ),
    functor(Head, F, N),
    declare_local(F/N, State, Module).

declare_local((A,B), State, Module) :- !,
    declare_local(A, State, Module),
    declare_local(B, State, Module).
declare_local([H|T], State, Module) :- !,
    declare_local(H, State, Module),
    declare_local(T, State, Module).
declare_local(F/N, State, Module) :-
    atom(F), integer(N), N >= 0,
    \+ owner(F/N, _),
    % Loading may shadow an inherited name. Check imports again when
    % reading clauses, after the chart has installed its local definition.
    ( current_predicate(Module:F/N)
    -> functor(Head, F, N),
       ( predicate_property(Module:Head, imported_from(_))
       ; predicate_property(Module:Head, thread_local),
         predicate_property(Module:Head, number_of_clauses(0))
       )
    ;  true
    ),
    assertz(owner(F/N, State)).

snapshot :-
    ( enabled, block_owner(_) -> observe(send_snapshot) ; true ).

send_snapshot :-
    statechart_runtime:chart_goal_module(Module),
    statechart_runtime:root_state(Root),
    findall(ID, (statechart_actor:n(_, ID), ID \== Root), IDs),
    setof(State, block_owner(State), States),
    findall(data(Key, Facts, false),
            ( member(State, States),
              ( State == Root -> Key = '#root' ; Key = State ),
              findall(Text, stored_clause(Module, State, Text), Facts)
            ), Data),
    ( previous(Data) -> true
    ; retractall(previous(_)),
      assertz(previous(Data)),
      emit(datamodel_snapshot(IDs, Data))
    ).

stored_clause(Module, State, Text) :-
    owner(F/N, State),
    functor(Head, F, N),
    predicate_property(Module:Head, dynamic),
    \+ predicate_property(Module:Head, imported_from(_)),
    clause(Module:Head, Body),
    numbervars(Head-Body, 0, _),
    with_output_to(atom(Text), write_datamodel_clause(Head, Body)).

write_datamodel_clause(Head, Body) :-
    write_term(Head, [quoted(true), numbervars(true)]),
    (Body == true -> write('.')
    ; write(' :-'), nl, write_datamodel_body(Body), write('.')).

write_datamodel_body((First, Rest)) :- !,
    write('    '), write_term(First, [quoted(true), numbervars(true), priority(999)]),
    write(','), nl, write_datamodel_body(Rest).
write_datamodel_body(Goal) :-
    write('    '), write_term(Goal, [quoted(true), numbervars(true), priority(999)]).
