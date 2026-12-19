% Accelerated allocator-only trial. Run in a fresh process.
:- use_module('../../prolog/web_prolog/distribution.pl', []).
trial :-
    distribution:issued_id_trie(T),
    trie_property(T,value_count(Base)),
    forall(between(1,12,Cycle),
        ( time(forall(between(1,10000,_),
                      (distribution:allocate_number(pid,P),distribution:finish_pid(P)))),
          aggregate_all(count,distribution:retired_pid(_,_),10000),
          trie_property(T,value_count(Base)),
          garbage_collect_clauses, storage(Peak),
          time(distribution:expire_pids(1.0e20)),
          \+ distribution:retired_pid(_,_),
          garbage_collect_clauses,
          storage(Bytes),
          format('cycle ~d, predicate bytes held ~d, expired ~d~n',[Cycle,Peak,Bytes]) )).

storage(Bytes) :-
    predicate_property(distribution:reserved_pid(_),size(A)),
    predicate_property(distribution:retired_pid(_,_),size(B)),
    Bytes is A+B.

baseline :-
    distribution:issued_id_trie(T),
    forall(between(1,12,Cycle),
        ( time(forall(between(1,10000,_),distribution:make_id(_))),
          trie_property(T,size(Bytes)),
          format('cycle ~d, permanent trie bytes ~d~n',[Cycle,Bytes]) )).
