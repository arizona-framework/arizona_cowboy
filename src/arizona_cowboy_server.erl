-module(arizona_cowboy_server).
-moduledoc """
The Cowboy `arizona_server` adapter: boots a Cowboy listener serving Arizona
routes.

The Arizona routes are compiled by `arizona_route_table` into a table kept per
listener in a `persistent_term` beside its limits (`find_listener/1`), read once
per request, by `arizona_cowboy_middleware`, which hands it to the handler, and
once per navigate, by `arizona_cowboy_req:resolve_route/3`. The listener's
middleware chain is `arizona_cowboy_middleware`, then Cowboy's router with one
catch-all route to `arizona_cowboy_handler`, then `cowboy_handler`: Arizona's
matcher sees every path first, as on a mounted listener, so a path Cowboy's
router would refuse (a malformed escape) is still matched, and one no Arizona
route matches is answered `404` there, a malformed escape included, since the
router holds nothing else. A `proto_opts` naming its own `middlewares` or `env`
may put other routes behind it, so on such a listener a miss reaches the router
as on a mounted one.

## Mounting on a listener another framework owns

`mount/2` serves Arizona routes on a Cowboy listener that something else
started (a Nova or plain Cowboy application): it compiles the routes under that
listener's ref without starting a listener, and `arizona_cowboy_middleware`, placed
in the listener's middleware chain, serves the requests they match and passes the
rest on. It takes `routes`, `compress`, `error_template`, `ws_opts`,
`max_content_length` and `max_query_keys` as below; the owner configures the
listener itself, TLS and `enable_connect_protocol` included. `unmount/1` forgets the routes,
`notify_drain/2` tells the live sessions to wind down, and `drain/2` also waits
for the requests in flight, then unmounts, leaving the owner's listener running.

## Options

- `routes` -- the Arizona route list, of `t:arizona_route:route/0` (required).
- `transport_opts` -- `[{port, Port}]` (default `4040`); other entries go to
  Ranch's socket options.
- `scheme` -- `http` (default) or `https`.
- `tls` -- `[ssl:tls_server_option()]`, merged into the socket options of a
  TLS listener, which negotiates HTTP/2 or HTTP/1.1 by ALPN. Supplying it
  makes the listener HTTPS, so `scheme => https` is optional beside it;
  `scheme => https` without it raises `https_requires_tls`, and with
  `scheme => http` it raises `tls_with_http_scheme`, rather than serving the
  certs' traffic in cleartext. An option `ssl` refuses is
  named in the error and in the log, a key, a password or another text in it as `redacted`.
- `max_content_length` -- the largest request body a controller can read, in
  bytes (default `10485760`); a larger one reads as `{error, too_large}`.
- `max_query_keys` -- the most keys a query string may hold: a non-negative
  integer (default `100`, Cowboy's own limit) or `infinity` for no limit; any
  other value is refused when the listener starts or mounts
  (`bad_max_query_keys`). Empty pairs are no keys, and on a WebSocket upgrade
  neither are the ones Arizona's client adds (`_az_path`, `_az_reconnect`,
  `_az_fps_follow`, `_az_refusal`, `_az_caps`, each once); the params a page's
  `connect(endpoint, params)` call passes are query keys there and count, so a
  page served within the limit is refused its socket when they push it over. A
  request to a live or controller route, or an upgrade, with more is answered
  `400`, whether or not the route reads its query; an asset route never counts.
  A live navigate or patch to such a URL is not served in place
  (`arizona_cowboy_req:resolve_route/3` answers `error`), so the client loads it
  over HTTP and gets the same `400`. Roadrunner has no such cap.
- `compress` -- `true` (default) compresses pages and assets
  (`arizona_route:transforms/2`).
- `error_template` -- `{Module, Function}` answering a page crash on any live
  route, in any render target, handed the crash (see `arizona_http`). Unset by
  default: a crash then answers plain text naming the request ID;
  `{arizona_error_template, render}` shows the crash report.
- `proto_opts` -- merged into Cowboy's protocol options. `enable_connect_protocol`
  is `true` by default, so a client may open a WebSocket over HTTP/2 (RFC 8441).
  A `middlewares` or `env` given here replaces the adapter's own, so keep
  `arizona_cowboy_middleware` in front of a router dispatching to
  `arizona_cowboy_handler` (with the listener name as its options).
- `ws_opts` -- merged into the `cowboy_websocket` options of every live session
  (default `#{idle_timeout => infinity, max_frame_size => 10485760}`: the frame
  cap bounds what one client can make a session buffer).
""".

-ifdef(ARIZONA).
-behaviour(arizona_server).
-endif.

%% --------------------------------------------------------------------
%% API function exports
%% --------------------------------------------------------------------

-export([start/2]).
-export([stop/1]).
-export([mount/2]).
-export([unmount/1]).
-export([find_listener/1]).
-export([drain/2]).
-export([notify_drain/2]).
-export([recompile_routes/0]).
-export([capabilities/0]).
-export([format_error/2]).

%% --------------------------------------------------------------------
%% Ignore xref warnings
%% --------------------------------------------------------------------

%% Called by `erl_error` via the `error_info` annotation, not directly.
-ignore_xref([format_error/2]).

%% --------------------------------------------------------------------
%% Types
%% --------------------------------------------------------------------

-export_type([listener/0]).

-type listener() :: #{
    table := arizona_route_table:table(),
    answers_misses := boolean(),
    max_query_keys := non_neg_integer() | infinity,
    max_content_length := non_neg_integer(),
    ws_opts := map(),
    _ => term()
}.

%% --------------------------------------------------------------------
%% Macros
%% --------------------------------------------------------------------

-define(KEY(Name), {?MODULE, Name}).
-define(WS_OPTS, #{idle_timeout => infinity, max_frame_size => 10485760}).
-define(MAX_CONTENT_LENGTH, 10485760).
-define(MAX_QUERY_KEYS, 100).

%% --------------------------------------------------------------------
%% API Functions
%% --------------------------------------------------------------------

-doc """
Serves the Arizona `routes` in `Opts` on the Cowboy listener `Ref` someone else
started, through `arizona_cowboy_middleware` in its middleware chain. Refused
when `Ref` already serves Arizona routes.
""".
-spec mount(Ref, Opts) -> ok | {error, {already_started, Ref}} when
    Ref :: atom(),
    Opts :: map().
mount(Ref, Opts) ->
    without_args(fun() -> locked(fun() -> mount_unless_running(Ref, Opts) end) end).

-doc "Stops serving Arizona routes on the listener `Ref`, which stays up.".
-spec unmount(Ref) -> ok | {error, not_found} when
    Ref :: atom().
unmount(Ref) ->
    locked(fun() -> unmount_mounted(Ref) end).

-doc "Starts the Cowboy listener `Name` serving the Arizona `routes` in `Opts`.".
-spec start(Name, Opts) -> {ok, pid()} | {error, term()} when
    Name :: atom(),
    Opts :: map().
start(Name, Opts) ->
    without_args(fun() -> locked(fun() -> start_unless_running(Name, Opts) end) end).

-doc "Stops the listener `Name` and forgets its routes.".
-spec stop(Name) -> ok | {error, not_found} when
    Name :: atom().
stop(Name) ->
    case persistent_term:get(?KEY(Name), undefined) of
        #{owner := other} -> unmount(Name);
        _Owned -> stop_listener(Name)
    end.

-doc """
Drains the listener `Name`: stops accepting connections, tells every live
session `{arizona_drain, Deadline}` (through `arizona_socket:drain/2`), and waits
up to `Timeout` milliseconds for every request in flight on this node -- a page, a
controller reply, a loop, a WebSocket session -- to finish, then stops it, closing the idle
keep-alive connections and killing what is left.
""".
-spec drain(Name, Timeout) -> ok | {error, not_found} when
    Name :: atom(),
    Timeout :: non_neg_integer().
drain(Name, Timeout) ->
    case persistent_term:get(?KEY(Name), undefined) of
        undefined ->
            {error, not_found};
        Stash ->
            %% A mounted listener is its owner's to close; only the Arizona
            %% sessions and requests on it are wound down.
            ok = suspend_owned(Stash, Name),
            Deadline = erlang:monotonic_time(millisecond) + Timeout,
            ok = notify_sessions(Name, Deadline),
            ok = await_requests(Name, Deadline),
            stop(Name)
    end.

-doc """
Tells every live session of the listener `Name` `{arizona_drain, Deadline}`, as
`drain/2` does, while the listener keeps accepting.
""".
-spec notify_drain(Name, Timeout) -> ok | {error, not_found} when
    Name :: atom(),
    Timeout :: non_neg_integer().
notify_drain(Name, Timeout) ->
    case persistent_term:get(?KEY(Name), undefined) of
        undefined -> {error, not_found};
        _Stash -> notify_sessions(Name, erlang:monotonic_time(millisecond) + Timeout)
    end.

-doc "Recompiles every running listener's routes from the list it started with.".
-spec recompile_routes() -> ok.
recompile_routes() ->
    lists:foreach(
        fun
            ({?KEY(Name), #{routes := Routes, build_opts := BuildOpts} = Stash}) ->
                Table = arizona_route_table:compile(Routes, BuildOpts, ?MODULE),
                locked(fun() -> put_table(Name, Stash, Table) end);
            (_Other) ->
                ok
        end,
        persistent_term:get()
    ).

-doc "Every controller reply kind, the MCP route and the dev reload route.".
-spec capabilities() -> #{routes := [mcp | reload], replies := [stream | sendfile | loop]}.
capabilities() ->
    #{routes => [mcp, reload], replies => [stream, sendfile, loop]}.

-doc """
What a request on the listener `Ref` reads, if it serves Arizona routes: its
compiled routes (`table`), its limits (`max_query_keys`, `max_content_length`),
its live sessions' `cowboy_websocket` options (`ws_opts`), and whether it answers
a path no Arizona route matches itself (`answers_misses`): true for one `start/2`
started with the adapter's default chain, whose router holds nothing else; false
for a mounted listener, and for one whose `proto_opts` names its own
`middlewares` or `env`, where other routes may lie behind. One read: a request
served from it is never caught between an unmount and a second one.
""".
-spec find_listener(Ref) -> {ok, listener()} | error when
    Ref :: atom().
find_listener(Ref) ->
    case persistent_term:get(?KEY(Ref), undefined) of
        #{table := _} = Listener -> {ok, Listener};
        undefined -> error
    end.

-doc "Renders this module's configuration errors.".
-spec format_error(Reason, Stacktrace) -> ErrorInfo when
    Reason :: term(),
    Stacktrace :: [tuple()],
    ErrorInfo :: #{general := iolist()}.
format_error(https_requires_tls, _ST) ->
    #{general => "scheme => https requires tls => [...]"};
format_error(tls_with_http_scheme, _ST) ->
    #{
        general =>
            "tls => [...] implies https; drop scheme => http (or drop tls) "
            "instead of serving the configured certs' traffic in cleartext"
    };
format_error({bad_max_query_keys, Max}, _ST) ->
    #{
        general => io_lib:format(
            "max_query_keys must be a non-negative integer or infinity, not ~0tp", [Max]
        )
    };
format_error(transport_opts_not_a_list, _ST) ->
    #{general => "transport_opts must be a list"};
format_error(tls_not_a_list, _ST) ->
    #{general => "tls must be a list of ssl options"};
format_error(options_not_a_map, _ST) ->
    #{general => "the listener options must be a map"};
format_error(missing_routes, _ST) ->
    #{general => "the listener options have no routes => [...]"};
format_error(ws_opts_not_a_map, _ST) ->
    #{general => "ws_opts must be a map"};
format_error(proto_opts_not_a_map, _ST) ->
    #{general => "proto_opts must be a map"};
format_error({bad_scheme, Scheme}, _ST) ->
    #{general => io_lib:format("scheme must be http or https, not ~0tp", [Scheme])}.

%% --------------------------------------------------------------------
%% Internal functions
%% --------------------------------------------------------------------

%% Cowboy with it, and the process that prunes `arizona_cowboy_in_flight`.
%% `temporary` when this starts it, hence the application order the README asks for.
start_app() ->
    {ok, _} = application:ensure_all_started(arizona_cowboy),
    ok.

%% The options may hold a TLS key and its password. Whoever starts a listener logs what
%% this raises with its stack trace, whose first entry can hold the arguments of the call
%% that raised, so each is cut to its arity: the reason and the line still say what is
%% wrong.
without_args(Fun) ->
    try
        Fun()
    catch
        Class:Reason:Stacktrace ->
            erlang:raise(Class, Reason, arizona_cowboy_crash:without_args(Stacktrace))
    end.

%% One change of a listener's entry at a time on this node: of two starts for the same name
%% the second would take the routes of the first away as it fails, and a recompile would put
%% back the entry a stop has just erased.
locked(Fun) ->
    global:trans({?MODULE, self()}, Fun, [node()]).

%% Only into the entry it was compiled from: the listener may have stopped meanwhile.
put_table(Name, Stash, Table) ->
    case persistent_term:get(?KEY(Name), undefined) of
        #{table := Current} = Serving when Serving =:= Stash#{table := Current} ->
            persistent_term:put(?KEY(Name), Stash#{table := Table});
        _StoppedOrAnother ->
            ok
    end.

unmount_mounted(Ref) ->
    case persistent_term:get(?KEY(Ref), undefined) of
        #{owner := other} ->
            true = persistent_term:erase(?KEY(Ref)),
            arizona_server_registry:listener_down(Ref);
        _NotMounted ->
            {error, not_found}
    end.

start_unless_running(_Name, Opts) when not is_map(Opts) ->
    config_error(options_not_a_map);
start_unless_running(Name, Opts0) ->
    case persistent_term:get(?KEY(Name), undefined) of
        undefined ->
            start_new(Name, arizona_config:resolve(Opts0));
        _Running ->
            %% Refused before anything is written: the running listener's
            %% requests read the table under this name.
            {error, {already_started, Name}}
    end.

mount_unless_running(_Ref, Opts) when not is_map(Opts) ->
    config_error(options_not_a_map);
mount_unless_running(Ref, Opts0) ->
    case persistent_term:get(?KEY(Ref), undefined) of
        undefined ->
            ok = start_app(),
            Opts = arizona_config:resolve(Opts0),
            Routes = routes(Opts),
            persistent_term:put(
                ?KEY(Ref), (stash(Routes, Opts))#{owner => other, answers_misses => false}
            ),
            arizona_server_registry:listener_up(?MODULE, Ref, Routes);
        _Serving ->
            {error, {already_started, Ref}}
    end.

start_new(Name, Opts) ->
    Routes = routes(Opts),
    Tls = tls(Opts),
    TransportOpts = transport_opts(Opts),
    Stash = stash(Routes, Opts),
    ok = start_app(),
    UserProtoOpts = proto_opts(Opts),
    %% With the adapter's default chain, the router behind the middleware holds
    %% only the catch-all to the handler, so the middleware answers every miss
    %% itself rather than leave Cowboy's router to refuse a path it cannot parse.
    DefaultChain =
        not is_map_key(middlewares, UserProtoOpts) andalso
            not is_map_key(env, UserProtoOpts),
    persistent_term:put(?KEY(Name), Stash#{owner => self, answers_misses => DefaultChain}),
    Dispatch = cowboy_router:compile([{'_', [{"/[...]", arizona_cowboy_handler, Name}]}]),
    ProtoOpts0 = maps:merge(
        #{
            middlewares => [arizona_cowboy_middleware, cowboy_router, cowboy_handler],
            env => #{dispatch => Dispatch},
            enable_connect_protocol => true
        },
        UserProtoOpts
    ),
    %% The adapter's own chain has nobody who could catch.
    ProtoOpts =
        case is_map_key(middlewares, UserProtoOpts) of
            true -> arizona_cowboy_crash:around(ProtoOpts0);
            false -> ProtoOpts0
        end,
    case start_listener(Name, Tls, TransportOpts, ProtoOpts) of
        {ok, _Pid} = Ok ->
            ok = arizona_server_registry:listener_up(?MODULE, Name, Routes),
            Ok;
        {error, _Reason} = Error ->
            persistent_term:erase(?KEY(Name)),
            Error
    end.

stop_listener(Name) ->
    %% The listener goes first, so no request arrives to find its routes gone
    %% and be answered `404` while it is still accepting.
    Result = cowboy:stop_listener(Name),
    ok = locked(fun() -> forget_stopped(Name) end),
    Result.

%% Not while a listener of the name runs: another start may have finished while this waited
%% for the lock, and without its routes it would answer every request `404`.
forget_stopped(Name) ->
    case is_running(Name) of
        true ->
            ok;
        false ->
            _Erased = persistent_term:erase(?KEY(Name)),
            arizona_server_registry:listener_down(Name)
    end.

is_running(Name) ->
    try ranch:get_status(Name) of
        _Status -> true
    catch
        error:badarg -> false;
        %% It is on its way out.
        exit:_ -> false
    end.

%% What a request on the listener reads: the compiled routes and the per-session
%% limits, the same whether this adapter started the listener or mounted on it.
stash(Routes, Opts) ->
    %% The listener option set (compress, error_template, the reload route's URL) is
    %% core's, built from the routes and the options.
    BuildOpts = arizona_route:build_opts(Routes, Opts),
    #{
        routes => Routes,
        build_opts => BuildOpts,
        table => arizona_route_table:compile(Routes, BuildOpts, ?MODULE),
        ws_opts => ws_opts(Opts),
        max_content_length => maps:get(max_content_length, Opts, ?MAX_CONTENT_LENGTH),
        max_query_keys => query_key_limit(Opts)
    }.

ws_opts(#{ws_opts := #{} = WsOpts}) -> maps:merge(?WS_OPTS, WsOpts);
ws_opts(#{ws_opts := _}) -> config_error(ws_opts_not_a_map);
ws_opts(#{}) -> ?WS_OPTS.

query_key_limit(#{max_query_keys := Max}) when Max =:= infinity; is_integer(Max), Max >= 0 ->
    Max;
query_key_limit(#{max_query_keys := Bad}) ->
    config_error({bad_max_query_keys, named(Bad)});
query_key_limit(#{}) ->
    ?MAX_QUERY_KEYS.

suspend_owned(#{owner := self}, Name) ->
    ranch:suspend_listener(Name);
suspend_owned(#{owner := other}, _Name) ->
    ok.

start_listener(Name, none, SocketOpts, ProtoOpts) ->
    listener_result(cowboy:start_clear(Name, ranch_opts(SocketOpts), ProtoOpts));
start_listener(Name, Tls, TransportOpts, ProtoOpts) ->
    listener_result(
        arizona_cowboy_secrets:clean_reports(fun() ->
            cowboy:start_tls(Name, ranch_opts(TransportOpts ++ Tls), ProtoOpts)
        end)
    ).

ranch_opts(SocketOpts) ->
    #{socket_opts => SocketOpts, logger => arizona_cowboy_secrets}.

listener_result({error, Reason}) -> {error, arizona_cowboy_secrets:error_reason(Reason)};
listener_result(Started) -> Started.

%% Both without the options in the error.
routes(#{routes := Routes}) -> Routes;
routes(_Opts) -> config_error(missing_routes).

proto_opts(#{proto_opts := #{} = ProtoOpts}) -> ProtoOpts;
proto_opts(#{proto_opts := _}) -> config_error(proto_opts_not_a_map);
proto_opts(#{}) -> #{}.

%% The TLS options the listener serves with, or `none` for plain HTTP. `tls`
%% alone means https; either half of the pair without the other is refused
%% rather than served in cleartext.
tls(#{scheme := http, tls := _}) ->
    config_error(tls_with_http_scheme);
tls(#{tls := Tls}) ->
    is_proper_list(Tls) orelse config_error(tls_not_a_list),
    Tls;
tls(#{scheme := https}) ->
    config_error(https_requires_tls);
tls(#{scheme := http}) ->
    none;
tls(#{scheme := Scheme}) ->
    config_error({bad_scheme, named(Scheme)});
tls(#{}) ->
    none.

%% A value in the place of another option's may be a secret.
named(Value) when is_atom(Value); is_number(Value) -> Value;
named(_Value) -> redacted.

config_error(Reason) ->
    erlang:error(Reason, none, [{error_info, #{module => ?MODULE}}]).

transport_opts(Opts) ->
    TransportOpts = maps:get(transport_opts, Opts, []),
    is_proper_list(TransportOpts) orelse config_error(transport_opts_not_a_list),
    case lists:keymember(port, 1, TransportOpts) of
        true -> TransportOpts;
        false -> [{port, 4040} | TransportOpts]
    end.

is_proper_list(List) when is_integer(length(List)) -> true;
is_proper_list(_Other) -> false.

notify_sessions(Name, Deadline) ->
    lists:foreach(
        fun(Pid) -> Pid ! {arizona_cowboy_drain, Deadline} end,
        arizona_cowboy_in_flight:sessions(Name)
    ).

await_requests(Name, Deadline) ->
    Idle = arizona_cowboy_in_flight:is_idle(Name),
    case Idle orelse erlang:monotonic_time(millisecond) >= Deadline of
        true ->
            ok;
        false ->
            receive
            after 20 -> await_requests(Name, Deadline)
            end
    end.
