-module(arizona_cowboy_drain_SUITE).
-moduledoc """
What a drain reaches and waits for: the listener's live sessions and the
requests in flight on it, on this node only.
""".
-include_lib("stdlib/include/assert.hrl").

-export([all/0]).
-export([init_per_suite/1]).
-export([end_per_suite/1]).

-export([drain_closes_the_live_sessions/1]).
-export([notify_drain_closes_them_and_keeps_accepting/1]).
-export([drain_reaches_only_its_listener/1]).
-export([drain_waits_for_a_request_in_flight/1]).
-export([drain_gives_up_at_the_deadline/1]).
-export([drain_does_not_wait_for_a_killed_session/1]).
-export([drain_leaves_the_other_nodes_sessions_open/1]).
-export([a_tracker_crash_loses_no_session/1]).
-export([tracking_costs_the_same_at_any_size/1]).

%% Called on the peer nodes.
-export([peer_listen/1]).
-ignore_xref([peer_listen/1]).

all() ->
    [
        drain_closes_the_live_sessions,
        notify_drain_closes_them_and_keeps_accepting,
        drain_reaches_only_its_listener,
        drain_waits_for_a_request_in_flight,
        drain_gives_up_at_the_deadline,
        drain_does_not_wait_for_a_killed_session,
        drain_leaves_the_other_nodes_sessions_open,
        a_tracker_crash_loses_no_session,
        tracking_costs_the_same_at_any_size
    ].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(arizona),
    Config.

end_per_suite(Config) when is_list(Config) ->
    ok = application:stop(arizona).

drain_closes_the_live_sessions(Config) when is_list(Config) ->
    Port = listen(drain_sessions),
    Socks = [ws_open(Port) || _ <- lists:seq(1, 3)],
    ?assertEqual(ok, arizona_cowboy_server:drain(drain_sessions, 5000)),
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
        ?assertEqual(ok, arizona_cowboy_server:drain(drain_one, 5000)),
        ?assertEqual(1001, ws_close_code(Sock)),
        ?assert(ws_answers_ping(Other))
    after
        ok = arizona_cowboy_server:stop(drain_other)
    end.

drain_waits_for_a_request_in_flight(Config) when is_list(Config) ->
    Port = listen(drain_request),
    {Sock, Action} = held_request(Port),
    {Drain, MRef} = spawn_monitor(fun() ->
        exit({drained, arizona_cowboy_server:drain(drain_request, 5000)})
    end),
    receive
        {'DOWN', MRef, process, Drain, Early} -> error({drained_too_early, Early})
    after 300 -> ok
    end,
    Action ! release,
    {ok, Response} = gen_tcp:recv(Sock, 0, 5000),
    ?assertMatch(<<"HTTP/1.1 200", _/binary>>, Response),
    receive
        {'DOWN', MRef, process, Drain, Result} -> ?assertEqual({drained, ok}, Result)
    after 5000 -> error(never_drained)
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
    Before = processes(),
    Sock = ws_open(Port),
    [exit(Pid, kill) || Pid <- processes() -- Before],
    ?assertEqual({error, closed}, gen_tcp:recv(Sock, 0, 5000)),
    {Micros, Result} = timer:tc(fun() -> arizona_cowboy_server:drain(drain_killed, 20000) end),
    ?assertEqual(ok, Result),
    ?assert(Micros < 10_000_000).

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
        %% Past the nodes learning of each other's processes.
        timer:sleep(500),
        ?assertEqual(ok, peer:call(Peer1, arizona_cowboy_server, drain, [drain_cluster, 3000])),
        ?assertEqual(1001, ws_close_code(Sock1)),
        ?assert(ws_answers_ping(Sock2))
    after
        peer:stop(Peer1),
        peer:stop(Peer2)
    end.

%% The sessions open before the crash are still reached, and still waited for.
a_tracker_crash_loses_no_session(Config) when is_list(Config) ->
    Port = listen(drain_crash),
    Sock = ws_open(Port),
    Tracker = whereis(arizona_cowboy_in_flight),
    MRef = monitor(process, Tracker),
    exit(Tracker, kill),
    receive
        {'DOWN', MRef, process, Tracker, killed} -> ok
    after 5000 -> error(tracker_not_killed)
    end,
    {Micros, Result} = timer:tc(fun() -> arizona_cowboy_server:drain(drain_crash, 20000) end),
    ?assertEqual(ok, Result),
    ?assertEqual(1001, ws_close_code(Sock)),
    ?assert(Micros < 10_000_000).

%% A deploy reconnects every session at once, so a cost growing with the
%% sessions already there would make the burst quadratic. Counted in reductions,
%% the work the scheduler charges for, which no other load on the machine moves.
tracking_costs_the_same_at_any_size(Config) when is_list(Config) ->
    Few = [track() || _ <- lists:seq(1, 10)],
    Small = lists:min([Cost || {_, Cost} <- Few]),
    Many = [track() || _ <- lists:seq(1, 5000)],
    Last = lists:nthtail(4990, Many),
    Large = lists:min([Cost || {_, Cost} <- Last]),
    [exit(Pid, kill) || {Pid, _} <- Few ++ Many],
    ?assert(Large < 3 * Small).

peer_listen(Name) ->
    {ok, _} = application:ensure_all_started(arizona),
    listen(Name).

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

%% A process serving a listener, and the reductions counting it took.
track() ->
    Test = self(),
    Pid = spawn(fun() ->
        {reductions, Before} = process_info(self(), reductions),
        ok = arizona_cowboy_in_flight:add(drain_cost, request),
        {reductions, After} = process_info(self(), reductions),
        Test ! {self(), After - Before},
        receive
            stop -> ok
        after 60000 -> ok
        end
    end),
    receive
        {Pid, Cost} -> {Pid, Cost}
    after 5000 -> error(never_tracked)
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
