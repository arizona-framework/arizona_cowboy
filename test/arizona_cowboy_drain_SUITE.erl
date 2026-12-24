-module(arizona_cowboy_drain_SUITE).
-moduledoc """
What a drain reaches and waits for: the listener's live sessions and the
requests in flight on it, on this node only.

A drain that must end by itself is given longer than the suite's timetrap, so
one that hangs fails its test.
""".
-include_lib("stdlib/include/assert.hrl").

-export([suite/0]).
-export([all/0]).
-export([init_per_suite/1]).
-export([end_per_suite/1]).

-export([drain_closes_the_live_sessions/1]).
-export([notify_drain_closes_them_and_keeps_accepting/1]).
-export([drain_reaches_only_its_listener/1]).
-export([drain_waits_for_a_request_in_flight/1]).
-export([drain_gives_up_at_the_deadline/1]).
-export([drain_does_not_wait_for_a_killed_session/1]).
-export([a_process_killed_while_it_is_added_leaves_nothing/1]).
-export([drain_leaves_the_other_nodes_sessions_open/1]).
-export([a_tracker_crash_loses_no_session/1]).
-export([sessions_open_while_the_tracker_is_stuck/1]).

%% Called on the peer nodes.
-export([peer_listen/1]).
-export([peer_subscribe/1]).
-export([peer_await_subscriber/1]).
-ignore_xref([peer_listen/1]).
-ignore_xref([peer_subscribe/1]).
-ignore_xref([peer_await_subscriber/1]).

-define(TIMETRAP, 60000).
-define(PAST_TIMETRAP, 2 * ?TIMETRAP).

suite() ->
    [{timetrap, ?TIMETRAP}].

all() ->
    [
        drain_closes_the_live_sessions,
        notify_drain_closes_them_and_keeps_accepting,
        drain_reaches_only_its_listener,
        drain_waits_for_a_request_in_flight,
        drain_gives_up_at_the_deadline,
        drain_does_not_wait_for_a_killed_session,
        a_process_killed_while_it_is_added_leaves_nothing,
        drain_leaves_the_other_nodes_sessions_open,
        a_tracker_crash_loses_no_session,
        sessions_open_while_the_tracker_is_stuck
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(arizona),
    Config.

end_per_suite(Config) when is_list(Config) ->
    ok = application:stop(arizona).

drain_closes_the_live_sessions(Config) when is_list(Config) ->
    Port = listen(drain_sessions),
    Socks = [ws_open(Port) || _ <- lists:seq(1, 3)],
    ?assertEqual(ok, arizona_cowboy_server:drain(drain_sessions, ?PAST_TIMETRAP)),
    ?assertEqual([1001, 1001, 1001], [ws_close_code(Sock) || Sock <- Socks]),
    ?assertEqual({error, not_found}, arizona_cowboy_server:drain(drain_sessions, 5000)).

notify_drain_closes_them_and_keeps_accepting(Config) when is_list(Config) ->
    Port = listen(drain_notify),
    try
        Sock = ws_open(Port),
        ?assertEqual(ok, arizona_cowboy_server:notify_drain(drain_notify, 5000)),
        ?assertEqual(1001, ws_close_code(Sock)),
        %% A session opened since is told by the next one.
        Again = ws_open(Port),
        ?assertEqual(ok, arizona_cowboy_server:notify_drain(drain_notify, 5000)),
        ?assertEqual(1001, ws_close_code(Again))
    after
        ok = arizona_cowboy_server:stop(drain_notify)
    end.

drain_reaches_only_its_listener(Config) when is_list(Config) ->
    Port = listen(drain_one),
    OtherPort = listen(drain_other),
    try
        Sock = ws_open(Port),
        Other = ws_open(OtherPort),
        ?assertEqual(ok, arizona_cowboy_server:drain(drain_one, ?PAST_TIMETRAP)),
        ?assertEqual(1001, ws_close_code(Sock)),
        ?assert(ws_answers_ping(Other))
    after
        ok = arizona_cowboy_server:stop(drain_other)
    end.

%% Cowboy lets a running request finish as its listener stops, so the response
%% arriving proves nothing: the drain itself must see the request, and stop the
%% listener only once it is gone.
drain_waits_for_a_request_in_flight(Config) when is_list(Config) ->
    Port = listen(drain_request),
    {Sock, Action} = held_request(Port),
    {Drain, MRef} = spawn_monitor(fun() ->
        receive
            go -> exit({drained, arizona_cowboy_server:drain(drain_request, ?PAST_TIMETRAP)})
        after 5000 -> error(never_told_to_drain)
        end
    end),
    IsIdle = {arizona_cowboy_in_flight, is_idle, 1},
    Stop = {cowboy, stop_listener, 1},
    {module, cowboy} = code:ensure_loaded(cowboy),
    1 = erlang:trace_pattern(IsIdle, [{'_', [], [{return_trace}]}], []),
    1 = erlang:trace_pattern(Stop, true, []),
    1 = erlang:trace(Drain, true, [call]),
    try
        Drain ! go,
        ?assertEqual({is_idle, false}, next_drain_step(Drain)),
        Action ! release,
        ?assertMatch({ok, <<"HTTP/1.1 200", _/binary>>}, gen_tcp:recv(Sock, 0, 5000)),
        ?assertEqual([{is_idle, true}, stop_listener], drain_steps_after_busy(Drain)),
        receive
            {'DOWN', MRef, process, Drain, Result} -> ?assertEqual({drained, ok}, Result)
        after 5000 -> error(never_drained)
        end
    after
        erlang:trace_pattern(IsIdle, false, []),
        erlang:trace_pattern(Stop, false, [])
    end.

drain_gives_up_at_the_deadline(Config) when is_list(Config) ->
    Port = listen(drain_deadline),
    {_Sock, Action} = held_request(Port),
    MRef = monitor(process, Action),
    ?assertEqual(ok, arizona_cowboy_server:drain(drain_deadline, 200)),
    receive
        {'DOWN', MRef, process, Action, _} -> ok
    after 5000 -> error(request_outlived_the_drain)
    end.

%% A session killed outright runs no cleanup of its own.
drain_does_not_wait_for_a_killed_session(Config) when is_list(Config) ->
    Port = listen(drain_killed),
    Sock = ws_open(Port),
    [Session] = arizona_cowboy_in_flight:sessions(drain_killed),
    exit(Session, kill),
    ?assertEqual({error, closed}, gen_tcp:recv(Sock, 0, 5000)),
    ?assertEqual(ok, arizona_cowboy_server:drain(drain_killed, ?PAST_TIMETRAP)).

%% Cowboy kills a request's process when its client hangs up, at any point of its
%% being added. The scheduler switches a process out once it has spent its
%% reductions, so starting each one at a different distance from that limit stops
%% some of them between any two steps, where the kill then finds them. One left
%% behind keeps the listener busy for good, and the timetrap fails the test.
a_process_killed_while_it_is_added_leaves_nothing(Config) when is_list(Config) ->
    {ok, _} = application:ensure_all_started(arizona_cowboy),
    [kill_while_added(drain_added, 3900 + I rem 120) || I <- lists:seq(1, 20000)],
    await_idle(drain_added).

%% Every node of a cluster runs its listener under the same name, and a rolling
%% deploy drains one of them.
drain_leaves_the_other_nodes_sessions_open(Config) when is_list(Config) ->
    {Peer1, Node1} = start_peer(),
    {Peer2, _Node2} = start_peer(),
    try
        Port1 = peer:call(Peer1, ?MODULE, peer_listen, [drain_cluster]),
        Port2 = peer:call(Peer2, ?MODULE, peer_listen, [drain_cluster]),
        true = peer:call(Peer2, net_kernel, connect_node, [Node1]),
        Sock1 = ws_open(Port1),
        Sock2 = ws_open(Port2),
        %% The nodes share core's pubsub groups, and a node hears of another's
        %% members in the order they joined: once the first knows this one, it
        %% would know a session put in a group before it, too.
        ok = peer:call(Peer2, ?MODULE, peer_subscribe, [drain_cluster_seen]),
        ok = peer:call(Peer1, ?MODULE, peer_await_subscriber, [drain_cluster_seen]),
        ?assertEqual(ok, peer:call(Peer1, arizona_cowboy_server, drain, [drain_cluster, 3000])),
        ?assertEqual(1001, ws_close_code(Sock1)),
        ?assert(ws_answers_ping(Sock2))
    after
        peer:stop(Peer1),
        peer:stop(Peer2)
    end.

%% The sessions open before the crash are still reached, and still waited for.
a_tracker_crash_loses_no_session(Config) when is_list(Config) ->
    %% Its supervisor counts restarts, those of an earlier run included.
    _ = application:stop(arizona_cowboy),
    Port = listen(drain_crash),
    Sock = ws_open(Port),
    Tracker = whereis(arizona_cowboy_in_flight),
    MRef = monitor(process, Tracker),
    exit(Tracker, kill),
    receive
        {'DOWN', MRef, process, Tracker, killed} -> ok
    after 5000 -> error(tracker_not_killed)
    end,
    ?assertEqual(ok, arizona_cowboy_server:drain(drain_crash, ?PAST_TIMETRAP)),
    ?assertEqual(1001, ws_close_code(Sock)).

%% A deploy reconnects every session at once: none may queue behind the others in
%% one process to be counted, so they open, counted, while that process is stuck.
sessions_open_while_the_tracker_is_stuck(Config) when is_list(Config) ->
    Port = listen(drain_stuck),
    ok = sys:suspend(arizona_cowboy_in_flight),
    Socks =
        try
            Opened = [ws_open(Port) || _ <- lists:seq(1, 20)],
            ?assertEqual(20, length(arizona_cowboy_in_flight:sessions(drain_stuck))),
            Opened
        after
            ok = sys:resume(arizona_cowboy_in_flight)
        end,
    ?assertEqual(ok, arizona_cowboy_server:drain(drain_stuck, ?PAST_TIMETRAP)),
    ?assertEqual([1001], lists:usort([ws_close_code(Sock) || Sock <- Socks])).

peer_listen(Name) ->
    {ok, _} = application:ensure_all_started(arizona),
    listen(Name).

%% Subscribes a process that outlives the call.
peer_subscribe(Topic) ->
    Pid = spawn(fun() -> timer:sleep(infinity) end),
    arizona_pubsub:subscribe(Topic, Pid).

peer_await_subscriber(Topic) ->
    case arizona_pubsub:monitor(Topic) of
        {_Ref, [_ | _]} ->
            ok;
        {Ref, []} ->
            receive
                {Ref, join, Topic, _Pids} -> ok
            after 10000 -> error(never_joined)
            end
    end.

%% --------------------------------------------------------------------
%% Helpers
%% --------------------------------------------------------------------

start_peer() ->
    {ok, Peer, Node} = peer:start(#{
        name => peer:random_name(),
        connection => standard_io,
        args => ["-setcookie", "arizona_cowboy_drain", "-pa" | code:get_path()]
    }),
    {Peer, Node}.

listen(Name) ->
    {ok, _} = arizona_cowboy_server:start(Name, #{
        transport_opts => [{port, 0}],
        routes => [
            {live, ~"/page", arizona_cowboy_echo_page, #{}},
            {get, ~"/held", arizona_cowboy_smoke_controller, #{state => {held, self()}}},
            {ws, ~"/ws", #{}}
        ]
    }),
    ranch:get_port(Name).

%% Adds a process that has spent `Reductions` of its turn, killed by another one
%% it tells just before.
kill_while_added(Name, Reductions) ->
    Killer = spawn(fun() ->
        receive
            {kill, Pid} -> exit(Pid, kill)
        after 5000 -> error(never_told_to_kill)
        end
    end),
    {Added, MRef} = spawn_monitor(fun() ->
        true = erlang:bump_reductions(Reductions),
        Killer ! {kill, self()},
        ok = arizona_cowboy_in_flight:add(Name, request),
        receive
        after ?PAST_TIMETRAP -> ok
        end
    end),
    receive
        {'DOWN', MRef, process, Added, killed} -> ok
    after 5000 -> error(not_killed)
    end.

await_idle(Name) ->
    case arizona_cowboy_in_flight:is_idle(Name) of
        true ->
            ok;
        false ->
            receive
            after 20 -> await_idle(Name)
            end
    end.

%% What a traced drain does next: finds the listener idle or not, or stops it.
next_drain_step(Drain) ->
    receive
        {trace, Drain, return_from, {arizona_cowboy_in_flight, is_idle, 1}, Idle} ->
            {is_idle, Idle};
        {trace, Drain, call, {cowboy, stop_listener, [_Name]}} ->
            stop_listener
    after 5000 -> error(drain_does_nothing)
    end.

drain_steps_after_busy(Drain) ->
    case next_drain_step(Drain) of
        {is_idle, false} -> drain_steps_after_busy(Drain);
        stop_listener -> [stop_listener];
        {is_idle, true} = Idle -> [Idle, next_drain_step(Drain)]
    end.

%% A request whose action has started and waits for a `release`.
held_request(Port) ->
    {ok, Sock} = gen_tcp:connect("localhost", Port, [binary, {active, false}]),
    ok = gen_tcp:send(Sock, ~"GET /held HTTP/1.1\r\nhost: localhost\r\n\r\n"),
    receive
        {held, Action} -> {Sock, Action}
    after 5000 -> error(request_never_started)
    end.

%% A live session, past its connect frame.
ws_open(Port) ->
    {ok, Sock} = gen_tcp:connect("localhost", Port, [binary, {active, false}]),
    ok = gen_tcp:send(Sock, [
        ~"GET /ws?_az_path=/page HTTP/1.1\r\nhost: localhost\r\n",
        ~"upgrade: websocket\r\nconnection: upgrade\r\n",
        ~"sec-websocket-version: 13\r\nsec-websocket-key: ",
        base64:encode(crypto:strong_rand_bytes(16)),
        ~"\r\n\r\n"
    ]),
    ok = recv_head(Sock, <<>>),
    {text, _Connect} = ws_recv(Sock),
    Sock.

%% Byte by byte, so none of a frame behind the head is taken with it.
recv_head(Sock, Head) ->
    case binary:longest_common_suffix([Head, ~"\r\n\r\n"]) of
        4 ->
            <<"HTTP/1.1 101", _/binary>> = Head,
            ok;
        _ ->
            {ok, Byte} = gen_tcp:recv(Sock, 1, 5000),
            recv_head(Sock, <<Head/binary, Byte/binary>>)
    end.

ws_close_code(Sock) ->
    case ws_recv(Sock) of
        {close, <<Code:16, _/binary>>} -> Code;
        {text, _} -> ws_close_code(Sock)
    end.

ws_answers_ping(Sock) ->
    ok = gen_tcp:send(Sock, <<1:1, 0:3, 9:4, 1:1, 0:7, 0:32>>),
    ws_recv(Sock) =:= {pong, <<>>}.

ws_recv(Sock) ->
    {ok, <<1:1, 0:3, Op:4, 0:1, Len0:7>>} = gen_tcp:recv(Sock, 2, 5000),
    Len =
        case Len0 of
            126 ->
                {ok, <<L:16>>} = gen_tcp:recv(Sock, 2, 5000),
                L;
            _ ->
                Len0
        end,
    Payload =
        case Len of
            0 ->
                <<>>;
            _ ->
                {ok, P} = gen_tcp:recv(Sock, Len, 5000),
                P
        end,
    Type =
        case Op of
            1 -> text;
            8 -> close;
            10 -> pong
        end,
    {Type, Payload}.
