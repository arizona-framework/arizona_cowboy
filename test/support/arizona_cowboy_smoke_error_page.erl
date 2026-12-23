-module(arizona_cowboy_smoke_error_page).
-include_lib("arizona/include/arizona_stateless.hrl").
-export([render/1]).
-export([crash/1]).

%% A listener error template: `render/1` shows the request ID it is handed,
%% `crash/1` crashes.

-spec render(az:bindings()) -> az:template().
render(Bindings) ->
    ?html({p, [{id, ~"oops"}], [~"Sorry. Request ID: ", ?get(request_id)]}).

-spec crash(az:bindings()) -> no_return().
crash(#{request_id := Id}) ->
    erlang:error({template_broke, Id}).
