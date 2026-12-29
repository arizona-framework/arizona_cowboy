-module(arizona_cowboy_crash).
-moduledoc false.
%% A crash of the app's code in a request, as it may be logged.
%%
%% The crash is not handled here: the server answers it and logs it, with the reason and
%% the stack trace. Both can hold the request, and with it the visitor's cookies, their
%% headers and what they typed. So these are taken out before the crash reaches the
%% server: requests, the arguments of calls, and the values in what Arizona itself raises.
%% What the app raises stays otherwise, as it says what went wrong.
%%
%% `arizona_roadrunner_crash` in arizona_roadrunner is the same module: change both. It is
%% not in arizona, since an adapter cannot ask for a version of arizona that has it (see
%% `rebar.config`), and uses only what arizona 0.5.0 has.

%% --------------------------------------------------------------------
%% API function exports
%% --------------------------------------------------------------------

-export([without_request/1]).

%% `limit_list/3` and `limit_map/4` take the same steps through different containers.
-elvis([{elvis_style, dont_repeat_yourself, disable}]).

%% --------------------------------------------------------------------
%% Macros
%% --------------------------------------------------------------------

-define(HIDDEN, redacted).
%% What a log line holds at most of a term.
-define(MAX_DEPTH, 20).
-define(MAX_ITEMS, 1000).
-define(MAX_INTEGER, (1 bsl 1024)).
%% What `erl_error` makes its explanation from.
-define(ERROR_INFO, [module, function]).

%% --------------------------------------------------------------------
%% API Functions
%% --------------------------------------------------------------------

%% Runs `Fun` and raises what it raises, of the same class, without the request. The dev
%% reloader shows values, here as in Arizona's own crash lines.
-spec without_request(fun(() -> Result)) -> Result.
without_request(Fun) ->
    try
        Fun()
    catch
        Class:Reason:Stacktrace ->
            case arizona_error:shows_values() of
                true ->
                    erlang:raise(Class, Reason, Stacktrace);
                false ->
                    erlang:raise(
                        Class, loggable(Class, Reason, Stacktrace), stack(Reason, Stacktrace)
                    )
            end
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

%% What is thrown may be caught above, as a reply for one, so it is cut only when it is too
%% deep to print.
loggable(throw, Thrown0, Stacktrace) ->
    Thrown = reason(Thrown0, Stacktrace),
    case is_deeper(Thrown, ?MAX_DEPTH) of
        true -> limit(Thrown);
        false -> Thrown
    end;
loggable(_Class, Reason, Stacktrace) ->
    limit(reason(Reason, Stacktrace)).

is_deeper([_ | _], 0) ->
    true;
is_deeper([Head | Tail], Depth) ->
    is_deeper(Head, Depth - 1) orelse is_deeper(Tail, Depth);
is_deeper(Tuple, Depth) when is_tuple(Tuple) -> is_deeper(tuple_to_list(Tuple), Depth);
is_deeper(#{} = Map, Depth) ->
    is_deeper(maps:keys(Map), Depth) orelse is_deeper(maps:values(Map), Depth);
is_deeper(_Term, _Depth) ->
    false.

reason(Reason, Stacktrace) ->
    case raised_by(Stacktrace) of
        %% It checks the action's reply: its form is wrong, so that is what to show.
        arizona_controller -> outline(Reason);
        arizona -> hide(element(1, arizona_error:loggable(Reason, Stacktrace)));
        app -> hide(Reason)
    end.

%% By the first frame that is not a library call: a failed `maps:get` is its caller's.
raised_by([{arizona_controller, _Function, _Args, _Location} | _]) ->
    arizona_controller;
raised_by(Stacktrace) ->
    raised_below(Stacktrace).

%% A library call right above the controller is the last one of the action.
raised_below([{arizona_controller, _Function, _Args, _Location} | _]) ->
    app;
raised_below([{Module, _Function, _Args, _Location} | Rest]) ->
    case code:which(Module) =:= preloaded orelse application:get_application(Module) of
        true ->
            raised_below(Rest);
        {ok, Library} when Library =:= kernel; Library =:= stdlib; Library =:= crypto ->
            raised_below(Rest);
        {ok, arizona} ->
            arizona;
        _App ->
            app
    end;
raised_below(_NoFrame) ->
    app.

%% `arizona_error:loggable/2` keeps the arguments that Arizona's own messages are made
%% from, such as the missing key, with the values taken out.
stack(Reason, Stacktrace) ->
    {_Reason, Loggable} = arizona_error:loggable(Reason, Stacktrace),
    [
        case Frame of
            {Module, Function, Args, Location} ->
                {Module, Function, limit(Args), location(Location)};
            _ ->
                frame(Frame)
        end
     || Frame <- Loggable
    ].

frame({Module, Function, Args, Location}) when is_list(Args) ->
    {Module, Function, length(Args), location(Location)};
frame({Module, Function, Arity, Location}) ->
    {Module, Function, Arity, location(Location)};
frame({Fun, Args, Location}) when is_list(Args) ->
    {Fun, length(Args), location(Location)};
frame(Frame) ->
    Frame.

location(Location) ->
    [
        case Entry of
            {error_info, #{cause := Cause} = Info} ->
                {error_info, (maps:with(?ERROR_INFO, Info))#{cause => cause(Cause)}};
            {error_info, #{} = Info} ->
                {error_info, maps:with(?ERROR_INFO, Info)};
            _ ->
                Entry
        end
     || Entry <- Location
    ].

%% A binary built of something else has the value that did not fit in its cause. An atom says
%% which kind of error it is.
cause({Segment, Type, Error, _Value}) -> {Segment, Type, Error, ?HIDDEN};
cause(Cause) when is_atom(Cause) -> Cause;
cause(_Cause) -> none.

%% `Term` with `redacted` for each request in it, Arizona's, Cowboy's or Roadrunner's, and for
%% the arguments of each call.
hide(#{adapter := Adapter, raw := _, method := Method}) when
    is_atom(Adapter), is_binary(Method)
->
    ?HIDDEN;
hide(#{ref := _, streamid := _, headers := _}) ->
    ?HIDDEN;
hide(#{method := Method, target := Target, version := {_, _}, headers := _}) when
    is_binary(Method), is_binary(Target)
->
    ?HIDDEN;
hide(#{} = Map) ->
    #{hide(Key) => hide(Value) || Key := Value <- Map};
%% What `json:encode/1` raises for a value it cannot write.
hide({unsupported_type, _Value}) ->
    {unsupported_type, ?HIDDEN};
hide({badkey, Key}) ->
    {badkey, hide(missing_key(Key))};
%% Elixir's `map.key` brings the map along.
hide({badkey, Key, #{}}) ->
    {badkey, hide(missing_key(Key)), ?HIDDEN};
%% What stood in the place of a fun, such as the text of a `{stream, ...}` reply.
hide({badfun, _NoFun}) ->
    {badfun, ?HIDDEN};
hide({badarity, {Fun, Args}}) when is_integer(length(Args)) ->
    {badarity, {Fun, length(Args)}};
%% A failed call: its arguments are the message. Its function has just run, so it is
%% loaded, unlike what an app's own `{error, invalid, ["why"]}` would name.
hide({Module, Function, Args} = Tuple) when
    is_atom(Module), is_atom(Function), is_integer(length(Args))
->
    case erlang:function_exported(Module, Function, length(Args)) of
        true -> {Module, Function, call_args(Module, Args)};
        false -> hide_elements(Tuple)
    end;
hide(Tuple) when is_tuple(Tuple) ->
    hide_elements(Tuple);
%% The reason of another process that crashed has its stack trace.
hide([Head | Tail] = List) ->
    case is_tuple(Head) andalso is_stacktrace(List) of
        true -> without_args(List);
        false -> [hide(Head) | hide_tail(Tail)]
    end;
hide(Term) ->
    Term.

%% The key that was missing, when it reads like a name (`user_id`, `Content-Type`): it can
%% also be what was looked up, such as a session's token. Random text of 128 bits is longer.
missing_key(Key) when is_binary(Key) ->
    Name = ~"^[A-Z]?[a-z]+([A-Z][a-z]+|[-_.][A-Z]?[a-z]+)*$",
    case byte_size(Key) =< 20 andalso re:run(Key, Name, [{capture, none}, dollar_endonly]) of
        match -> Key;
        _ -> ?HIDDEN
    end;
missing_key(Key) when is_tuple(Key) ->
    list_to_tuple([missing_key(Element) || Element <- tuple_to_list(Key)]);
missing_key(Key) when is_list(Key); is_map(Key); is_bitstring(Key) ->
    ?HIDDEN;
missing_key(Key) ->
    Key.

%% A server that did not answer is named.
call_args(Module, [Server | Args]) when
    Module =:= gen_server; Module =:= gen_statem; Module =:= gen_event
->
    [server(Server) | [?HIDDEN || _ <- Args]];
call_args(_Module, Args) ->
    length(Args).

server(Server) when is_atom(Server); is_pid(Server) -> Server;
server({Name, Node} = Server) when is_atom(Name), is_atom(Node) -> Server;
server(_Server) -> ?HIDDEN.

hide_tail([Head | Tail]) -> [hide(Head) | hide_tail(Tail)];
hide_tail(Tail) -> hide(Tail).

hide_elements(Tuple) ->
    list_to_tuple([hide(Element) || Element <- tuple_to_list(Tuple)]).

is_stacktrace([]) ->
    true;
is_stacktrace([{Module, Function, Args, Location} | Rest]) when
    is_atom(Module), is_atom(Function), is_integer(length(Location))
->
    is_args(Args) andalso lists:all(fun is_location/1, Location) andalso is_stacktrace(Rest);
is_stacktrace(_Other) ->
    false.

is_args(Arity) when is_integer(Arity) -> true;
is_args(Args) when is_integer(length(Args)) -> true;
is_args(_Other) -> false.

is_location({file, _File}) -> true;
is_location({line, _Line}) -> true;
is_location({error_info, _Info}) -> true;
is_location(_Entry) -> false.

%% The form of a reply: its numbers and atoms, the names of its headers, and `redacted` for
%% the rest.
outline({bad_reply_header, Header}) ->
    {bad_reply_header, outline_header(Header)};
outline(Tuple) when is_tuple(Tuple) ->
    list_to_tuple([outline(Element) || Element <- tuple_to_list(Tuple)]);
outline([Head | Tail]) when is_tuple(Head) ->
    [outline_header(Head) | outline(Tail)];
outline([_ | _]) ->
    ?HIDDEN;
outline(Bitstring) when is_bitstring(Bitstring) ->
    ?HIDDEN;
outline(#{}) ->
    ?HIDDEN;
outline(Term) ->
    Term.

outline_header({Name, Value}) when is_binary(Name) -> {Name, outline(Value)};
outline_header(Header) -> outline(Header).

%% `Term` as deep and as large as a log line needs it, with `'...'` where it is cut. A match
%% that fails on what a client sent keeps it whole, and `~p` indents each level: the time and
%% the text grow with the square of the depth.
limit(Term) ->
    {Limited, _Left} = limit(Term, ?MAX_DEPTH, ?MAX_ITEMS),
    Limited.

%% More digits than any number of an app has.
limit(Integer, _Depth, Left) when is_integer(Integer), abs(Integer) > ?MAX_INTEGER ->
    {'...', Left};
limit(<<Head:?MAX_ITEMS/binary, _, _/bitstring>>, _Depth, Left) ->
    {<<Head/binary, "...">>, Left};
limit(Term, Depth, Left) when Depth =:= 0; Left =:= 0 ->
    case is_compound(Term) of
        true -> {'...', Left};
        false -> {Term, Left}
    end;
limit([_ | _] = List, Depth, Left) ->
    limit_list(List, Depth - 1, Left);
limit(Tuple, Depth, Left0) when is_tuple(Tuple) ->
    {List, Left} = limit_list(tuple_to_list(Tuple), Depth - 1, Left0),
    {list_to_tuple(List), Left};
limit(Map, Depth, Left) when is_map(Map) ->
    limit_map(maps:next(maps:iterator(Map)), Depth - 1, Left, #{});
limit(Term, _Depth, Left) ->
    {Term, Left}.

is_compound([_ | _]) -> true;
is_compound({}) -> false;
is_compound(Tuple) when is_tuple(Tuple) -> true;
is_compound(#{} = Map) -> map_size(Map) > 0;
is_compound(_Term) -> false.

limit_list([], _Depth, Left) ->
    {[], Left};
limit_list([_ | _], _Depth, 0) ->
    {['...'], 0};
limit_list([Head0 | Tail0], Depth, Left0) ->
    {Head, Left1} = limit(Head0, Depth, Left0 - 1),
    {Tail, Left} = limit_list(Tail0, Depth, Left1),
    {[Head | Tail], Left};
limit_list(ImproperTail, Depth, Left) ->
    limit(ImproperTail, Depth, Left).

limit_map(none, _Depth, Left, Acc) ->
    {Acc, Left};
limit_map(_Next, _Depth, 0, Acc) ->
    {Acc#{'...' => '...'}, 0};
limit_map({Key0, Value0, Iterator}, Depth, Left0, Acc) ->
    {Key, Left1} = limit(Key0, Depth, Left0 - 1),
    {Value, Left} = limit(Value0, Depth, Left1),
    limit_map(maps:next(Iterator), Depth, Left, Acc#{Key => Value}).
