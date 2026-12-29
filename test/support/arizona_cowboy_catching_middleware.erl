-module(arizona_cowboy_catching_middleware).
-moduledoc """
**TEST FIXTURE.** An app's own middleware that runs Arizona's. The first part of the path says
what it does with what an action throws.
""".
-behaviour(cowboy_middleware).

-export([execute/2]).

-spec execute(Req, Env) -> {ok, Req, Env} | {stop, Req} when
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
execute(Req, Env) ->
    arizona_cowboy_middleware:execute(Req, Env).

catching(Req, Env) ->
    try
        arizona_cowboy_middleware:execute(Req, Env)
    catch
        throw:{respond, Status, [{~"set-cookie", Cookie}]} ->
            Headers = #{~"location" => ~"/in", ~"x-cookie" => Cookie},
            {stop, cowboy_req:reply(Status, Headers, Req)};
        throw:{go, To, ArzReq} ->
            Headers = #{~"location" => To, ~"x-method" => arizona_req:method(ArzReq)},
            {stop, cowboy_req:reply(302, Headers, Req)}
    end.
