:- module(test_node_log_viewer, []).

:- use_module('../../../prolog/web_prolog/node_log_viewer', []).
:- use_module(library(plunit)).

:- begin_tests(node_log_viewer).

put_log(File, Mode, Text) :-
    setup_call_cleanup(open(File, Mode, Out, [encoding(utf8)]),
                       format(Out, '~s', [Text]), close(Out)).

page(File, Cursor, Since, Limit, Page) :-
    node_log_viewer:viewer_page(File, Cursor, Since, Limit, Page).

timestamps(Page, Times) :-
    maplist(get_dict(ts), Page.events, Times).

test(filter_before_limit, [cleanup(delete_file(F))]) :-
    tmp_file(viewer, F),
    put_log(F, write, '{"ts":7}\n{"ts":5}\ninvalid\n{"ts":4}\n{"ts":2}\n'),
    page(F, '', 2, 2, P),
    timestamps(P, [5,4]),
    page(F, 'invalid', 2, 1, Again),
    assertion(Again.reset == true),
    timestamps(Again, [4]).

test(cursor_and_partial_write, [cleanup(delete_file(F))]) :-
    tmp_file(viewer, F),
    put_log(F, write, ''),
    page(F, '', 0, 10, Empty),
    timestamps(Empty, []),
    put_log(F, append, '{"ts":1}\n{"ts":1'),
    page(F, Empty.cursor, 0, 10, First),
    timestamps(First, [1]),
    page(F, First.cursor, 0, 10, Idle),
    assertion(Idle.cursor == First.cursor),
    assertion(Idle.reset == false),
    timestamps(Idle, []),
    put_log(F, append, ',"event":"å"}\n'),
    page(F, Idle.cursor, 0, 10, Second),
    assertion(Second.reset == false),
    Second.events = [Event],
    assertion(Event.event == "å").

test(replaced_and_truncated, [cleanup(delete_file(F))]) :-
    tmp_file(viewer, F),
    put_log(F, write, '{"ts":1}\n'),
    page(F, '', 0, 10, Old),
    delete_file(F),
    page(F, Old.cursor, 0, 10, Missing),
    assertion(Missing.reset == true),
    put_log(F, write, '{"ts":2}\n{"ts":3}\n'),
    page(F, Old.cursor, 0, 10, New),
    assertion(New.reset == true),
    timestamps(New, [2,3]),
    put_log(F, write, '{"ts":4}\n'),
    page(F, New.cursor, 0, 10, Short),
    assertion(Short.reset == true),
    timestamps(Short, [4]).

test(multiblock_utf8_and_csv, [cleanup(delete_file(F))]) :-
    tmp_file(viewer, F),
    length(Cs, 24000), maplist(=(0'€), Cs), string_codes(Wide, Cs),
    format(string(Text), '{"ts":1}\n{"ts":2,"event":"~s"}\r\n{"ts":3,"event":"a,b"}\n{"ts":4}', [Wide]),
    put_log(F, write, Text),
    page(F, '', 0, 3, P),
    timestamps(P, [1,2,3]),
    P.events = [_,E,_],
    assertion(E.event == Wide),
    setup_call_cleanup(open(F, read, In, [type(binary)]),
                       with_output_to(string(Csv),
                                      node_log_viewer:export_rows(In, 0, 2, [event])),
                       close(In)),
    string_concat(Wide, '\n"a,b"\n', Expected),
    assertion(Csv == Expected).

:- end_tests(node_log_viewer).
