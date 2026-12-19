% Shared by distribution readers and the node's HTTP and relay workers.
% Keep this module independent of the HTTP server and its event listeners.
:- module(worker_stack_policy, [oversized/0, trim_reader_stack/0]).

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

% Run in the socket reader itself, between frames. The check must never
% block the read or discard a frame. Match the experimental relay threshold.
trim_reader_stack :-
    (   statistics(local, Local),
        Local > 1572864,
        oversized
    ->  trim_stacks
    ;   true
    ).
