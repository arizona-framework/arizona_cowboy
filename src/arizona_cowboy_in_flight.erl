-module(arizona_cowboy_in_flight).
-moduledoc """
The processes serving each listener now: its requests in flight and its live
WebSocket sessions, which a drain notifies and waits for.

One table row per process, on this node only: every node of a cluster runs its
listener under the same name, and a drain is one node's. Adding a process costs
hardly more however many there are, so a deploy's burst of reconnects is not held
up here. A row goes when its process exits, however it exits: this server
monitors each one.
""".

-behaviour(gen_server).

%% --------------------------------------------------------------------
%% API function exports
%% --------------------------------------------------------------------

-export([start_link/0]).
-export([new_table/0]).
-export([add/2]).
-export([sessions/1]).
-export([is_idle/1]).
-export([init/1]).
-export([handle_call/3]).
-export([handle_cast/2]).
-export([handle_info/2]).

%% --------------------------------------------------------------------
%% Ignore xref warnings
%% --------------------------------------------------------------------

-ignore_xref([start_link/0]).

%% --------------------------------------------------------------------
%% Records
%% --------------------------------------------------------------------

%% The rows are the state, and each monitor carries its row's key.
-record(state, {}).
-opaque state() :: #state{}.
-export_type([state/0]).

%% --------------------------------------------------------------------
%% API Functions
%% --------------------------------------------------------------------

-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, undefined, []).

-doc "Creates the table, owned by the caller.".
-spec new_table() -> ok.
new_table() ->
    ?MODULE = ets:new(?MODULE, [ordered_set, public, named_table, {write_concurrency, true}]),
    ok.

-doc """
Counts the calling process as serving the listener `Name` until it exits. A
process answering a request that becomes a session (an HTTP/2 upgrade) calls it
again as one.
""".
-spec add(Name, Kind) -> ok when
    Name :: atom(),
    Kind :: request | session.
add(Name, Kind) ->
    Key = {Name, self()},
    %% Asked for first: a process killed between the two steps then leaves no row,
    %% where the other way round it would leave one nothing ever removes.
    ok =
        case ets:member(?MODULE, Key) of
            true -> ok;
            false -> gen_server:cast(?MODULE, {monitor, Key})
        end,
    true = ets:insert(?MODULE, {Key, Kind}),
    ok.

-doc "The live WebSocket sessions of the listener `Name`.".
-spec sessions(Name) -> [pid()] when
    Name :: atom().
sessions(Name) ->
    ets:select(?MODULE, [{{{Name, '$1'}, session}, [], ['$1']}]).

-doc "Whether nothing is serving the listener `Name`.".
-spec is_idle(Name) -> boolean() when
    Name :: atom().
is_idle(Name) ->
    ets:select(?MODULE, [{{{Name, '_'}, '_'}, [], [true]}], 1) =:= '$end_of_table'.

%% --------------------------------------------------------------------
%% gen_server callbacks
%% --------------------------------------------------------------------

-spec init(undefined) -> {ok, state()}.
init(undefined) ->
    %% After a crash: the rows already there lost their monitors with it.
    ok = lists:foreach(fun monitor_row/1, ets:select(?MODULE, [{{'$1', '_'}, [], ['$1']}])),
    {ok, #state{}}.

-spec handle_call(term(), gen_server:from(), state()) -> {noreply, state()}.
handle_call(_Request, _From, State) ->
    {noreply, State}.

-spec handle_cast({monitor, {atom(), pid()}}, state()) -> {noreply, state()}.
handle_cast({monitor, Key}, State) ->
    ok = monitor_row(Key),
    {noreply, State}.

-spec handle_info(term(), state()) -> {noreply, state()}.
handle_info({{gone, Name}, _MRef, process, Pid, _Reason}, State) ->
    true = ets:delete(?MODULE, {Name, Pid}),
    {noreply, State};
handle_info(_Message, State) ->
    {noreply, State}.

%% --------------------------------------------------------------------
%% Internal functions
%% --------------------------------------------------------------------

%% One already dead reports at once.
monitor_row({Name, Pid}) ->
    _MRef = monitor(process, Pid, [{tag, {gone, Name}}]),
    ok.
