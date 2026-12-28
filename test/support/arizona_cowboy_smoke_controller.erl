-module(arizona_cowboy_smoke_controller).
-moduledoc """
**TEST FIXTURE.** A controller answering with its route's `body`, the request's ID, the
number of its cookies, a header holding a NUL, which the adapter must refuse, a header
sent three times, one of them empty, or once a test releases it.
""".

-export([handle/2]).

-spec handle(Req, Ctx) -> {Reply, Req} when
    Req :: arizona_req:request(),
    Ctx :: arizona_controller:context(),
    Reply :: arizona_controller:reply().
handle(Req, #{state := #{body := Body}}) ->
    {{200, [{~"content-type", ~"text/plain"}], Body}, Req};
handle(Req, #{state := request_id}) ->
    {{200, [{~"content-type", ~"text/plain"}], arizona_req:request_id(Req)}, Req};
handle(Req0, #{state := cookies}) ->
    {Cookies, Req} = arizona_req:cookies(Req0),
    {{200, [{~"content-type", ~"text/plain"}], integer_to_binary(length(Cookies))}, Req};
%% The request wrapped again from its raw value, as a navigate's rebuild does.
handle(Req, #{state := nul_header}) ->
    {{200, [{~"x-bad", <<"a", 0, "b">>}], ~"never"}, Req};
handle(Req, #{state := repeated_header}) ->
    {{200, [{~"x-list", ~"a"}, {~"x-list", ~"b"}, {~"x-list", ~""}], ~"ok"}, Req};
handle(Req, #{state := rewrapped_id}) ->
    Again = arizona_cowboy_req:new(arizona_req:raw(Req)),
    Ids = [arizona_req:request_id(Req), ~" ", arizona_req:request_id(Again)],
    {{200, [{~"content-type", ~"text/plain"}], Ids}, Req};
%% In flight until the test it tells of itself releases it.
handle(Req, #{state := {held, Test}}) ->
    Test ! {held, self()},
    receive
        release -> {{200, [], ~"released"}, Req}
    after 30000 -> error(never_released)
    end.
