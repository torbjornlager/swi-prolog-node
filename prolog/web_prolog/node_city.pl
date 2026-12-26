:- module(node_city, [request_location/2, city_enabled/0]).

/** <module> Optional local IP range lookup for Activity

The index built by tools/build-city-index.py starts with CITY and a
big-endian record count. Sorted 40-byte records contain two family-prefixed
17-byte keys and a 4-byte offset and 2-byte length into the UTF-8 table.
*/
:- use_module(library(socket), [ip_name/2]).
:- use_module(library(utf8)).
:- use_module(node_auth, [client_ip/2]).

city_file(File) :- getenv('WP_ACTIVITY_CITY_INDEX', File), File \== ''.

city_enabled :-
    city_file(File),
    catch(setup_call_cleanup(open(File,read,S,[type(binary)]),
                             header(S,_), close(S)), _, fail).

request_location(Request, Location) :-
    ( city_file(File),
      catch((client_ip(Request, IP), address_key(IP, Key),
             setup_call_cleanup(open(File,read,S,[type(binary)]),
                                lookup(S, Key, City, Country), close(S))), _, fail)
    -> Location = json{city:City, country:Country}
    ; Location = json{}
    ).

address_key(IP, Key) :-
    string_length(IP, N), N > 0, N =< 45,
    ip_name(Address, IP),
    ( Address = ip(A,B,C,D)
    -> ipv4_key(A,B,C,D,Key)
    ; Address = ip(0,0,0,0,0,65535,X,Y)
    -> A is X>>8, B is X /\ 255, C is Y>>8, D is Y /\ 255,
       ipv4_key(A,B,C,D,Key)
    ; Address =.. [ip|Words],
      Words = [First|_], First >= 0x2000, First < 0x4000,
      findall(Byte, (member(W,Words), (Byte is W>>8 ; Byte is W /\ 255)), Bytes),
      string_codes(Key, [0'6|Bytes])
    ).

ipv4_key(A,B,C,D,Key) :-
    A > 0, A < 224, A =\= 10, A =\= 127,
    \+ (A=172, between(16,31,B)), \+ (A=192,B=168),
    \+ (A=169,B=254), \+ (A=100,between(64,127,B)),
    string_codes(Key, [0'4,0,0,0,0,0,0,0,0,0,0,0,0,A,B,C,D]).

header(S, Count) :-
    read_string(S,4,"CITY"), uint(S,4,Count), Count > 0.

uint(S, Size, N) :-
    read_string(S,Size,Bytes), string_length(Bytes,Size),
    string_codes(Bytes,Codes), foldl(add_byte,Codes,0,N).

add_byte(B,X,N) :- N is X*256+B.

lookup(S, Key, City, Country) :-
    header(S,Count),
    range(S,Key,0,Count),
    uint(S,4,Offset), uint(S,2,Length),
    Start is 8+40*Count+Offset,
    seek(S,Start,bof,_), read_string(S,Length,Data),
    string_codes(Data,Bytes), phrase(utf8_codes(Codes),Bytes),
    string_codes(Text,Codes), split_string(Text,"\t","",[Country,City]).

range(S,Key,Low,High) :-
    Low < High,
    Mid is (Low+High)//2, Pos is 8+40*Mid,
    seek(S,Pos,bof,_), read_string(S,17,From), read_string(S,17,To),
    ( Key @< From -> range(S,Key,Low,Mid)
    ; Key @> To -> Next is Mid+1, range(S,Key,Next,High)
    ; true ).
