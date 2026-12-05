:- module(format_guard, [
    check_format/3,          % +Format, +Args, +Mode
    check_write_options/2,   % +Options, +Mode
    check_message/2,         % +Message, +Mode
    check_message_lines/2    % +Lines, +Mode
]).

/** <module> Code-free format and write_term arguments (layer 1)

format/2,3 and write_term/2,3 can run goals. Two routes do it:

  - the `~@` directive calls its argument;
  - the write_term option `portray_goal(G)`, reached through `~W`,
    term_string/3, write_length/3, sformat/2,3, print_message/2 and
    similar, calls G for each subterm written. With G = shell, the
    printed term runs as a shell command.

These checks reject both routes. Format strings are parsed with
format_types/2 from library(prolog_format), the parser that
library(sandbox) uses, so modified directives such as `~1@` and
`~*c` are classified correctly, and `~~@` is not mistaken for `~@`.
The options of every `~W` argument must be write options from a fixed
allow-list.

Mode is `strict` or `lenient`.

  - `strict` is for run-time checks immediately before the output
    call. Anything that cannot be classified (an unbound format string
    or option list, an unknown directive, a non-list option list) is
    rejected.
  - `lenient` is for the static sandbox walk, where arguments are
    often bound only at run time. Unbound parts are accepted, but
    whatever is bound is checked. Use it only for goals that a strict
    run-time wrapper also covers.

The `~@` error term is unchanged from the earlier specifier scan:
permission_error(use, format_specifier, '~@').
*/

:- use_module(library(prolog_format), [format_types/2]).
:- use_module(library(error), [instantiation_error/1, type_error/2]).

%!  check_format(+Format, +Args, +Mode) is det.
%
%   Throws if a call format(Format, Args) could run a goal.

check_format(Format, Args, Mode) :-
    (   format_text_codes(Format, Codes)
    ->  (   catch(format_types(Codes, Types), Error, true)
        ->  (   var(Error)
            ->  format_args_list(Args, Mode, ArgList),
                check_format_types(Types, ArgList, Mode)
            ;   Mode == strict
            ->  throw(Error)
            ;   true
            )
        ;   strict_reject(Mode, type_error(format, Format))
        )
    ;   var(Format)
    ->  strict_instantiation(Mode)
    ;   strict_reject(Mode, type_error(format, Format))
    ).

%   format/2 treats a non-list argument as a one-element list. In
%   lenient mode a partial list contributes its bound prefix.
format_args_list(Args, Mode, List) :-
    (   is_list(Args)
    ->  List = Args
    ;   Mode == lenient,
        nonvar(Args),
        Args = [_|_]
    ->  bound_prefix(Args, List)
    ;   List = [Args]
    ).

bound_prefix(List, Prefix) :-
    (   nonvar(List),
        List = [Head|Tail]
    ->  Prefix = [Head|Prefix1],
        bound_prefix(Tail, Prefix1)
    ;   Prefix = []
    ).

%   `~@` is rejected whatever its argument, even when the argument is
%   missing. The options of each `~W` (type `list`) are then checked.
check_format_types(Types, Args, Mode) :-
    (   memberchk(callable, Types)
    ->  throw(error(permission_error(use, format_specifier, '~@'),
                    context(format/2,
                            'the ~@ format specifier is disabled for security')))
    ;   check_write_option_args(Types, Args, Mode)
    ).

check_write_option_args([], _, _) :- !.
check_write_option_args(_, [], _) :- !.     % too few arguments: format/2 raises
check_write_option_args([Type|Types], [Arg|Args], Mode) :-
    (   Type == list
    ->  check_write_options(Arg, Mode)
    ;   true
    ),
    check_write_option_args(Types, Args, Mode).

%!  check_write_options(+Options, +Mode) is det.
%
%   Throws unless Options is a list of allow-listed write options.

check_write_options(Options, Mode) :-
    (   var(Options)
    ->  strict_instantiation(Mode)
    ;   Options == []
    ->  true
    ;   Options = [Option|Rest]
    ->  check_write_option(Option, Mode),
        check_write_options(Rest, Mode)
    ;   strict_reject(Mode, type_error(list, Options))
    ).

check_write_option(Option, Mode) :-
    (   var(Option)
    ->  strict_instantiation(Mode)
    ;   option_name_value(Option, Name, Value)
    ->  (   safe_write_option(Name, Value, Mode)
        ->  true
        ;   throw_unsafe_write_option(Option)
        )
    ;   throw_unsafe_write_option(Option)
    ).

%   write_term/2 accepts both Name(Value) and Name = Value.
option_name_value(Name = Value, Name, Value) :-
    !,
    atom(Name).
option_name_value(Option, Name, Value) :-
    compound(Option),
    compound_name_arity(Option, Name, 1),
    arg(1, Option, Value).

%   attributes(portray) calls attribute portray hooks: only the
%   hook-free values are allowed. portray_goal/1 is deliberately absent.
safe_write_option(attributes, Value, Mode) :-
    !,
    (   var(Value)
    ->  strict_instantiation(Mode)
    ;   memberchk(Value, [ignore, dots, write])
    ).
safe_write_option(Name, _, _) :-
    safe_write_option_name(Name).

safe_write_option_name(back_quotes).
safe_write_option_name(blobs).
safe_write_option_name(brace_terms).
safe_write_option_name(character_escapes).
safe_write_option_name(character_escapes_unicode).
safe_write_option_name(cycles).
safe_write_option_name(dotlists).
safe_write_option_name(fullstop).
safe_write_option_name(ignore_ops).
safe_write_option_name(max_depth).
safe_write_option_name(module).
safe_write_option_name(nl).
safe_write_option_name(no_lists).
safe_write_option_name(numbervars).
safe_write_option_name(partial).
safe_write_option_name(portray).
safe_write_option_name(portrayed).
safe_write_option_name(priority).
safe_write_option_name(quote_non_ascii).
safe_write_option_name(quoted).
safe_write_option_name(radix).
safe_write_option_name(spacing).
safe_write_option_name(variable_names).

throw_unsafe_write_option(Option) :-
    throw(error(permission_error(use, write_option, Option),
                context(write_term/2,
                        'this write option is disabled for security'))).

%!  check_message(+Message, +Mode) is det.
%
%   Throws if printing Message could run a goal. print_message/2 renders
%   format(Format, Args) with format/3, so every such subterm is checked.
%   A message that is unbound in lenient mode is accepted; one that is
%   unbound at run time prints as an unknown message and is harmless.

check_message(Message, Mode) :-
    (   var(Message)
    ->  true
    ;   \+ acyclic_term(Message)
    ->  strict_reject(Mode, type_error(acyclic_term, Message))
    ;   forall(( sub_term(Sub, Message),
                 nonvar(Sub),
                 Sub = format(Format, Args),
                 format_text(Format)
               ),
               check_format(Format, Args, Mode))
    ).

%!  check_message_lines(+Lines, +Mode) is det.
%
%   Throws if print_message_lines/3 could run a goal while printing
%   Lines. Format-Args and ansi(Attr, Format, Args) elements are format
%   calls; a bare text element is a format string without arguments.

check_message_lines(Lines, Mode) :-
    (   var(Lines)
    ->  strict_instantiation(Mode)
    ;   \+ acyclic_term(Lines)
    ->  strict_reject(Mode, type_error(acyclic_term, Lines))
    ;   Lines == []
    ->  true
    ;   Lines = [Line|Rest]
    ->  check_message_line(Line, Mode),
        check_message_lines(Rest, Mode)
    ;   strict_reject(Mode, type_error(list, Lines))
    ).

check_message_line(Line, Mode) :-
    (   var(Line)
    ->  strict_instantiation(Mode)
    ;   Line = Format-Args
    ->  check_format(Format, Args, Mode)
    ;   Line = ansi(_, Format, Args)
    ->  check_format(Format, Args, Mode)
    ;   format_text(Line)
    ->  check_format(Line, [], Mode)
    ;   true
    ).

                 /*******************************
                 *            HELPERS           *
                 *******************************/

format_text(Format) :-
    format_text_codes(Format, _).

%   Atom, string, code list or character list, as format/2 accepts.
format_text_codes(Format, Codes) :-
    (   atom(Format)
    ->  atom_codes(Format, Codes)
    ;   string(Format)
    ->  string_codes(Format, Codes)
    ;   is_list(Format)
    ->  (   Format == []
        ->  Codes = []
        ;   catch(atom_codes(Atom, Format), _, fail)
        ->  atom_codes(Atom, Codes)
        )
    ).

strict_instantiation(strict) :-
    !,
    instantiation_error(_).
strict_instantiation(_).

strict_reject(strict, Error) :-
    !,
    throw(error(Error, _)).
strict_reject(_, _).
