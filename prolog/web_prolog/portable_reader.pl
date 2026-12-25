% SPDX-License-Identifier: MIT
:- module(portable_reader, [term_string/2, term_string/3]).
:- use_module(library(option), [merge_options/3]).

:- redefine_system_predicate(term_string(_,_)).
:- redefine_system_predicate(term_string(_,_,_)).
:- module_transparent term_string/2, term_string/3.

% Imported only into portable actor modules. SWI otherwise reads in
% the host context. Explicit reader options take precedence.
term_string(Term, Text) :-
    context_module(Module),
    system:term_string(Term, Text, [module(Module), double_quotes(chars)]).

term_string(Term, Text, Options) :-
    context_module(Module),
    merge_options(Options, [module(Module), double_quotes(chars)], Effective),
    system:term_string(Term, Text, Effective).
