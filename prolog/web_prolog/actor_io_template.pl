:- module(actor_io_template,
   [ nl/0,
     write/1,
     writeq/1,
     write_term/2,
     writeln/1,
     print/1,
     display/1,
     write_canonical/1,
     format/1,
     format/2,
     format/3,
     print_message/2,
     read/1,
     time/1,
     listing/0,
     listing/1
   ]).

/** <module> Precompiled actor I/O template

This module avoids compiling the actor I/O prelude in every private actor
module.  Its exported predicates have the same behaviour as the generated
prelude in actor_io_support.  Actor-specific state remains outside this
module: output, input, and private listing are resolved from the calling
actor's pid at run time.

The isolation layer imports this module by default.  The former generated
prelude remains available through the internal `isolation_io(generated)` spawn
option as a compatibility and benchmarking path.
*/

:- use_module(format_guard, []).

:- redefine_system_predicate(nl).
:- redefine_system_predicate(write(_)).
:- redefine_system_predicate(writeq(_)).
:- redefine_system_predicate(write_term(_,_)).
:- redefine_system_predicate(writeln(_)).
:- redefine_system_predicate(print(_)).
:- redefine_system_predicate(display(_)).
:- redefine_system_predicate(write_canonical(_)).
:- redefine_system_predicate(format(_)).
:- redefine_system_predicate(format(_,_)).
:- redefine_system_predicate(format(_,_,_)).
:- redefine_system_predicate(print_message(_,_)).
:- redefine_system_predicate(read(_)).
:- redefine_system_predicate(time(_)).
:- redefine_system_predicate(listing).
:- redefine_system_predicate(listing(_)).

:- meta_predicate time(0).

nl :-
    atom_codes(Newline, [10]),
    actors:terminal_output(Newline, [source(io)]).

write(Term) :-
    actor_term_output(Term, io).

writeq(Term) :-
    system:format(string(String), '~q', [Term]),
    actors:terminal_output(String, [source(io)]).

write_term(Term, Options) :-
    format_guard:check_write_options(Options, strict),
    system:format(string(String), '~W', [Term, Options]),
    actors:terminal_output(String, [source(io)]).

writeln(Term) :-
    actor_term_output(Term, io_line).

% A character list is a term here, while prompts/format results are text.
% Render it before the terminal bridge can apply its character-list text
% conversion. Retain the existing atom/string/structured-message payloads
% for other arguments, including variable sharing and partial lists.
actor_term_output(Term, Source) :-
    ( is_list(Term),
      forall(member(Char, Term), (atom(Char), atom_length(Char, 1)))
    -> system:format(string(Output), '~q', [Term])
    ; Output = Term
    ),
    actors:terminal_output(Output, [source(Source)]).

print(Term) :-
    system:format(string(String), '~p', [Term]),
    actors:terminal_output(String, [source(io)]).

display(Term) :-
    system:format(string(String), '~W',
                  [Term, [quoted(true), ignore_ops(true)]]),
    actors:terminal_output(String, [source(io)]).

write_canonical(Term) :-
    system:format(string(String), '~k', [Term]),
    actors:terminal_output(String, [source(io)]).

format(Format) :-
    format_guard:check_format(Format, [], strict),
    system:format(string(String), Format, []),
    actors:terminal_output(String, [source(io)]).

format(Format, Args) :-
    format_guard:check_format(Format, Args, strict),
    system:format(string(String), Format, Args),
    actors:terminal_output(String, [source(io)]).

%   format/3 keeps its output argument; only the format string and the
%   arguments are checked. Which outputs an actor may use is a sandbox
%   policy decided elsewhere.
format(Output, Format, Args) :-
    format_guard:check_format(Format, Args, strict),
    system:format(Output, Format, Args).

print_message(Kind, Message) :-
    format_guard:check_message(Message, strict),
    system:print_message(Kind, Message).

read(Term) :-
    actors:input('|:', Term).

%   Kept for callers and tests that check a format string on its own.
reject_format_call_specifier(Format) :-
    format_guard:check_format(Format, [], lenient).

time(Goal) :-
    system:call_time(Goal, Time, Result),
    actor_time_output(Time),
    call(Result).

actor_time_output(Time) :-
    actor_time_string(Time, String),
    actors:terminal_output(timing_report(String), [source(io)]).

actor_time_string(Time, String) :-
    get_dict(inferences, Time, Inferences0),
    get_dict(wall, Time, Wall0),
    Inferences is max(0, Inferences0),
    Wall is max(0.0, Wall0),
    system:format(string(String), '% ~D inferences in ~3f seconds',
                  [Inferences, Wall]).

listing :-
    isolation:listing_private.

listing(What) :-
    isolation:listing_private(What).
