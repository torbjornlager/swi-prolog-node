:- module(actor_io_support, [
    actor_io_prelude_text/1,
    '$parent'/1
]).

/** <module> Actor I/O Prelude Support (layer 1)

Source text injected into actor modules to redirect standard textual
I/O predicates through the actor I/O channel (terminal_output/2,
input/2).  The injected clauses reference the `actors`, `isolation` and
`format_guard` modules by name; this is call-time data, not a load-time
dependency.  The format and write-option checks live in format_guard,
which this module loads so that the prelude can call it.
*/

:- use_module(format_guard, []).

actor_io_prelude_text(Text) :-
    atomics_to_string([
        ":- redefine_system_predicate(nl).\n",
        ":- redefine_system_predicate(write(_)).\n",
        ":- redefine_system_predicate(writeq(_)).\n",
        ":- redefine_system_predicate(write_term(_,_)).\n",
        ":- redefine_system_predicate(writeln(_)).\n",
        ":- redefine_system_predicate(print(_)).\n",
        ":- redefine_system_predicate(display(_)).\n",
        ":- redefine_system_predicate(write_canonical(_)).\n",
        ":- redefine_system_predicate(format(_)).\n",
        ":- redefine_system_predicate(format(_,_)).\n",
        ":- redefine_system_predicate(format(_,_,_)).\n",
        ":- redefine_system_predicate(print_message(_,_)).\n",
        ":- redefine_system_predicate(read(_)).\n",
        ":- redefine_system_predicate(time(_)).\n",
        ":- redefine_system_predicate(listing).\n",
        ":- redefine_system_predicate(listing(_)).\n",
        ":- meta_predicate time(0).\n",
        "nl :-\n",
        "    atom_codes(Newline, [10]),\n",
        "    actors:terminal_output(Newline, [source(io)]).\n",
        "write(Term) :-\n",
        "    actor_term_output(Term, io).\n",
        "writeq(Term) :-\n",
        "    system:format(string(String), '~q', [Term]),\n",
        "    actors:terminal_output(String, [source(io)]).\n",
        "write_term(Term, Options) :-\n",
        "    format_guard:check_write_options(Options, strict),\n",
        "    system:format(string(String), '~W', [Term, Options]),\n",
        "    actors:terminal_output(String, [source(io)]).\n",
        "writeln(Term) :-\n",
        "    actor_term_output(Term, io_line).\n",
        "actor_term_output(Term, Source) :-\n",
        "    ( is_list(Term),\n",
        "      forall(member(Char, Term), (atom(Char), atom_length(Char, 1)))\n",
        "    -> system:format(string(Output), '~q', [Term])\n",
        "    ; Output = Term\n",
        "    ),\n",
        "    actors:terminal_output(Output, [source(Source)]).\n",
        "print(Term) :-\n",
        "    system:format(string(String), '~p', [Term]),\n",
        "    actors:terminal_output(String, [source(io)]).\n",
        "display(Term) :-\n",
        "    system:format(string(String), '~W', [Term, [quoted(true), ignore_ops(true)]]),\n",
        "    actors:terminal_output(String, [source(io)]).\n",
        "write_canonical(Term) :-\n",
        "    system:format(string(String), '~k', [Term]),\n",
        "    actors:terminal_output(String, [source(io)]).\n",
        "format(Format) :-\n",
        "    format_guard:check_format(Format, [], strict),\n",
        "    system:format(string(String), Format, []),\n",
        "    actors:terminal_output(String, [source(io)]).\n",
        "format(Format, Args) :-\n",
        "    format_guard:check_format(Format, Args, strict),\n",
        "    system:format(string(String), Format, Args),\n",
        "    actors:terminal_output(String, [source(io)]).\n",
        "format(Output, Format, Args) :-\n",
        "    format_guard:check_format(Format, Args, strict),\n",
        "    system:format(Output, Format, Args).\n",
        "print_message(Kind, Message) :-\n",
        "    format_guard:check_message(Message, strict),\n",
        "    system:print_message(Kind, Message).\n",
        "read(Term) :-\n",
        "    actors:input('|:', Term).\n",
        "time(Goal) :-\n",
        "    system:call_time(Goal, Time, Result),\n",
        "    actor_time_output(Time),\n",
        "    call(Result).\n",
        "actor_time_output(Time) :-\n",
        "    actor_time_string(Time, String),\n",
        "    actors:terminal_output(timing_report(String), [source(io)]).\n",
        "actor_time_string(Time, String) :-\n",
        "    get_dict(inferences, Time, Inferences0),\n",
        "    get_dict(wall, Time, Wall0),\n",
        "    Inferences is max(0, Inferences0),\n",
        "    Wall is max(0.0, Wall0),\n",
        "    system:format(string(String), '% ~D inferences in ~3f seconds', [Inferences, Wall]).\n",
        "listing :-\n",
        "    isolation:listing_private.\n",
        "listing(What) :-\n",
        "    isolation:listing_private(What).\n"
    ], "", Text).

% An explicit import masks actors:'$parent'/1 in public actor modules.
% This static predicate carries no parent identity or per-actor state.
'$parent'(_) :-
    throw(error(existence_error(procedure, '$parent'/1), _)).
