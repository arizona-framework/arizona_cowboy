-module(arizona_cowboy_smoke_SUITE).
-moduledoc """
Boots a listener through `arizona_cowboy_server` and serves a controller route. The
adapter's full contract is verified by arizona's conformance suite, which runs
against this package from arizona's test profile.
""".
-include_lib("stdlib/include/assert.hrl").

-export([all/0]).
-export([init_per_suite/1]).
-export([end_per_suite/1]).

-export([serves_a_controller_route/1]).
-export([refuses_a_nul_in_a_header/1]).
-export([joins_a_repeated_header_without_its_empty_value/1]).
-export([answers_unknown_paths_and_methods/1]).
-export([stops_once/1]).
-export([error_template_is_threaded_only_when_set/1]).
-export([named_report_shows_the_crash/1]).
-export([crashing_template_is_plain_text/1]).
-export([unconfigured_crash_is_plain_text/1]).
-export([configured_template_answers_the_crash/1]).
-export([each_request_gets_its_own_id/1]).
-export([a_rewrapped_request_keeps_its_id/1]).
-export([a_transformed_response_mints_no_id/1]).
-export([an_odd_cookie_does_not_refuse_the_request/1]).
-export([cookies_are_read_leniently/1]).

all() ->
    [
        serves_a_controller_route,
        refuses_a_nul_in_a_header,
        joins_a_repeated_header_without_its_empty_value,
        answers_unknown_paths_and_methods,
        stops_once,
        error_template_is_threaded_only_when_set,
        named_report_shows_the_crash,
        crashing_template_is_plain_text,
        unconfigured_crash_is_plain_text,
        configured_template_answers_the_crash,
        each_request_gets_its_own_id,
        a_rewrapped_request_keeps_its_id,
        a_transformed_response_mints_no_id,
        an_odd_cookie_does_not_refuse_the_request,
        cookies_are_read_leniently
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(arizona),
    Port = pick_port(),
    {ok, _} = arizona_cowboy_server:start(smoke, #{
        transport_opts => [{port, Port}],
        routes => [
            {get, ~"/hello", arizona_cowboy_smoke_controller, #{state => #{body => ~"hi"}}},
            {get, ~"/id", arizona_cowboy_smoke_controller, #{state => request_id}},
            {get, ~"/rewrapped_id", arizona_cowboy_smoke_controller, #{state => rewrapped_id}},
            {get, ~"/repeated_header", arizona_cowboy_smoke_controller, #{
                state => repeated_header
            }},
            {get, ~"/cookies", arizona_cowboy_smoke_controller, #{state => cookies}},
            {get, ~"/nul_header", arizona_cowboy_smoke_controller, #{state => nul_header}},
            {asset, ~"/static", {dir, filename:dirname(code:which(?MODULE))}, #{}}
        ]
    }),
    [{port, Port} | Config].

end_per_suite(Config) when is_list(Config) ->
    _ = arizona_cowboy_server:stop(smoke),
    ok = application:stop(arizona).

serves_a_controller_route(Config) ->
    ?assertMatch({200, <<"hi">>}, request(Config, ~"GET", ~"/hello")).

%% A NUL in a response header is no header any response may carry: refused with a
%% 500, as Cowboy itself refuses a CR or LF, never sent on.
refuses_a_nul_in_a_header(Config) ->
    Head = head(Config, ~"/nul_header"),
    ?assertMatch(<<"HTTP/1.1 500 ", _/binary>>, Head),
    ?assertEqual(nomatch, binary:match(Head, <<0>>)).

joins_a_repeated_header_without_its_empty_value(Config) ->
    Head = head(Config, ~"/repeated_header"),
    ?assertMatch(<<"HTTP/1.1 200 ", _/binary>>, Head),
    ?assertMatch({_, _}, binary:match(Head, ~"\r\nx-list: a, b\r\n")).

%% Cowboy does not close the socket of a crashed request at once, so the head is
%% read alone rather than up to the close.
head(Config, Path) ->
    {ok, Sock} = gen_tcp:connect("localhost", proplists:get_value(port, Config), [
        binary, {active, false}
    ]),
    ok = gen_tcp:send(Sock, [~"GET ", Path, ~" HTTP/1.1\r\nhost: localhost\r\n\r\n"]),
    Head = recv_head(Sock, <<>>),
    ok = gen_tcp:close(Sock),
    Head.

recv_head(Sock, Acc) ->
    case binary:match(Acc, ~"\r\n\r\n") of
        nomatch ->
            {ok, Data} = gen_tcp:recv(Sock, 0, 5000),
            recv_head(Sock, <<Acc/binary, Data/binary>>);
        _Found ->
            Acc
    end.

answers_unknown_paths_and_methods(Config) ->
    ?assertMatch({404, _}, request(Config, ~"GET", ~"/nope")),
    ?assertMatch({405, _}, request(Config, ~"POST", ~"/hello")).

stops_once(Config) when is_list(Config) ->
    {ok, _} = arizona_cowboy_server:start(smoke_stop, #{
        transport_opts => [{port, pick_port()}],
        routes => []
    }),
    ?assertEqual(ok, arizona_cowboy_server:stop(smoke_stop)),
    ?assertEqual({error, not_found}, arizona_cowboy_server:stop(smoke_stop)).

%% Core has no default error template, so the listener passes `error_template` on
%% to its live routes only when its config sets one, and `reload_url` when it
%% serves a reload route.
error_template_is_threaded_only_when_set(Config) when is_list(Config) ->
    {ok, _} = arizona_cowboy_server:start(smoke_no_page, #{
        transport_opts => [{port, pick_port()}],
        routes => []
    }),
    {ok, _} = arizona_cowboy_server:start(smoke_page, #{
        transport_opts => [{port, pick_port()}],
        routes => [{reload, ~"/arizona/reload", #{}}],
        error_template => {my_error_template, render}
    }),
    try
        ?assertEqual(#{compress => true}, build_opts(smoke_no_page)),
        ?assertEqual(
            #{
                compress => true,
                error_template => {my_error_template, render},
                reload_url => ~"/arizona/reload"
            },
            build_opts(smoke_page)
        )
    after
        ok = arizona_cowboy_server:stop(smoke_no_page),
        ok = arizona_cowboy_server:stop(smoke_page)
    end.

%% A listener naming `arizona_error_template` answers an `?html` route's crash
%% with the HTML backend's crash report, naming the request's ID.
named_report_shows_the_crash(Config) when is_list(Config) ->
    Port = pick_port(),
    {ok, _} = arizona_cowboy_server:start(smoke_report, #{
        transport_opts => [{port, Port}],
        routes => [
            {live, ~"/crash", arizona_cowboy_smoke_crash, #{}},
            {reload, ~"/arizona/reload", #{}}
        ],
        error_template => {arizona_error_template, render}
    }),
    try
        {Status, Body} = request([{port, Port}], ~"GET", ~"/crash"),
        ?assertEqual(500, Status),
        ?assertNotEqual(nomatch, binary:match(Body, ~"<title>500 -- Server Error</title>")),
        ?assertNotEqual(nomatch, binary:match(Body, ~"crash_on_mount")),
        ?assertNotEqual(nomatch, binary:match(Body, ~"Request ID: "))
    after
        ok = arizona_cowboy_server:stop(smoke_report)
    end.

%% A listener error template that crashes is answered with plain text naming
%% only the request's ID, never the crash.
crashing_template_is_plain_text(Config) when is_list(Config) ->
    Port = pick_port(),
    {ok, _} = arizona_cowboy_server:start(smoke_crashing_template, #{
        transport_opts => [{port, Port}],
        routes => [
            {live, ~"/crash", arizona_cowboy_smoke_crash, #{}},
            {reload, ~"/arizona/reload", #{}}
        ],
        error_template => {arizona_cowboy_smoke_error_page, crash}
    }),
    try
        {Status, Head, Body} = request_head([{port, Port}], ~"GET", ~"/crash"),
        ?assertEqual(500, Status),
        ?assertNotEqual(nomatch, binary:match(Head, ~"content-type: text/plain")),
        ?assertMatch(
            {match, _}, re:run(Body, ~"^Internal Server Error\nRequest ID: [0-9a-f]{16}\n$")
        )
    after
        ok = arizona_cowboy_server:stop(smoke_crashing_template)
    end.

%% With no `error_template` there is no page, on a listener serving a reload route
%% too: plain text naming only the request's ID, which the adapter generated,
%% never cached.
unconfigured_crash_is_plain_text(Config) when is_list(Config) ->
    Port = pick_port(),
    {ok, _} = arizona_cowboy_server:start(smoke_unconfigured, #{
        transport_opts => [{port, Port}],
        routes => [
            {live, ~"/crash", arizona_cowboy_smoke_crash, #{}},
            {reload, ~"/arizona/reload", #{}}
        ]
    }),
    try
        {Status, Head, Body} = request_head([{port, Port}], ~"GET", ~"/crash"),
        ?assertEqual(500, Status),
        ?assertNotEqual(nomatch, binary:match(Head, ~"content-type: text/plain")),
        ?assertNotEqual(nomatch, binary:match(Head, ~"cache-control: no-store")),
        ?assertMatch(
            {match, _}, re:run(Body, ~"^Internal Server Error\nRequest ID: [0-9a-f]{16}\n$")
        )
    after
        ok = arizona_cowboy_server:stop(smoke_unconfigured)
    end.

%% The listener's `error_template` answers the crash.
configured_template_answers_the_crash(Config) when is_list(Config) ->
    Port = pick_port(),
    {ok, _} = arizona_cowboy_server:start(smoke_configured_template, #{
        transport_opts => [{port, Port}],
        routes => [{live, ~"/crash", arizona_cowboy_smoke_crash, #{}}],
        error_template => {arizona_cowboy_smoke_error_page, render}
    }),
    try
        {Status, Head, Body} = request_head([{port, Port}], ~"GET", ~"/crash"),
        ?assertEqual(500, Status),
        ?assertNotEqual(nomatch, binary:match(Head, ~"content-type: text/html")),
        %% The page's own markup holds the ID (slot markers sit around it).
        ?assertNotEqual(nomatch, binary:match(Body, ~"Sorry. Request ID: ")),
        ?assertMatch({match, _}, re:run(Body, ~"-->[0-9a-f]{16}<!--")),
        ?assertEqual(nomatch, binary:match(Body, ~"crash_on_mount"))
    after
        ok = arizona_cowboy_server:stop(smoke_configured_template)
    end.

%% Cowboy gives a request no ID, so the adapter mints one per request.
each_request_gets_its_own_id(Config) when is_list(Config) ->
    Ids = [request_id_of(Config) || _ <- lists:seq(1, 3)],
    ?assertEqual(3, length(lists:usort(Ids))),
    [?assertMatch({match, _}, re:run(Id, ~"^[0-9a-f]{16}$")) || Id <- Ids].

%% A request wrapped again from the raw value one wrap returned (as a navigate's
%% rebuild does) keeps that request's ID.
a_rewrapped_request_keeps_its_id(Config) when is_list(Config) ->
    {200, Body} = request(Config, ~"GET", ~"/rewrapped_id"),
    [Id, Again] = binary:split(Body, ~" "),
    ?assertMatch({match, _}, re:run(Id, ~"^[0-9a-f]{16}$")),
    ?assertEqual(Id, Again).

%% An asset never reaches Arizona: its response is only transformed, and the
%% transform reads the client scheme off the raw request, so no `arizona_req`
%% is built and no ID minted (a controller's request is, once).
a_transformed_response_mints_no_id(Config) when is_list(Config) ->
    MFA = {arizona_cowboy_req, new, 1},
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    try
        Asset = <<"/static/", (atom_to_binary(?MODULE))/binary, ".beam">>,
        ?assertMatch({200, _}, request(Config, ~"GET", Asset)),
        ?assertEqual({call_count, 0}, erlang:trace_info(MFA, call_count)),
        ?assertMatch({200, <<"hi">>}, request(Config, ~"GET", ~"/hello")),
        ?assertEqual({call_count, 1}, erlang:trace_info(MFA, call_count))
    after
        erlang:trace_pattern(MFA, false, [call_count])
    end.

request_id_of(Config) ->
    {200, Id} = request(Config, ~"GET", ~"/id"),
    Id.

%% The build options a listener's routes were compiled with.
build_opts(Name) ->
    #{build_opts := BuildOpts} = persistent_term:get({arizona_cowboy_server, Name}),
    BuildOpts.

%% Cowboy's own parser raises on each of these, which was a `400` or a `500`.
an_odd_cookie_does_not_refuse_the_request(Config) ->
    Many = iolist_to_binary(
        lists:join(~"; ", [[~"c", integer_to_binary(N), ~"=1"] || N <- lists:seq(1, 101)])
    ),
    [
        ?assertMatch({Cookie, 200}, {Cookie, cookie_status(Config, Cookie)})
     || Cookie <- [~"=x", ~"a=1; =x", ~"a=1; b=\t", Many]
    ].

cookie_status(Config, Cookie) ->
    {ok, Sock} = gen_tcp:connect("localhost", proplists:get_value(port, Config), [
        binary, {active, false}
    ]),
    ok = gen_tcp:send(Sock, [
        ~"GET /cookies HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\ncookie: ",
        Cookie,
        ~"\r\n\r\n"
    ]),
    {ok, <<"HTTP/1.1 ", Status:3/binary, _/binary>>} = gen_tcp:recv(Sock, 0, 5000),
    ok = gen_tcp:close(Sock),
    binary_to_integer(Status).

%% The request is not a whole one, which Dialyzer would have `cowboy_req` refuse.
-dialyzer({nowarn_function, cookies_are_read_leniently/1}).
cookies_are_read_leniently(Config) when is_list(Config) ->
    Read = fun(Cookie) ->
        arizona_cowboy_req:parse_cookies(cowboy_request(#{~"cookie" => Cookie}))
    end,
    ?assertEqual([], arizona_cowboy_req:parse_cookies(cowboy_request(#{}))),
    [
        ?assertEqual({Cookie, Expected}, {Cookie, Read(Cookie)})
     || {Cookie, Expected} <:- [
            {<<>>, []},
            {~"=x", []},
            {~"foo", []},
            {~"a=1; foo; =x; b=2", [{~"a", ~"1"}, {~"b", ~"2"}]},
            {~"a=1;;b=2;", [{~"a", ~"1"}, {~"b", ~"2"}]},
            {~" a = 1 ;\tb=", [{~"a", ~"1"}, {~"b", <<>>}]},
            {~"a=b=c; a=2", [{~"a", ~"b=c"}, {~"a", ~"2"}]},
            {~"a=\"q s\",x", [{~"a", ~"\"q s\",x"}]},
            {<<"a=", 255>>, [{~"a", <<255>>}]}
        ]
    ].

%% Only what reading its cookies takes.
cowboy_request(Headers) ->
    #{method => ~"GET", path => ~"/", qs => <<>>, version => 'HTTP/1.1', headers => Headers}.

%% A port the OS just handed out, so parallel runs do not collide.
pick_port() ->
    {ok, Listen} = gen_tcp:listen(0, [{reuseaddr, true}]),
    {ok, Port} = inet:port(Listen),
    ok = gen_tcp:close(Listen),
    Port.

%% One HTTP/1.1 request on its own connection; the status and the body after
%% the head (the server closes, so read to the end).
request(Config, Method, Path) ->
    {Status, _Head, Body} = request_head(Config, Method, Path),
    {Status, Body}.

%% As `request/3`, with the head too, lowercased.
request_head(Config, Method, Path) ->
    {ok, Sock} = gen_tcp:connect("localhost", proplists:get_value(port, Config), [
        binary, {active, false}
    ]),
    ok = gen_tcp:send(Sock, [
        Method,
        ~" ",
        Path,
        ~" HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n",
        ~"content-length: 0\r\n\r\n"
    ]),
    Response = recv_all(Sock, <<>>),
    ok = gen_tcp:close(Sock),
    [Head, Body] = binary:split(Response, ~"\r\n\r\n"),
    <<"HTTP/1.1 ", Code:3/binary, _/binary>> = Head,
    {binary_to_integer(Code), string:lowercase(Head), Body}.

recv_all(Sock, Acc) ->
    case gen_tcp:recv(Sock, 0, 5000) of
        {ok, Data} -> recv_all(Sock, <<Acc/binary, Data/binary>>);
        {error, closed} -> Acc
    end.
