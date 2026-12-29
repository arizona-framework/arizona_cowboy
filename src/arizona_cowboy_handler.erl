-module(arizona_cowboy_handler).
-moduledoc """
The Cowboy adapter's single handler, which routes with `arizona_route_table`. A
request reaches it in one of two ways:

- Through `arizona_cowboy_middleware`, along with the listener's routes the
  middleware read: a path an Arizona route matches, and, on a listener this
  adapter started with its default chain, any other path, answered `404`.
- Through a Cowboy router's route to it, which names only the listener, whose
  routes the handler then reads itself: the catch-all route of a listener this
  adapter started whose `proto_opts` replaces its `middlewares`, or an owner's
  own route to it. A path no Arizona route serves is answered `404`, and so is
  every path while nothing is mounted. When those `middlewares` leave
  `arizona_cowboy_middleware` out, every request, Arizona's routes included,
  comes this way, so Cowboy's router answers a path holding a malformed escape
  `400` before the handler sees it.

What each route kind answers comes from core -- `arizona_http:reply/3` for a
page, `arizona_ws:upgrade/3` for a WebSocket, `arizona_controller:dispatch/3`
for a controller -- and this module only maps it onto Cowboy, wrapping it in the
route's response transforms (`arizona_http_transforms`). It is also the
`cowboy_loop` handler of a controller's `{loop, ...}` reply and the
`cowboy_websocket` handler of a live session.
""".

-behaviour(cowboy_handler).

-include_lib("kernel/include/file.hrl").

%% --------------------------------------------------------------------
%% API function exports
%% --------------------------------------------------------------------

-export([init/2]).
-export([info/3]).
-export([terminate/3]).
-export([websocket_init/1]).
-export([websocket_handle/2]).
-export([websocket_info/2]).

%% --------------------------------------------------------------------
%% Ignore xref warnings
%% --------------------------------------------------------------------

%% Cowboy calls these once `init/2` hands it a loop or a WebSocket; the
%% `cowboy_loop` and `cowboy_websocket` behaviours are not declared beside
%% `cowboy_handler`, since all three define `init/2`.
-ignore_xref([info/3]).
-ignore_xref([websocket_init/1]).
-ignore_xref([websocket_handle/2]).
-ignore_xref([websocket_info/2]).

%% --------------------------------------------------------------------
%% Macros
%% --------------------------------------------------------------------

-define(CRASH_KEY, '$arizona_cowboy_crash').

%% --------------------------------------------------------------------
%% API Functions
%% --------------------------------------------------------------------

-doc """
Cowboy `init/2`: routes the request and answers it. `arizona_cowboy_middleware`
hands over the listener it read along with its name; the router's catch-all
route only the name, and the listener is read here.
""".
-spec init(Req, Opts) -> Result when
    Req :: cowboy_req:req(),
    Opts :: Name | {Name, arizona_cowboy_server:listener()},
    Name :: atom(),
    Result ::
        {ok, Req, Name}
        | {cowboy_loop, Req, map()}
        | {cowboy_websocket, Req, map(), map()}.
init(Req, Opts) ->
    arizona_cowboy_crash:start_without_request(fun() -> route(Req, Opts) end).

-doc "Cowboy `cowboy_loop` `info/3`: hands a message to the controller's loop.".
-spec info(Msg, Req, State) -> {ok, Req, State} | {stop, Req, State} when
    Msg :: term(),
    Req :: cowboy_req:req(),
    State :: map().
info(Msg, Req, State) ->
    arizona_cowboy_crash:without_request(fun() ->
        try
            loop_info(Msg, Req, State)
        catch
            Class:Reason:Stacktrace ->
                %% For the controller's last call, which `cowboy_loop` makes with the
                %% reason as it may be logged.
                _Previous = put(?CRASH_KEY, {Class, Reason}),
                erlang:raise(Class, Reason, Stacktrace)
        end
    end).

-doc """
Cowboy `terminate/3`. A loop that ends without having stopped itself lost its
client, which the controller hears as `{arizona_disconnect, Reason}`.
""".
-spec terminate(Reason, Req, State) -> ok when
    Reason :: term(),
    Req :: cowboy_req:req() | map(),
    State :: term().
%% After a crash too, so the mailbox is still there for the controller's last call.
terminate(Reason, _Req, State) ->
    try
        ok = disconnected(own_reason(Reason), State)
    catch
        Class:Raised:Stacktrace ->
            ok = hide_values(),
            erlang:raise(Class, Raised, Stacktrace)
    end,
    case Reason of
        {crash, _Class, _Reason} -> hide_values();
        _ -> ok
    end.

-doc """
Cowboy `websocket_init/1`: counts as a session of the listener (how a drain
reaches it) and starts the Arizona socket.
""".
-spec websocket_init(State) -> {[cow_ws:frame()], State} when
    State :: map().
websocket_init(#{listener := Listener, ws := WsState} = State) ->
    ok = arizona_cowboy_in_flight:add(Listener, session),
    arizona_cowboy_crash:without_request(fun() -> to_cowboy(arizona_ws:init(WsState), State) end).

-doc "Cowboy `websocket_handle/2`: text frames go to the socket.".
-spec websocket_handle(Frame, State) -> {[cow_ws:frame()], State} when
    Frame :: cow_ws:frame() | ping | pong,
    State :: map().
websocket_handle({text, Data}, #{socket := Sock} = State) ->
    to_cowboy(arizona_socket:handle_in(Data, Sock), State);
websocket_handle(_Frame, State) ->
    {[], State}.

-doc "Cowboy `websocket_info/2`: a drain, or a message for the socket.".
-spec websocket_info(Msg, State) -> {[cow_ws:frame()], State} when
    Msg :: term(),
    State :: map().
websocket_info({arizona_cowboy_drain, Deadline}, #{socket := Sock} = State) ->
    ok = arizona_socket:drain(Sock, Deadline),
    {[], State};
websocket_info(Msg, #{socket := Sock} = State) ->
    to_cowboy(arizona_socket:handle_info(Msg, Sock), State).

%% --------------------------------------------------------------------
%% Internal functions
%% --------------------------------------------------------------------

%% The process ends with the crash, and proc_lib would print its mailbox and its dictionary.
hide_values() ->
    arizona_error:hide_values().

own_reason({crash, Class, _Loggable} = Reason) ->
    case erase(?CRASH_KEY) of
        {Class, Own} -> {crash, Class, Own};
        undefined -> Reason
    end;
own_reason(Reason) ->
    Reason.

disconnected(Reason, #{loop := {Handler, LoopState}} = State) when
    not is_map_key(stopped, State)
->
    Gone = fun(_Data) -> {error, closed} end,
    arizona_cowboy_crash:without_request(fun() ->
        case Handler:handle_info({arizona_disconnect, Reason}, Gone, LoopState) of
            {ok, _} -> ok;
            {stop, _} -> ok
        end
    end);
disconnected(_Reason, _State) ->
    ok.

route(Req, {Name, Stash}) ->
    init(Req, Name, Stash);
route(Req, Name) ->
    case arizona_cowboy_server:find_listener(Name) of
        {ok, Stash} ->
            init(Req, Name, Stash);
        error ->
            {ok, reply({404, [], <<>>}, Req), Name}
    end.

%% Trapping exits is only how a client disconnect reaches `terminate/3`; any
%% other linked process's exit keeps its untrapped meaning (Cowboy's parent exit
%% never gets here, `cowboy_loop` takes it). A `normal` one is no event, and any
%% other ends the loop with that reason, taking the processes linked to it along.
loop_info({'EXIT', _Pid, normal}, Req, State) ->
    {ok, Req, State};
loop_info({'EXIT', _Pid, Reason}, _Req, _State) ->
    exit(Reason);
loop_info(Msg, Req, #{loop := {Handler, LoopState}} = State) ->
    Push = fun(Data) -> cowboy_req:stream_body(Data, nofin, Req) end,
    case Handler:handle_info(Msg, Push, LoopState) of
        {ok, LoopState1} ->
            {ok, Req, State#{loop => {Handler, LoopState1}}};
        {stop, LoopState1} ->
            ok = cowboy_req:stream_body(<<>>, fin, Req),
            {stop, Req, State#{loop => {Handler, LoopState1}, stopped => true}}
    end.

%% Served wholly from `Stash`, one read of the listener's routes and limits:
%% an unmount landing mid-request leaves it what it started with.
init(Req, Name, #{table := Table} = Stash) ->
    %% Counted in flight until this process exits, so a drain waits for it.
    ok = arizona_cowboy_in_flight:add(Name, request),
    case arizona_route_table:match(cowboy_req:method(Req), cowboy_req:path(Req), Table) of
        not_found ->
            {ok, reply({404, [], <<>>}, Req), Name};
        {method_not_allowed, Allow} ->
            {ok, reply({405, [{~"allow", join(Allow)}], <<>>}, Req), Name};
        {ok, #{transforms := Transforms} = Entry, Bindings} ->
            Req1 = arizona_cowboy_req:with_limits(Req#{bindings => Bindings}, Stash),
            case within_key_limit(Entry, Req1, Stash) of
                false ->
                    %% What Cowboy's own query parser has answered.
                    {ok, reply({400, [], <<>>}, Req1), Name};
                true ->
                    case
                        arizona_http_transforms:preflight(
                            Transforms, cowboy_req:method(Req1), cowboy_req:headers(Req1)
                        )
                    of
                        none -> serve(Entry, Req1, Name, Stash);
                        Preflight -> {ok, reply(Preflight, Req1), Name}
                    end
            end
    end.

%% Counted once, eagerly, before anything parses the query: a route that never
%% reads it refuses one over the listener's `max_query_keys` as one that does,
%% and a navigate (`arizona_cowboy_req:resolve_route/3`) applies the same rule.
%% An asset never reads its query. An upgrade's query is the page's, the extra
%% params the page's `connect(endpoint, params)` call passes, and the keys
%% Arizona's client adds, which `arizona_ws` strips before the page sees it.
%% Only those last count for none (each once): the server cannot tell connect
%% params from page keys, so they count, and a page served within the limit is
%% refused its socket when its connect params push it over.
within_key_limit(#{kind := asset}, _Req, _Stash) ->
    true;
within_key_limit(#{kind := Kind}, Req, #{max_query_keys := MaxKeys}) ->
    Uncounted =
        case Kind of
            ws -> [~"_az_path", ~"_az_reconnect", ~"_az_fps_follow", ~"_az_refusal", ~"_az_caps"];
            _Other -> []
        end,
    arizona_cowboy_req:within_key_limit(
        cowboy_req:qs(Req), MaxKeys, Uncounted
    ).

%% A plain OPTIONS reaches a route only when it was opened for a CORS
%% preflight; it answers with the URL's Allow set, never the route.
serve(
    #{cors_options := true} = Entry, #{method := ~"OPTIONS"} = Req, Listener, #{table := Table}
) ->
    Allow = arizona_route_table:allow(cowboy_req:path(Req), Table),
    finish(Entry, Req, {204, [{~"allow", join(Allow)} || Allow =/= []], <<>>}, Listener);
serve(#{kind := live, target := #{handler := Handler} = Live} = Entry, Req, Listener, _Stash) ->
    {Status, Headers, Body, ArzReq} = arizona_http:reply(
        Handler, arizona_cowboy_req:new(Req), Live
    ),
    finish(Entry, arizona_req:raw(ArzReq), {Status, Headers, Body}, Listener);
serve(
    #{kind := Kind, target := #{handler := Handler} = Controller} = Entry, Req, Listener, _Stash
) when
    Kind =:= controller; Kind =:= mcp; Kind =:= reload
->
    {Reply, ArzReq} = arizona_controller:dispatch(
        Controller, arizona_cowboy_req:new(Req), arizona_cowboy_server
    ),
    controller_reply(Entry, Handler, Reply, arizona_req:raw(ArzReq), Listener);
serve(#{kind := ws}, Req, Listener, #{ws_opts := WsOpts}) ->
    case
        arizona_ws:upgrade(arizona_cowboy_req:parse_qs(cowboy_req:qs(Req)), arizona_cowboy_req, Req)
    of
        {reply, Status, Headers, Raw} ->
            {ok, reply({Status, Headers, <<>>}, Raw), Listener};
        {upgrade, Headers, WsState} ->
            {Cookies, Others} = split_cookies(Headers),
            Req1 = cowboy_req:set_resp_headers(header_map(Others), with_cookies(Cookies, Req)),
            {cowboy_websocket, Req1, #{listener => Listener, ws => WsState}, WsOpts}
    end;
serve(#{kind := asset, route := Route, target := Dir} = Entry, Req, Listener, _Stash) ->
    Segments = maps:get(~"path", cowboy_req:bindings(Req), []),
    case asset_file(Dir, Segments) of
        undefined -> finish(Entry, Req, {404, [], <<>>}, Listener);
        File -> serve_file(Entry, Route, inside(Dir, File), Req, Listener)
    end.

serve_file(Entry, _Route, outside, Req, Listener) ->
    finish(Entry, Req, {404, [], <<>>}, Listener);
serve_file(Entry, Route, File, Req, Listener) ->
    case filelib:is_regular(File) of
        true ->
            Headers =
                [{~"content-type", content_type(File)}] ++
                    cache_control(Route),
            {Status, Headers1, stream} = wrap(Entry, Req, {200, Headers, stream}),
            Size = filelib:file_size(File),
            {ok, reply({Status, Headers1, {sendfile, 0, Size, File}}, Req), Listener};
        false ->
            finish(Entry, Req, {404, [], <<>>}, Listener)
    end.

%% From the extension, by `cow_mimetypes`, which folds its case with
%% `string:lowercase/1` and so raises on bytes that are not UTF-8. No type has
%% an extension past ASCII, so such a one names none and is never looked up.
content_type(File) ->
    case is_ascii(filename:extension(File)) of
        true ->
            {Type, SubType, _Params} = cow_mimetypes:all(File),
            <<Type/binary, "/", SubType/binary>>;
        false ->
            ~"application/octet-stream"
    end.

is_ascii(<<C, Rest/binary>>) when C < 128 -> is_ascii(Rest);
is_ascii(<<>>) -> true;
is_ascii(_NotAscii) -> false.

controller_reply(Entry, _Handler, {Status, Headers, Body}, Req, Listener) when
    is_integer(Status)
->
    finish(Entry, Req, {Status, Headers, Body}, Listener);
controller_reply(Entry, _Handler, {stream, Status, Headers, Fun}, Req, Listener) when
    is_function(Fun, 1)
->
    {Status1, Headers1} = wrap_head(Entry, Req, Status, Headers),
    Req1 = stream_reply(Status1, Headers1, Req),
    Fun(fun(Data, IsFin) -> cowboy_req:stream_body(Data, IsFin, Req1) end),
    {ok, Req1, Listener};
%% No fun of one argument: refused before the status is sent.
controller_reply(_Entry, _Handler, {stream, Status, _Headers, _NoFun}, _Req, _Listener) ->
    error({bad_reply, {stream, Status, redacted, redacted}});
controller_reply(
    Entry, _Handler, {sendfile, Status, Headers, {Path, Offset, Length}}, Req, Listener
) ->
    {Status1, Headers1} = wrap_head(Entry, Req, Status, Headers),
    {ok, reply({Status1, Headers1, {sendfile, Offset, Length, Path}}, Req), Listener};
controller_reply(Entry, Handler, {loop, Status, Headers, LoopState}, Req, _Listener) ->
    {Status1, Headers1} = wrap_head(Entry, Req, Status, Headers),
    %% A client that goes away makes Cowboy shut this process down: trapped, the
    %% shutdown reaches `terminate/3`, which tells the controller.
    _WasTrapping = process_flag(trap_exit, true),
    {cowboy_loop, stream_reply(Status1, Headers1, Req), #{loop => {Handler, LoopState}}}.

finish(Entry, Req, Response, Listener) ->
    {ok, reply(wrap(Entry, Req, Response), Req), Listener}.

%% The transformed status and headers of a response whose body is not known up
%% front (stream, sendfile, loop, a static file): header-level transforms only.
wrap_head(Entry, Req, Status, Headers) ->
    {Status1, Headers1, stream} = wrap(Entry, Req, {Status, Headers, stream}),
    {Status1, Headers1}.

%% The client scheme is read off the raw request: wrapping it in an `arizona_req`
%% would mint a request ID for every asset and 404 this transforms.
wrap(#{transforms := Transforms}, Req, Response) ->
    Headers = cowboy_req:headers(Req),
    Request = #{
        method => cowboy_req:method(Req),
        headers => Headers,
        scheme => arizona_req:client_scheme(arizona_cowboy_req:scheme(Req), Headers)
    },
    arizona_http_transforms:wrap(Transforms, Request, Response).

reply({Status, Headers, Body}, Req) ->
    {Cookies, Others} = split_cookies(Headers),
    cowboy_req:reply(Status, header_map(Others), Body, with_cookies(Cookies, Req)).

stream_reply(Status, Headers, Req) ->
    {Cookies, Others} = split_cookies(Headers),
    cowboy_req:stream_reply(Status, header_map(Others), with_cookies(Cookies, Req)).

%% Cowboy takes cookies only through its `resp_cookies` map, one value per key,
%% and sends them in key order: integer keys keep Arizona's send order, which a
%% cookie written twice depends on (the browser keeps the last).
split_cookies(Headers) ->
    {Cookies, Others} = lists:partition(fun({Name, _}) -> Name =:= ~"set-cookie" end, Headers),
    {[Value || {_, Value} <- Cookies], Others}.

with_cookies([], Req) ->
    Req;
with_cookies(Cookies, Req) when length(Cookies) =< 32 ->
    Req#{resp_cookies => maps:from_list(lists:enumerate(Cookies))};
with_cookies(Cookies, Req) ->
    %% Past 32 keys the map stops iterating in key order, so the order cannot be
    %% kept. Keep what the browser would: the last line per cookie (name, domain,
    %% path), after which no two lines name the same cookie and order is moot.
    Req#{resp_cookies => maps:from_list(lists:enumerate(last_per_cookie(Cookies)))}.

last_per_cookie(Cookies) ->
    {Kept, _Seen} = lists:foldr(
        fun(Line, {Acc, Seen}) ->
            Id = cookie_id(Line),
            case Seen of
                #{Id := _} -> {Acc, Seen};
                #{} -> {[Line | Acc], Seen#{Id => true}}
            end
        end,
        {[], #{}},
        Cookies
    ),
    Kept.

cookie_id(Line) ->
    [Pair | Attrs] = binary:split(iolist_to_binary(Line), ~"; ", [global]),
    [Name | _] = binary:split(Pair, ~"="),
    Attr = fun(Key) ->
        case [V || A <- Attrs, [K, V] <- [binary:split(A, ~"=")], string:lowercase(K) =:= Key] of
            [Value | _] -> Value;
            [] -> undefined
        end
    end,
    {Name, Attr(~"domain"), Attr(~"path")}.

%% A field sent twice becomes one comma-joined line (RFC 9110 §5.3), an empty value
%% adding nothing to it: Cowboy answers 500 for a line ending in a space.
%% Every response header passes here, so this is where a NUL, which no header may
%% carry, is refused naming the header, whatever Cowboy's `invalid_response_headers`
%% says. Raised like Cowboy's own refusal, so the client gets a 500.
header_map(Headers) ->
    lists:foldl(
        fun({Name, Value}, Acc) ->
            ok = check_no_nul(Name, Value),
            case Acc of
                #{Name := Prev} -> Acc#{Name => join(Prev, Value)};
                #{} -> Acc#{Name => Value}
            end
        end,
        #{},
        Headers
    ).

join(Prev, Value) ->
    case {iolist_size(Prev), iolist_size(Value)} of
        {_, 0} -> Prev;
        {0, _} -> Value;
        {_, _} -> [Prev, ~", ", Value]
    end.

check_no_nul(Name, Value) ->
    case binary:match(iolist_to_binary([Name, Value]), <<0>>) of
        nomatch -> ok;
        _Found -> erlang:error({unsafe_header, Name})
    end.

%% The wildcard's segments, refused when any could leave the directory.
asset_file(Dir, Segments) ->
    Unsafe = fun(S) ->
        S =:= ~".." orelse S =:= ~"." orelse binary:match(S, [~"/", ~"\\", <<0>>]) =/= nomatch
    end,
    case Segments =/= [] andalso not lists:any(Unsafe, Segments) of
        true -> filename:join([Dir | Segments]);
        false -> undefined
    end.

%% `File` with its symlinks resolved when it stays inside `Dir` (also
%% resolved), else `outside`: a link must not serve what lies beyond the asset
%% directory, the rule roadrunner's static handler applies by default.
inside(Dir, File) ->
    case {real_path(Dir), real_path(File)} of
        {{ok, RealDir}, {ok, RealFile}} ->
            %% Compared as bytes: either name need not be UTF-8.
            Size = byte_size(RealDir),
            case RealFile of
                <<RealDir:Size/binary, $/, _Rest/binary>> -> RealFile;
                _Beyond -> outside
            end;
        _Unresolved ->
            outside
    end.

%% Paths as binaries throughout: an asset segment is the octets its escapes
%% encode, so `%FF` is a raw (non-UTF-8) file name, looked up as such.
real_path(Path) ->
    resolve(filename:split(name(filename:absname(Path))), [], 0).

resolve(_Components, _Resolved, Links) when Links > 40 ->
    error;
resolve([], Resolved, _Links) ->
    {ok, filename:join(lists:reverse(Resolved))};
resolve([~"." | Rest], Resolved, Links) ->
    resolve(Rest, Resolved, Links);
resolve([~".." | Rest], [Root], Links) ->
    resolve(Rest, [Root], Links);
resolve([~".." | Rest], [_Last | Resolved], Links) ->
    resolve(Rest, Resolved, Links);
resolve([Component | Rest], Resolved, Links) ->
    Path = filename:join(lists:reverse([Component | Resolved])),
    case file:read_link_info(Path) of
        {ok, #file_info{type = symlink}} ->
            {ok, Target} = file:read_link_all(Path),
            Base = filename:join(lists:reverse(Resolved)),
            Next = name(filename:absname(Target, Base)),
            resolve(filename:split(Next) ++ Rest, [], Links + 1);
        {ok, _Info} ->
            resolve(Rest, [Component | Resolved], Links);
        {error, _Reason} ->
            error
    end.

%% A name as the raw bytes the file system holds. A binary is that already. A
%% list (the asset dir, a link target the encoding can read) holds characters
%% the node's file name encoding maps to bytes: one per character under latin1
%% (`+fnl`), UTF-8 otherwise.
name(Name) when is_binary(Name) -> Name;
name(Name) -> unicode:characters_to_binary(Name, unicode, file:native_name_encoding()).

cache_control({asset, _Path, _Source, #{cache_control := Value}}) ->
    [{~"cache-control", Value}];
%% The names of the client's files stay the same from version to version.
cache_control(Route) when
    element(1, element(3, Route)) =:= priv_dir, element(2, element(3, Route)) =:= arizona
->
    [{~"cache-control", ~"no-cache"}];
cache_control(_Route) ->
    [].

to_cowboy({ok, Sock}, State) ->
    {[], State#{socket => Sock}};
to_cowboy({reply, Data, Sock}, State) ->
    {[{text, Data}], State#{socket => Sock}};
to_cowboy({reply_many, Frames, Sock}, State) ->
    {[{text, Data} || Data <- Frames], State#{socket => Sock}};
to_cowboy({close, Code, Reason, Sock}, State) ->
    {[{close, Code, Reason}], State#{socket => Sock}}.

join(Values) -> iolist_to_binary(lists:join(~", ", Values)).
