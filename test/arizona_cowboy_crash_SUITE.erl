-module(arizona_cowboy_crash_SUITE).
-moduledoc """
A crash in the app's code is logged, by Cowboy and by proc_lib, without the request: no
cookie, header, query or body of the visitor. The metadata of a line is the server's: Roadrunner
puts the path with its query there, crash or not.
""".
-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0]).
-export([init_per_suite/1]).
-export([end_per_suite/1]).
-export([init_per_testcase/2]).

-export([crash_is_logged_without_the_request/1]).
-export([upgrade_crash_is_logged_without_the_request/1]).
-export([middleware_catches_a_throw_whole/1]).
-export([throw_after_the_start_is_no_reply/1]).
-export([owned_listener_gets_a_throw_without_the_request/1]).
-export([own_middlewares_run_as_cowboy_runs_them/1]).
-export([uncaught_reply_is_logged_without_the_request/1]).
-export([log_says_what_is_wrong/1]).
-export([older_arizona_shows_only_the_form/1]).
-export([crashed_loop_hears_its_own_reason/1]).
-export([missing_key_is_named/1]).
-export([crash_is_answered_with_500/1]).

%% logger handler callback
-export([log/2]).

-define(SECRETS, ["S3CRETCOOKIE", "S3CRETAUTH", "S3CRETQUERY", "S3CRETBODY"]).

all() ->
    [
        crash_is_logged_without_the_request,
        upgrade_crash_is_logged_without_the_request,
        middleware_catches_a_throw_whole,
        throw_after_the_start_is_no_reply,
        owned_listener_gets_a_throw_without_the_request,
        own_middlewares_run_as_cowboy_runs_them,
        uncaught_reply_is_logged_without_the_request,
        log_says_what_is_wrong,
        older_arizona_shows_only_the_form,
        crashed_loop_hears_its_own_reason,
        missing_key_is_named,
        crash_is_answered_with_500
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(arizona),
    Port = pick_port(),
    C = arizona_cowboy_crash_controller,
    Checked = #{action => fine, middlewares => [{C, check}]},
    {ok, _} = arizona_cowboy_server:start(crashes, #{
        transport_opts => [{port, Port}],
        routes => [
            {post, <<"/", (atom_to_binary(Action))/binary>>, C, #{action => Action}}
         || Action <- [
                no_clause,
                bad_match,
                thrown,
                thrown_reply,
                thrown_request,
                thrown_text,
                linked,
                loop,
                streamed,
                last_words,
                bare_reply,
                text_status,
                bad_header,
                missing_key,
                swapped_reply,
                no_server,
                stream_without_fun
            ]
        ] ++
            [
                {post, ~"/checked", C, Checked},
                {live, ~"/page", C, #{middlewares => [{C, refuse}]}},
                {ws, ~"/ws", #{}}
            ]
    }),
    [{port, Port} | Config].

end_per_suite(Config) when is_list(Config) ->
    ok = arizona_cowboy_server:stop(crashes),
    ok = application:stop(arizona).

%% The first part of the path is for `arizona_cowboy_catching_middleware`.
throwing_routes() ->
    [
        {post, <<"/:middleware/", (atom_to_binary(Action))/binary>>,
            arizona_cowboy_crash_controller, #{
                action => Action
            }}
     || Action <- [
            thrown_reply, thrown_request, thrown_text, loop, throwing_stream, throwing_loop
        ]
    ].

pick_port() ->
    {ok, Listen} = gen_tcp:listen(0, []),
    {ok, Port} = inet:port(Listen),
    ok = gen_tcp:close(Listen),
    Port.

%% Arizona has `arizona_crash` since 0.6.1. Beside an older one the log says less.
init_per_testcase(Case, Config) ->
    IsOlder = code:ensure_loaded(arizona_crash) =/= {module, arizona_crash},
    case lists:member(Case, [log_says_what_is_wrong, missing_key_is_named]) of
        true when IsOlder -> {skip, "beside an older arizona"};
        _ when Case =:= older_arizona_shows_only_the_form, not IsOlder ->
            {skip, "beside a newer one"};
        _ ->
            Config
    end.

crash_is_logged_without_the_request(Config) ->
    [
        logged_without_secrets(Path, fun() -> post(Config, Path) end)
     || Path <- [
            ~"/no_clause",
            ~"/bad_match",
            ~"/thrown",
            ~"/linked",
            ~"/loop",
            ~"/streamed",
            ~"/checked"
        ]
    ].

upgrade_crash_is_logged_without_the_request(Config) ->
    logged_without_secrets(~"/ws", fun() -> upgrade(Config) end).

%% The same where the log shows values, or who develops would see something else.
middleware_catches_a_throw_whole(Config) when is_list(Config) ->
    [
        with_own_middleware(Redact, fun(Own) ->
            [
                begin
                    {ok, Answer} = post(Own, <<Kind/binary, Action/binary>>),
                    ?assertMatch({Kind, <<"HTTP/1.1 302", _/binary>>}, {Kind, Answer}),
                    ?assertNotEqual({Kind, nomatch}, {Kind, binary:match(Answer, Holds)})
                end
             || Kind <- [~"/catches/", ~"/sleeps_and_catches/"],
                {Action, Holds} <- [
                    {~"thrown_reply", ~"sid=S3CRETCOOKIE"}, {~"thrown_request", ~"x-method: POST"}
                ]
            ],
            {ok, Text} = post(Own, ~"/catches/thrown_text"),
            ?assertMatch({Redact, <<"HTTP/1.1 422", _/binary>>}, {Redact, Text}),
            ?assertNotEqual({Redact, nomatch}, {Redact, binary:match(Text, ~"x-mailbox: kept")})
        end)
     || Redact <- [true, false]
    ].

%% A second reply would crash Cowboy's connection, whose state holds the request.
throw_after_the_start_is_no_reply(Config) when is_list(Config) ->
    _ = with_own_middleware(true, fun(Own) ->
        [
            begin
                Text = logged_without_secrets(Path, fun() ->
                    {ok, <<"HTTP/1.1 200", _/binary>>} = post(Own, Path)
                end),
                ?assertNotEqual({Path, nomatch}, {Path, string:find(Text, "nocatch")}),
                ?assertEqual({Path, nomatch}, {Path, string:find(Text, "cowboy_http,")})
            end
         || Path <- [~"/catches/throwing_stream", ~"/catches/throwing_loop"]
        ]
    end).

%% On a listener that another framework started, nothing of this adapter's stands outside of the
%% middlewares, so what is thrown is cleaned before they get it.
owned_listener_gets_a_throw_without_the_request(Config) when is_list(Config) ->
    Port = pick_port(),
    {ok, _} = cowboy:start_clear(owned, [{port, Port}], #{
        middlewares => [arizona_cowboy_catching_middleware]
    }),
    ok = arizona_cowboy_server:mount(owned, #{routes => throwing_routes()}),
    Owned = [{port, Port}],
    try
        %% It answers with the cookie it caught, which is `redacted`.
        ?assertMatch({ok, <<"HTTP/1.1 500", _/binary>>}, post(Owned, ~"/catches/thrown_reply")),
        %% What holds nothing private it gets as it was thrown.
        {ok, Text} = post(Owned, ~"/catches/thrown_text"),
        ?assertMatch(<<"HTTP/1.1 422", _/binary>>, Text),
        ?assertNotEqual(nomatch, binary:match(Text, ~"name is taken")),
        [
            logged_without_secrets(Path, fun() -> post(Owned, Path) end)
         || Path <- [~"/looks/thrown_reply", ~"/looks/thrown_request"]
        ]
    after
        ok = arizona_cowboy_server:unmount(owned),
        ok = cowboy:stop_listener(owned)
    end.

%% By a middleware that only looks at the answer, one that makes an error of a throw, one that
%% hands the request on, one that has the process hibernate first, and the adapter's own chain.
uncaught_reply_is_logged_without_the_request(Config) ->
    %% The loop has secrets in its mailbox and its dictionary, too.
    Actions = [~"thrown_reply", ~"thrown_request", ~"loop"],
    _ = with_own_middleware(true, fun(Own) ->
        [
            logged_without_secrets(Path, fun() -> post(Own, Path) end)
         || Kind <- [~"/looks/", ~"/raises/", ~"/hands_on/", ~"/sleeps/"],
            Action <- Actions,
            Path <- [<<Kind/binary, Action/binary>>]
        ]
    end),
    [
        logged_without_secrets(Path, fun() -> post(Config, Path) end)
     || Path <- [~"/thrown_reply", ~"/thrown_request"]
    ].

%% They run in their order, and Cowboy's own among them, where the app puts them.
own_middlewares_run_as_cowboy_runs_them(Config) when is_list(Config) ->
    Port = pick_port(),
    Handler = {"/cowboy", arizona_cowboy_catching_middleware, []},
    Dispatch = cowboy_router:compile([{'_', [Handler]}]),
    {ok, _} = arizona_cowboy_server:start(own_middleware, #{
        transport_opts => [{port, Port}],
        proto_opts => #{
            middlewares => [arizona_cowboy_middleware, cowboy_router, cowboy_handler],
            env => #{dispatch => Dispatch}
        },
        routes => throwing_routes()
    }),
    try
        Own = [{port, Port}],
        ?assertMatch({ok, <<"HTTP/1.1 200", _/binary>>}, post(Own, ~"/cowboy")),
        ?assertMatch({ok, <<"HTTP/1.1 404", _/binary>>}, post(Own, ~"/nowhere")),
        logged_without_secrets(~"/looks", fun() -> post(Own, ~"/looks/thrown_reply") end)
    after
        ok = arizona_cowboy_server:stop(own_middleware)
    end.

with_own_middleware(Redact, Fun) ->
    Port = pick_port(),
    ok = application:set_env(arizona, log, #{redact => Redact}),
    {ok, _} = arizona_cowboy_server:start(own_middleware, #{
        transport_opts => [{port, Port}],
        proto_opts => #{middlewares => [arizona_cowboy_catching_middleware]},
        routes => throwing_routes()
    }),
    try
        Fun([{port, Port}])
    after
        ok = arizona_cowboy_server:stop(own_middleware),
        ok = application:unset_env(arizona, log)
    end.

%% An app may throw an improper list.
-dialyzer({no_improper_lists, older_arizona_shows_only_the_form/1}).
older_arizona_shows_only_the_form(Config) when is_list(Config) ->
    Raised = fun(Class, Reason) ->
        try
            arizona_cowboy_crash:without_request(fun() -> erlang:raise(Class, Reason, []) end)
        catch
            Class1:Reason1 -> {Class1, Reason1}
        end
    end,
    [
        ?assertEqual({Class, Expected}, Raised(Class, Reason))
     || Class <- [error, exit],
        {Reason, Expected} <- [
            {{badmatch, {error, enoent}}, {badmatch, {error, enoent}}},
            {{badmatch, #{~"password" => ~"secret"}}, {badmatch, redacted}},
            {{told, "secret", [secret], 5511987654321}, {told, redacted, redacted, redacted}},
            {~"secret", redacted},
            {noproc, noproc}
        ]
    ],
    %% What is thrown may be a reply that somebody catches.
    Page = binary:copy(~"<p>taken</p>", 1000),
    [
        ?assertEqual({throw, Reply}, Raised(throw, Reply))
     || Reply <- [{respond, 422, Page}, {halt, 404}, [stop, "text"], {error, {taken, "name"}}]
    ],
    Deep = lists:foldl(fun(_, Acc) -> [Acc] end, 1, lists:seq(1, 700)),
    [
        ?assertEqual({throw, Expected}, Raised(throw, Thrown))
     || {Thrown, Expected} <- [
            {{respond, 302, [{~"set-cookie", ~"secret"}]}, {respond, redacted, redacted}},
            {{respond, 302, [{"Set-Cookie", "secret"}]}, {respond, redacted, redacted}},
            {{refused, {'Cookie', ~"secret"}}, {refused, {'Cookie', redacted}}},
            {{go, ~"/in", #{method => ~"GET"}}, {go, redacted, redacted}},
            {{seen, [a | #{}]}, {seen, redacted}},
            {{deep, Deep}, {deep, redacted}}
        ]
    ].

log_says_what_is_wrong(Config) ->
    [
        begin
            Text = logged_without_secrets(Path, fun() -> post(Config, Path) end),
            [?assertNotEqual({Path, S, nomatch}, {Path, S, string:find(Text, S)}) || S <- Said]
        end
     || {Path, Said} <- [
            {~"/bare_reply", ["{200,[],redacted}"]},
            {~"/text_status", ["bad_reply", "redacted,[],"]},
            {~"/bad_header", ["bad_reply_header", "x-count", "nope"]},
            {~"/swapped_reply", ["bad_reply", "{redacted,200}"]},
            {~"/missing_key", ["missing_binding"]},
            {~"/no_server", ["noproc", "no_such_server"]}
        ]
    ].

%% `erl_error` makes its sentence from these arguments: the missing key, and those there are.
missing_key_is_named(Config) when is_list(Config) ->
    try
        arizona_cowboy_crash:without_request(fun() ->
            arizona_template:get(nmae, #{name => ~"secret"})
        end)
    catch
        error:missing_binding:Stacktrace ->
            ?assertMatch(
                [{arizona_template, get, [nmae, #{name := Hidden}], _} | _] when is_atom(Hidden),
                Stacktrace
            )
    end.

%% A fault that is known before the status is sent is not a `200` that breaks off.
crash_is_answered_with_500(Config) ->
    [
        ?assertMatch({Path, {ok, <<"HTTP/1.1 500", _/binary>>}}, {Path, post(Config, Path)})
     || Path <- [~"/no_clause", ~"/bare_reply", ~"/no_server", ~"/stream_without_fun", ~"/checked"]
    ].

%% The controller's last call says what happened, not what may be logged.
crashed_loop_hears_its_own_reason(Config) ->
    true = register(?FUNCTION_NAME, self()),
    _ = post(Config, ~"/last_words"),
    receive
        {last_words, Reason} -> ?assertMatch({crash, error, {told, <<_:3000/binary>>}}, Reason)
    after 5000 -> error(no_last_words)
    end.

%% The crash `Request` causes is logged, with the place it happened at and no secret.
logged_without_secrets(Path, Request) ->
    ok = logger:add_handler(?MODULE, ?MODULE, #{config => self()}),
    try
        {ok, _Answer} = Request(),
        Text = lists:flatten(io_lib:format("~0tp", [reports()])),
        ?assertNotEqual({Path, nomatch}, {Path, string:find(Text, "arizona_")}),
        [?assertEqual({Path, S, false}, {Path, S, holds(Text, S)}) || S <- ?SECRETS],
        Text
    after
        ok = logger:remove_handler(?MODULE)
    end.

%% As text, or as the numbers of its bytes.
holds(Text, Secret) ->
    Bytes = lists:flatten(lists:join(",", [integer_to_list(C) || C <- Secret])),
    string:find(Text, Secret) =/= nomatch orelse string:find(Text, Bytes) =/= nomatch.

%% Without the `path` Roadrunner adds to the metadata of every line, crash or not: it has
%% the query.
log(#{meta := Meta} = Event, #{config := Pid}) ->
    Pid ! {?MODULE, Event#{meta => maps:remove(path, Meta)}}.

%% Every report until none comes for a while: they come from other processes.
reports() ->
    receive
        {?MODULE, Event} -> [Event | more_reports()]
    after 5000 -> []
    end.

more_reports() ->
    receive
        {?MODULE, Event} -> [Event | more_reports()]
    after 300 -> []
    end.

post(Config, Path) ->
    send(Config, [~"POST ", Path, ~"?q=S3CRETQUERY"], ~"content-length: 12\r\n\r\nb=S3CRETBODY").

upgrade(Config) ->
    send(Config, ~"GET /ws?_az_path=/page&q=S3CRETQUERY", [
        ~"connection: Upgrade\r\nupgrade: websocket\r\nsec-websocket-version: 13\r\n",
        ~"sec-websocket-key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
    ]).

send(Config, Line, Rest) ->
    {ok, Sock} = gen_tcp:connect("localhost", ?config(port, Config), [binary, {active, false}]),
    ok = gen_tcp:send(Sock, [
        Line,
        ~" HTTP/1.1\r\nhost: localhost\r\ncookie: s=S3CRETCOOKIE\r\n",
        ~"authorization: Bearer S3CRETAUTH\r\n",
        Rest
    ]),
    %% It stays open until the case ends: a server may stop a request whose client is gone before
    %% it has logged the crash.
    gen_tcp:recv(Sock, 0, 5000).
