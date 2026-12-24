:- module(pid_utils, [
    localhost_node/1,
    node_url_atom/2,
    normalize_node_url/2,
    register_node_self/1,
    registered_self_node_url/1,
    self_node_url/1,
    canonical_pid/2,
    local_node_url/1,
    pid_local/2,
    parse_pid_or_throw/4,
    parse_transport_pid_or_throw/4
]).

/** <module> Pid and Node URL Helpers

Shared normalization utilities for:

  - local-vs-global pid handling,
  - canonical node URL handling,
  - transport-facing pid parsing.
*/

%  The node layer scopes "current node URL" per request/thread; below
%  the node layer there is no such scoping.  hook_current_node_url/1
%  is implemented by the node layer (Phase 6); the fallback chain is
%  the registered self URL, then http://localhost.
:- use_module(library(error), [must_be/2,type_error/2]).

:- multifile hook_current_node_url/1.

:- dynamic self_node/1.
:- op(200, xfx, @).


%!  localhost_node(+Node) is semidet.
%
%   True if Node denotes the local node — the atom `localhost`, or any
%   atom/string whose lowercase form is `"localhost"`. This selects the
%   local-node alias. Explicit URLs retain their receiving transport context.

localhost_node(localhost).
localhost_node(Node) :-
    atom(Node),
    atom_length(Node, 9),
    downcase_atom(Node, localhost).
localhost_node(Node) :-
    string(Node),
    string_lower(Node, "localhost").


%!  node_url_atom(+Node0, -NodeURL) is det.
node_url_atom(NodeURL, NodeURL) :-
    atom(NodeURL),
    !.
node_url_atom(Node0, NodeURL) :-
    string(Node0),
    !,
    atom_string(NodeURL, Node0).
node_url_atom(Node0, NodeURL) :-
    node_text_list_atom(Node0, NodeURL),
    !.
node_url_atom(Value, _) :-
    must_be(nonvar, Value), type_error(atom_or_string, Value).

% A URI is an atom or a string: a string object, or a proper list of
% characters or codes.
node_text_list_atom(List, Atom) :-
    is_list(List), List = [First|_],
    (   integer(First)
    ->  catch(atom_codes(Atom, List), _, fail)
    ;   catch(atom_chars(Atom, List), _, fail)
    ).


%!  normalize_node_url(+Node0, -Node) is det.
normalize_node_url(Node0, Node) :-
    node_url_atom(Node0, Node1),
    (node_root_alias(Node1, Canonical) -> Node = Canonical ; Node = Node1).

% Only an empty root path is a spelling variant. Non-root paths, queries,
% fragments, schemes and authorities retain their exact distinctions.
node_root_alias(URL, Canonical) :-
    sub_atom(URL, _, 1, 0, '/'),
    member(Scheme, ['http://','https://','ws://','wss://']),
    atom_concat(Scheme, Rest, URL),
    atom_concat(Authority, '/', Rest), Authority \== '',
    \+ sub_atom(Authority, _, _, _, '/'),
    \+ sub_atom(Authority, _, _, _, '?'),
    \+ sub_atom(Authority, _, _, _, '#'),
    atom_concat(Scheme, Authority, Canonical).



%!  register_node_self(+URL0) is det.
register_node_self(URL0) :-
    normalize_node_url(URL0, URL),
    retractall(self_node(_)),
    assertz(self_node(URL)).

%!  registered_self_node_url(-URL) is semidet.
%
%   True when a node self URL has been explicitly registered.
registered_self_node_url(URL) :-
    self_node(URL).


%!  self_node_url(-URL) is det.
self_node_url(URL) :-
    hook_current_node_url(URL),
    !.
self_node_url(URL) :-
    self_node(URL),
    !.
self_node_url('http://localhost').


%!  canonical_pid(+Pid0, -Pid) is det.
%
%   Canonicalize pid values coming from local terms, JSON strings, or atoms.
canonical_pid(Pid0, Pid) :-
    nonvar(Pid0),
    canonical_pid_1(Pid0, Pid1),
    canonical_pid_2(Pid1, Pid).

canonical_pid_1(main, main) :-
    !.
canonical_pid_1(Pid@Node0, Pid@Node) :-
    integer(Pid),
    !,
    % As on the other engines, Id@localhost names this node.
    (   nonvar(Node0), localhost_node(Node0)
    ->  self_node_url(Node)
    ;   normalize_node_url(Node0, Node)
    ).
canonical_pid_1(Pid, Pid) :-
    integer(Pid),
    !.
canonical_pid_1(PidAtom0, Pid) :-
    atom(PidAtom0),
    !,
    (   atom_number(PidAtom0, PidInt)
    ->  Pid = PidInt
    ;   catch(term_to_atom(Term, PidAtom0), _, fail),
        Term \== PidAtom0
    ->  canonical_pid_1(Term, Pid)
    ;   Pid = PidAtom0
    ).
canonical_pid_1(PidString, Pid) :-
    string(PidString),
    !,
    atom_string(PidAtom, PidString),
    canonical_pid_1(PidAtom, Pid).
canonical_pid_1(Pid, Pid).

canonical_pid_2(main, main) :-
    !.
canonical_pid_2(Pid@Node, Pid@Node) :-
    integer(Pid),
    !.
canonical_pid_2(Pid, Pid@Node) :-
    integer(Pid),
    !,
    self_node_url(Node).
canonical_pid_2(Pid, Pid).


%!  local_node_url(+Node0) is semidet.
local_node_url(Node0) :-
    nonvar(Node0),
    localhost_node(Node0),
    !.
local_node_url(Node0) :-
    self_node_url(Self0),
    (   atom(Node0), Node0 == Self0
    ->  true
    ;   normalize_node_url(Node0, Node),
        normalize_node_url(Self0, Self),
        Node == Self
    ).


%!  pid_local(+Pid0, -LocalPid) is semidet.
pid_local(main, main) :-
    !.
pid_local(Pid@Node0, Pid) :-
    integer(Pid),
    local_node_url(Node0),
    !.
pid_local(Pid, Pid) :-
    integer(Pid),
    !.


%!  parse_pid_or_throw(+Raw, +Context, +Message, -Pid) is det.
parse_pid_or_throw(Raw, Context, Message, Pid) :-
    (   catch(canonical_pid(Raw, Pid), _, fail)
    ->  true
    ;   throw(error(type_error(pid, Raw), context(Context, Message)))
    ).


%!  parse_transport_pid_or_throw(+Raw, +Context, +Message, -Pid) is det.
%
%   Parse pid/name values received over HTTP/WS transports while preserving
%   plain local integer pids and registered-name atoms. Compound `Id@Node`
%   forms are still normalized.
parse_transport_pid_or_throw(Raw, Context, Message, Pid) :-
    (   catch(parse_transport_pid(Raw, Pid), _, fail)
    ->  true
    ;   throw(error(type_error(pid, Raw), context(Context, Message)))
    ).

parse_transport_pid(main, main) :-
    !.
parse_transport_pid(Pid@Node0, Pid@Node) :-
    integer(Pid),
    !,
    normalize_node_url(Node0, Node).
parse_transport_pid(Pid, Pid) :-
    integer(Pid),
    !.
parse_transport_pid(PidAtom0, Pid) :-
    atom(PidAtom0),
    !,
    (   atom_number(PidAtom0, PidInt)
    ->  Pid = PidInt
    ;   catch(term_to_atom(Term, PidAtom0), _, fail),
        Term \== PidAtom0
    ->  parse_transport_pid(Term, Pid)
    ;   Pid = PidAtom0
    ).
parse_transport_pid(PidString, Pid) :-
    string(PidString),
    !,
    atom_string(PidAtom, PidString),
    parse_transport_pid(PidAtom, Pid).
