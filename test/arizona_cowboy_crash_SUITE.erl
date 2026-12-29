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

-export([crash_is_logged_without_the_request/1]).
-export([upgrade_crash_is_logged_without_the_request/1]).
-export([middleware_catches_a_throw_without_the_request/1]).
-export([uncaught_reply_is_logged_without_the_request/1]).
-export([reason_loses_only_the_request/1]).
-export([log_says_what_is_wrong/1]).
-export([crashed_loop_hears_its_own_reason/1]).
-export([reason_is_cut_to_what_a_log_needs/1]).
-export([missing_key_is_named/1]).
-export([crash_is_answered_with_500/1]).

%% logger handler callback
-export([log/2]).

-define(SECRETS, ["S3CRETCOOKIE", "S3CRETAUTH", "S3CRETQUERY", "S3CRETBODY"]).

all() ->
    [
        crash_is_logged_without_the_request,
        upgrade_crash_is_logged_without_the_request,
        middleware_catches_a_throw_without_the_request,
        uncaught_reply_is_logged_without_the_request,
        reason_loses_only_the_request,
        log_says_what_is_wrong,
        crashed_loop_hears_its_own_reason,
        reason_is_cut_to_what_a_log_needs,
        missing_key_is_named,
        crash_is_answered_with_500
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(arizona),
    {ok, Listen} = gen_tcp:listen(0, []),
    {ok, Port} = inet:port(Listen),
    ok = gen_tcp:close(Listen),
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

%% A middleware of the app's own that runs Arizona's and catches: it gets no request and no
%% cookie. That is the same where the log shows values, or who develops would not see it.
middleware_catches_a_throw_without_the_request(Config) when is_list(Config) ->
    [
        with_own_middleware(Redact, fun(Own) ->
            [
                ?assertMatch(
                    {Redact, Path, {ok, <<"HTTP/1.1 500", _/binary>>}},
                    {Redact, Path, post(Own, Path)}
                )
             || Path <- [~"/catches/thrown_reply", ~"/catches/thrown_request"]
            ]
        end)
     || Redact <- [true, false]
    ].

%% By a middleware that only looks at the answer, one that makes an error of a throw, one that
%% hands the request on, and the adapter's own chain.
uncaught_reply_is_logged_without_the_request(Config) ->
    Actions = [~"thrown_reply", ~"thrown_request"],
    _ = with_own_middleware(true, fun(Own) ->
        [
            logged_without_secrets(Path, fun() -> post(Own, Path) end)
         || Kind <- [~"/looks/", ~"/raises/", ~"/hands_on/"],
            Action <- Actions,
            Path <- [<<Kind/binary, Action/binary>>]
        ]
    end),
    [
        logged_without_secrets(Path, fun() -> post(Config, Path) end)
     || Path <- [~"/thrown_reply", ~"/thrown_request"]
    ].

with_own_middleware(Redact, Fun) ->
    {ok, Listen} = gen_tcp:listen(0, []),
    {ok, Port} = inet:port(Listen),
    ok = gen_tcp:close(Listen),
    ok = application:set_env(arizona, log, #{redact => Redact}),
    {ok, _} = arizona_cowboy_server:start(own_middleware, #{
        transport_opts => [{port, Port}],
        proto_opts => #{middlewares => [arizona_cowboy_catching_middleware]},
        routes => [
            {post, <<Prefix/binary, (atom_to_binary(Action))/binary>>,
                arizona_cowboy_crash_controller, #{action => Action}}
         || Prefix <- [~"/catches/", ~"/looks/", ~"/raises/", ~"/hands_on/"],
            Action <- [thrown_reply, thrown_request]
        ]
    }),
    try
        Fun([{port, Port}])
    after
        ok = arizona_cowboy_server:stop(own_middleware),
        ok = application:unset_env(arizona, log)
    end.

%% An app's reason may hold one.
-dialyzer({no_improper_lists, reason_loses_only_the_request/1}).
reason_loses_only_the_request(Config) when is_list(Config) ->
    Call = {gen_server, call, [auth, {login, secret}]},
    Req = #{adapter => some_req, raw => secret, method => ~"GET"},
    Info = {error_info, #{module => erl_erts_errors, cause => {1, binary, type, secret}}},
    Kept = {error_info, #{module => erl_erts_errors, cause => {1, binary, type, redacted}}},
    [
        ?assertEqual({Class, Expected}, raised(Class, Reason))
     || {Class, Reason, Expected} <- [
            {error, {told, {error, [1 | 2]}}, {told, {error, [1 | 2]}}},
            {error, {badkey, id}, {badkey, id}},
            {error, {badfun, ~"secret"}, {badfun, redacted}},
            {error, {badmatch, #{~"password" => ~"secret"}},
                {badmatch, #{~"password" => redacted}}},
            {error, {badmatch, {error, enoent}}, {badmatch, {error, enoent}}},
            {error, {badarg, ~"secret"}, {badarg, redacted}},
            {error, {badmatch, #{5511987654321 => a}}, {badmatch, #{redacted => redacted}}},
            {error, {badmatch, #{{phone, 5511987654321} => a}},
                {badmatch, #{{phone, redacted} => redacted}}},
            {error, {badkey, 5511987654321}, {badkey, redacted}},
            {error, {badbool, 'and', #{~"password" => ~"secret"}},
                {badbool, 'and', #{~"password" => redacted}}},
            {error, {badmatch, #{~"secret@example.org" => 1, id => ~"secret"}},
                {badmatch, #{redacted => redacted, id => redacted}}},
            {error, {case_clause, {login, ~"secret"}}, {case_clause, {login, redacted}}},
            {error, {{badmatch, ~"secret"}, [{m, f, [1], []}]},
                {{badmatch, redacted}, [{m, f, 1, []}]}},
            {error, {told, {[{~"s", secret}], Req}}, {told, {redacted, redacted}}},
            {error, {told, {ok, ~"password=secret", Req}}, {told, {ok, redacted, redacted}}},
            {throw, {~"secret", Req}, {redacted, redacted}},
            {throw, [refused, ~"secret", Req], [refused, redacted, redacted]},
            {throw, {refused, #{told => ~"secret", req => Req}},
                {refused, #{told => redacted, req => redacted}}},
            {throw, {refused, {missing_role, admin}, Req},
                {refused, {missing_role, admin}, redacted}},
            {throw, {refused, #{~"Authorization" => ~"secret", ~"host" => h}},
                {refused, #{~"Authorization" => redacted, ~"host" => h}}},
            {error, {told, [{~"cookie", ~"secret"}, {~"host", h}]},
                {told, [{~"cookie", redacted}, {~"host", h}]}},
            {error, {upstream, 503, #{method => ~"GET", headers => []}},
                {upstream, 503, #{method => ~"GET", headers => []}}},
            {error, {badkey, ~"user_id"}, {badkey, ~"user_id"}},
            {error, {badkey, ~"Content-Type"}, {badkey, ~"Content-Type"}},
            {error, {badkey, ~"token9f3b"}, {badkey, redacted}},
            {error, {badkey, id, #{a => secret}}, {badkey, id, redacted}},
            {error, {badkey, ~"user\n"}, {badkey, redacted}},
            {error, {badkey, ~"abcdefghijklmnopqrstuv"}, {badkey, redacted}},
            {error, {badarity, {fun erlang:node/0, [secret]}}, {badarity, {fun erlang:node/0, 1}}},
            {error, {exception, undef, [{m, f, [secret], []}]},
                {exception, undef, [{m, f, 1, []}]}},
            {error, {told, #{adapter => pump, raw => 1, method => fast}},
                {told, #{adapter => pump, raw => 1, method => fast}}},
            {error, {told, {error, {timeout, Call}}},
                {told, {error, {timeout, {gen_server, call, [auth, redacted]}}}}},
            {exit, {{{told, 1}, [{m, f, [Req], []}]}, Call}, {
                {{told, 1}, [{m, f, 1, []}]}, {gen_server, call, [auth, redacted]}
            }},
            {error, {unsupported_type, {id, ~"secret"}}, {unsupported_type, redacted}},
            %% What only looks like a call or a stack frame says what went wrong.
            {error, {told, {error, invalid, ["taken"]}}, {told, {error, invalid, ["taken"]}}},
            {error, {refused, {error, db_down, "refused"}}, {refused, {error, db_down, "refused"}}},
            {error, {told, {ok, rows, []}}, {told, {ok, rows, []}}},
            {error, {told, {error, db, "08006", "refused"}},
                {told, {error, db, "08006", "refused"}}},
            {throw, [#{Req => [Req | Req]}], [#{redacted => [redacted | redacted]}]},
            {exit, {badarg, [{m, f, 2, [Info]}]}, {badarg, [{m, f, 2, [Kept]}]}},
            {exit, {undef, [{m, f, [Req, 1], [{line, 3}]}]}, {undef, [{m, f, 2, [{line, 3}]}]}},
            {exit, {m, f, [Req], [Req]}, {m, f, [redacted], [redacted]}},
            {exit, {timeout, Call}, {timeout, {gen_server, call, [auth, redacted]}}}
        ]
    ].

%% An action that fails to match on a decoded body has all of it in the reason. Printed whole,
%% each level would be indented further than the one above it.
-dialyzer({no_improper_lists, reason_is_cut_to_what_a_log_needs/1}).
reason_is_cut_to_what_a_log_needs(Config) when is_list(Config) ->
    Deep = lists:foldl(fun(_, Acc) -> #{~"a" => Acc} end, 1, lists:seq(1, 700)),
    Rows = lists:duplicate(20000, [~"a", null]),
    Long = binary:copy(~"x", 1000000),
    [
        begin
            {error, {told, Cut}} = raised(error, {told, Term}),
            ?assert(iolist_size(io_lib:format("~p", [Cut])) < 100000)
        end
     || Term <- [Deep, Rows, Long, #{Long => Rows}, {Deep, [Rows | Deep]}]
    ],
    %% What fits stays whole.
    Small = #{~"name" => ~"Ada", ~"tags" => [~"a", [1, 2.5, {ok, nil}]]},
    ?assertEqual({error, {told, Small}}, raised(error, {told, Small})),
    %% A reply that is thrown may be caught above.
    Reply = {respond, 422, Long, lists:seq(1, 5000)},
    ?assertEqual({throw, Reply}, raised(throw, Reply)),
    {throw, Thrown} = raised(throw, {respond, Deep}),
    ?assert(iolist_size(io_lib:format("~p", [Thrown])) < 100000).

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

raised(Class, Reason) ->
    try
        arizona_cowboy_crash:without_request(fun() -> erlang:raise(Class, Reason, []) end)
    catch
        Class1:Reason1 -> {Class1, Reason1}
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
    Answer = gen_tcp:recv(Sock, 0, 5000),
    ok = gen_tcp:close(Sock),
    Answer.
