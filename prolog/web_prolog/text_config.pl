:- module(text_config, [text_double_quotes/1, configure_text_module/1, request_language/2, request_language/3, with_language/2]).

/** <module> Portable language text configuration

Double-quoted Web Prolog literals are lists of one-character atoms by default.
Public readers and generated language modules share that convention. Host
implementation/library modules retain native strings at explicit boundaries.
The former WP_EXPERIMENTAL_TEXT=portable-text-0.2 opt-in remains accepted for
existing launchers; it is no longer needed. A session can select SWI syntax before loading application code.
*/
:- dynamic selected_double_quotes/1.
:- initialization(select_text_configuration).

select_text_configuration :-
    ( getenv('WP_EXPERIMENTAL_TEXT', Value), Value \== ''
    -> ( Value == 'portable-text-0.2' -> Mode = chars
       ; throw(error(domain_error(experimental_text_configuration, Value), _)) )
    ; Mode = chars
    ),
    assertz(selected_double_quotes(Mode)).

% Scope application syntax to a request or actor, never the server process.
:- thread_local swi_language/0.
:- meta_predicate with_language(+,0).

request_language(Request, Language) :-
    request_language(Request, [portable,swi], Language).

% An unspecified language selects the first allowed reader.
request_language(Request, Allowed, Language) :-
    ( ( memberchk(x_web_prolog_language(Value), Request)
      ; memberchk(search(Params), Request), memberchk(language=Value, Params) )
    -> ( memberchk(Value,[portable,swi]) -> Language = Value
       ; domain_error(web_prolog_language, Value) )
    ; Allowed = [Language|_] ),
    ( memberchk(Language, Allowed) -> true
    ; permission_error(use, web_prolog_language, Language) ).

with_language(portable, Goal) :- call(Goal).
with_language(swi, Goal) :-
    setup_call_cleanup(asserta(swi_language, Ref), Goal, erase(Ref)).

text_double_quotes(Mode) :-
    ( swi_language -> Mode = string ; selected_double_quotes(Mode) ).

configure_text_module(Module) :-
    text_double_quotes(Mode),
    set_prolog_flag(Module:double_quotes, Mode).
