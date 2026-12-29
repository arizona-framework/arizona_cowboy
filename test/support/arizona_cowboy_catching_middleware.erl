-module(arizona_cowboy_catching_middleware).
-moduledoc """
**TEST FIXTURE.** An app's own middleware that runs Arizona's. The first part of the path says
what it does with what an action throws. As a handler it answers `200`.
""".
-behaviour(cowboy_middleware).

-export([execute/2]).
-export([catching/2]).
-export([init/2]).

-spec execute(Req, Env) ->
    {ok, Req, Env} | {suspend, module(), atom(), [term()]} | {stop, Req}
when
    Req :: cowboy_req:req(),
    Env :: cowboy_middleware:env().
execute(#{path := <<"/catches", _/binary>>} = Req, Env) ->
    catching(Req, Env);
execute(#{path := <<"/looks", _/binary>>} = Req, Env) ->
    case arizona_cowboy_middleware:execute(Req, Env) of
        {stop, Req1} -> {stop, Req1};
        Other -> Other
    end;
execute(#{path := <<"/raises", _/binary>>} = Req, Env) ->
    try
        arizona_cowboy_middleware:execute(Req, Env)
    catch
        throw:Thrown -> error({unexpected, Thrown})
    end;
execute(#{path := <<"/sleeps_and_catches", _/binary>>} = Req, Env) ->
    self() ! wake_up,
    {suspend, ?MODULE, catching, [Req, Env]};
execute(#{path := <<"/sleeps", _/binary>>} = Req, Env) ->
    self() ! wake_up,
    {suspend, arizona_cowboy_middleware, execute, [Req, Env]};
execute(Req, Env) ->
    arizona_cowboy_middleware:execute(Req, Env).

-spec init(Req, State) -> {ok, Req, State} when Req :: cowboy_req:req().
init(Req, State) ->
    {ok, cowboy_req:reply(200, Req), State}.

-spec catching(Req, Env) -> {ok, Req, Env} | {stop, Req} when
    Req :: cowboy_req:req(),
    Env :: cowboy_middleware:env().
catching(Req, Env) ->
    self() ! for_the_middleware,
    try
        arizona_cowboy_middleware:execute(Req, Env)
    catch
        throw:{respond, Status, Text} when is_binary(Text) ->
            {stop, cowboy_req:reply(Status, #{~"x-mailbox" => mailbox()}, Text, Req)};
        throw:{respond, Status, [{~"set-cookie", Cookie}]} ->
            Headers = #{~"location" => ~"/in", ~"x-cookie" => Cookie},
            {stop, cowboy_req:reply(Status, Headers, Req)};
        throw:{go, To, ArzReq} ->
            Headers = #{~"location" => To, ~"x-method" => arizona_req:method(ArzReq)},
            {stop, cowboy_req:reply(302, Headers, Req)}
    end.

%% The request goes on, so what waits for this process has to be there still.
mailbox() ->
    receive
        for_the_middleware -> ~"kept"
    after 0 -> ~"lost"
    end.
