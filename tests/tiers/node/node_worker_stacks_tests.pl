:- module(test_node_worker_stacks, []).

:- use_module('../../../prolog/web_prolog/node.pl', [node/2]).
:- use_module(library(plunit)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_open)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(time)).

:- http_handler(root(stack_test_deep), deep_request, []).
:- http_handler(root(stack_test_hold), hold_request, []).

% Force a large local stack, then return to the ordinary request loop.
deep(0) :- !.
deep(N) :- M is N-1, deep(M), N > M.

deep_request(_) :-
    deep(50000),
    format('Content-type: text/plain~n~nok').

hold_request(_) :-
    statistics(local, Before),
    sleep(0.4),
    statistics(local, After),
    format('Content-type: text/plain~n~n~d ~d', [Before,After]).

get(Port, Path, Body) :-
    format(atom(URL), 'http://127.0.0.1:~d/stack_test_~w', [Port,Path]),
    setup_call_cleanup(http_open(URL, In, [connection(close), timeout(4)]),
                       read_string(In, _, Body), close(In)).

wait_small(T) :-
    (   thread_statistics(T, local, Size), Size < 1572864
    ->  true
    ;   sleep(0.02), wait_small(T)
    ).

:- begin_tests(node_worker_stacks).

test(oversized_worker_trims_only_after_delay) :-
    setup_call_cleanup(node(Port,[workers(1)]),
      ( once(http_current_worker(Port,T)),
        get(Port,deep,"ok"),
        sleep(0.05),
        thread_statistics(T,local,Size),
        assertion(Size >= 1572864),
        call_with_time_limit(3,wait_small(T))
      ), http_stop_server(Port,[])).

test(cancel_during_next_request) :-
    setup_call_cleanup(node(Port,[workers(1)]),
      ( once(http_current_worker(Port,T)),
        get(Port,deep,"ok"),
        get(Port,hold,Body),
        split_string(Body," ","",[A,B]),
        number_string(Before,A), number_string(After,B),
        assertion(Before >= 1572864),
        assertion(After >= 1572864),
        call_with_time_limit(3,wait_small(T)),
        get(Port,hold,Small),
        split_string(Small," ","",[C,_]),
        number_string(Last,C),
        assertion(Last < 1572864)
      ), http_stop_server(Port,[])).

test(other_http_servers_keep_their_own_stack_policy) :-
    setup_call_cleanup(http_server(http_dispatch,[port(Port),workers(1)]),
      ( once(http_current_worker(Port,T)),
        get(Port,deep,"ok"),
        sleep(0.45),
        thread_statistics(T,local,Size),
        assertion(Size >= 1572864)
      ),http_stop_server(Port,[])).

:- end_tests(node_worker_stacks).
