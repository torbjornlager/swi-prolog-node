:- module(node_worker_stacks, []).

/** <module> Release oversized HTTP worker stacks between requests

A worker arms its own one-shot alarm on completion. The next request
cancels it, so bursts can reuse the allocation. Never signal other
threads or change the server's queue and idle timeout handling.
*/

:- use_module(library(broadcast)).
:- use_module(library(http/thread_httpd), [http_current_server/2, http_current_worker/2]).
:- use_module(library(time), [alarm/4, remove_alarm/1]).

:- thread_local pending_trim/1.

:- listen(http(request_start(_, _)), cancel_trim).
:- listen(http(request_finished(_, _, _, _, _)), schedule_trim).

node_worker :-
    thread_self(Self),
    http_current_worker(Port, Self),
    http_current_server(node:http_dispatch, Port).

oversized :-
    statistics(local, Local),
    statistics(global, Global),
    statistics(trail, Trail),
    Capacity is Local + Global + Trail,
    Capacity >= 1572864,                 % 1.5 MiB
    statistics(localused, LU),
    statistics(globalused, GU),
    statistics(trailused, TU),
    4 * (LU + GU + TU) < Capacity.

cancel_trim :-
    (   retract(pending_trim(Alarm))
    ->  remove_alarm(Alarm)
    ;   true
    ).

schedule_trim :-
    cancel_trim,
    (   oversized, node_worker
    ->  alarm(0.25, trim_if_idle, Alarm, [remove(true)]),
        asserta(pending_trim(Alarm))
    ;   true
    ).

trim_if_idle :-
    (   retract(pending_trim(_)), node_worker, oversized
    ->  trim_stacks
    ;   true
    ).
