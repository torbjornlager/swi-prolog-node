:- module(node_history_tests, []).
:- use_module('../../../prolog/web_prolog/node_history').
:- use_module(library(filesex)).
:- use_module(library(plunit)).

:- begin_tests(node_history).

fixture(Dir, Old) :-
    (getenv('WP_ACTIVITY_DIR', D) -> Old=some(D) ; Old=none),
    tmp_file(history,Dir), make_directory(Dir), setenv('WP_ACTIVITY_DIR',Dir).

cleanup(Dir, Old) :-
    (Old=some(D) -> setenv('WP_ACTIVITY_DIR',D) ; unsetenv('WP_ACTIVITY_DIR')),
    delete_directory_and_contents(Dir).

test(metadata_only, [setup(fixture(D,O)),cleanup(cleanup(D,O))]) :-
    record_history(node_port(42), _{event_type:"request",action:"call",principal:"Zoë",
        status:"success",summary:"omit",peer:"omit",goal:"omit",duration_ms:3}),
    record_history(node_port(42), _{event_type:"actor_output",summary:"omit"}),
    history_snapshot(node_port(42), A),
    A.events = [E], assertion(E.principal == "Zoë"), assertion(E.duration_ms == 3),
    directory_file_path(D,'activity-42.jsonl',F),
    read_file_to_string(F,Text,[]), assertion(\+ sub_string(Text,_,_,_,"omit")),
    history_snapshot(node_port(43), B), assertion(B.events == []).

test(rotation_and_recovery, [setup(fixture(D,O)),cleanup(cleanup(D,O))]) :-
    directory_file_path(D,'activity-42.jsonl',F),
    forall(between(1,5,I),
        ( record_history(node_port(42), _{event_type:admin,action:I}),
          setup_call_cleanup(open(F,append,S),format(S,'~*c',[524288,10]),close(S)) )),
    setup_call_cleanup(open(F,append,T),write(T,'{"at":'),close(T)),
    retractall(node_history:initialized(F)),
    record_history(node_port(42), _{event_type:request,action:6}),
    history_snapshot(node_port(42), A),
    findall(Id,(member(E,A.events),Id=E.action),Ids),
    assertion(Ids == [6,5,4,3]), assertion(A.skipped == 1),
    directory_files(D,Files), length(Files,6).

test(write_failure, [setup(fixture(D,O)),cleanup(cleanup(D,O))]) :-
    directory_file_path(D,'file',F), open(F,write,S),close(S),
    setenv('WP_ACTIVITY_DIR',F),
    history_status(node_port(44), Before),
    record_history(node_port(44), _{event_type:request}),
    history_status(node_port(44), After),
    assertion(After.write_failures =:= Before.write_failures+1).

:- end_tests(node_history).
