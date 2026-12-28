-module(arizona_cowboy_http2_SUITE).
-moduledoc """
The `host` header an HTTP/2 or HTTP/3 request has none of, made from its authority:
what Arizona's Origin check compares a request's `Origin` with, on a controller
route, a WebSocket upgrade and a navigate alike.
""".
-include_lib("stdlib/include/assert.hrl").

%% These hand the adapter a Cowboy request with only the keys it reads.
-dialyzer(
    {nowarn_function, [
        host_is_the_authority/1,
        host_over_http1_is_the_header_sent/1,
        a_navigate_keeps_the_host/1,
        host/1
    ]}
).

-export([all/0]).
-export([init_per_suite/1]).
-export([end_per_suite/1]).

-export([a_same_origin_post_is_served/1]).
-export([an_authority_on_the_default_port_has_none/1]).
-export([a_cross_origin_post_is_403/1]).
-export([an_https_page_behind_a_tls_proxy_is_served/1]).
-export([a_websocket_opens_from_its_own_origin_only/1]).
-export([host_is_the_authority/1]).
-export([host_over_http1_is_the_header_sent/1]).
-export([a_navigate_keeps_the_host/1]).

-define(LISTENER, http2).
-define(EVIL, ~"https://evil.example").

all() ->
    [
        a_same_origin_post_is_served,
        an_authority_on_the_default_port_has_none,
        a_cross_origin_post_is_403,
        an_https_page_behind_a_tls_proxy_is_served,
        a_websocket_opens_from_its_own_origin_only,
        host_is_the_authority,
        host_over_http1_is_the_header_sent,
        a_navigate_keeps_the_host
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(arizona),
    {ok, _} = application:ensure_all_started(gun),
    Port = pick_port(),
    {ok, _} = arizona_cowboy_server:start(?LISTENER, #{
        transport_opts => [{port, Port}],
        tls => tls_opts(),
        routes => [
            {post, ~"/hello", arizona_cowboy_smoke_controller, #{state => #{body => ~"hi"}}},
            {live, ~"/live", arizona_cowboy_echo_page, #{}},
            {ws, ~"/ws", #{}}
        ]
    }),
    [{port, Port} | Config].

end_per_suite(Config) when is_list(Config) ->
    ok = arizona_cowboy_server:stop(?LISTENER),
    ok = application:stop(gun),
    ok = application:stop(arizona).

%% --------------------------------------------------------------------
%% Cases
%% --------------------------------------------------------------------

%% The listener's port is not the scheme's default, so the authority names it, and
%% another port of the same host is another origin.
a_same_origin_post_is_served(Config) ->
    Origin = <<"https://", (authority(Config))/binary>>,
    ?assertEqual({200, ~"hi"}, post(Config, [{~"origin", Origin}])),
    ?assertMatch({403, _}, post(Config, [{~"origin", ~"https://localhost"}])).

%% Behind a port forward the page's port is the default one, which neither its
%% `Origin` nor its authority names.
an_authority_on_the_default_port_has_none(Config) ->
    Host = {~"host", ~"app.example"},
    ?assertEqual({200, ~"hi"}, post(Config, [Host, {~"origin", ~"https://app.example"}])),
    ?assertMatch({403, _}, post(Config, [Host, {~"origin", ~"https://app.example:8443"}])),
    IPv6 = {~"host", ~"[::1]:8443"},
    ?assertEqual({200, ~"hi"}, post(Config, [IPv6, {~"origin", ~"https://[::1]:8443"}])).

a_cross_origin_post_is_403(Config) ->
    ?assertMatch({403, _}, post(Config, [{~"origin", ?EVIL}])),
    %% The plain-http page on the same authority is another origin.
    Http = <<"http://", (authority(Config))/binary>>,
    ?assertMatch({403, _}, post(Config, [{~"origin", Http}])).

%% A proxy that ends TLS may forward over cleartext HTTP/2: the page's `Origin` is https
%% on a connection that is not, with or without `X-Forwarded-Proto`.
an_https_page_behind_a_tls_proxy_is_served(Config) when is_list(Config) ->
    Name = http2_clear,
    Port = pick_port(),
    {ok, _} = arizona_cowboy_server:start(Name, #{
        transport_opts => [{port, Port}],
        routes => [{post, ~"/hello", arizona_cowboy_smoke_controller, #{state => #{body => ~"hi"}}}]
    }),
    Clear = [{port, Port}, {transport, tcp}],
    Host = {~"host", ~"app.example"},
    Https = {~"origin", ~"https://app.example"},
    Forwarded = {~"x-forwarded-proto", ~"https"},
    try
        ?assertEqual({200, ~"hi"}, post(Clear, [Host, Https])),
        ?assertEqual({200, ~"hi"}, post(Clear, [Host, Https, Forwarded])),
        Http = {~"origin", ~"http://app.example"},
        ?assertMatch({403, _}, post(Clear, [Host, Http, Forwarded])),
        ?assertMatch({403, _}, post(Clear, [Host, {~"origin", ?EVIL}]))
    after
        ok = arizona_cowboy_server:stop(Name)
    end.

a_websocket_opens_from_its_own_origin_only(Config) ->
    Origin = <<"https://", (authority(Config))/binary>>,
    ?assertEqual(upgraded, upgrade(Config, Origin)),
    ?assertEqual({response, 403}, upgrade(Config, ?EVIL)).

%% The authority is what counts, whatever a `host` header beside it names (Cowboy
%% itself refuses a request where the two differ).
host_is_the_authority(Config) when is_list(Config) ->
    [
        ?assertEqual(
            Expected,
            host(#{
                version => Version, scheme => Scheme, host => Host, port => Port, headers => Headers
            })
        )
     || Version <- ['HTTP/2', 'HTTP/3'],
        Headers <- [#{}, #{~"host" => ~"evil.example"}],
        {Expected, Scheme, Host, Port} <- [
            {~"app.example", ~"https", ~"app.example", 443},
            {~"app.example", ~"http", ~"app.example", 80},
            {~"app.example:80", ~"https", ~"app.example", 80},
            {~"app.example:443", ~"http", ~"app.example", 443},
            {~"app.example:8443", ~"https", ~"app.example", 8443},
            {~"[::1]", ~"https", ~"[::1]", 443},
            {~"[::1]:8443", ~"https", ~"[::1]", 8443}
        ]
    ].

host_over_http1_is_the_header_sent(Config) when is_list(Config) ->
    Req = #{version => 'HTTP/1.1', scheme => ~"http", host => ~"app.example", port => 80},
    ?assertEqual(~"App.example:80", host(Req#{headers => #{~"host" => ~"App.example:80"}})),
    %% HTTP/1.0 may name no host, and then none is made up.
    ?assertEqual(
        undefined, host(Req#{version => 'HTTP/1.0', host => <<>>, headers => #{}})
    ).

%% A navigate runs its route's middlewares, the Origin check among them, on a request
%% rebuilt from the upgrade's.
a_navigate_keeps_the_host(Config) when is_list(Config) ->
    Raw = #{
        ref => ?LISTENER,
        method => ~"CONNECT",
        version => 'HTTP/2',
        scheme => ~"https",
        host => ~"app.example",
        port => 8443,
        path => ~"/ws",
        qs => <<>>,
        headers => #{}
    },
    {ok, _Handler, _Opts, Req} = arizona_cowboy_req:resolve_route(~"/live", <<>>, Raw),
    ?assertMatch({#{~"host" := ~"app.example:8443"}, _}, arizona_req:headers(Req)).

%% --------------------------------------------------------------------
%% Helpers
%% --------------------------------------------------------------------

host(CowboyReq) ->
    maps:get(~"host", arizona_cowboy_req:parse_headers(CowboyReq), undefined).

authority(Config) ->
    <<"localhost:", (integer_to_binary(proplists:get_value(port, Config)))/binary>>.

post(Config, Headers) ->
    with_connection(Config, fun(Conn) ->
        Stream = gun:post(Conn, ~"/hello", Headers, ~""),
        case gun:await(Conn, Stream, 5000) of
            {response, fin, Status, _} ->
                {Status, <<>>};
            {response, nofin, Status, _} ->
                {ok, Body} = gun:await_body(Conn, Stream, 5000),
                {Status, Body}
        end
    end).

upgrade(Config, Origin) ->
    with_connection(Config, fun(Conn) ->
        Stream = gun:ws_upgrade(Conn, ~"/ws?_az_path=/live", [{~"origin", Origin}]),
        receive
            {gun_upgrade, Conn, Stream, [~"websocket"], _Headers} -> upgraded;
            {gun_response, Conn, Stream, _IsFin, Status, _Headers} -> {response, Status}
        after 5000 -> ct:fail(no_answer)
        end
    end).

with_connection(Config, Fun) ->
    {ok, Conn} = gun:open("localhost", proplists:get_value(port, Config), #{
        transport => proplists:get_value(transport, Config, tls),
        tls_opts => [{verify, verify_none}],
        protocols => [http2],
        http2_opts => #{notify_settings_changed => true}
    }),
    try
        {ok, http2} = gun:await_up(Conn, 5000),
        %% A client may use extended CONNECT once the server's SETTINGS allowed it.
        receive
            {gun_notify, Conn, settings_changed, #{enable_connect_protocol := true}} -> ok
        after 5000 -> ct:fail(no_connect_protocol)
        end,
        Fun(Conn)
    after
        ok = gun:close(Conn)
    end.

%% A port the OS just handed out, so parallel runs do not collide.
pick_port() ->
    {ok, Listen} = gen_tcp:listen(0, [{reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    ok = gen_tcp:close(Listen),
    Port.

%% Self-signed server options, in memory.
tls_opts() ->
    Key = fun() -> public_key:generate_key({rsa, 2048, 65537}) end,
    Chain = fun() ->
        #{root => [{key, Key()}, {digest, sha256}], peer => [{key, Key()}, {digest, sha256}]}
    end,
    #{server_config := ServerConf} = public_key:pkix_test_data(#{
        server_chain => Chain(), client_chain => Chain()
    }),
    ServerConf.
