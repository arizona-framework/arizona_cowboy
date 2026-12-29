-module(arizona_cowboy_smoke_SUITE).
-moduledoc """
Boots a listener through `arizona_cowboy_server` and serves a controller route. The
adapter's full contract is verified by arizona's conformance suite, which runs
against this package from arizona's test profile.
""".
-include_lib("stdlib/include/assert.hrl").

%% `ssl` hands `lookup/3` the identity.
-hank([{unnecessary_function_arguments, [{lookup, 3}]}]).

-export([all/0]).
-export([init_per_suite/1]).
-export([end_per_suite/1]).

-export([serves_a_controller_route/1]).
-export([client_files_are_asked_for_again/1]).
-export([refuses_a_nul_in_a_header/1]).
-export([joins_a_repeated_header_without_its_empty_value/1]).
-export([answers_unknown_paths_and_methods/1]).
-export([stops_once/1]).
-export([recompile_brings_no_stopped_listener_back/1]).
-export([a_stop_during_a_start_takes_no_routes_away/1]).
-export([a_start_survives_a_new_primary_config/1]).
-export([error_template_is_threaded_only_when_set/1]).
-export([named_report_shows_the_crash/1]).
-export([crashing_template_is_plain_text/1]).
-export([unconfigured_crash_is_plain_text/1]).
-export([configured_template_answers_the_crash/1]).
-export([refused_start_tells_no_secret/1]).
-export([websocket_crash_tells_no_session/1]).
-export([refused_tls_option_is_named_without_its_value/1]).
-export([options_ssl_skips_do_not_stop_the_start/1]).
-export([report_of_another_form_does_not_crash_the_filter/1]).
-export([starts_at_once_leave_one_listener/1]).
-export([error_reason_shows_paths_and_harmless_options/1]).
-export([taken_port_tells_no_pre_shared_key/1]).
-export([starts_with_an_inet_backend/1]).
-export([missing_file_is_named/1]).
-export([each_request_gets_its_own_id/1]).
-export([a_rewrapped_request_keeps_its_id/1]).
-export([a_transformed_response_mints_no_id/1]).
-export([an_odd_cookie_does_not_refuse_the_request/1]).
-export([cookies_are_read_leniently/1]).

all() ->
    [
        serves_a_controller_route,
        client_files_are_asked_for_again,
        refuses_a_nul_in_a_header,
        joins_a_repeated_header_without_its_empty_value,
        answers_unknown_paths_and_methods,
        stops_once,
        recompile_brings_no_stopped_listener_back,
        a_stop_during_a_start_takes_no_routes_away,
        a_start_survives_a_new_primary_config,
        error_template_is_threaded_only_when_set,
        named_report_shows_the_crash,
        crashing_template_is_plain_text,
        unconfigured_crash_is_plain_text,
        configured_template_answers_the_crash,
        refused_start_tells_no_secret,
        websocket_crash_tells_no_session,
        refused_tls_option_is_named_without_its_value,
        options_ssl_skips_do_not_stop_the_start,
        report_of_another_form_does_not_crash_the_filter,
        starts_at_once_leave_one_listener,
        error_reason_shows_paths_and_harmless_options,
        taken_port_tells_no_pre_shared_key,
        starts_with_an_inet_backend,
        missing_file_is_named,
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
            {asset, ~"/client", {priv_dir, arizona, "static/assets/js"}},
            {asset, ~"/own", {priv_dir, arizona, "static/assets/js"}, #{
                cache_control => ~"max-age=5"
            }},
            {asset, ~"/other", {dir, filename:join(code:lib_dir(arizona_cowboy), "ebin")}},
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

%% A browser asks for the client's files at each load, so it has the new ones after an
%% upgrade. A route's own word wins, and other files are left to it.
client_files_are_asked_for_again(Config) ->
    [
        begin
            {200, Head, _Body} = request_head(Config, ~"GET", Path),
            ?assertEqual({Path, Expected}, {Path, cache_control(Head)})
        end
     || {Path, Expected} <- [
            {~"/client/arizona.min.js", ~"no-cache"},
            {~"/own/arizona.min.js", ~"max-age=5"},
            {~"/other/arizona_cowboy.app", none}
        ]
    ].

cache_control(Head) ->
    case re:run(Head, ~"\r\ncache-control: ([^\r]*)", [{capture, all_but_first, binary}]) of
        {match, [Value]} -> Value;
        nomatch -> none
    end.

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

%% Whichever comes first, a listener that runs has its routes.
a_stop_during_a_start_takes_no_routes_away(Config) when is_list(Config) ->
    Name = ?FUNCTION_NAME,
    Routes = [
        {get, <<"/r", (integer_to_binary(N))/binary>>, arizona_cowboy_smoke_controller, #{}}
     || N <- lists:seq(1, 300)
    ],
    [
        begin
            {Pid, MRef} = spawn_monitor(fun() ->
                {ok, _} = arizona_cowboy_server:start(Name, #{
                    transport_opts => [{port, 0}], routes => Routes
                })
            end),
            ok = busy_wait(Us),
            _ = arizona_cowboy_server:stop(Name),
            receive
                {'DOWN', MRef, process, Pid, _Reason} -> ok
            after 10000 -> error(start_hangs)
            end,
            Runs = lists:member(Name, maps:keys(ranch:info())),
            Has = arizona_cowboy_server:find_listener(Name) =/= error,
            ?assertEqual({Us, Runs}, {Us, Has}),
            _ = arizona_cowboy_server:stop(Name)
        end
     || Us <- lists:seq(0, 5000, 50)
    ].

busy_wait(Us) ->
    Until = erlang:monotonic_time(microsecond) + Us,
    busy_wait_until(Until).

busy_wait_until(Until) ->
    case erlang:monotonic_time(microsecond) >= Until of
        true -> ok;
        false -> busy_wait_until(Until)
    end.

%% It takes every primary filter away, the one of a TLS start included.
a_start_survives_a_new_primary_config(Config) when is_list(Config) ->
    #{} = Primary = logger:get_primary_config(),
    ?assertEqual(
        started,
        arizona_cowboy_secrets:clean_reports(fun() ->
            ok = logger:set_primary_config(Primary#{filters => []}),
            started
        end)
    ),
    ok = logger:set_primary_config(Primary).

%% The routes are many, so that the unmount falls into the time they compile.
recompile_brings_no_stopped_listener_back(Config) when is_list(Config) ->
    Routes = [
        {get, <<"/r", (integer_to_binary(N))/binary>>, arizona_cowboy_smoke_controller, #{}}
     || N <- lists:seq(1, 5000)
    ],
    [
        begin
            ok = arizona_cowboy_server:mount(?FUNCTION_NAME, #{routes => Routes}),
            {Pid, MRef} = spawn_monitor(fun arizona_cowboy_server:recompile_routes/0),
            timer:sleep(Ms),
            ok = arizona_cowboy_server:unmount(?FUNCTION_NAME),
            receive
                {'DOWN', MRef, process, Pid, Reason} -> ?assertEqual(normal, Reason)
            after 10000 -> error(recompile_hangs)
            end,
            ?assertEqual({Ms, error}, {Ms, arizona_cowboy_server:find_listener(?FUNCTION_NAME)})
        end
     || Ms <- [0, 1, 2, 5, 10, 20]
    ].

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
%% A listener's options may hold a TLS key and its password, and an app that starts one
%% itself logs what the start raises, stack trace included.
refused_start_tells_no_secret(Config) when is_list(Config) ->
    Tls = [{key, {'PrivateKeyInfo', ~"S3CRETKEY"}}, {password, "S3CRETPASS"}],
    Https = #{scheme => https, tls => Tls, routes => []},
    [
        try arizona_cowboy_server:start(refused, Opts) of
            Started -> error({started, Started})
        catch
            error:Reason:Stacktrace ->
                Told = lists:flatten(io_lib:format("~0tp", [{Reason, Stacktrace}])),
                [
                    ?assertEqual({Name, nomatch}, {Name, string:find(Told, Secret)})
                 || Secret <- ["S3CRETKEY", "S3CRETPASS"]
                ],
                %% What is wrong is still told.
                ?assertEqual(Name, error_name(Reason))
        end
     || {Name, Opts} <:- [
            {tls_with_http_scheme, Https#{scheme => http}},
            {https_requires_tls, #{
                scheme => https, routes => [], proto_opts => #{env => #{x => Tls}}
            }},
            {bad_max_query_keys, Https#{max_query_keys => -1}},
            {bad_max_query_keys, Https#{max_query_keys => "S3CRETPASS"}},
            {bad_scheme, #{scheme => "S3CRETPASS", routes => []}},
            {ws_opts_not_a_map, Https#{ws_opts => Tls}},
            {missing_routes, maps:remove(routes, Https)},
            {options_not_a_map, maps:to_list(Https)},
            {transport_opts_not_a_list, Https#{transport_opts => #{socket_opts => Tls}}},
            {tls_not_a_list, Https#{tls => maps:from_list(Tls)}},
            {proto_opts_not_a_map, Https#{proto_opts => [{tls, Tls}]}}
        ]
    ].

%% `ssl` returns the value of an option it refuses. Ranch, proc_lib and a supervisor log
%% what it returns.
refused_tls_option_is_named_without_its_value(Config) when is_list(Config) ->
    File = code:which(?MODULE),
    [
        begin
            {{error, Reason}, Logged} = logged(fun() ->
                arizona_cowboy_server:start(refused, #{
                    transport_opts => [{port, 0}], tls => Tls, routes => []
                })
            end),
            ?assertNotEqual({Name, []}, {Name, Logged}),
            Text = lists:flatten(io_lib:format("~0tp", [[Reason | Logged]])),
            ?assertEqual({Name, nomatch}, {Name, string:find(Text, "S3CRET")}),
            %% As the numbers of its bytes.
            ?assertEqual({Name, nomatch}, {Name, string:find(Text, "83,51,67,82,69,84")}),
            ?assertNotEqual({Name, nomatch}, {Name, string:find(Text, atom_to_list(Name))})
        end
     || {Name, Tls} <- [
            {key, [{certfile, File}, {key, ~"S3CRET"}]},
            {key, [{certfile, File}, {key, {no_type, ~"S3CRET"}}]},
            {key, [{cert, ~"C"}, {key, #{algorithm => rsa, engin => x, password => "S3CRET"}}]},
            {key, [{certs_keys, [#{cert => ~"C", key => ~"S3CRET"}]}]},
            {password, [{certfile, File}, {password, {"S3CRET"}}]},
            {certs_keys, [{certs_keys, ~"S3CRET"}]},
            {cert, [{cert, {ok, ~"S3CRET"}}]},
            {keyfile, [{cert, ~"C"}, {keyfile, "S3CRET"}]},
            {certfile, [{certfile, "S3CRET"}]},
            {listen_error, [{cert, ~"C"}, {"password", "S3CRET"}]},
            {ranch_acceptors_sup, [{cert, ~"C"}, {sni_hosts, [{~"a.test", [{key, ~"S3CRET"}]}]}]}
        ]
    ],
    ?assertEqual({error, not_found}, arizona_cowboy_server:stop(refused)),
    %% The filter that cleans the reports is there for the start alone.
    #{filters := Filters} = logger:get_primary_config(),
    Filter = fun arizona_cowboy_secrets:filter/2,
    ?assertEqual([], [Id || {Id, {Fun, _}} <- Filters, Fun =:= Filter]).

%% The one that comes second is told so, and the listener has its routes.
starts_at_once_leave_one_listener(Config) when is_list(Config) ->
    Route = {get, ~"/hello", arizona_cowboy_smoke_controller, #{state => #{body => ~"hi"}}},
    [
        begin
            Port = pick_port(),
            Opts = #{transport_opts => [{port, Port}], routes => [Route]},
            Self = self(),
            Starters = [
                spawn_link(fun() -> Self ! {self(), arizona_cowboy_server:start(twice, Opts)} end)
             || _ <- [1, 2, 3]
            ],
            Results = [
                receive
                    {Starter, Result} -> Result
                after 10000 -> no_answer
                end
             || Starter <- Starters
            ],
            ?assertMatch([{ok, _}], [Started || {ok, _} = Started <- Results]),
            ?assertEqual(2, length([E || {error, {already_started, twice}} = E <- Results])),
            ?assertMatch({200, ~"hi"}, request([{port, Port}], ~"GET", ~"/hello")),
            ok = arizona_cowboy_server:stop(twice)
        end
     || _ <- lists:seq(1, 10)
    ].

%% An error may hold one.
-dialyzer({no_improper_lists, error_reason_shows_paths_and_harmless_options/1}).
error_reason_shows_paths_and_harmless_options(Config) when is_list(Config) ->
    [
        ?assertEqual({Opt, Shown}, {Opt, arizona_cowboy_secrets:error_reason(Opt)})
     || {Opt, Shown} <-
            [
                {Same, Same}
             || Same <- [
                    {certfile, {"priv/tls/fullchain", enoent}},
                    {keyfile, {~"tls/server.p8", enoent}},
                    {keyfile, {"/etc/tls/key", eacces}},
                    {ip, {local, ~"/run/app.sock"}},
                    {ifaddr, {127, 0, 0, 1}},
                    {bind_to_device, ~"eth0"},
                    {netns, "/run/netns/a"},
                    {depth, "3"},
                    eaddrinuse
                ]
            ] ++
                [
                    {{keyfile, {"MIIE/vgIBADANBg", enoent}}, {keyfile, {redacted, enoent}}},
                    {{keyfile, {"my.secret", enoent}}, {keyfile, {redacted, enoent}}},
                    {{certfile, {"-----BEGIN x/y", enoent}}, {certfile, {redacted, enoent}}},
                    {{passwrd, "secret"}, {passwrd, redacted}},
                    {[{m, f, [secret], []} | secret], [{m, f, 1, []}]}
                ]
    ].

report_of_another_form_does_not_crash_the_filter(Config) when is_list(Config) ->
    [
        ?assertEqual(
            Expected,
            arizona_cowboy_secrets:filter(
                #{level => error, msg => {report, Report}, meta => #{}}, []
            )
        )
     || {Expected, Report} <- [
            {ignore, #{label => {supervisor, start_error}, report => [{offender, [{id, other}]}]}},
            {ignore, #{label => {proc_lib, crash}, report => [[], []]}},
            {stop, #{
                label => {supervisor, start_error},
                report => [{offender, [{id, ranch_acceptors_sup}]}]
            }},
            {ignore, #{hello => world}}
        ]
    ].

%% Which options are right is for `ssl` to say: it skips some beside others.
options_ssl_skips_do_not_stop_the_start(Config) when is_list(Config) ->
    Chain = #{root => [], intermediates => [], peer => []},
    #{server_config := Server} = public_key:pkix_test_data(#{
        server_chain => Chain, client_chain => Chain
    }),
    CertKey = maps:from_list([Opt || {Name, _} = Opt <- Server, Name =:= cert orelse Name =:= key]),
    [
        begin
            Opts = #{transport_opts => [{port, 0}], tls => Tls, routes => []},
            ?assertMatch({ok, _}, arizona_cowboy_server:start(skipped, Opts)),
            ok = arizona_cowboy_server:stop(skipped)
        end
     || Tls <- [
            [{certs_keys, [CertKey]}, {password, undefined}],
            [{certs_keys, [CertKey]}, {key, ~"bad"}, {keyfile, "none"}],
            [{certfile, "none"}, {keyfile, "none"} | maps:to_list(CertKey)]
        ]
    ].

%% What `Fun` returns, and every event logged while it ran.
logged(Fun) ->
    Log = arizona_cowboy_crash_SUITE,
    ok = logger:add_handler(?MODULE, Log, #{config => self()}),
    try
        {Fun(), logged_events(Log)}
    after
        ok = logger:remove_handler(?MODULE)
    end.

logged_events(Log) ->
    receive
        {Log, Event} -> [Event | logged_events(Log)]
    after 100 -> []
    end.

%% Ranch logs the options then, and `user_lookup_fun` holds the keys in its state.
taken_port_tells_no_pre_shared_key(Config) when is_list(Config) ->
    {ok, Listen} = gen_tcp:listen(0, []),
    {ok, Port} = inet:port(Listen),
    Log = arizona_cowboy_crash_SUITE,
    ok = logger:add_handler(?FUNCTION_NAME, Log, #{config => self()}),
    try
        {error, eaddrinuse} = arizona_cowboy_server:start(taken, psk_opts([{port, Port}])),
        receive
            {Log, Event} ->
                Text = lists:flatten(io_lib:format("~0tp", [Event])),
                ?assertNotEqual(nomatch, string:find(Text, "user_lookup_fun")),
                ?assertEqual(nomatch, string:find(Text, "S3CRETPSK"))
        after 5000 -> error(nothing_logged)
        end
    after
        ok = logger:remove_handler(?FUNCTION_NAME),
        ok = gen_tcp:close(Listen)
    end.

%% The lookup still gets its state, and `inet_backend` its place as the first option.
starts_with_an_inet_backend(Config) when is_list(Config) ->
    {ok, _} = arizona_cowboy_server:start(psk, psk_opts([{inet_backend, socket}, {port, 0}])),
    try
        {ok, Socket} = ssl:connect(
            "localhost",
            ranch:get_port(psk),
            [
                {verify, verify_none},
                {versions, ['tlsv1.2']},
                {ciphers, psk_ciphers()},
                {psk_identity, "client"},
                {user_lookup_fun, {fun lookup/3, ~"S3CRETPSK"}}
            ],
            5000
        ),
        ok = ssl:close(Socket)
    after
        ok = arizona_cowboy_server:stop(psk)
    end.

%% What `ssl` finds wrong itself is told as before, with the path of the file.
missing_file_is_named(Config) when is_list(Config) ->
    ?assertMatch(
        {error, {
            {shutdown,
                {failed_to_start_child, _,
                    {listen_error, _, {options, {certfile, {"/no/such.pem", _}}}}}},
            _
        }},
        arizona_cowboy_server:start(refused, #{
            transport_opts => [{port, 0}], tls => [{certfile, "/no/such.pem"}], routes => []
        })
    ).

psk_opts(TransportOpts) ->
    #{
        transport_opts => TransportOpts,
        routes => [],
        tls => [
            {versions, ['tlsv1.2']},
            {ciphers, psk_ciphers()},
            {user_lookup_fun, {fun lookup/3, ~"S3CRETPSK"}},
            {sni_hosts, [{"a.test", [{user_lookup_fun, {fun lookup/3, ~"S3CRETPSK"}}]}]}
        ]
    }.

psk_ciphers() ->
    [#{key_exchange => psk, cipher => aes_128_gcm, mac => aead, prf => sha256}].

lookup(psk, _Identity, Key) -> {ok, Key}.

error_name(Reason) when is_tuple(Reason) -> element(1, Reason);
error_name(Reason) -> Reason.

%% The server logs what this one raises, with the session among the arguments. Arizona's
%% socket catches and logs a crash after it.
websocket_crash_tells_no_session(Config) when is_list(Config) ->
    try arizona_cowboy_handler:websocket_init(#{listener => smoke, ws => ~"S3CRET"}) of
        Result -> error({no_crash, Result})
    catch
        Class:Reason:Stacktrace ->
            Told = lists:flatten(io_lib:format("~0tp", [{Class, Reason, Stacktrace}])),
            ?assertEqual(nomatch, string:find(Told, "S3CRET")),
            ?assertNotEqual(nomatch, string:find(Told, "arizona_ws"))
    end.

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
