:- module(node_sandbox, [
    sandbox_mode/1,
    normalize_sandbox_mode/2,
    sandbox_enabled/0,
    sandbox_check_goal/2,
    sandbox_check_goal_in_module/3,
    sandbox_check_supervisor_child_specs/3,
    sandbox_check_dynamic_clause/3,
    sandbox_check_spawn_options/2,
    sandbox_check_source_text/3,
    sandbox_check_source_options/3,
    sandbox_prepare_source_options/4,
    sandbox_prepare_ws_spawn/5,
    sandbox_prepare_public_spawn/5,
    sandbox_check_goal_with_source/4,
    sandbox_check_goal_with_options/4
]).

:- use_module(text_config, [text_double_quotes/1]).

/** <module> Node Sandbox Policy

One node-owned sandbox layer around `library(sandbox)` for all public
execution paths.
*/

:- op(800, xfx, !).
:- op(200, xfx, @).
:- op(1000, xfy, if).

:- use_module(node_lifetime, [check_term/1]).
:- use_module(library(error)).
:- use_module(actors, [validate_spawn_options/2]).
:- use_module(library(lists)).
:- use_module(library(modules)).
:- use_module(library(option)).
:- use_module(library(settings)).
:- use_module(library(sandbox)).
:- use_module(library(uri)).

:- use_module(goal_walker, [walk_goal/2]).
:- use_module(format_guard, [
    check_format/3,
    check_write_options/2,
    check_message/2,
    check_message_lines/2
]).
:- use_module(rpc, [text_to_string/2]).
:- use_module(isolation, [prepare_actor_module/3]).
:- use_module(node_runtime_state, [current_node_value/2]).
:- use_module(node_execution_context, [without_public_execution_context/1]).
:- use_module(node_input_limits, [
    current_max_load_text_bytes/1,
    check_source_text_size/2
]).
:- use_module(node_profile_policy, [
    profile_check_goal/2,
    profile_check_spawn_options/2,
    profile_check_source_text/3,
    profile_check_source_options/3
]).
:- use_module(node_builtin_policy, [
    builtin_goal_policy/3,
    builtin_family_enabled/2
]).
:- use_module(isolation, [
    source_options/3,
    load_option_text/3,
    canonical_source_option/2
]).
:- use_module(source_utils, [
    normalize_load_uri_allowed_origins/2,
    uri_to_source_limited/3
]).

:- multifile
    sandbox:safe_primitive/1,
    sandbox:safe_meta/2.


%!  sandbox_mode(-Mode) is det.
%
%   Effective node sandbox mode. Canonical values are `off`, `whitelist`,
%   and `blacklist`. Legacy values `on`, `demo`, and `strict` are accepted
%   as aliases for `whitelist`.
sandbox_mode(Mode) :-
    (   current_node_value(sandbox, Mode1)
    ->  Mode0 = Mode1
    ;   setting(node:sandbox, Mode0)
    ),
    normalize_sandbox_mode(Mode0, Mode).


%!  normalize_sandbox_mode(+Mode0, -Mode) is det.
normalize_sandbox_mode(off, off) :-
    !.
normalize_sandbox_mode(whitelist, whitelist) :-
    !.
normalize_sandbox_mode(blacklist, blacklist) :-
    !.
normalize_sandbox_mode(on, whitelist) :-
    !.
normalize_sandbox_mode(demo, whitelist) :-
    !.
normalize_sandbox_mode(strict, whitelist) :-
    !.
normalize_sandbox_mode(Mode, _) :-
    throw(error(domain_error(node_sandbox_mode, Mode),
                context(node_sandbox:normalize_sandbox_mode/2,
                        'sandbox mode must be off, whitelist, or blacklist (on/demo/strict are accepted as aliases for whitelist)'))).

%!  sandbox_enabled is semidet.
sandbox_enabled :-
    sandbox_mode(Mode),
    Mode \== off.


%!  sandbox_check_goal(+Profile, +QualifiedGoal) is det.
%
%   Validate a goal against the active sandbox policy.
sandbox_check_goal(Profile, QualifiedGoal) :-
    must_be(callable, QualifiedGoal),
    profile_check_goal(Profile, QualifiedGoal),
    sandbox_mode(Mode),
    (   Mode == off
    ->  true
    ;   QualifiedGoal = (Module:Goal),
        atom(Module)
    ->  sandbox_check_qualified_goal(Mode, Profile, Module, Goal)
    ;   strip_module(QualifiedGoal, Module, Goal),
        sandbox_check_goal_in_module_(Mode, Profile, Module, Goal)
    ).

%!  sandbox_check_goal_in_module(+Profile, +Module, +Goal) is det.
%
%   Validate Goal as code that executes in Module. This is the internal entry
%   point for temporary actor modules created during source validation.
sandbox_check_goal_in_module(Profile, Module, Goal) :-
    check_term(Goal),
    must_be(atom, Module),
    must_be(callable, Goal),
    profile_check_goal(Profile, Module:Goal),
    sandbox_mode(Mode),
    (   Mode == off
    ->  true
    ;   sandbox_check_goal_in_module_(Mode, Profile, Module, Goal)
    ).

sandbox_check_qualified_goal(blacklist, Profile, Module, Goal) :-
    (   Module == actor
    ;   Module == node
    ),
    !,
    (Module==node->reject_forbidden_qualified_goal(Profile,node,Goal);true),
    sandbox_check_goal_in_module_(blacklist, Profile, Module, Goal).
sandbox_check_qualified_goal(blacklist, _Profile, Module, Goal) :-
    throw(error(permission_error(call, sandboxed, Module:Goal),
                context(node_sandbox:sandbox_check_goal/2,
                        'top-level module-qualified goal is disabled in blacklist sandbox mode'))).
sandbox_check_qualified_goal(Mode, Profile, Module, Goal) :-
    sandbox_check_goal_in_module_(Mode, Profile, Module, Goal).

sandbox_check_goal_in_module_(Mode, Profile, Module, Goal) :-
    reject_forbidden_goal(Profile, Module, Goal),
    sandbox_enforce_goal(Mode, Module, Goal).


%!  sandbox_check_dynamic_clause(+Profile, +Module, +Clause) is det.
%
%   Validate a dynamic clause term under blacklist sandbox policy.
sandbox_check_dynamic_clause(Profile, Module, Clause) :-
    precheck_dynamic_clause_term(Profile, Module, Clause).


%!  sandbox_check_spawn_options(+Profile, +Options) is det.
%
%   Validate public spawn options that affect capability surface.
sandbox_check_spawn_options(_Profile, Options) :-
    var(Options),
    !.
sandbox_check_spawn_options(Profile, Options) :-
    must_be(list, Options),
    profile_check_spawn_options(Profile, Options),
    (   \+ sandbox_enabled
    ->  true
    ;   maplist(reject_forbidden_spawn_option(Profile), Options)
    ).


%!  sandbox_check_source_text(+Profile, +GoalModule, +SourceText) is det.
%
%   Validate source text in an isolated temporary actor module.
sandbox_check_source_text(Profile, GoalModule, SourceText0) :-
    profile_check_source_text(Profile, GoalModule, SourceText0),
    text_to_string(SourceText0, SourceText),
    (   SourceText == ""
    ->  true
    ;   \+ sandbox_enabled
    ->  true
    ;   in_temporary_module(Module,
                            sandbox_prepare_module(Module),
                            validate_and_load_source_text(Profile, Module, SourceText, sandbox_source))
    ).


%!  sandbox_check_source_options(+Profile, +GoalModule, +Options) is det.
%
%   Validate all src_* options in order.
sandbox_check_source_options(Profile, GoalModule, Options) :-
    profile_check_source_options(Profile, GoalModule, Options),
    sandbox_check_spawn_options(Profile, Options),
    (   \+ sandbox_enabled
    ->  true
    ;   in_temporary_module(Module,
                            sandbox_prepare_module(Module),
                            validate_source_options(Profile, Module, GoalModule, Options))
    ).


%!  sandbox_prepare_source_options(+Profile, +GoalModule, +Options0, -Options)
%!  is det.
%
%   Validate public source options and, in sandbox mode, materialize them to
%   `src_text/1` so the later actor/session load uses the same source text
%   that was checked here.
sandbox_prepare_source_options(Profile, GoalModule, Options0, Options) :-
    checked_source_options(Profile, GoalModule, Options0, CanonicalOptions),
    (   \+ sandbox_enabled
    ->  Options = CanonicalOptions
    ;   in_temporary_module(Module,
                            sandbox_prepare_module(Module),
                            prepare_source_options(Profile, Module, GoalModule,
                                                   CanonicalOptions, Options))
    ).

checked_source_options(Profile, GoalModule, Options0, CanonicalOptions) :-
    must_be(list, Options0),
    maplist(canonical_source_option_or_same, Options0, CanonicalOptions),
    profile_check_spawn_options(Profile, CanonicalOptions),
    profile_check_source_options(Profile, GoalModule, CanonicalOptions).

%!  sandbox_prepare_ws_spawn(+Profile, +GoalModule, +Goal, +Options0, -Options) is det.
%
%   Bare WebSocket spawns check the goal against the very sources just
%   materialized here. Keep both the original and expanded option checks
%   (e.g. src_uri becomes src_text). Never share this module across spawns.
sandbox_prepare_ws_spawn(Profile, GoalModule, Goal, Options0, Options) :-
    checked_source_options(Profile, GoalModule, Options0, Canonical),
    (   \+ sandbox_enabled
    ->  Options = Canonical,
        check_spawn_goal_options(Profile, GoalModule, Goal, Options)
    ;   in_temporary_module(Module,
            sandbox_prepare_module(Module),
            ( prepare_source_options(Profile, Module, GoalModule, Canonical, Options),
              check_spawn_goal_options(Profile, GoalModule, Goal, Options),
              sandbox_check_goal_in_module(Profile, Module, Goal)
            ))
    ).


canonical_source_option_or_same(Option0, Option) :-
    (   canonical_source_option(Option0, Canonical)
    ->  Option = Canonical
    ;   Option = Option0
    ).


%!  sandbox_prepare_public_spawn(+Profile, +GoalModule, +Goal, +Options0, -Options)
%!  is det.
%
%   Runtime validation/materialization for public nested spawn/3 after any
%   computed source options have become concrete.
sandbox_prepare_public_spawn(Profile, GoalModule, Goal, Options0, Options) :-
    must_be(list, Options0),
    option(source_module(SourceModule), Options0, GoalModule),
    (   public_runtime_support_goal(GoalModule, Goal)
    ->  true
    ;   profile_check_goal(Profile, GoalModule:Goal)
    ),
    profile_check_spawn_options(Profile, Options0),
    profile_check_source_options(Profile, SourceModule, Options0),
    (   \+ sandbox_enabled
    ->  Options = Options0
    ;   in_temporary_module(
            Module,
            sandbox_prepare_public_module(Module, GoalModule),
            (
                prepare_source_options(Profile, Module, SourceModule,
                                       Options0, Options),
                (   public_runtime_support_goal(GoalModule, Goal)
                ->  check_framework_spawn(Profile,Module,GoalModule,Goal)
                ;   sandbox_check_goal_in_module(Profile, Module, Goal)
                )
            )
        )
    ).

% The runtime checks client code separately from the supervisor/server loops.
public_runtime_support_goal(supervisor_actor,sup_init(_,_)).
public_runtime_support_goal(supervisor_actor,start_sub_supervisor(_,_)).
public_runtime_support_goal(server_actor,server_loop(_,_)).

public_runtime_support_goal(actor, Goal) :-
    callable(Goal),
    functor(Goal, Name, Arity),
    public_runtime_support_goal_pi(Name/Arity).

%  PTCP is trusted framework code. Its client goal is checked separately by
%  prepared_goal/3 when a '$call' message enters state s2. In particular, do
%  not ask library(sandbox) to unfold the mutually recursive lifecycle loop.
public_runtime_support_goal(toplevel_actors, Goal) :-
    callable(Goal),
    functor(Goal, ptcp, 3).

%  Statechart interpreter entry goals spawned by statechart_spawn/2.
%  They are framework code, not client code; the chart's own embedded
%  goals are sandbox-checked separately at execution (hook_check_chart_goal/2),
%  so exempting the entry goal here does not bypass any client-supplied goal.
public_runtime_support_goal(statechart_actor, Goal) :-
    callable(Goal),
    functor(Goal, Name, Arity),
    statechart_runtime_support_goal_pi(Name/Arity).

%  The predicate-generic worker wrappers are framework code.  Their enclosed
%  client goals have already been exposed to library(sandbox) by safe_meta.
public_runtime_support_goal(parallel, Goal) :-
    callable(Goal),
    functor(Goal, par_worker, 4).
public_runtime_support_goal(first_solution, Goal) :-
    callable(Goal),
    functor(Goal, first_worker, 4).

check_framework_spawn(_Profile,_,supervisor_actor,sup_init(Specs,_)) :- !,
    supervisor_actor:check_child_spec_guards(supervisor_actor,Specs).
check_framework_spawn(Profile,Module,server_actor,server_loop(Pred,_)) :- !,
    strip_module(Pred,Fallback,Closure),
    Closure=..Parts, append(Parts,[_,_,_,_],Full), Goal=..Full,
    (predicate_property(Module:Goal,defined)->Context=Module;Context=Fallback),
    sandbox_check_goal_in_module(Profile,Context,Goal).
check_framework_spawn(_,_,_,_).

public_runtime_support_goal_pi(remote_actor_proxy/3).
public_runtime_support_goal_pi(send_with_delay/3).

statechart_runtime_support_goal_pi(interpret/1).
statechart_runtime_support_goal_pi(interpret_text/1).
statechart_runtime_support_goal_pi(interpret_trace/2).
statechart_runtime_support_goal_pi(interpret_text_trace/2).


%!  sandbox_check_goal_with_source(+Profile, +GoalModule, +Goal, +SourceText) is det.
%
%   Validate source text and a goal in one isolated actor module so calls to
%   predicates defined by the provided source remain analyzable.
sandbox_check_goal_with_source(Profile, GoalModule, Goal, SourceText0) :-
    profile_check_source_text(Profile, GoalModule, SourceText0),
    profile_check_goal(Profile, Goal),
    text_to_string(SourceText0, SourceText),
    (   \+ sandbox_enabled
    ->  true
    ;   in_temporary_module(Module,
                            sandbox_prepare_module(Module),
                            (   validate_and_load_source_text(Profile, Module, SourceText, sandbox_source),
                                sandbox_check_goal_in_module(Profile, Module, Goal)
                            ))
    ).


%!  sandbox_check_goal_with_options(+Profile, +GoalModule, +Goal, +Options) is det.
%
%   Validate spawn source options and a spawn goal in one isolated actor
%   module.
sandbox_check_goal_with_options(Profile, GoalModule, Goal, Options) :-
    check_spawn_goal_options(Profile, GoalModule, Goal, Options),
    (   \+ sandbox_enabled
    ->  true
    ;   in_temporary_module(Module,
                            sandbox_prepare_module(Module),
                            (   validate_source_options(Profile, Module, GoalModule, Options),
                                sandbox_check_goal_in_module(Profile, Module, Goal)
                            ))
    ).


check_spawn_goal_options(Profile, GoalModule, Goal, Options) :-
    profile_check_spawn_options(Profile, Options),
    profile_check_source_options(Profile, GoalModule, Options),
    profile_check_goal(Profile, Goal),
    sandbox_check_spawn_options(Profile, Options).

% Match actual public children: copied source and shared DB, without inheriting
% the parent's private predicate implementations during temporary validation.
sandbox_prepare_public_module(Module, GoalModule) :-
    without_public_execution_context(
        isolation:prepare_actor_module(Module, GoalModule,
             [isolation_io(public_io),inherit_goal_module(false)])).

sandbox_prepare_module(Module) :-
    sandbox_prepare_module(Module, actor).

sandbox_prepare_module(Module, GoalModule) :-
    without_public_execution_context(
        prepare_actor_module(Module, GoalModule,
                             [isolation_io(public_io)])
    ).


validate_source_options(Profile, Module, GoalModule, Options) :-
    prepare_source_options(Profile, Module, GoalModule, Options, _Prepared).

sandbox_source_id(Index, SourceId) :-
    format(atom(SourceId), 'sandbox_source_~d', [Index]).

prepare_source_options(Profile, Module, GoalModule, Options0, Options) :-
    prepare_source_options(Profile, Module, GoalModule, Options0, Options, 1).

prepare_source_options(_, _, _, [], [], _).
prepare_source_options(Profile, Module, GoalModule, [Option0|Options0],
                       [Option|Options], Index0) :-
    (   materialize_source_option(GoalModule, Option0, Field, SourceText)
    ->  check_source_text_size(Field, SourceText),
        sandbox_source_id(Index0, SourceId),
        validate_and_load_source_text(Profile, Module, SourceText, SourceId),
        Option = src_text(SourceText),
        Index is Index0 + 1
    ;   reject_forbidden_spawn_option(Profile, Option0),
        Option = Option0,
        Index = Index0
    ),
    prepare_source_options(Profile, Module, GoalModule, Options0, Options, Index).

materialize_source_option(_, src_uri(URI), src_uri, SourceText) :-
    !,
    current_max_load_text_bytes(Limit),
    uri_to_source_limited(URI, Limit, SourceText).
materialize_source_option(GoalModule, Option0, Field, SourceText) :-
    source_option_field(Option0, Field),
    load_option_text(GoalModule, Option0, SourceText).

source_option_field(src_text(_), src_text).
source_option_field(src_list(_), src_list).
source_option_field(src_predicates(_), src_predicates).


validate_and_load_source_text(_Profile, _Module, SourceText0, _SourceId) :-
    text_to_string(SourceText0, SourceText),
    SourceText == "",
    !.
validate_and_load_source_text(Profile, Module, SourceText0, SourceId) :-
    text_to_string(SourceText0, SourceText),
    precheck_source_text(Profile, Module, SourceText),
    load_source_text_checked(Profile, SourceText, Module, SourceId).

%   Loading runs the source's directives.  The precheck above cannot see a
%   goal that a directive builds at run time (`:- G =.. L, call(G).`), so a
%   validation load must be as guarded as the real load in the actor:
%   whitelist mode loads with sandboxed(true); blacklist mode loads the
%   public-guard rewrite of the text under the public profile, so that
%   computed calls are checked when they run.

load_source_text_checked(Profile, SourceText0, Module, SourceId) :-
    % SWI treats a stream's source name as a file identity, independent of
    % the destination module. Keep logical labels stable within one module,
    % but distinct across overlapping temporary validation modules.
    format(atom(PrivateSourceId), '~w_~w', [Module, SourceId]),
    sandbox_mode(Mode),
    load_source_text_mode_options(Mode, ModeOptions),
    guarded_validation_text(Mode, Module, SourceText0, SourceText),
    append([ stream(Stream),
             module(Module),
             silent(true)
           ],
           ModeOptions,
           LoadOptions),
    with_validation_profile(Mode, Profile,
        isolation:failing_directives_as_errors(
            setup_call_cleanup(
                open_chars_stream(SourceText, Stream),
                load_files(Module:PrivateSourceId, LoadOptions),
                close(Stream)))).

load_source_text_mode_options(whitelist, [sandboxed(true)]) :-
    !.
load_source_text_mode_options(_, []).

guarded_validation_text(blacklist, Module, SourceText0, SourceText) :-
    !,
    public_goal_guard:rewrite_source_text(Module, SourceText0, SourceText).
guarded_validation_text(_, _, SourceText, SourceText).

:- meta_predicate with_validation_profile(+, +, 0).
with_validation_profile(blacklist, Profile, Goal) :-
    !,
    node_execution_context:with_public_execution_profile(Profile, Goal).
with_validation_profile(_, _, Goal) :-
    call(Goal).


precheck_source_text(Profile, Module, SourceText) :-
    setup_call_cleanup(
        open_string(SourceText, Stream),
        precheck_source_terms(Profile, Module, Stream),
        close(Stream)
    ).

precheck_source_terms(Profile, Module, Stream) :-
    text_double_quotes(TextMode),
    read_term(Stream, Term, [module(Module), double_quotes(TextMode)]),
    (   Term == end_of_file
    ->  true
    ;   precheck_source_term(Profile, Module, Term),
        precheck_source_terms(Profile, Module, Stream)
    ).

precheck_source_term(Profile, Module, (:- Directive)) :-
    !,
    reject_expansion_declaration(Directive),
    reject_forbidden_directive(Profile, Directive),
    reject_forbidden_directive_goal(Profile, Module, Directive).
precheck_source_term(Profile, Module, (Head :- Body)) :-
    !,
    reject_qualified_head(Head),
    reject_expansion_clause(Head),
    reject_forbidden_goal(Profile, Module, Body).
precheck_source_term(Profile, Module, Rule) :-
    Rule = (_Head --> _Body),
    !,
    dcg_translate_rule(Rule, Expanded),
    precheck_expanded_source_term(Profile, Module, Expanded).
precheck_source_term(_Profile, _Module, Fact) :-
    reject_qualified_head(Fact),
    reject_expansion_clause(Fact).


%!  reject_expansion_clause(+Head) is det.
%
%   Client source must not install term/goal expansion hooks. Such a hook
%   fires while the loader reads the rest of the client's own source, which
%   runs before the per-goal sandbox check and can rewrite a benign-looking
%   clause body into a forbidden call (Soundness item S2 / Semantic
%   Contracts D6c). The node reads client source with expansion otherwise
%   off and does DCG translation itself, so refusing these definitions
%   closes the only route by which client source adds a load-time hook.

reject_expansion_clause(Head) :-
    callable(Head),
    functor(Head, Name, Arity),
    expansion_predicate(Name, Arity),
    !,
    throw(error(permission_error(define, expansion_hook, Name/Arity),
                context(node_sandbox:reject_expansion_clause/1,
                        'client source may not define expansion hooks'))).
reject_expansion_clause(_).

%!  reject_expansion_declaration(+Directive) is det.
%
%   Reject a multifile/dynamic/discontiguous declaration that would attach a
%   client clause to an expansion hook, so the rejection above cannot be
%   bypassed by declaring the hook first.

reject_expansion_declaration(Directive) :-
    callable(Directive),
    functor(Directive, Decl, 1),
    memberchk(Decl, [multifile, dynamic, discontiguous]),
    arg(1, Directive, Spec),
    spec_names_expansion(Spec),
    !,
    throw(error(permission_error(define, expansion_hook, Decl),
                context(node_sandbox:reject_expansion_declaration/1,
                        'client source may not declare expansion hooks'))).
reject_expansion_declaration(_).

spec_names_expansion(Spec) :-
    nonvar(Spec),
    (   Spec = (A, B)
    ->  ( spec_names_expansion(A) ; spec_names_expansion(B) )
    ;   is_list(Spec)
    ->  ( member(S, Spec), spec_names_expansion(S) )
    ;   Spec = _Module:Inner
    ->  spec_names_expansion(Inner)
    ;   Spec = Name/Arity,
        expansion_predicate(Name, Arity)
    ).

expansion_predicate(term_expansion, 2).
expansion_predicate(goal_expansion, 2).
expansion_predicate(term_expansion, 4).
expansion_predicate(goal_expansion, 4).

precheck_expanded_source_term(_, _, []) :-
    !.
precheck_expanded_source_term(Profile, Module, [Term|Terms]) :-
    !,
    precheck_expanded_source_term(Profile, Module, Term),
    precheck_expanded_source_term(Profile, Module, Terms).
precheck_expanded_source_term(Profile, Module, Term) :-
    precheck_source_term(Profile, Module, Term).

reject_qualified_head(Head) :-
    (   Head = _:_ 
    ->  throw(error(permission_error(clause, sandboxed, Head),
                    context(node_sandbox:reject_qualified_head/1,
                            'module-qualified clause heads are not allowed in sandbox mode')))
    ;   callable(Head)
    ->  true
    ;   throw(error(type_error(callable, Head),
                    context(node_sandbox:reject_qualified_head/1,
                            'source term must be a fact or rule')))
    ).


reject_forbidden_spawn_option(_Profile, Option) :-
    nonvar(Option),
    Option = node(_),
    spawn_option_node_allowed(Option),
    !.
reject_forbidden_spawn_option(_Profile, Option) :-
    nonvar(Option),
    Option = node(_),
    !,
    throw(error(permission_error(option, sandboxed, Option),
                context(node_sandbox:reject_forbidden_spawn_option/2,
                        'spawn option is disabled in sandbox mode'))).
reject_forbidden_spawn_option(_, _).

spawn_option_node_allowed(node(NodeURL0)) :-
    spawn_option_node_origin_allowed(NodeURL0),
    !.

spawn_option_node_origin_allowed(NodeURL0) :-
    text_to_string(NodeURL0, NodeURL),
    uri_components(NodeURL, Components),
    uri_data(scheme, Components, Scheme0),
    nonvar(Scheme0),
    downcase_atom(Scheme0, Scheme),
    memberchk(Scheme, [http, https]),
    uri_data(authority, Components, Authority),
    nonvar(Authority),
    uri_authority_components(Authority, AuthorityComponents),
    uri_authority_data(host, AuthorityComponents, Host0),
    nonvar(Host0),
    downcase_atom(Host0, Host),
    memberchk(Host, [localhost, '127.0.0.1', '::1', '[::1]']).
spawn_option_node_origin_allowed(NodeURL0) :-
    current_node_value(load_uri_allowed_origins, Origins0),
    Origins0 \== unrestricted,
    catch(normalize_load_uri_allowed_origins(Origins0, AllowedOrigins), _, fail),
    catch(normalize_load_uri_allowed_origins([NodeURL0], [Origin]), _, fail),
    memberchk(Origin, AllowedOrigins).


reject_forbidden_directive(_Profile, Directive) :-
    sandbox_mode(Mode),
    sandbox_forbidden_directive(Mode, Directive, _Category),
    !,
    throw(error(permission_error(execute, sandboxed_directive, (:- Directive)),
                context(node_sandbox:reject_forbidden_directive/2,
                        'directive is disabled in sandbox mode'))).
reject_forbidden_directive(_, _).

%!  reject_forbidden_directive_goal(+Profile, +Module, +Directive) is det.
%
%   A goal directive runs while the source loads, so it must pass the same
%   goal policy as a clause body or a submitted query. Before this check a
%   directive was compared only with sandbox_forbidden_directive/3, so a
%   visitor could run, for example, `:- open(File, read, S)` through any
%   source option. Declarations keep their existing, separate checks.

reject_forbidden_directive_goal(_Profile, _Module, Directive) :-
    source_declaration_directive(Directive),
    !.
reject_forbidden_directive_goal(Profile, Module, Directive) :-
    catch(reject_forbidden_goal(Profile, Module, Directive),
          error(permission_error(_, _, _), _),
          throw(error(permission_error(execute, sandboxed_directive, (:- Directive)),
                      context(node_sandbox:reject_forbidden_directive_goal/3,
                              'directive calls a goal disabled in sandbox mode')))).

source_declaration_directive(Directive) :-
    callable(Directive),
    functor(Directive, Name, Arity),
    source_declaration(Name, Arity).

source_declaration(dynamic, 1).
source_declaration(discontiguous, 1).
source_declaration(multifile, 1).
source_declaration(op, 3).
source_declaration(char_conversion, 2).
source_declaration(set_prolog_flag, 2).

sandbox_forbidden_directive(_, use_module(_), module_loading).
sandbox_forbidden_directive(_, use_module(_, _), module_loading).
sandbox_forbidden_directive(_, ensure_loaded(_), module_loading).
sandbox_forbidden_directive(_, load_files(_), module_loading).
sandbox_forbidden_directive(_, load_files(_, _), module_loading).
sandbox_forbidden_directive(_, include(_), module_loading).
sandbox_forbidden_directive(_, consult(_), module_loading).
sandbox_forbidden_directive(_, reconsult(_), module_loading).
sandbox_forbidden_directive(_, initialization(_), startup_effects).
sandbox_forbidden_directive(_, initialization(_, _), startup_effects).
sandbox_forbidden_directive(_, module(_), module_state).
sandbox_forbidden_directive(_, module(_, _), module_state).
sandbox_forbidden_directive(_, redefine_system_predicate(_), runtime_override).
sandbox_forbidden_directive(blacklist, op(_, _, _), parser_state).
sandbox_forbidden_directive(blacklist, char_conversion(_, _), parser_state).
sandbox_forbidden_directive(blacklist, set_prolog_flag(_, _), runtime_state).

reject_forbidden_goal(Profile, Module, Goal) :-
    sandbox_mode(Mode),
    walk_goal(sandbox_check(Mode, Profile, Module), Goal).

sandbox_check(Mode, Profile, Module, Goal) :-
    (   Goal = (QM:Inner),
        atom(QM)
    ->  % Qualified goal — dispatch on module, then on inner goal functor
        (   QM == actor,
            sandbox_check_actor_(Inner, Profile, Module)
        ->  true
        ;   QM == node
        ->  reject_forbidden_qualified_goal(Profile, QM, Inner),
            reject_forbidden_goal(Profile, QM, Inner)
        ;   Mode == blacklist,
            QM == Module,
            \+ sub_atom(QM,0,5,_,'node_')
        ->  reject_forbidden_goal(Profile, QM, Inner)
        ;   Mode == blacklist
        ->  throw(error(permission_error(call, sandboxed, QM:Inner),
                        context(node_sandbox:reject_forbidden_goal/3,
                                'module-qualified goal is disabled in blacklist sandbox mode')))
        ;   reject_forbidden_qualified_goal(Profile, QM, Inner),
            reject_forbidden_goal(Profile, QM, Inner)
        )
    ;   % Qualified meta-calls must not re-enter private node predicates via
        % an unqualified closure (for example node:call(cache(...))).
        (Mode==blacklist,Module==node
        ->reject_forbidden_qualified_goal(Profile,node,Goal);true),
        reject_code_running_output(Goal),
        (   sandbox_check_unqualified_(Mode, Goal, Profile, Module)
        ->  true
        ;   sandbox_forbidden_goal(Mode, Module, Goal, Category)
        ->  throw_forbidden_goal(Goal, Category)
        ;   true
        )
    ).

sandbox_enforce_goal(whitelist, Module, Goal) :-
    (   sandbox_public_goal(Goal)
    ->  true
    ;   sandbox:safe_goal(Module:Goal)
    ).
%  Blacklist mode is a curated DENYLIST, not an allowlist.  reject_forbidden_goal/3
%  (run before this) walks the goal and throws on any blacklisted_goal_pattern/2 --
%  process execution, filesystem, network, native-code loading, etc.  It does NOT
%  run safe_goal, because the isotope/relation/actor profiles intentionally allow
%  runtime-bound assert/format/call/shared-DB that safe_goal cannot clear
%  statically (flooring on safe_goal broke those profiles wholesale).
%
%  Runtime goals reached through guarded call/N and declared meta-predicate
%  callbacks are checked when invoked by public_goal_guard. This remains a
%  curated denylist, not a complete security boundary: host code that invokes
%  an undeclared goal argument, or other unmediated reflective paths, still
%  requires scrutiny. Whitelist mode and host containment remain necessary
%  for the stronger public-node isolation claim.
sandbox_enforce_goal(blacklist, _Module, _Goal).
sandbox_enforce_goal(off, _Module, _Goal).

%!  sandbox_check_actor_(+Goal, +Profile, +Module) is semidet.
%
%   Handle actor-qualified goals. Goal is first for first-argument
%   indexing. No catch-all — fails for unrecognized actor goals,
%   falling back to the generic qualified-goal handler.

sandbox_check_actor_(receive(Clauses), Profile, Module) :-
    reject_receive_clauses(Profile, Module, Clauses).
sandbox_check_actor_(receive(Clauses, Options), Profile, Module) :-
    reject_receive_clauses(Profile, Module, Clauses),
    reject_receive_options(Profile, Module, Options).
sandbox_check_actor_(spawn(Goal), Profile, Module) :-
    sandbox_check_goal_in_module(Profile, Module, Goal).
sandbox_check_actor_(spawn(Goal, _Pid), Profile, Module) :-
    sandbox_check_goal_in_module(Profile, Module, Goal).
sandbox_check_actor_(spawn(Goal, _Pid, Options), Profile, Module) :-
    reject_nested_spawn_goal(Profile, Module, Goal, Options).
sandbox_check_actor_(supervisor_spawn(ChildSpecs, _Pid), Profile, Module) :-
    precheck_supervisor_child_specs(Profile, Module, ChildSpecs).
sandbox_check_actor_(supervisor_spawn(ChildSpecs, _Pid, _Options), Profile, Module) :-
    precheck_supervisor_child_specs(Profile, Module, ChildSpecs).
sandbox_check_actor_(supervisor_spawn_child(_Sup, ChildSpec, _Reply), Profile, Module) :-
    precheck_supervisor_child_specs(Profile, Module, [ChildSpec]).
sandbox_check_actor_(with_io_target(_Target, Goal), Profile, Module) :-
    reject_forbidden_goal(Profile, Module, Goal).

%!  sandbox_check_unqualified_(+Goal, +Profile, +Module) is semidet.
%
%   Handle unqualified goals. Goal is first for first-argument
%   indexing. No catch-all — fails for non-structural goals,
%   falling back to the forbidden_plain_goal check.

sandbox_check_unqualified_(blacklist, clause(Head, Body), _Profile, Module) :-
    allow_application_clause_goal(Module, Head, Body).
sandbox_check_unqualified_(blacklist, format(Sink, _Format, _Args), _Profile, _Module) :-
    format_memory_sink(Sink).      % format and arguments: reject_code_running_output/1
sandbox_check_unqualified_(blacklist, assert(Clause), Profile, Module) :-
    precheck_dynamic_clause_term(Profile, Module, Clause).
sandbox_check_unqualified_(blacklist, assert(Clause, _Ref), Profile, Module) :-
    precheck_dynamic_clause_term(Profile, Module, Clause).
sandbox_check_unqualified_(blacklist, asserta(Clause), Profile, Module) :-
    precheck_dynamic_clause_term(Profile, Module, Clause).
sandbox_check_unqualified_(blacklist, asserta(Clause, _Ref), Profile, Module) :-
    precheck_dynamic_clause_term(Profile, Module, Clause).
sandbox_check_unqualified_(blacklist, assertz(Clause), Profile, Module) :-
    precheck_dynamic_clause_term(Profile, Module, Clause).
sandbox_check_unqualified_(blacklist, assertz(Clause, _Ref), Profile, Module) :-
    precheck_dynamic_clause_term(Profile, Module, Clause).
sandbox_check_unqualified_(blacklist, time(Goal), Profile, Module) :-
    allow_time_goal(Profile, Module, Goal).
sandbox_check_unqualified_(_, receive(Clauses), Profile, Module) :-
    reject_receive_clauses(Profile, Module, Clauses).
sandbox_check_unqualified_(_, receive(Clauses, Options), Profile, Module) :-
    reject_receive_clauses(Profile, Module, Clauses),
    reject_receive_options(Profile, Module, Options).
sandbox_check_unqualified_(_, spawn(Goal), Profile, Module) :-
    sandbox_check_goal_in_module(Profile, Module, Goal).
sandbox_check_unqualified_(_, spawn(Goal, _Pid), Profile, Module) :-
    sandbox_check_goal_in_module(Profile, Module, Goal).
sandbox_check_unqualified_(_, spawn(Goal, _Pid, Options), Profile, Module) :-
    reject_nested_spawn_goal(Profile, Module, Goal, Options).
sandbox_check_unqualified_(_, supervisor_spawn(ChildSpecs, _Pid), Profile, Module) :-
    precheck_supervisor_child_specs(Profile, Module, ChildSpecs).
sandbox_check_unqualified_(_, supervisor_spawn(ChildSpecs, _Pid, _Options), Profile, Module) :-
    precheck_supervisor_child_specs(Profile, Module, ChildSpecs).
sandbox_check_unqualified_(_, supervisor_spawn_child(_Sup, ChildSpec, _Reply), Profile, Module) :-
    precheck_supervisor_child_specs(Profile, Module, [ChildSpec]).
sandbox_check_unqualified_(_, toplevel_call(_Pid, Goal), Profile, Module) :-
    reject_forbidden_goal(Profile, Module, Goal).
sandbox_check_unqualified_(_, toplevel_call(_Pid, Goal, Options), Profile, Module) :-
    reject_forbidden_goal(Profile, Module, Goal),
    reject_toplevel_call_options(Profile, Options).
sandbox_check_unqualified_(_, toplevel_call_synch(_Pid, Goal, _Answer), Profile, Module) :-
    reject_forbidden_goal(Profile, Module, Goal).
sandbox_check_unqualified_(_, toplevel_call_synch(_Pid, Goal, _Answer, Options0), Profile, Module) :-
    reject_forbidden_goal(Profile, Module, Goal),
    synchronous_options_module(Options0, Module, Caller, Options),
    reject_receive_options(Profile, Caller, Options).
sandbox_check_unqualified_(_, toplevel_next_synch(_Pid, _Answer, Options0), Profile, Module) :-
    synchronous_options_module(Options0, Module, Caller, Options),
    reject_receive_options(Profile, Caller, Options).
sandbox_check_unqualified_(_, with_io_target(_Target, Goal), Profile, Module) :-
    reject_forbidden_goal(Profile, Module, Goal).

synchronous_options_module(Options0, Default, Module, Options) :-
    (   nonvar(Options0), Options0 = M:List, atom(M)
    ->  Module = M, Options = List
    ;   Module = Default, Options = Options0
    ).

sandbox_public_goal(toplevel_spawn(_)).
sandbox_public_goal(toplevel_spawn(_, _)).
sandbox_public_goal(toplevel_call(_, _)).
sandbox_public_goal(toplevel_call(_, _, _)).
sandbox_public_goal(toplevel_next(_)).
sandbox_public_goal(toplevel_next(_, _)).
sandbox_public_goal(toplevel_stop(_)).
sandbox_public_goal(toplevel_halt(_)).
sandbox_public_goal(toplevel_halt(_, _)).
sandbox_public_goal(toplevel_abort(_)).
sandbox_public_goal(supervisor_spawn(_, _)).
sandbox_public_goal(supervisor_spawn(_, _, _)).
sandbox_public_goal(supervisor_spawn_child(_, _, _)).

forbidden_plain_goal(consult(_)).
forbidden_plain_goal(reconsult(_)).
forbidden_plain_goal(ensure_loaded(_)).
forbidden_plain_goal(load_files(_)).
forbidden_plain_goal(load_files(_, _)).
forbidden_plain_goal(use_module(_)).
forbidden_plain_goal(use_module(_, _)).

sandbox_forbidden_goal(_Mode, _Module, Goal, module_loading) :-
    forbidden_plain_goal(Goal),
    !.
sandbox_forbidden_goal(_Mode, Module, Goal, deferred_execution) :-
    deferred_goal(Goal),
    \+ program_predicate(Module, Goal),
    !.
sandbox_forbidden_goal(blacklist, Module, Goal, Category) :-
    blacklisted_goal_in_context(Module, Goal, Category),
    !.

throw_forbidden_goal(Goal, Category) :-
    throw(error(permission_error(call, sandboxed, Goal),
                context(node_sandbox:reject_forbidden_goal/3,
                        Category))).

blacklisted_goal_in_context(Module, Goal, Category) :-
    blacklisted_goal_pattern(Goal, Category),
    \+ actor_io_wrapper(Category, Module, Goal),
    \+ goal_shadowed_by_local_predicate(Module, Goal).

% Only the six blacklisted signatures routed through the static template
% qualify. Explicit system calls and unrelated imports stay restricted.
actor_io_wrapper(iso_stream_io, Module, Goal) :-
    atom(Module),
    predicate_property(Module:Goal, imported_from(actor_io_template)),
    functor(Goal, Name, Arity),
    memberchk(Name/Arity, [read/1, write/1, writeq/1, write_canonical/1,
                           write_term/2, format/3]).

%  Goals that keep a goal to run later, in another thread or outside the
%  public goal guard: event listeners (run by whoever broadcasts, such as
%  the HTTP server on every request), thread start and exit hooks, halt
%  hooks, signal handlers and engines. The guard does not see the kept goal
%  when it runs, so these are refused in every sandbox mode: whitelist mode
%  cannot rely on library(sandbox), whose safe_goal/1 accepts listen/2,3
%  with any goal. Broadcasting is refused too, since it runs the node's own
%  listeners with terms of the caller's choosing.
deferred_goal(listen(_, _)).
deferred_goal(listen(_, _, _)).
deferred_goal(unlisten(_)).
deferred_goal(unlisten(_, _)).
deferred_goal(unlisten(_, _, _)).
deferred_goal(listening(_, _, _)).
deferred_goal(broadcast(_)).
deferred_goal(broadcast_request(_)).
deferred_goal(prolog_listen(_, _)).
deferred_goal(prolog_listen(_, _, _)).
deferred_goal(prolog_unlisten(_, _)).
deferred_goal(thread_at_exit(_)).
deferred_goal(at_halt(_)).
deferred_goal(cancel_halt(_)).
deferred_goal(on_signal(_, _, _)).
deferred_goal(engine_create(_, _, _)).
deferred_goal(engine_create(_, _, _, _)).

%  A program's own predicate of that name, such as an actor's listen/2, is
%  not affected; a library's or the system's always is (broadcast:listen/2).
program_predicate(Module, Goal) :-
    atom(Module),
    \+ module_property(Module, class(system)),
    \+ module_property(Module, class(library)),
    goal_shadowed_by_local_predicate(Module, Goal).

goal_shadowed_by_local_predicate(Module, Goal) :-
    atom(Module),
    callable(Goal),
    functor(Goal, Name, Arity),
    current_predicate(Module:Name/Arity),
    functor(Head, Name, Arity),
    \+ predicate_property(Module:Head, imported_from(_)).

blacklisted_goal_pattern(open(_, _, _), iso_stream_io).
blacklisted_goal_pattern(open(_, _, _, _), iso_stream_io).
blacklisted_goal_pattern(close(_), iso_stream_io).
blacklisted_goal_pattern(close(_, _), iso_stream_io).
blacklisted_goal_pattern(current_input(_), iso_stream_io).
blacklisted_goal_pattern(current_output(_), iso_stream_io).
blacklisted_goal_pattern(set_input(_), iso_stream_io).
blacklisted_goal_pattern(set_output(_), iso_stream_io).
blacklisted_goal_pattern(at_end_of_stream, iso_stream_io).
blacklisted_goal_pattern(at_end_of_stream(_), iso_stream_io).
blacklisted_goal_pattern(stream_property(_, _), iso_stream_io).
blacklisted_goal_pattern(set_stream_position(_, _), iso_stream_io).
blacklisted_goal_pattern(flush_output, iso_stream_io).
blacklisted_goal_pattern(flush_output(_), iso_stream_io).
blacklisted_goal_pattern(get_byte(_), iso_stream_io).
blacklisted_goal_pattern(get_byte(_, _), iso_stream_io).
blacklisted_goal_pattern(get_char(_), iso_stream_io).
blacklisted_goal_pattern(get_char(_, _), iso_stream_io).
blacklisted_goal_pattern(get_code(_), iso_stream_io).
blacklisted_goal_pattern(get_code(_, _), iso_stream_io).
blacklisted_goal_pattern(peek_byte(_), iso_stream_io).
blacklisted_goal_pattern(peek_byte(_, _), iso_stream_io).
blacklisted_goal_pattern(peek_char(_), iso_stream_io).
blacklisted_goal_pattern(peek_char(_, _), iso_stream_io).
blacklisted_goal_pattern(peek_code(_), iso_stream_io).
blacklisted_goal_pattern(peek_code(_, _), iso_stream_io).
blacklisted_goal_pattern(put_byte(_), iso_stream_io).
blacklisted_goal_pattern(put_byte(_, _), iso_stream_io).
blacklisted_goal_pattern(put_char(_), iso_stream_io).
blacklisted_goal_pattern(put_char(_, _), iso_stream_io).
blacklisted_goal_pattern(put_code(_), iso_stream_io).
blacklisted_goal_pattern(put_code(_, _), iso_stream_io).
blacklisted_goal_pattern(read(_), iso_stream_io).
blacklisted_goal_pattern(read(_, _), iso_stream_io).
blacklisted_goal_pattern(read_term(_, _), iso_stream_io).
blacklisted_goal_pattern(read_term(_, _, _), iso_stream_io).
blacklisted_goal_pattern(write(_), iso_stream_io).
blacklisted_goal_pattern(write(_, _), iso_stream_io).
blacklisted_goal_pattern(nl(_), iso_stream_io).
blacklisted_goal_pattern(writeln(_, _), iso_stream_io).
blacklisted_goal_pattern(print(_, _), iso_stream_io).
blacklisted_goal_pattern(writeq(_), iso_stream_io).
blacklisted_goal_pattern(writeq(_, _), iso_stream_io).
blacklisted_goal_pattern(write_canonical(_), iso_stream_io).
blacklisted_goal_pattern(write_canonical(_, _), iso_stream_io).
blacklisted_goal_pattern(write_term(_, _), iso_stream_io).
blacklisted_goal_pattern(write_term(_, _, _), iso_stream_io).
blacklisted_goal_pattern(format(_, _, _), iso_stream_io).
blacklisted_goal_pattern(current_predicate(_), runtime_reflection).
blacklisted_goal_pattern(predicate_property(_, _), runtime_reflection).
blacklisted_goal_pattern(current_prolog_flag(_, _), runtime_reflection).
blacklisted_goal_pattern(current_op(_, _, _), runtime_reflection).
blacklisted_goal_pattern(current_char_conversion(_, _), runtime_reflection).
blacklisted_goal_pattern(set_prolog_flag(_, _), runtime_state).
%  create_prolog_flag/3 also gives an existing writable flag a new value.
blacklisted_goal_pattern(create_prolog_flag(_, _, _), runtime_state).
blacklisted_goal_pattern(char_conversion(_, _), parser_state).
blacklisted_goal_pattern(op(_, _, _), parser_state).
blacklisted_goal_pattern(halt, runtime_state).
blacklisted_goal_pattern(halt(_), runtime_state).
%  format_predicate/2 installs a format directive for the whole process.
blacklisted_goal_pattern(format_predicate(_, _), runtime_state).
blacklisted_goal_pattern(nb_setval(_, _), stateful_term_storage).
blacklisted_goal_pattern(b_setval(_, _), stateful_term_storage).
blacklisted_goal_pattern(nb_getval(_, _), stateful_term_storage).
blacklisted_goal_pattern(b_getval(_, _), stateful_term_storage).
blacklisted_goal_pattern(shell, shell_commands).
blacklisted_goal_pattern(shell(_), shell_commands).
blacklisted_goal_pattern(shell(_, _), shell_commands).
blacklisted_goal_pattern(cd, shell_commands).
blacklisted_goal_pattern(cd(_), shell_commands).
blacklisted_goal_pattern(pushd, shell_commands).
blacklisted_goal_pattern(pushd(_), shell_commands).
blacklisted_goal_pattern(popd, shell_commands).
blacklisted_goal_pattern(dirs, shell_commands).
blacklisted_goal_pattern(pwd, shell_commands).
blacklisted_goal_pattern(ls, shell_commands).
blacklisted_goal_pattern(ls(_), shell_commands).
blacklisted_goal_pattern(mv(_, _), shell_commands).
blacklisted_goal_pattern(rm(_), shell_commands).
blacklisted_goal_pattern(file_style(_, _), shell_commands).
blacklisted_goal_pattern(message_queue_create(_, _), iso_threads).
blacklisted_goal_pattern(message_queue_destroy(_), iso_threads).
blacklisted_goal_pattern(message_queue_property(_, _), iso_threads).
blacklisted_goal_pattern(mutex_create(_, _), iso_threads).
blacklisted_goal_pattern(mutex_destroy(_), iso_threads).
blacklisted_goal_pattern(mutex_lock(_), iso_threads).
blacklisted_goal_pattern(mutex_property(_, _), iso_threads).
blacklisted_goal_pattern(mutex_trylock(_), iso_threads).
blacklisted_goal_pattern(mutex_unlock(_), iso_threads).
blacklisted_goal_pattern(thread_create(_, _, _), iso_threads).
blacklisted_goal_pattern(thread_detach(_), iso_threads).
blacklisted_goal_pattern(thread_get_message(_), iso_threads).
blacklisted_goal_pattern(thread_get_message(_, _), iso_threads).
blacklisted_goal_pattern(thread_get_message(_, _, _), iso_threads).
blacklisted_goal_pattern(thread_peek_message(_), iso_threads).
blacklisted_goal_pattern(thread_peek_message(_, _), iso_threads).
blacklisted_goal_pattern(thread_property(_, _), iso_threads).
blacklisted_goal_pattern(thread_self(_), iso_threads).
blacklisted_goal_pattern(thread_send_message(_, _), iso_threads).
blacklisted_goal_pattern(thread_signal(_, _), iso_threads).
blacklisted_goal_pattern(with_mutex(_, _), iso_threads).

%  --- Sandbox-escape families (close the blacklist-mode RCE/file/network holes) ---
%  None of these are needed by the public profiles' runtime-bound assert/format/
%  call/shared-DB operations, so denying them does not regress those features.
%  (A goal CONSTRUCTED at runtime and run via call/1 still bypasses this static
%  check -- see the note on sandbox_enforce_goal/3.)

%  Process execution -> arbitrary command execution.
blacklisted_goal_pattern(process_create(_, _), process_execution).
blacklisted_goal_pattern(process_create(_, _, _), process_execution).
blacklisted_goal_pattern(process_kill(_), process_execution).
blacklisted_goal_pattern(process_kill(_, _), process_execution).

%  Filesystem read/write/enumerate/metadata.
blacklisted_goal_pattern(read_file_to_string(_, _, _), filesystem).
blacklisted_goal_pattern(read_file_to_terms(_, _, _), filesystem).
blacklisted_goal_pattern(read_file_to_codes(_, _, _), filesystem).
blacklisted_goal_pattern(see(_), filesystem).
blacklisted_goal_pattern(tell(_), filesystem).
blacklisted_goal_pattern(delete_file(_), filesystem).
blacklisted_goal_pattern(rename_file(_, _), filesystem).
blacklisted_goal_pattern(delete_directory(_), filesystem).
blacklisted_goal_pattern(make_directory(_), filesystem).
blacklisted_goal_pattern(make_directory_path(_), filesystem).
blacklisted_goal_pattern(directory_files(_, _), filesystem).
blacklisted_goal_pattern(working_directory(_, _), filesystem).
blacklisted_goal_pattern(tmp_file(_, _), filesystem).
blacklisted_goal_pattern(tmp_file_stream(_, _, _), filesystem).
blacklisted_goal_pattern(tmp_file_stream(_, _, _, _), filesystem).
blacklisted_goal_pattern(exists_file(_), filesystem).
blacklisted_goal_pattern(exists_directory(_), filesystem).
blacklisted_goal_pattern(access_file(_, _), filesystem).
blacklisted_goal_pattern(read_link(_, _, _), filesystem).

%  Environment.
blacklisted_goal_pattern(setenv(_, _), environment).
blacklisted_goal_pattern(unsetenv(_), environment).
blacklisted_goal_pattern(getenv(_, _), environment).

%  Network egress / SSRF.
blacklisted_goal_pattern(http_open(_, _), network).
blacklisted_goal_pattern(http_open(_, _, _), network).
blacklisted_goal_pattern(http_get(_, _, _), network).
blacklisted_goal_pattern(http_post(_, _, _, _), network).
blacklisted_goal_pattern(tcp_socket(_), network).
blacklisted_goal_pattern(tcp_connect(_, _), network).
blacklisted_goal_pattern(tcp_connect(_, _, _), network).
blacklisted_goal_pattern(tcp_connect(_, _, _, _), network).
blacklisted_goal_pattern(tcp_bind(_, _), network).
blacklisted_goal_pattern(tcp_listen(_, _), network).
blacklisted_goal_pattern(tcp_accept(_, _, _), network).
blacklisted_goal_pattern(udp_socket(_), network).
blacklisted_goal_pattern(unix_domain_socket(_), network).

%  Native code / image loading.
blacklisted_goal_pattern(load_foreign_library(_), foreign_code).
blacklisted_goal_pattern(load_foreign_library(_, _), foreign_code).
blacklisted_goal_pattern(use_foreign_library(_), foreign_code).
blacklisted_goal_pattern(use_foreign_library(_, _), foreign_code).
blacklisted_goal_pattern(open_shared_object(_, _), foreign_code).
blacklisted_goal_pattern(open_shared_object(_, _, _), foreign_code).
blacklisted_goal_pattern(qsave_program(_), foreign_code).
blacklisted_goal_pattern(qsave_program(_, _), foreign_code).

precheck_dynamic_clause_term(Profile, Module, Clause) :-
    precheck_source_term(Profile, Module, Clause).

allow_time_goal(Profile, Module, Goal) :-
    sandbox_check_goal_in_module(Profile, Module, Goal).

format_memory_sink(atom(_)).
format_memory_sink(string(_)).
format_memory_sink(codes(_)).
format_memory_sink(chars(_)).

%!  reject_code_running_output(+Goal) is det.
%
%   Throws if Goal is an output call whose format string or write options
%   could run a goal: the `~@` directive, or `portray_goal(G)` reached
%   through `~W` or a write-option list (see format_guard).  Runs in every
%   sandbox mode: library(sandbox) in older SWI-Prolog releases does not
%   inspect `~W` options.
%
%   The checks are lenient (unbound parts pass) only where the actor I/O
%   template and generated prelude repeat them strictly at run time:
%   format/1,2,3, write_term/2 and print_message/2.  The remaining
%   predicates have no run-time wrapper, so their checks are strict.

reject_code_running_output(Goal) :-
    (   output_goal_check(Goal, Check)
    ->  call(Check)
    ;   true
    ).

output_goal_check(format(Format), check_format(Format, [], lenient)).
output_goal_check(format(Format, Args), check_format(Format, Args, lenient)).
output_goal_check(format(_, Format, Args), check_format(Format, Args, lenient)).
output_goal_check(write_term(_, Options), check_write_options(Options, lenient)).
output_goal_check(print_message(_, Message), check_message(Message, lenient)).
output_goal_check(write_term(_, _, Options), check_write_options(Options, strict)).
output_goal_check(write_length(_, _, Options), check_write_options(Options, strict)).
output_goal_check(sformat(_, Format), check_format(Format, [], strict)).
output_goal_check(sformat(_, Format, Args), check_format(Format, Args, strict)).
output_goal_check(debug(_, Format, Args), check_format(Format, Args, strict)).
output_goal_check(message_to_codes(Message, _, _), check_message(Message, strict)).
output_goal_check(print_message_lines(_, Prefix, Lines),
                  ( check_message_prefix(Prefix), check_message_lines(Lines, strict) )).

check_message_prefix(Prefix) :-
    (   nonvar(Prefix),
        Prefix = kind(_)
    ->  true
    ;   check_format(Prefix, [], strict)
    ).

%!  reject_format_call_specifier(+Format) is det.
%
%   Throws a permission error if Format contains the ~@ specifier.  Kept
%   for callers that check a format string on its own.

reject_format_call_specifier(Format) :-
    check_format(Format, [], lenient).

allow_application_clause_goal(_Module, Head0, Body) :-
    (   nonvar(Head0),
        Head0 = _:_
    ->  throw(error(permission_error(call, sandboxed, clause(Head0, Body)),
                    context(node_sandbox:reject_forbidden_goal/3,
                            'module-qualified clause/2 heads are disabled in blacklist sandbox mode')))
    ;   true
    ).

reject_forbidden_qualified_goal(Profile, node, Goal) :-
    builtin_goal_policy(Goal, Family, _RequiredProfile),
    !,
    (   builtin_family_enabled(Profile, Family)
    ->  true
    ;   throw(error(permission_error(call, sandboxed, node:Goal),
                    context(node_sandbox:reject_forbidden_goal/2,
                            'predicate not available in the current profile')))
    ).
% `node:` is a public API alias, not access to controller/cache internals.
% Ordinary system/library calls remain checked by the same blacklist walker.
reject_forbidden_qualified_goal(_,node,Goal) :-
    (predicate_property(system:Goal,built_in)
    ;predicate_property(node:Goal,imported_from(Library)),
     memberchk(Library,[lists,apply,aggregate])), !.
reject_forbidden_qualified_goal(_,node,Goal) :- !,
    throw(error(permission_error(call,sandboxed,node:Goal),
                context(node_sandbox:reject_forbidden_goal/2,'private controller predicate'))).
reject_forbidden_qualified_goal(_,supervisor_actor,Goal) :-
    callable(Goal),functor(Goal,Name,Arity),
    \+memberchk(Name/Arity,[supervisor_spawn/2,supervisor_spawn/3,supervisor_spawn_child/3,
       supervisor_terminate_child/3,supervisor_delete_child/3,supervisor_respawn_child/3,
       supervisor_which_children/2,supervisor_count_children/2,supervisor_halt/1,supervisor_stop/1]), !,
    throw(error(permission_error(call,sandboxed,supervisor_actor:Goal),private_framework_entry)).
reject_forbidden_qualified_goal(_,server_actor,server_loop(Pred,State)) :- !,
    throw(error(permission_error(call,sandboxed,server_actor:server_loop(Pred,State)),private_framework_entry)).
reject_forbidden_qualified_goal(_,control_guard,Goal) :- !,
    throw(error(permission_error(call,sandboxed,control_guard:Goal),
                context(node_sandbox:reject_forbidden_goal/3,
                        'private runtime control bridge'))).
reject_forbidden_qualified_goal(_, _, _).

reject_nested_spawn_goal(Profile, GoalModule, Goal, Options) :-
    % Use the same schema as native spawn/3, including recognised framework
    % metadata; the existing policy checks still decide authorisation.
    ( ground(Options) -> validate_spawn_options(Options, runtime) ; true ),
    (   is_list(Options), \+ ground(Options), has_source_like_option(Options)
    ->  reject_deferred_nested_spawn_options(Profile, Options),
        % Source definitions may be unknown here. Keep known goal checks and
        % defer only missing procedures supplied by the pending source. The
        % runtime spawn hook checks the loaded goal in both modes.
        catch(sandbox_check_goal_in_module(Profile, GoalModule, Goal),
              error(existence_error(procedure,_),_), true)
    ;   has_deferred_nested_source_option(Options)
    ->  reject_deferred_nested_spawn_options(Profile, Options),
        % Inspect every known leaf even when a copied helper is unavailable.
        % The runtime hook validates the actual loaded source before spawning.
        reject_forbidden_goal(Profile, GoalModule, Goal),
        sandbox_mode(Mode),
        walk_goal(check_deferred_source_leaf(Mode,GoalModule), Goal)
    ;   has_source_like_option(Options)
    ->  sandbox_check_goal_with_options(Profile, GoalModule, Goal, Options)
    ;   sandbox_check_spawn_options(Profile, Options),
        sandbox_check_goal_in_module(Profile, GoalModule, Goal)
    ).

check_deferred_source_leaf(Mode, Module, Goal) :-
    catch(sandbox_enforce_goal(Mode, Module, Goal),
          error(existence_error(procedure,_),_), true).

has_source_like_option(Options) :-
    is_list(Options),
    member(Option, Options),
    nonvar(Option),
    source_option_like(Option),
    !.

has_deferred_nested_source_option(Options) :-
    is_list(Options),
    member(Option, Options),
    nonvar(Option),
    deferred_nested_source_option(Option),
    !.

%!  deferred_nested_source_option(+Option) is semidet.
%
%   True when a nested spawn option must not be materialized during
%   static source pre-checking.  src_predicates/1 is always deferred
%   because the predicates it references may be defined in the same
%   source text being loaded (chicken-and-egg).  Other source-like
%   options are deferred only when they are non-ground (contain
%   variables), since their content is not yet known.  Runtime spawn
%   validates src_predicates source through sandbox_prepare_public_spawn.
deferred_nested_source_option(src_predicates(_)) :- !.
deferred_nested_source_option(Option) :-
    source_option_like(Option),
    \+ ground(Option).

reject_deferred_nested_spawn_options(Profile, Options) :-
    forall(
        member(Option, Options),
        reject_deferred_nested_spawn_option(Profile, Option)
    ).

reject_deferred_nested_spawn_option(_Profile, Option) :-
    \+ ground(Option), !.
reject_deferred_nested_spawn_option(_Profile, Option) :-
    source_option_like(Option),
    !.
reject_deferred_nested_spawn_option(Profile, Option) :-
    reject_forbidden_spawn_option(Profile, Option).

source_option_like(src_text(_)).
source_option_like(src_list(_)).
source_option_like(src_predicates(_)).
source_option_like(src_uri(_)).

reject_toplevel_call_options(Profile, Options) :-
    is_list(Options),
    !,
    forall(member(Option, Options),
           reject_toplevel_call_option(Profile, Option)).
reject_toplevel_call_options(_, _).

reject_toplevel_call_option(Profile, src_text(SourceText)) :-
    !,
    sandbox_check_source_text(Profile, actor, SourceText).
reject_toplevel_call_option(Profile, src_list(Terms)) :-
    !,
    sandbox_check_source_options(Profile, actor, [src_list(Terms)]).
reject_toplevel_call_option(Profile, src_uri(URI)) :-
    !,
    sandbox_check_source_options(Profile, actor, [src_uri(URI)]).
reject_toplevel_call_option(Profile, src_predicates(PIs)) :-
    !,
    sandbox_check_source_options(Profile, actor, [src_predicates(PIs)]).
reject_toplevel_call_option(_, _).

reject_receive_options(Profile, Module, Options) :-
    is_list(Options),
    !,
    forall(member(Option, Options),
           reject_receive_option(Profile, Module, Option)).
reject_receive_options(_, _, _).

reject_receive_option(Profile, Module, on_timeout(Goal)) :-
    !,
    reject_forbidden_goal(Profile, Module, Goal).
reject_receive_option(_, _, _).

reject_receive_clauses(Profile, _CurrentModule, Module:{Clauses}) :-
    atom(Module),
    !,
    reject_receive_clauses(Profile, Module, Clauses).
reject_receive_clauses(Profile, Module, Clauses) :-
    reject_receive_clauses_1(Profile, Module, Clauses).

reject_receive_clauses_1(Profile, Module, (Clause ; Clauses)) :-
    !,
    reject_receive_clauses_1(Profile, Module, Clause),
    reject_receive_clauses_1(Profile, Module, Clauses).
reject_receive_clauses_1(Profile, Module, (Head -> Body)) :-
    !,
    reject_receive_head(Profile, Module, Head),
    reject_forbidden_goal(Profile, Module, Body).
reject_receive_clauses_1(_, _, _).

reject_receive_head(Profile, Module, if(_Pattern, Guard)) :-
    !,
    reject_forbidden_goal(Profile, Module, Guard).
reject_receive_head(_, _, _).


receive_meta_calls(Clauses, Options, Calls) :-
    receive_clause_calls(Clauses, ClauseCalls),
    receive_option_calls(Options, OptionCalls),
    append(ClauseCalls, OptionCalls, Calls).

receive_clause_calls(Module:{Clauses}, Calls) :-
    atom(Module),
    !,
    receive_clause_calls(Clauses, Calls).
receive_clause_calls((Clause ; Clauses), Calls) :-
    !,
    receive_clause_calls(Clause, Calls0),
    receive_clause_calls(Clauses, Calls1),
    append(Calls0, Calls1, Calls).
receive_clause_calls((Head -> Body), Calls) :-
    !,
    receive_head_calls(Head, GuardCalls),
    append(GuardCalls, [Body], Calls).
receive_clause_calls(_, []).

receive_head_calls(if(_Pattern, Guard), [Guard]) :-
    !.
receive_head_calls(_, []).

receive_option_calls(Options, Calls) :-
    is_list(Options),
    !,
    findall(Goal,
            member(on_timeout(Goal), Options),
            Calls).
receive_option_calls(_, []).


%!  supervisor_child_meta_calls(+DefaultModule, +ChildSpecs, -Calls) is det.
%
%   Expose executable start/1 entries embedded in supervisor child-spec data.
%   A list-valued meta argument only qualifies the list as a whole; it does
%   not make library(sandbox) discover goals nested inside the list.  Server
%   callbacks are deliberately omitted: the behaviour calls a callback of a
%   different arity and its supplied source is checked independently.

% Unknown specification data is deferred to the mandatory public-node
% supervisor guard after API normalisation. It is never an executable var goal.
supervisor_child_meta_calls(DefaultModule, ChildSpecs0, Calls) :-
    supervisor_specs_context(DefaultModule, ChildSpecs0, Module, ChildSpecs),
    supervisor_child_specs_calls(Module, ChildSpecs, Calls).

supervisor_specs_context(_Default, Qualified, Module, ChildSpecs) :-
    nonvar(Qualified), Qualified = Module:ChildSpecs,
    atom(Module), !.
supervisor_specs_context(Default, ChildSpecs, Default, ChildSpecs).

supervisor_child_specs_calls(_, ChildSpecs, []) :- var(ChildSpecs), !.
supervisor_child_specs_calls(_, [], []) :- !.
supervisor_child_specs_calls(Module, [ChildSpec|ChildSpecs], Calls) :- !,
    supervisor_child_spec_calls(Module, ChildSpec, Here),
    supervisor_child_specs_calls(Module, ChildSpecs, Rest),
    append(Here, Rest, Calls).
supervisor_child_specs_calls(_, _, []).

supervisor_child_spec_calls(Module, ChildSpec, Calls) :-
    nonvar(ChildSpec), ChildSpec = child(_Id, Options),
    !, supervisor_child_option_calls(Module, Options, Calls).
supervisor_child_spec_calls(_, _, []).

supervisor_child_option_calls(_, Options, []) :- var(Options), !.
supervisor_child_option_calls(_, [], []) :- !.
supervisor_child_option_calls(Module, [Option|Options], Calls) :- !,
    ( nonvar(Option), Option = start(Start)
    -> supervisor_start_calls(Module, Start, Calls)
    ; supervisor_child_option_calls(Module, Options, Calls)
    ).
supervisor_child_option_calls(_, _, []).

supervisor_start_calls(_, Goal, []) :- var(Goal), !.
supervisor_start_calls(_Default, Qualified, Calls) :-
    nonvar(Qualified), Qualified = Module:Goal,
    atom(Module), !,
    supervisor_start_calls(Module, Goal, Calls).
supervisor_start_calls(_, server(_, _), []) :- !.
supervisor_start_calls(Module, start_sub_supervisor(Specs, _), Calls) :- !,
    supervisor_child_meta_calls(Module, Specs, Calls).
supervisor_start_calls(Module, Goal, [Module:Goal]).

% Called by the node's guard hook only after specification normalisation.
% Static safe_meta exposure and runtime checks use the same nonbinding walk.
sandbox_check_supervisor_child_specs(Profile, Module, ChildSpecs) :-
    check_term(ChildSpecs),
    must_be(atom, Module),
    reject_supervisor_child_specs(Profile, Module, ChildSpecs).

% Source prechecking happens before all private definitions have been loaded.
% Inspect forbidden operations now; full callback admission is repeated by the
% mandatory runtime guard after normalization and source preparation.
precheck_supervisor_child_specs(Profile,Module,Specs) :-
    supervisor_child_meta_calls(Module,Specs,Calls),
    forall(member(Context:Goal,Calls),
      catch(sandbox_check_goal_in_module(Profile,Context,Goal),Error,
            defer_unknown_supervisor_helper(Error))).

% Only unresolved source definitions are deferred. Known forbidden operations
% still fail at admission; the runtime guard never uses this exception path.
defer_unknown_supervisor_helper(error(existence_error(procedure,_),_)) :- !.
defer_unknown_supervisor_helper(Error) :- throw(Error).

reject_supervisor_child_specs(Profile, Module, ChildSpecs) :-
    supervisor_child_meta_calls(Module, ChildSpecs, Calls),
    maplist(reject_supervisor_child_goal(Profile), Calls).

reject_supervisor_child_goal(Profile, Module:Goal) :-
    sandbox_check_goal_in_module(Profile, Module, Goal).


% Same head restriction as SWI's clause/2 primitive; the module is installed
% by the runtime. Direct application calls to private control guards are denied.
sandbox:safe_primitive(control_guard:'$clause'(Module,Head,_)) :-
    atom(Module), (var(Head);nonvar(Head),Head \= _:_).
sandbox:safe_meta(control_guard:Call, Calls) :-
    nonvar(Call), Call=..['$library_call',Module,Closure|Args],
    library_callback_calls(Module,Closure,Args,Calls).
sandbox:safe_meta('$apply':forall(Generate,Test), Context, Calls) :-
    library_callback_calls(Context,Generate,[],First),
    ( Generate == fail -> Rest=[]
    ; library_callback_calls(Context,Test,[],Rest) ), append(First,Rest,Calls).
sandbox:safe_meta(solution_sequences:call_nth(Goal,_), Context, Calls) :-
    library_callback_calls(Context,Goal,[],Calls).

library_callback_calls(Context,Closure,Args,Calls) :-
    strip_module(Context:Closure,Module,Plain),
    ( var(Plain) -> throw(error(instantiation_error,_))
    ; callable(Plain) -> copy_term(Plain-Args,Copy-Extra),
      Copy=..Parts, append(Parts,Extra,Full), Complete=..Full,
      Calls=[Module:Complete]
    ; Calls=[] ).

% Expose the completed user closure rather than the library's checked bridge.
% Invalid scalar callbacks cannot execute; their type error is raised lazily.
sandbox:safe_meta(standard_library:Goal, Context, Calls) :-
    nonvar(Goal), functor(Goal,Name,Arity),
    (Name == maplist, between(2,8,Arity);Name == foldl, between(4,6,Arity);
     Name == countall, Arity == 2),
    arg(1,Goal,Closure),
    ( Name == countall -> Extra=0 ; Extra is Arity-1 ),
    length(Args,Extra), library_callback_calls(Context,Closure,Args,Calls).

sandbox:safe_primitive(actors:self(_)).
sandbox:safe_primitive(actors:make_ref(_)).
sandbox:safe_primitive(actors:monitor(_, _)).
sandbox:safe_primitive(actors:demonitor(_)).
sandbox:safe_primitive(actors:demonitor(_, _)).
sandbox:safe_primitive(actors:register(_, _)).
sandbox:safe_primitive(actors:unregister(_)).
sandbox:safe_primitive(actors:whereis(_, _)).
sandbox:safe_primitive(actors:exit(_)).
sandbox:safe_primitive(actors:exit(_, _)).
sandbox:safe_primitive(actors:send(_, _)).
sandbox:safe_primitive(actors:send(_, _, _)).
sandbox:safe_primitive(actors:!(_, _)).
sandbox:safe_primitive(actors:cancel(_)).
sandbox:safe_primitive(actors:output(_)).
sandbox:safe_primitive(actors:output(_, _)).
sandbox:safe_primitive(actors:terminal_output(_)).
sandbox:safe_primitive(actors:terminal_output(_, _)).
sandbox:safe_primitive(actors:input(_, _)).
sandbox:safe_primitive(actors:input(_, _, _)).
sandbox:safe_primitive(actors:respond(_, _, _)).
sandbox:safe_primitive(actors:retarget_prompt(_, _, _)).
sandbox:safe_primitive(actors:flush).
%  listing_private is the current actor's public listing/0-1 backend.
%  The cross-actor listing_actor_private/1 helper is intentionally not safe.
sandbox:safe_primitive(isolation:listing_private).
sandbox:safe_primitive(isolation:listing_private(_)).
sandbox:safe_primitive(actor_api:node_setting(_, _)).
sandbox:safe_primitive(integer_relations:succ(_, _)).

%  Web Prolog distribution API.  rpc/2,3, promise/3,4, and yield/2,3 marshal
%  the goal to a REMOTE node, which validates and executes it under its own
%  sandbox; nothing in the supplied goal runs in this process, so these are
%  safe primitives at the local floor.  (src_* options only read the
%  caller's own clause text to ship; any URI fetch is the remote node's
%  concern under its origin policy.)
%
%  NOTE: statechart_spawn and server_spawn require their own handling. Those
%  route through spawn/3 (so the runtime hook re-checks what they spawn) and
%  carry a client callback (server_spawn's Pred, server_upgrade) or a URI
%  loader (statechart interpret/1)
%  that must stay sandbox-checked.  Declaring them safe requires per-predicate
%  handling (safe_meta listing the goal args + public_runtime_support_goal
%  exemptions for the internal loops); see the review notes.
%  rpc/2,3 and promise/3,4 are meta-predicates whose goals are shipped;
%  declare them safe_meta
%  with NO checked goal arg -- the goal is shipped as text and runs only on
%  the remote node, so it must not be analysed against the LOCAL predicate
%  set here (it names the remote's predicates, not ours).
sandbox:safe_meta(rpc:rpc(_, _), []).
sandbox:safe_meta(rpc:rpc(_, _, _), []).
sandbox:safe_meta(rpc:promise(_, _, _), []).
sandbox:safe_meta(rpc:promise(_, _, _, _), []).
sandbox:safe_primitive(rpc:promise_cleanup(_)).
sandbox:safe_primitive(rpc:yield(_, _)).
sandbox:safe_meta(rpc:yield(_, _, Options0), Calls) :-
    strip_module(Options0, Module, Options),
    receive_option_calls(Options, Goals),
    maplist(qualify_sandbox_goal(Module), Goals, Calls).
sandbox:safe_primitive(rpc:runtime_property(_)).

% Client goals run in the target toplevel through prepared_goal/3. Only
% timeout callbacks execute here and must be exposed to whitelist checking.
sandbox:safe_meta(toplevel_actors:toplevel_call_synch(_, _, _), []).
sandbox:safe_meta(toplevel_actors:toplevel_call_synch(_, _, _, Options0), Calls) :-
    strip_module(Options0, Module, Options),
    receive_option_calls(Options, Goals),
    maplist(qualify_sandbox_goal(Module), Goals, Calls).
sandbox:safe_meta(toplevel_actors:toplevel_next_synch(_, _), []).
sandbox:safe_meta(toplevel_actors:toplevel_next_synch(_, _, Options0), Calls) :-
    strip_module(Options0, Module, Options),
    receive_option_calls(Options, Goals),
    maplist(qualify_sandbox_goal(Module), Goals, Calls).

%  Statechart behaviour entry points.  statechart_spawn/2 routes through
%  spawn/3, so its chart source options are re-validated by the runtime
%  spawn hook, and the chart's own scripts/conditions are sandbox-checked
%  at execution time via statechart_runtime:hook_check_chart_goal/2 (the
%  glue is in node_glue).  The interpreter entry goals it spawns
%  (interpret/1 and interpret_text/1) are exempted from spawn
%  re-validation by public_runtime_support_goal/2 below, so they remain
%  reachable only THROUGH statechart_spawn, never as a direct client goal.
% statechart_spawn/2 is meta only so src_predicates can be copied from the
% caller's private module.  Its qualified options are data, not a goal to be
% called here; the spawned interpreter and chart goals are checked by the
% runtime hooks described above.
sandbox:safe_meta(statechart_actor:statechart_spawn(_, _), []).
sandbox:safe_primitive(statechart_actor:statechart_halt(_, _)).
sandbox:safe_primitive(statechart_actor:statechart_halt(_, _, _)).
sandbox:safe_primitive(statechart_runtime:raise(_)).
sandbox:safe_primitive(statechart_runtime:in(_)).

%  Actor-based predicate generics execute every listed goal locally.  Expose
%  those goals to library(sandbox), preserving the caller module supplied by
%  meta-predicate qualification.
sandbox:safe_meta(parallel:parallel(QualifiedGoals), Calls) :-
    sandbox_goal_list_calls(QualifiedGoals, Calls).
sandbox:safe_meta(first_solution:first_solution(_, QualifiedGoals), Calls) :-
    sandbox_goal_list_calls(QualifiedGoals, Calls).
sandbox:safe_meta(first_solution:first_solution(_, QualifiedGoals, _), Calls) :-
    sandbox_goal_list_calls(QualifiedGoals, Calls).

%  Supervisor child start goals are embedded in list data, so describe them
%  explicitly to library(sandbox).  Runtime spawn hooks still validate child
%  source options and the internal supervisor/child entry loops.
sandbox:safe_meta(supervisor_actor:supervisor_spawn(ChildSpecs, _Pid), Context, Calls) :-
    supervisor_child_meta_calls(Context, ChildSpecs, Calls).
sandbox:safe_meta(supervisor_actor:supervisor_spawn(ChildSpecs, _Pid, _Options), Context, Calls) :-
    supervisor_child_meta_calls(Context, ChildSpecs, Calls).
sandbox:safe_meta(supervisor_actor:supervisor_spawn_child(_Sup, ChildSpec, _Reply), Context, Calls) :-
    supervisor_child_meta_calls(Context, [ChildSpec], Calls).

sandbox_goal_list_calls(QualifiedGoals, Calls) :-
    strip_module(QualifiedGoals, Module, Goals),
    (   is_list(Goals)
    ->  maplist(qualify_sandbox_goal(Module), Goals, Calls)
    ;   Calls = []
    ).

qualify_sandbox_goal(Module, Goal, Module:Goal).

sandbox:safe_meta(call_cleanup(Goal, Cleanup), [Goal, Cleanup]).
sandbox:safe_meta(setup_call_cleanup(Setup, Goal, Cleanup), [Setup, Goal, Cleanup]).

% Generated receive guards retain their actor's source module. Expose every
% executable callback to whitelist analysis; never mark the bridge primitive.
sandbox:safe_meta(control_guard:'$receive'(Module, Clauses), Calls) :-
    guarded_receive_meta_calls(Module, Clauses, [], Calls).
sandbox:safe_meta(control_guard:'$receive'(Module, Clauses, Options), Calls) :-
    guarded_receive_meta_calls(Module, Clauses, Options, Calls).

guarded_receive_meta_calls(Module, Clauses0, Options, Calls) :-
    atom(Module),
    control_guard:receive_module(Module, Clauses0, Source, Clauses),
    receive_meta_calls(Source:{Clauses}, Options, Raw),
    maplist(qualify_sandbox_goal(Source), Raw, Calls).

sandbox:safe_meta(actors:receive(Clauses), Calls) :-
    receive_meta_calls(Clauses, [], Calls).
sandbox:safe_meta(actors:receive(Clauses, Options), Calls) :-
    receive_meta_calls(Clauses, Options, Calls).
sandbox:safe_meta(actors:spawn(_Goal), []).
sandbox:safe_meta(actors:spawn(_Goal, _Pid), []).
sandbox:safe_meta(actors:spawn(_Goal, _Pid, _Options), []).
sandbox:safe_meta(actors:with_io_target(_Target, Goal), [Goal]).
