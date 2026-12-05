:- module(test_format_guard, []).

/*  ~@ and write_term's portray_goal(G) both run goals from inside output
    calls. portray_goal is reachable through ~W, write_term/2,3,
    write_length/3, sformat/2,3, debug/3, print_message/2 and
    print_message_lines/3. These tests cover format_guard itself, the static
    sandbox walk in both sandbox modes, and one end-to-end WebSocket
    toplevel_call. No probe names a dangerous predicate: a regression is
    detected by the missing permission error, never by running anything.
*/

:- use_module('../../../prolog/web_prolog/format_guard.pl', [
    check_format/3,
    check_write_options/2,
    check_message/2,
    check_message_lines/2
]).
:- use_module('../../../prolog/web_prolog/node.pl', []).
:- use_module('../../../prolog/web_prolog/node_sandbox.pl', [sandbox_check_goal/2]).
:- use_module(library(settings)).
:- use_module(library(plunit)).
:- use_module(library(lists)).

:- meta_predicate with_mode(+, 0).
with_mode(Mode, Goal) :-
    setting(node:sandbox, Previous),
    setup_call_cleanup(set_setting(node:sandbox, Mode), Goal,
                       set_setting(node:sandbox, Previous)).

unsafe_options([portray_goal(probe)]).

%   Goals that would call probe/2 (or a ~@ argument) if they were run.
unsafe_static_goal(format(atom(_), '~W', [x, Options])) :- unsafe_options(Options).
unsafe_static_goal(format(string(_), "~W", [x, [portray_goal = probe]])).
unsafe_static_goal(format(codes(_), [~,'W'], [x, Options])) :- unsafe_options(Options).
unsafe_static_goal(format('~w ~W', [a, x, Options])) :- unsafe_options(Options).
unsafe_static_goal(format(atom(_), '~1@', [true])).
unsafe_static_goal(print_message(error, format('~W', [x, Options]))) :- unsafe_options(Options).
unsafe_static_goal(write_length(x, _, Options)) :- unsafe_options(Options).
unsafe_static_goal(sformat(_, '~W', [x, Options])) :- unsafe_options(Options).
unsafe_static_goal(debug(topic, '~W', [x, Options])) :- unsafe_options(Options).
unsafe_static_goal(print_message_lines(user_error, '', ['~W'-[x, Options]])) :-
    unsafe_options(Options).
unsafe_static_goal(atom_length(abc, _)-format(atom(_), '~a~W', [a, x, Options])) :-
    unsafe_options(Options).

static_goal(Goal0, Goal) :-
    (   Goal0 = First-Second
    ->  Goal = (First, Second)
    ;   Goal = Goal0
    ).

code_running_error(error(permission_error(use, write_option, _), _)).
code_running_error(error(permission_error(use, format_specifier, '~@'), _)).

:- begin_tests(format_guard).

test(strict_rejects_portray_goal_in_both_option_forms,
     [forall(member(Option, [portray_goal(probe), portray_goal = probe])),
      throws(error(permission_error(use, write_option, Option), _))]) :-
    check_format('~W', [x, [quoted(true), Option]], strict).

test(strict_rejects_hooked_attribute_portrayal,
     throws(error(permission_error(use, write_option, attributes(portray)), _))) :-
    check_write_options([attributes(portray)], strict).

test(strict_rejects_unknown_write_option,
     throws(error(permission_error(use, write_option, unknown(x)), _))) :-
    check_write_options([unknown(x)], strict).

test(strict_allows_hook_free_options) :-
    check_format('~a~W~p', [a, x, [quoted(true), max_depth(3), portray(true),
                                   attributes(write), blobs(portray)], y],
                 strict).

test(strict_requires_bound_format_and_options,
     [forall(member(Format-Args, [_-[x], '~W'-[x, _], '~W'-[x, [quoted(true)|_]]])),
      throws(error(instantiation_error, _))]) :-
    check_format(Format, Args, strict).

test(lenient_accepts_unbound_parts_but_checks_bound_ones) :-
    check_format(_, [x], lenient),
    check_format('~W', [x, _], lenient),
    check_format('~W', [x|_], lenient),
    catch(check_format('~w ~W', [a, x, [portray_goal(probe)]|_], lenient),
          Error, true),
    assertion(nonvar(Error)).

test(call_specifier_is_found_through_modifiers,
     [forall(member(Format, ['~@', '~1@', '~:@', '~*:@', '~`xt~30|~@', [~,@], `~@`])),
      throws(error(permission_error(use, format_specifier, '~@'), _))]) :-
    check_format(Format, [], strict).

test(escaped_tilde_is_not_a_call_specifier) :-
    check_format('~~@', [], strict).

test(unknown_directive_is_rejected_strictly_only) :-
    catch(check_format('~x', [a], strict), Error, true),
    assertion(nonvar(Error)),
    check_format('~x', [a], lenient).

test(messages_and_lines_are_checked_wherever_format_appears) :-
    forall(member(Goal,
                  [ check_message(format('~W', [x, [portray_goal(probe)]]), strict),
                    check_message(error(type_error(t, v),
                                        context(f/1, format('~@', [true]))), strict),
                    check_message_lines(['~W'-[x, [portray_goal(probe)]]], strict),
                    check_message_lines([ansi(bold, '~@', [true])], strict),
                    check_message_lines(['~@'], strict)
                  ]),
           ( catch(Goal, Error, true),
             assertion(code_running_error(Error)) )),
    check_message(error(type_error(t, v), _), strict),
    check_message(_, strict),
    check_message_lines(['~w'-[x], nl], strict).

test(sandbox_rejects_code_running_output,
     [forall(( member(Mode, [blacklist, whitelist]),
               unsafe_static_goal(Goal0) ))]) :-
    static_goal(Goal0, Goal),
    with_mode(Mode, catch(sandbox_check_goal(actor, Goal), Error, true)),
    assertion(code_running_error(Error)).

test(blacklist_rejects_format_predicate,
     throws(error(permission_error(call, sandboxed, format_predicate(_, _)), _))) :-
    with_mode(blacklist, sandbox_check_goal(actor, format_predicate(x, probe(_, _)))).

test(blacklist_allows_safe_and_runtime_bound_output,
     [forall(member(Goal,
                    [ format(atom(_), '~W', [x, [quoted(true), max_depth(3)]]),
                      format(atom(_), '~p ~q', [x, y]),
                      format(atom(_), '~~@', []),
                      format(atom(_), _Format, [x]),
                      format(atom(_), '~W', [x, _Options]),
                      print_message(error, _Message),
                      print_message(error, format('~w', [x]))
                    ]))]) :-
    with_mode(blacklist, sandbox_check_goal(actor, Goal)).

%  End to end: a WebSocket toplevel_call that reaches portray_goal through
%  ~W. Before the fix this ran the portray goal; probe/2 does not exist, so
%  an unfixed node answers with an existence error rather than doing harm.
test(ws_toplevel_call_rejects_portray_goal_option,
     true(sub_string(Details, _, _, _, "write_option"))) :-
    test_node:with_node_server_options(
        [auth(open), profile(actor), sandbox(blacklist)], URI,
        setup_call_cleanup(
            test_node:ws_open(URI, WS),
            (   test_node:ws_send_json(WS, json{command:toplevel_spawn,
                                                options:"[session(true)]"}),
                test_node:ws_receive_json(WS, Spawned),
                get_dict(pid, Spawned, Pid),
                test_node:ws_send_json(WS, json{
                    command:toplevel_call,
                    pid:Pid,
                    goal:"format(string(_), \"~W\", [x, [portray_goal(probe)]])",
                    template:"true"
                }),
                test_node:ws_receive_json(WS, Reply),
                assertion(Reply.type == "error"),
                Details = Reply.details
            ),
            catch(test_node:ws_close(WS, 1000, done), _, true))).

:- end_tests(format_guard).
