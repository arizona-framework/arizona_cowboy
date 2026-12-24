-module(arizona_cowboy_app).
-moduledoc false.

-behaviour(application).

%% --------------------------------------------------------------------
%% API function exports
%% --------------------------------------------------------------------

-export([start/2]).
-export([stop/1]).

%% --------------------------------------------------------------------
%% API Functions
%% --------------------------------------------------------------------

-spec start(application:start_type(), term()) -> supervisor:startlink_ret().
start(_Type, _Args) ->
    arizona_cowboy_sup:start_link().

-spec stop(term()) -> ok.
stop(_State) ->
    ok.
