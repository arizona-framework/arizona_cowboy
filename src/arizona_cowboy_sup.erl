-module(arizona_cowboy_sup).
-moduledoc false.

-behaviour(supervisor).

%% --------------------------------------------------------------------
%% API function exports
%% --------------------------------------------------------------------

-export([start_link/0]).
-export([init/1]).

%% --------------------------------------------------------------------
%% Ignore xref warnings
%% --------------------------------------------------------------------

-ignore_xref([start_link/0]).

%% --------------------------------------------------------------------
%% API Functions
%% --------------------------------------------------------------------

-spec start_link() -> supervisor:startlink_ret().
start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, undefined).

-spec init(undefined) -> {ok, {supervisor:sup_flags(), [supervisor:child_spec()]}}.
init(undefined) ->
    %% Owned here, so the rows outlive a crash of the process that prunes them.
    ok = arizona_cowboy_in_flight:new_table(),
    {ok, {#{}, [#{id => in_flight, start => {arizona_cowboy_in_flight, start_link, []}}]}}.
