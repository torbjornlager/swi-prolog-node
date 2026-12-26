:- module(node_history, [record_history/2, record_history/3, utc_timestamp/2, history_snapshot/2, history_status/2]).

/** <module> Optional per-port history of request and Admin outcomes

WP_ACTIVITY_DIR belongs to a single deployment. Only scalar metadata
crosses the persistence boundary. Keep four generations of 512 KiB.
*/

:- use_module(library(http/json)).
:- use_module(library(filesex)).
:- use_module(node_city, [city_enabled/0]).
:- use_module(library(readutil)).
:- dynamic missed/2, initialized/1.

history_file(node_port(Port), File) :-
    integer(Port),
    getenv('WP_ACTIVITY_DIR', Dir), Dir \== '',
    format(atom(Name), 'activity-~d.jsonl', [Port]),
    directory_file_path(Dir, Name, File).

history_status(Scope, json{enabled:Enabled, write_failures:Count, city_lookup:City}) :-
    (city_enabled -> City=true ; City=false),
    ( history_file(Scope, _) -> Enabled = true ; Enabled = false ),
    ( missed(Scope, N) -> Count = N ; Count = 0 ).

record_history(Scope, Event) :-
    get_time(Time),
    record_history(Scope, Event, Time).

record_history(Scope, Event, Time) :-
    ( history_file(Scope, File),
      get_dict(event_type, Event, Type),
      memberchk(Type, [request,admin,"request","admin"])
    -> ( catch(write_record(File, Event, Time), _, fail) -> true
       ; with_mutex(activity_history,
             ( (retract(missed(Scope, N)) -> true ; N=0),
               Next is N+1, assertz(missed(Scope, Next)) ))
       )
    ; true
    ).

% Never copy free text, arguments, answers, network addresses or credentials.
field(Key, Event, Key-Value) :-
    member(Key, [event_type,principal,transport,route,action,status,
                 duration_ms,error_kind,profile,city,country]),
    get_dict(Key, Event, Raw),
    ( number(Raw) -> Value = Raw
    ; (atom(Raw) -> atom_string(Raw, Text) ; string(Raw), Text = Raw),
      string_length(Text, Length), Keep is min(128, Length),
      sub_string(Text, 0, Keep, _, Value)
    ).

utc_timestamp(Time, At) :-
    stamp_date_time(Time, UTC, 'UTC'),
    format_time(string(At), '%FT%TZ', UTC).

write_record(File, Event, Time) :-
    utc_timestamp(Time, At),
    findall(Pair, field(_, Event, Pair), Fields),
    dict_create(Row, json, [at-At,ts-Time|Fields]),
    with_output_to(string(Line), json_write_dict(current_output, Row, [width(0)])),
    with_mutex(activity_history, append_line(File, Line)).


append_line(File, Line) :-
    file_directory_name(File, Dir),
    make_directory_path(Dir),
    ( exists_file(File), size_file(File, Size), Size >= 524288
    -> rotate(File, 3)
    ; true ),
    % Check the tail once per process, in case the last write was torn.
    ( initialized(File) -> Prefix = ""
    ; partial_line(File) -> Prefix = "\n"
    ; Prefix = ""
    ),
    setup_call_cleanup(open(File, append, Out, [encoding(utf8)]),
        format(Out, '~s~s~n', [Prefix, Line]), close(Out)),
    ( initialized(File) -> true ; assertz(initialized(File)) ).

partial_line(File) :-
    exists_file(File), size_file(File, Bytes), Bytes > 0,
    setup_call_cleanup(open(File, read, In, [type(binary)]),
        (seek(In, -1, eof, _), get_byte(In, Byte), Byte =\= 10), close(In)).

generation(File, 0, File) :- !.
generation(File, N, Name) :- format(atom(Name), '~w.~d', [File,N]).

rotate(_, 0) :- !.
rotate(File, N) :-
    M is N-1,
    generation(File, M, From), generation(File, N, To),
    ( exists_file(From) -> rename_file(From, To) ; true ),
    rotate(File, M).

% Copy a consistent set of segments, then parse outside the writer lock.
history_snapshot(Scope, json{history:Status, events:Events, skipped:Skipped, as_of:Now}) :-
    history_status(Scope, Status),
    ( history_file(Scope, File)
    -> with_mutex(activity_history,
           findall(Text, (between(0,3,N), generation(File,N,Path),
                          exists_file(Path), read_file_to_string(Path,Text,[encoding(utf8)])), Parts)),
       reverse(Parts, OldestFirst),
       findall(Line, (member(Part,OldestFirst), split_string(Part,"\n","\r",Lines),
                      member(Line,Lines), Line \== ""), Raw),
       findall(Row, (member(Line,Raw), valid_record(Line,Row)), Rows),
       length(Raw,A), length(Rows,B), Skipped is A-B,
       reverse(Rows, Events)
    ; Events=[], Skipped=0
    ),
    get_time(Now).

valid_record(Line, Row) :-
    catch(atom_json_dict(Line, Row, []), _, fail),
    is_dict(Row), get_dict(ts, Row, Time), number(Time),
    get_dict(at, Row, At), string(At),
    get_dict(event_type, Row, Type), memberchk(Type, ["request","admin"]).
