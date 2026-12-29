-module(arizona_cowboy_crash).
-moduledoc false.
%% A crash of the app's code in a request, as it may be logged.
%%
%% The crash is not handled here: the server answers it and logs it, with the reason and
%% the stack trace. Both can hold the request, and with it the visitor's cookies, their
%% headers and what they typed. So these are taken out before the crash reaches the server.
%%
%% What is thrown may be caught by a middleware of the app's, as a reply for one. Cowboy runs the
%% middlewares of a listener one after the other, so nothing stands outside of them. On a listener
%% of this adapter's that names its own, this module is the only one Cowboy knows, and runs them:
%% a throw reaches them whole, and is cleaned here when none of them caught it, or one raised it
%% again as an error. A listener that another framework owns keeps its list, so there a throw is
%% cleaned before it reaches them.
%%
%% What may be shown of them is Arizona's to say, in `arizona_crash`. An adapter cannot ask for a
%% version of arizona that has it (see `rebar.config`): beside an older one, only the atoms of a
%% reason and the form of its tuples are left.

%% --------------------------------------------------------------------
%% API function exports
%% --------------------------------------------------------------------

-behaviour(cowboy_middleware).

-export([around/1]).
-export([execute/2]).
-export([resume/4]).
-export([without_request/1]).
-export([start_without_request/1]).
-export([hide_values/0]).
-export([after_start/1]).
-export([without_args/1]).

%% Called by Cowboy, as `execute/2` asks it to.
-ignore_xref([resume/4]).

%% --------------------------------------------------------------------
%% Types definitions
%% --------------------------------------------------------------------

-export_type([cowboy_result/2]).

-type cowboy_result(Req, Env) ::
    {ok, Req, Env} | {suspend, module(), atom(), [term()]} | {stop, Req}.

%% --------------------------------------------------------------------
%% Macros
%% --------------------------------------------------------------------

%% Where the environment of a request keeps the middlewares of the app.
-define(MIDDLEWARES, arizona_middlewares).
%% Set while one of them may still catch what is thrown.
-define(CATCHABLE, arizona_catchable).
%% How deep a term is looked at.
-define(MAX_DEPTH, 20).
-define(IS_CREDENTIAL(Name),
    (Name =:= cookie orelse Name =:= 'Cookie' orelse Name =:= cookies orelse
        Name =:= 'set-cookie' orelse Name =:= 'Set-Cookie' orelse Name =:= set_cookie orelse
        Name =:= authorization orelse Name =:= 'Authorization')
).

%% --------------------------------------------------------------------
%% API Functions
%% --------------------------------------------------------------------

%% Cowboy's protocol options with this module around the middlewares the app named.
-spec around(ProtoOpts) -> ProtoOpts when ProtoOpts :: map().
around(#{middlewares := [_ | _] = Middlewares} = ProtoOpts) ->
    Env = maps:get(env, ProtoOpts, #{}),
    ProtoOpts#{middlewares := [?MODULE], env => Env#{?MIDDLEWARES => Middlewares}};
around(ProtoOpts) ->
    ProtoOpts.

-spec execute(Req, Env) -> cowboy_result(Req, Env) when
    Req :: cowboy_req:req(),
    Env :: cowboy_middleware:env().
execute(Req, Env0) ->
    {Middlewares, Env} = maps:take(?MIDDLEWARES, Env0),
    catchable(fun() -> next(Middlewares, Req, Env) end).

%% One of the middlewares had the process hibernate. Cowboy calls this when it goes on, with
%% nothing of `execute/2` on the stack any more.
-spec resume([module()], module(), atom(), [term()]) ->
    cowboy_result(cowboy_req:req(), cowboy_middleware:env()).
resume(Middlewares, Module, Function, Args) ->
    catchable(fun() -> continue(apply(Module, Function, Args), Middlewares) end).

%% Runs `Fun` and raises what it raises, of the same class, without the request. The dev
%% reloader shows values, here as in Arizona's own crash lines.
-spec without_request(fun(() -> Result)) -> Result.
without_request(Fun) ->
    try
        Fun()
    catch
        Class:Reason:Stacktrace -> raise(Class, Reason, Stacktrace)
    end.

%% For the start of a request, where a middleware may catch what is thrown. Where it cannot get
%% the whole, it does not where values are shown either: it would work for who develops and fail
%% in production.
-spec start_without_request(fun(() -> Result)) -> Result.
start_without_request(Fun) ->
    try
        Fun()
    catch
        throw:Thrown0:Stacktrace0 ->
            case get(?CATCHABLE) of
                true ->
                    erlang:raise(throw, Thrown0, Stacktrace0);
                undefined ->
                    {Thrown, Stacktrace} = loggable(throw, Thrown0, Stacktrace0),
                    erlang:raise(throw, Thrown, Stacktrace)
            end;
        Class:Reason:Stacktrace ->
            raise(Class, Reason, Stacktrace)
    end.

%% Once the response has begun, nobody can answer with what is thrown: a second reply would crash
%% Cowboy's connection, and the report of that has its whole state. So it is raised as Erlang
%% raises what nobody catches.
-spec after_start(fun(() -> Result)) -> Result.
after_start(Fun) ->
    without_request(fun() ->
        try
            Fun()
        catch
            throw:Thrown:Stacktrace -> erlang:raise(error, {nocatch, Thrown}, Stacktrace)
        end
    end).

%% Once the process ends with a crash, since proc_lib would print its mailbox and its dictionary.
%% While a middleware may still catch what was thrown, the request may go on, and needs them.
-spec hide_values() -> ok.
hide_values() ->
    case get(?CATCHABLE) of
        true -> ok;
        undefined -> arizona_error:hide_values()
    end.

%% `Stacktrace` with the arity of each call for its arguments.
-spec without_args(erlang:stacktrace()) -> erlang:stacktrace().
without_args([Frame | Rest]) ->
    [frame(Frame) | without_args(Rest)];
without_args(_End) ->
    [].

%% --------------------------------------------------------------------
%% Internal functions
%% --------------------------------------------------------------------

catchable(Fun) ->
    undefined = put(?CATCHABLE, true),
    try
        Fun()
    catch
        Class:Reason:Stacktrace ->
            ok = arizona_error:hide_values(),
            raise(Class, Reason, Stacktrace)
    after
        erase(?CATCHABLE)
    end.

%% As `cowboy_stream_h` runs them.
next([], Req, Env) ->
    {ok, Req, Env};
next([Middleware | Middlewares], Req, Env) ->
    continue(Middleware:execute(Req, Env), Middlewares).

continue({ok, Req, Env}, Middlewares) ->
    next(Middlewares, Req, Env);
continue({suspend, Module, Function, Args}, Middlewares) ->
    {suspend, ?MODULE, resume, [Middlewares, Module, Function, Args]};
continue({stop, Req}, _Middlewares) ->
    {stop, Req}.

-spec raise(error | exit | throw, term(), erlang:stacktrace()) -> no_return().
raise(Class, Reason0, Stacktrace0) ->
    case arizona_error:shows_values() of
        true ->
            erlang:raise(Class, Reason0, Stacktrace0);
        false ->
            {Reason, Stacktrace} = loggable(Class, Reason0, Stacktrace0),
            erlang:raise(Class, Reason, Stacktrace)
    end.

%% An older Arizona has no such function. And should it fail, that must not show what it was given.
loggable(Class, Reason, Stacktrace) ->
    try
        arizona_crash:loggable(Class, Reason, Stacktrace, #{})
    catch
        _:_ -> {strict(Class, Reason, Stacktrace), without_args(Stacktrace)}
    end.

%% What an action or a middleware throws may be a reply that somebody catches, so it stays whole
%% when nothing in it can be of the request.
strict(throw, Thrown, Stacktrace) ->
    case is_by_action(Stacktrace) andalso is_harmless(Thrown, ?MAX_DEPTH) of
        true -> Thrown;
        false -> words(Thrown)
    end;
strict(_Class, Reason, _Stacktrace) ->
    words(Reason).

%% Not by Arizona itself, and not by a session store, which `arizona_req` hands the session to.
is_by_action(Stacktrace) ->
    Arizona = [
        Module
     || {Module, _, _, _} <- Stacktrace, application:get_application(Module) =:= {ok, arizona}
    ],
    case {Arizona, Stacktrace} of
        {[arizona_req | _], _} -> false;
        {[Module | _], [{Module, _, _, _} | _]} -> false;
        _ -> true
    end.

%% No map, as a request is one, and no header or cookie, a pair with its name first.
is_harmless(_Term, 0) ->
    false;
is_harmless({Name, _Value}, _Depth) when is_binary(Name); is_list(Name); ?IS_CREDENTIAL(Name) ->
    false;
is_harmless(Tuple, Depth) when is_tuple(Tuple) ->
    lists:all(fun(Element) -> is_harmless(Element, Depth - 1) end, tuple_to_list(Tuple));
is_harmless([Head | Tail], Depth) ->
    is_harmless(Head, Depth - 1) andalso is_harmless(Tail, Depth);
is_harmless(Term, _Depth) ->
    not is_map(Term).

words(Atom) when is_atom(Atom) -> Atom;
words(Tuple) when is_tuple(Tuple) -> list_to_tuple([words(E) || E <- tuple_to_list(Tuple)]);
words(_Value) -> redacted.

frame({Module, Function, Args, Location}) when is_list(Args) ->
    {Module, Function, length(Args), location(Location)};
frame({Module, Function, Arity, Location}) ->
    {Module, Function, Arity, location(Location)};
frame({Fun, Args, Location}) when is_list(Args) ->
    {Fun, length(Args), location(Location)};
frame(Frame) ->
    Frame.

%% `erl_error` makes its explanation from the module and the function, and prints the cause.
location(Location) ->
    [
        case Entry of
            {error_info, #{} = Info} -> {error_info, maps:with([module, function], Info)};
            _ -> Entry
        end
     || Entry <- Location
    ].
