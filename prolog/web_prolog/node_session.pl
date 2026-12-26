:- module(node_session, [
    rewrite_isotope_goal/2,
    register_isotope_session/1,
    register_isotope_session/2,
    register_isotope_session/3,
    register_isotope_session/4,
    remember_isotope_session_profile/2,
    remember_isotope_session_namespace/2,
    set_isotope_session_trace/2,
    enable_chart_inspection/1,
    chart_inspection_enabled/1,
    isotope_session_trace_enabled/1,
    is_client_session_pid/1,
    with_isotope_session_public_execution_profile/2,
    cleanup_isotope_session/1,
    isotope_session_queue/2,
    take_retired_down/3,
    require_isotope_session_owner/2,
    ensure_isotope_ready/3,
    wait_for_session_event/4,
    wait_for_session_event/5,
    start_isotope_call/3,
    abort_isotope_session/4,
    read_response_input/5,
    clear_isotope_prompt/1,
    load_text_into_session/2,
    current_isotope_session_infos/1,
    admin_terminate_isotope_session/1,
    admin_terminate_isotope_session/2
]).

:- use_module(text_config, [text_double_quotes/1]).

/** <module> ISOTOPE Session Helpers

Session lifecycle and queue/message normalization for node ISOTOPE endpoints.
*/

:- use_module(actor_api, [actor_module/2, exit/2]).
:- use_module(toplevel_actors, [toplevel_call/3, toplevel_abort/2]).
:- use_module(rpc, [text_to_string/2]).
:- use_module(pid_utils, [canonical_pid/2, local_node_url/1]).
:- use_module(isolation, [load_source_text/3]).
:- use_module(public_goal_guard, [rewrite_source_text/3]).
:- use_module(dollar_expansion, [clear_session_bindings/1]).
:- use_module(node_limits, [forget_isotope_session_owner/1]).
:- use_module(node_log, [finish_activity/3]).
:- use_module(node_runtime_state, [current_node_port/1, with_node_port_context/2]).
:- use_module(node_sandbox, [sandbox_check_source_text/3]).
:- use_module(node_execution_context, [
    with_public_execution_profile/2,
    with_public_execution_namespace/2
]).

:- dynamic isotope_session/2.
:- dynamic isotope_loaded_text/2.
:- dynamic isotope_session_profile/2.
:- dynamic isotope_session_namespace/2.
:- dynamic isotope_session_namespace_port/2.
:- dynamic isotope_session_owner/2.
:- dynamic isotope_session_ended/4.      % SessionPid, OwnerId, EndedAt, Delivery
:- dynamic isotope_session_trace/1.
:- dynamic chart_inspection/1.
:- dynamic isotope_ready/1.
:- dynamic isotope_pending_prompt/2.
:- dynamic isotope_event_waiter/2.
:- dynamic isotope_abort_waiter/2.
:- dynamic isotope_call_running/1.

:- meta_predicate with_isotope_session_public_execution_profile(+, 0).
:- meta_predicate wait_for_session_event(+, +, +, 0, -).
:- meta_predicate start_isotope_call(+, +, 0).

:- multifile actors:hook_stop/1.
:- multifile actors:hook_prompt_relay/1.
:- multifile actors:hook_send/2.

actors:hook_prompt_relay(Queue) :- node_session:isotope_session(_, Queue).

% Update the pending slot when the actor publishes the event. A concurrent
% poll must not restore a reference from an event dequeued before Abort.
actors:hook_send(Queue, Event) :-
    nonvar(Event), Event = '$input_prompt'(Pid, Mode, Prompt),
    node_session:isotope_session(Pid, Queue),
    !,
    node_session:publish_session_prompt(Pid, Queue, Mode, Prompt).
actors:hook_send(Queue, Event) :-
    nonvar(Event), Event = abort(Pid),
    node_session:isotope_session(Pid, Queue),
    !,
    node_session:clear_isotope_prompt(Pid),
    thread_send_message(Queue, abort(Pid)).
actors:hook_send('$isotope_abort_ack'(Queue, AckQueue), Event) :-
    nonvar(Event), Event = abort(Pid),
    !,
    node_session:publish_isotope_abort(Pid, Queue, AckQueue).

publish_session_prompt(Pid, Queue, correlated(Ref), Prompt) :-
    term_to_atom(Ref, Token),
    remember_pending_prompt(Pid, correlated(Ref, Token), Prompt),
    thread_send_message(Queue, prompt(Pid, Token, Prompt)).


clear_isotope_prompt(Pid0) :-
    session_pid_key(Pid0, Pid),
    with_mutex(isotope_prompts, retractall(isotope_pending_prompt(Pid, _))).
:- multifile actors:hook_terminal_stream/1.

actors:hook_terminal_stream(Queue) :- node_session:isotope_session(_, Queue).


% Retire even when the browser never returns for the final poll.
actors:hook_stop(Pid0) :-
    session_pid_key(Pid0, Pid),
    retractall(chart_inspection(Pid)),
    isotope_session(Pid, _),
    clear_isotope_prompt(Pid),
    (   actors:exit_reason(Pid0, Reason0)
    ->  Reason = Reason0
    ;   Reason = true
    ),
    notify_isotope_abort_waiters(Pid, down(Pid, Pid, Reason)),
    ignore(catch(finish_activity(isotope_session, Pid, Reason), _, true)),
    cleanup_isotope_session(Pid, pending(Reason)).


%!  rewrite_isotope_goal(+Goal0, -Goal) is det.
%
%   Rewrite blocking input goals so session calls do not depend on
%   process-local standard streams. Output predicates are handled by the
%   actor module I/O prelude.
rewrite_isotope_goal(Var, Var) :-
    var(Var),
    !.
rewrite_isotope_goal(read(Term), input('|:', Term)) :-
    !.
%  Compare the qualifier by identity before destructuring input/2-3. A clause
%  head written as actors:input(...) would also unify with a data term M:G
%  whose arguments are still variables (for example writeln(N:Pid)).
rewrite_isotope_goal(Module:Input, input(Prompt, Term)) :-
    Module == actors,
    nonvar(Input),
    Input = input(Prompt, Term),
    !.
rewrite_isotope_goal(Module:Input, input(Prompt, Term, Options)) :-
    Module == actors,
    nonvar(Input),
    Input = input(Prompt, Term, Options),
    !.
rewrite_isotope_goal(Module:Goal0, Module:Goal) :-
    atom(Module),
    current_module(Module),
    !,
    rewrite_isotope_goal(Goal0, Goal).
rewrite_isotope_goal(Term0, Term) :-
    compound(Term0),
    !,
    % Unlike =../2, preserve the distinction between f and f().
    compound_name_arguments(Term0, F, Args0),
    maplist(rewrite_isotope_goal, Args0, Args),
    compound_name_arguments(Term, F, Args).
rewrite_isotope_goal(Term, Term).


%!  register_isotope_session(+Pid) is det.
%!  register_isotope_session(+Pid, +InitialLoadText) is det.
%!  register_isotope_session(+Pid, +InitialLoadText, +Profile) is det.
%!  register_isotope_session(+Pid, +InitialLoadText, +Profile, +OwnerId) is det.
%
%   Create or replace queue bookkeeping for an ISOTOPE session. Profile is
%   the public execution ceiling remembered for subsequent calls, and OwnerId
%   identifies the principal allowed to operate on the session. The shorter
%   forms default Profile to `isotope` and OwnerId to `anonymous`.
register_isotope_session(Pid) :-
    register_isotope_session(Pid, '').

register_isotope_session(Pid, InitialLoadText0) :-
    register_isotope_session(Pid, InitialLoadText0, isotope).

register_isotope_session(Pid, InitialLoadText0, Profile) :-
    register_isotope_session(Pid, InitialLoadText0, Profile, anonymous).

register_isotope_session(Pid, InitialLoadText0, Profile, OwnerId) :-
    session_pid_key(Pid, SessionPid),
    reset_isotope_session(SessionPid),
    text_to_string(InitialLoadText0, InitialLoadText),
    message_queue_create(Queue),
    assertz(isotope_session(SessionPid, Queue)),
    assertz(isotope_loaded_text(SessionPid, InitialLoadText)),
    with_mutex(isotope_session_ownership,
        ( retractall(isotope_session_ended(SessionPid, _, _, _)),
          assertz(isotope_session_owner(SessionPid, OwnerId)) )),
    remember_isotope_session_profile(SessionPid, Profile).


%!  remember_isotope_session_profile(+Pid, +Profile) is det.
remember_isotope_session_profile(Pid, Profile) :-
    session_pid_key(Pid, SessionPid),
    retractall(isotope_session_profile(SessionPid, _)),
    assertz(isotope_session_profile(SessionPid, Profile)).


%!  remember_isotope_session_namespace(+Pid, +Namespace) is det.
remember_isotope_session_namespace(Pid, Namespace) :-
    session_pid_key(Pid, SessionPid),
    with_mutex(actors_registry,
        (   retractall(isotope_session_namespace(SessionPid, _)),
            assertz(isotope_session_namespace(SessionPid, Namespace)),
            retractall(isotope_session_namespace_port(SessionPid, _)),
            (current_node_port(Port)
            -> assertz(isotope_session_namespace_port(SessionPid,Port)); true),
            (Namespace = isotope_session(_), \+ actors:monitor_target_alive(SessionPid)
            -> node_execution_context:close_client_namespace(Namespace)
            ;  true)
        )).


% Inspection is a spawn default for charts created directly by this session.
% It never overrides an explicit chart option or enables a disabled trace.
enable_chart_inspection(Pid0) :-
    session_pid_key(Pid0, Pid),
    assertz(chart_inspection(Pid)).

chart_inspection_enabled(Pid0) :-
    session_pid_key(Pid0, Pid),
    chart_inspection(Pid).

%!  set_isotope_session_trace(+Pid, +Enabled) is det.
%
%   Remember whether statechart trace output is enabled for the given client
%   session. This setting is client-scoped and survives across later calls on
%   the same session until explicit change or session cleanup.
set_isotope_session_trace(Pid0, Enabled) :-
    must_be(oneof([true, false]), Enabled),
    session_pid_key(Pid0, Pid),
    retractall(isotope_session_trace(Pid)),
    (   Enabled == true
    ->  assertz(isotope_session_trace(Pid))
    ;   true
    ).


%!  isotope_session_trace_enabled(+Pid) is semidet.
isotope_session_trace_enabled(Pid0) :-
    session_pid_key(Pid0, Pid),
    isotope_session_trace(Pid).


%!  is_client_session_pid(+Pid) is semidet.
%
%   True when Pid identifies a live or remembered interactive client session.
%   WebSocket-owned toplevels share this bookkeeping surface with HTTP
%   ISOTOPE sessions.
is_client_session_pid(Pid0) :-
    session_pid_key(Pid0, Pid),
    (   isotope_session(Pid, _)
    ;   isotope_loaded_text(Pid, _)
    ;   isotope_session_profile(Pid, _)
    ;   isotope_session_namespace(Pid, _)
    ;   isotope_session_owner(Pid, _)
    ;   isotope_session_trace(Pid)
    ;   isotope_ready(Pid)
    ),
    !.


%!  with_isotope_session_public_execution_profile(+Pid, :Goal) is det.
%
%   Run Goal inside the public execution profile remembered for the given
%   ISOTOPE session. This preserves public sandbox/source handling across
%   later `/toplevel_call`, `/toplevel_next`, and `/toplevel_respond` steps.
with_isotope_session_public_execution_profile(Pid0, Goal) :-
    session_pid_key(Pid0, Pid),
    isotope_session_profile_or_default(Pid, Profile),
    (   isotope_session_namespace(Pid, Namespace)
    ->  with_public_execution_profile(
            Profile,
            with_public_execution_namespace(Namespace, Goal)
        )
    ;   with_public_execution_profile(Profile, Goal)
    ).


%!  cleanup_isotope_session(+Pid) is det.
%
%   Tear down queue bookkeeping and remembered source for a session.
:- multifile hook_session_cleanup/1.

cleanup_isotope_session(Pid) :-
    cleanup_isotope_session(Pid, consumed).

cleanup_isotope_session(Pid, Delivery) :-
    session_pid_key(Pid, SessionPid),
    with_mutex(actors_registry,
        (close_http_session_namespace(SessionPid),
         retractall(isotope_session_namespace(SessionPid, _)),
         retractall(isotope_session_namespace_port(SessionPid, _)))),
    reset_isotope_session(SessionPid, Delivery).

% Queue/bookkeeping replacement does not end the namespace.
reset_isotope_session(SessionPid) :-
    reset_isotope_session(SessionPid, consumed).

reset_isotope_session(SessionPid, Delivery) :-
    ignore(catch(finish_activity(isotope_session, SessionPid, cleanup),
                 _, true)),
    % Publish before destroying the queue wakes a blocked poll.
    % A former owner must see either the live session or its retirement record.
    with_mutex(isotope_session_ownership,
        forall(retract(isotope_session_owner(SessionPid, OwnerId)),
               remember_ended_session(SessionPid, OwnerId, Delivery))),
    with_mutex(isotope_event_waiters, retire_isotope_queue(SessionPid)),
    retractall(isotope_loaded_text(SessionPid, _)),
    retractall(isotope_session_profile(SessionPid, _)),
    retractall(isotope_session_trace(SessionPid)),
    retractall(chart_inspection(SessionPid)),
    retractall(isotope_ready(SessionPid)),
    with_mutex(isotope_event_waiters, retractall(isotope_call_running(SessionPid))),
    clear_isotope_prompt(SessionPid),
    forget_isotope_session_owner(SessionPid),
    clear_session_bindings(SessionPid),
    forall(hook_session_cleanup(SessionPid), true).

retire_isotope_queue(Pid) :-
    (   retract(isotope_session(Pid, Queue))
    ->  catch(message_queue_destroy(Queue), _, true),
        Error = error(existence_error(isotope_session, Pid),
                      context(node_session:abort_isotope_session/4, 'session ended during Abort')),
        notify_isotope_abort_waiters(Pid, error(Pid, Error))
    ;   true
    ).


% Local retirement and remembering a newly spawned session serialize here,
% so even an early exit closes the HTTP namespace. Shared WS namespaces end
% only when their connection ends, never when one toplevel terminates.
:- multifile actors:hook_registry_retire/1.
actors:hook_registry_retire(Pid) :-
    node_session:close_http_session_namespace(Pid).

close_http_session_namespace(Pid) :-
    (   isotope_session_namespace(Pid, Namespace), Namespace = isotope_session(_)
    ->  % at_exit runs after the actor's inherited node context has unwound.
        (isotope_session_namespace_port(Pid,Port)
        -> with_node_port_context(Port,node_execution_context:close_client_namespace(Namespace))
        ;  node_execution_context:close_client_namespace(Namespace))
    ;   true
    ).


%!  isotope_session_queue(+Pid, -Queue) is det.
%
%   Resolve session queue or throw a descriptive existence error.
isotope_session_queue(Pid, Queue) :-
    session_pid_key(Pid, SessionPid),
    isotope_session(SessionPid, Queue),
    !.
isotope_session_queue(Pid, _) :-
    throw(error(existence_error(isotope_session, Pid),
                context(node:isotope_session_queue/2,
                        'unknown or expired ISOTOPE session pid'))).


%!  require_isotope_session_owner(+PrincipalId, +Pid) is det.
%
%   Enforce ownership on canonicalized session pids using the same key mapping
%   as queue and cleanup bookkeeping.
require_isotope_session_owner(PrincipalId, Pid) :-
    session_pid_key(Pid, SessionPid),
    with_mutex(isotope_session_ownership,
        check_isotope_session_owner(PrincipalId, SessionPid)).

check_isotope_session_owner(PrincipalId, SessionPid) :-
    (   isotope_session_owner(SessionPid, PrincipalId)
    ->  true
    ;   isotope_session_ended(SessionPid, PrincipalId, _, _)
    ->  %  Only the former owner learns that the session has ended; any
        %  other principal gets the ordinary authorization error.
        throw(error(existence_error(isotope_session, SessionPid),
                    context(node_session:require_isotope_session_owner/2,
                            'session lost: ended or expired')))
    ;   throw(error(authorization_error(PrincipalId, session(SessionPid)),
                    context(node_session:require_isotope_session_owner/2,
                            'principal does not own this ISOTOPE session')))
    ).


%!  ensure_isotope_ready(+Pid, +Queue, +Timeout) is det.
%
%   Ensure session actor has finished startup before handling first call.
ensure_isotope_ready(Pid, _, _) :-
    session_pid_key(Pid, SessionPid),
    isotope_ready(SessionPid),
    !.
ensure_isotope_ready(Pid, Queue, Timeout) :-
    session_pid_key(Pid, SessionPid),
    toplevel_call(SessionPid, true, [
        template(true),
        limit(1),
        target(Queue)
    ]),
    (   thread_get_message(Queue, Message, [timeout(Timeout)])
    ->  session_message_event(SessionPid, Message, Event),
        (   Event = success(SessionPid, _, _)
        ;   Event = failure(SessionPid)
        ),
        assertz(isotope_ready(SessionPid))
    ;   throw(error(timeout,
                    context(node:ensure_isotope_ready/2,
                            'timeout while waiting for ISOTOPE startup')))
    ).


%!  wait_for_session_event(+Pid, +Queue, +Timeout, -Event) is det.
%
%   Wait for a message from the session queue and map it to the external JSON
%   event vocabulary. A wait timeout is a non-destructive transport outcome:
%   return `timeout(Pid)` and leave PTCP execution/lifecycle enforcement to
%   the actor's separate `time_limit` and `idle_limit`.
wait_for_session_event(Pid, Queue, Timeout, Event) :-
    wait_for_session_event(Pid, Queue, Timeout, true, Event).

wait_for_session_event(Pid, Queue, Timeout, Start, Event) :-
    session_pid_key(Pid, SessionPid),
    flag(isotope_event_wait, Token, Token+1),
    setup_call_cleanup(register_isotope_waiter(SessionPid, Token),
        ( call(Start),
          get_time(Now), Deadline is Now+Timeout,
          wait_for_isotope_message(SessionPid, Queue, Token, Deadline, Event)
        ),
        with_mutex(isotope_event_waiters, retractall(isotope_event_waiter(SessionPid, Token)))).

register_isotope_waiter(Pid, Token) :-
    with_mutex(isotope_event_waiters,
        ( isotope_event_waiter(Pid, _) ->
            throw(error(permission_error(wait, busy_isotope_session, Pid), _))
        ; assertz(isotope_event_waiter(Pid, Token))
        )).

wait_for_isotope_message(SessionPid, Queue, Token, Deadline, Event) :-
    (   catch(thread_get_message(Queue, Message, [deadline(Deadline)]),
              error(existence_error(message_queue, Queue), _),
              throw(error(existence_error(isotope_session, SessionPid),
                          context(node:wait_for_session_event/4, 'session ended while waiting'))))
    ->  ( Message = '$isotope_interrupted'(Interrupted) ->
            ( Interrupted == Token -> Event = abort(SessionPid)
            ; wait_for_isotope_message(SessionPid, Queue, Token, Deadline, Event)
            )
        ; session_message_event(SessionPid, Message, Event),
          note_isotope_event(SessionPid, Event)
        )
    ;   Event = timeout(SessionPid)
    ).


%!  start_isotope_call(+Pid, +Queue, :Send) is det.
%
%   Admit one HTTP `/toplevel_call` and run Send, which passes the goal to
%   the toplevel. A wait timeout leaves a goal running (see
%   wait_for_session_event/5), and a toplevel in state **s2** would only
%   hold a new call in its mailbox: it would run after the earlier goal and
%   its events would answer some later request. A call is therefore refused
%   until the earlier goal has produced its final event; the client polls
%   for it or aborts the goal. Events of a finished goal that no client
%   polled are discarded on admission, so that this call waits for its own.
start_isotope_call(Pid0, Queue, Send) :-
    session_pid_key(Pid0, Pid),
    with_mutex(isotope_event_waiters, admit_isotope_call(Pid, Queue)),
    catch(Send, Error,
          ( with_mutex(isotope_event_waiters,
                       retractall(isotope_call_running(Pid))),
            throw(Error) )).

admit_isotope_call(Pid, Queue) :-
    (   isotope_call_running(Pid),
        \+ queued_final_message(Queue)
    ->  throw(error(permission_error(call, busy_isotope_session, Pid),
                    context(node:toplevel_call/3,
                            'the previous goal is still running; poll for its events or abort it')))
    ;   discard_finished_goal_messages(Queue),
        retractall(isotope_call_running(Pid)),
        assertz(isotope_call_running(Pid))
    ).

% A queue retired by Halt counts as finished: the wait then reports the end.
queued_final_message(Queue) :-
    final_session_message(Message),
    catch(thread_peek_message(Queue, Message), _, true),
    !.

final_session_message(success(_, _, _)).
final_session_message(failure(_)).
final_session_message(error(_, _)).
final_session_message(abort(_)).
final_session_message('$abort_goal').
final_session_message(down(_, _, _)).

% A queued `down` still reports the end of the session to the next reader.
discard_finished_goal_messages(Queue) :-
    drain_session_queue(Queue, Messages),
    forall(( member(Message, Messages), Message = down(_, _, _) ),
           thread_send_message(Queue, Message)).

drain_session_queue(Queue, [Message|Messages]) :-
    catch(thread_get_message(Queue, Message, [timeout(0)]), _, fail),
    !,
    drain_session_queue(Queue, Messages).
drain_session_queue(_, []).

note_isotope_event(Pid, Event) :-
    (   final_session_event(Event)
    ->  with_mutex(isotope_event_waiters, retractall(isotope_call_running(Pid)))
    ;   true
    ).

final_session_event(success(_, _, _)).
final_session_event(failure(_)).
final_session_event(error(_, _)).
final_session_event(abort(_)).
final_session_event(down(_, _, _)).

abort_isotope_session(Pid0, Queue, Timeout, Event) :-
    session_pid_key(Pid0, Pid),
    setup_call_cleanup(message_queue_create(AckQueue),
        setup_call_cleanup(register_isotope_abort_waiter(Pid, Queue, AckQueue),
            ( clear_isotope_prompt(Pid),
              toplevel_abort(Pid, '$isotope_abort_ack'(Queue, AckQueue)),
              ( thread_get_message(AckQueue, Message, [timeout(Timeout)]) ->
                  session_message_event(Pid, Message, Event)
              ; Event = timeout(Pid)
              )
            ),
            retractall(isotope_abort_waiter(Pid, AckQueue))),
        message_queue_destroy(AckQueue)).

register_isotope_abort_waiter(Pid, Queue, AckQueue) :-
    % Register against the live queue before Halt can retire it.
    with_mutex(isotope_event_waiters,
        ( isotope_session_queue(Pid, Queue),
          assertz(isotope_abort_waiter(Pid, AckQueue))
        )).

notify_isotope_abort_waiters(Pid, Message) :-
    forall(isotope_abort_waiter(Pid, AckQueue),
           catch(thread_send_message(AckQueue, Message), _, true)).

% The PTCP sends its acknowledgement after unwinding the old goal and
% before running another one. Discard buffered output at that boundary and
% notify the active reader separately from the Abort request itself.
publish_isotope_abort(Pid, Queue, AckQueue) :-
    clear_isotope_prompt(Pid),
    with_mutex(isotope_event_waiters,
        ( discard_isotope_messages(Queue),
          retractall(isotope_call_running(Pid)),
          ( isotope_event_waiter(Pid, Token) ->
              catch(thread_send_message(Queue, '$isotope_interrupted'(Token)), _, true)
          ; true
          )
        )),
    catch(thread_send_message(AckQueue, abort(Pid)), _, true).

discard_isotope_messages(Queue) :-
    ( catch(thread_get_message(Queue, _, [timeout(0)]), _, fail) ->
        discard_isotope_messages(Queue)
    ; true
    ).


%!  session_message_event(+Pid, +Message, -Event) is det.
%
%   Normalize internal actor messages to the endpoint event model.
session_message_event(Pid, success(Pid, Slice, More), success(Pid, Slice, More)).
session_message_event(Pid, failure(Pid), failure(Pid)).
session_message_event(Pid, error(Pid, Error), error(Pid, Error)).
session_message_event(Pid, output(Pid, Data), output(Pid, Data)).
session_message_event(Pid, terminal_io_output(Pid, Data), terminal_io_output(Pid, Data)).
session_message_event(Pid, terminal_output(Pid, Data), terminal_output(Pid, Data)).
session_message_event(Pid, prompt(Pid, Prompt), prompt(Pid, Prompt)).
session_message_event(Pid, prompt(Pid, Token, Prompt), prompt(Pid, Token, Prompt)).
session_message_event(Pid, '$abort_goal', abort(Pid)).
session_message_event(Pid, abort(_), abort(Pid)).
session_message_event(Pid, down(Pid, Ref, Reason), down(Pid, Ref, Reason)) :-
    cleanup_isotope_session(Pid).
session_message_event(Pid, Message, error(Pid, Unexpected)) :-
    Unexpected = error(unexpected_session_message(Message),
                       context(node:wait_for_session_event/4,
                               'unexpected session event')).


%!  read_response_input(+Pid, +SubmittedRef, +InputAtom, -Ref, -Input) is semidet.
%
%   Parse one browser response for a pending prompt. Responses to `read/1`
%   prompts must be full Prolog terms terminated by a period, matching stream
%   `read/1` semantics. Other prompts keep the historical URL-parameter
%   convenience and may omit the final period.
read_response_input(Pid0, Submitted, InputAtom, Ref, Input) :-
    session_pid_key(Pid0, Pid),
    with_mutex(isotope_prompts,
        ( % Halt may retire the session after the HTTP ownership check.
          isotope_session_queue(Pid, _),
          isotope_pending_prompt(Pid, pending(correlated(Ref, Token), Prompt)),
          Submitted == Token,
          parse_response_input(Prompt, InputAtom, Input),
          retractall(isotope_pending_prompt(Pid, _))
        )).

parse_response_input(Prompt, Text, Input) :-
    ( Prompt == '|:' -> read_period_terminated_term(Text, Input)
    ; text_double_quotes(TextMode), read_term_from_atom(Text, Input, [double_quotes(TextMode)])
    ).

remember_pending_prompt(Pid, Mode, Prompt) :-
    with_mutex(isotope_prompts,
        ( isotope_session(Pid, _) ->
            retractall(isotope_pending_prompt(Pid, _)),
            assertz(isotope_pending_prompt(Pid, pending(Mode, Prompt)))
        ; true
        )).


read_period_terminated_term(InputAtom, Input) :-
    setup_call_cleanup(
        open_string(InputAtom, Stream),
        read_period_terminated_stream(Stream, Input),
        close(Stream)
    ).


read_period_terminated_stream(Stream, Input) :-
    text_double_quotes(TextMode),
    read_term(Stream, Input, [syntax_errors(error), double_quotes(TextMode)]),
    read_string(Stream, _, Rest),
    (   string_codes(Rest, Codes),
        forall(member(Code, Codes), code_type(Code, space))
    ->  true
    ;   throw(error(syntax_error(unexpected_input_after_full_stop),
                    context(node_session:read_response_input/5,
                            'read/1 response must contain exactly one period-terminated term')))
    ).


%!  load_text_into_session(+Pid, +LoadText) is det.
%
%   Replace session private code when source changed since last successful load.
load_text_into_session(Pid, LoadText0) :-
    session_pid_key(Pid, SessionPid),
    text_to_string(LoadText0, LoadText),
    (   LoadText == ""
    ->  true
    ;   isotope_loaded_text(SessionPid, LoadText)
    ->  true
    ;   actor_module(SessionPid, Module),
        isotope_session_profile_or_default(SessionPid, Profile),
        % Validate exactly what the client supplied.  read/1 is public in
        % ISOTOPE; the input/2 goal to which it is rewritten below is trusted
        % runtime plumbing and is intentionally ACTOR-only for client code.
        sandbox_check_source_text(Profile, Module, LoadText),
        rewrite_isotope_source_text(LoadText, RewrittenLoadText),
        (   current_predicate(node_sandbox:sandbox_mode/1),
            node_sandbox:sandbox_mode(SandboxMode),
            SandboxMode == blacklist
        ->  rewrite_source_text(Module, RewrittenLoadText, GuardedLoadText)
        ;   GuardedLoadText = RewrittenLoadText
        ),
        isotope_load_source_id(Module, SourceId),
        load_source_text(GuardedLoadText, Module, SourceId),
        remember_isotope_loaded_text(SessionPid, LoadText)
    ).


%!  current_isotope_session_infos(-Infos) is det.
%
%   Enumerate active HTTP-owned ISOTOPE sessions for the current node.
current_isotope_session_infos(Infos) :-
    findall(
        json{
            pid:PidString,
            owner:OwnerId,
            profile:Profile,
            ready:Ready
        },
        current_isotope_session_info(PidString, OwnerId, Profile, Ready),
        Infos
    ).


%!  admin_terminate_isotope_session(+Pid) is det.
%
%   Force-stop a session actor and clear its bookkeeping immediately.
admin_terminate_isotope_session(Pid) :-
    admin_terminate_isotope_session(Pid, kill).

%!  admin_terminate_isotope_session(+Pid, +Reason) is det.
%
%   Force-stop a session actor with an explicit reason and clear its
%   bookkeeping immediately.
admin_terminate_isotope_session(Pid, Reason) :-
    isotope_session_queue(Pid, _),
    catch(exit(Pid, Reason), _, true),
    cleanup_isotope_session(Pid).


%!  rewrite_isotope_source_text(+SourceIn, -SourceOut) is det.
%
%   Parse source and apply rewrite_isotope_goal/2 to clause bodies and
%   directives before loading into session module.
rewrite_isotope_source_text(SourceIn, SourceOut) :-
    setup_call_cleanup(
        open_string(SourceIn, In),
        read_rewritten_isotope_terms(In, Terms),
        close(In)
    ),
    with_output_to(string(SourceOut),
                   forall(member(Term, Terms),
                          write_term(Term, [
                              quoted(true),
                              fullstop(true),
                              nl(true)
                          ]))).


%!  read_rewritten_isotope_terms(+In, -Terms:list) is det.
read_rewritten_isotope_terms(In, Terms) :-
    text_double_quotes(TextMode),
    read_term(In, Term0, [double_quotes(TextMode)]),
    (   Term0 == end_of_file
    ->  Terms = []
    ;   rewrite_isotope_source_term(Term0, Term),
        Terms = [Term|Rest],
        read_rewritten_isotope_terms(In, Rest)
    ).


%!  rewrite_isotope_source_term(+Term0, -Term) is det.
rewrite_isotope_source_term((Head :- Body0), (Head :- Body)) :-
    !,
    rewrite_isotope_goal(Body0, Body).
rewrite_isotope_source_term((:- Directive0), (:- Directive)) :-
    !,
    rewrite_isotope_goal(Directive0, Directive).
rewrite_isotope_source_term(Term, Term).


%!  isotope_load_source_id(+Module, -SourceId) is det.
%
%   Deterministic source id used when reloading session code into its module.
isotope_load_source_id(Module, SourceId) :-
    format(atom(SourceId), '~w_isotope_call_load', [Module]).


%!  remember_isotope_loaded_text(+Pid, +LoadText) is det.
remember_isotope_loaded_text(Pid, LoadText) :-
    session_pid_key(Pid, SessionPid),
    retractall(isotope_loaded_text(SessionPid, _)),
    assertz(isotope_loaded_text(SessionPid, LoadText)).


isotope_session_profile_or_default(Pid, Profile) :-
    (   isotope_session_profile(Pid, Profile0)
    ->  Profile = Profile0
    ;   Profile = isotope
    ).

%!  session_pid_key(+Pid0, -Pid) is det.
%
%   Normalize pid values so integer and canonical `Id@Node` forms resolve to
%   the same ISOTOPE session bookkeeping key.
session_pid_key(Pid0, Pid) :-
    (   catch(canonical_pid(Pid0, CanonPid), _, fail)
    ->  Pid = CanonPid
    ;   Pid = Pid0
    ).


current_isotope_session_info(PidString, OwnerId, Profile, Ready) :-
    isotope_session(SessionPid, _Queue),
    session_pid_local(SessionPid),
    pid_string(SessionPid, PidString),
    isotope_session_owner_or_default(SessionPid, OwnerId),
    isotope_session_profile_or_default(SessionPid, Profile),
    (   isotope_ready(SessionPid)
    ->  Ready = true
    ;   Ready = false
    ).


isotope_session_owner_or_default(Pid, OwnerId) :-
    (   isotope_session_owner(Pid, OwnerId0)
    ->  OwnerId = OwnerId0
    ;   OwnerId = anonymous
    ).


session_pid_local(Pid0) :-
    nonvar(Pid0),
    Pid0 =.. ['@', Pid, Node],
    integer(Pid),
    local_node_url(Node),
    !.
session_pid_local(Pid) :-
    integer(Pid).


pid_string(Pid, PidString) :-
    term_string(Pid, PidString).


% Only a poll by the former owner can consume this notification.
% Check age here too, since an idle node may have no further retirements.
take_retired_down(Owner, Pid, down(Key, Key, Reason)) :-
    session_pid_key(Pid, Key),
    with_mutex(isotope_session_ownership,
        ( get_time(Now),
          isotope_session_ended(Key, Owner, At, pending(Reason)),
          Now - At < 3600,
          retract(isotope_session_ended(Key, Owner, At, pending(Reason))),
          assertz(isotope_session_ended(Key, Owner, At, consumed))
        )).

%!  remember_ended_session(+SessionPid, +OwnerId, +Delivery) is det.
%
%   Keep a bounded record of recently ended sessions so that their owner
%   receives a distinct `session_lost` error rather than an authorization
%   error.  Registration clears older records for a recycled PID.
remember_ended_session(SessionPid, OwnerId, Delivery) :-
    get_time(Now),
    assertz(isotope_session_ended(SessionPid, OwnerId, Now, Delivery)),
    prune_ended_sessions(Now).

prune_ended_sessions(Now) :-
    Cutoff is Now - 3600,
    forall(( isotope_session_ended(P, O, At, _), At < Cutoff ),
           retractall(isotope_session_ended(P, O, At, _))),
    (   aggregate_all(count, isotope_session_ended(_, _, _, _), N),
        N > 10000
    ->  forall(( limit(1000, isotope_session_ended(P, O, At, _)) ),
               retractall(isotope_session_ended(P, O, At, _)))
    ;   true
    ).
