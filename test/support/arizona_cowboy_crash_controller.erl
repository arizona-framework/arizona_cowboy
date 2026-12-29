-module(arizona_cowboy_crash_controller).
-moduledoc """
**TEST FIXTURE.** Actions, a loop and a middleware that crash with the request in the
stack trace or in the reason.
""".

%% The contract of an action hands each both arguments.
-hank([unnecessary_function_arguments]).

-export([no_clause/2]).
-export([bad_match/2]).
-export([thrown/2]).
-export([thrown_reply/2]).
-export([thrown_request/2]).
-export([thrown_text/2]).
-export([throwing_stream/2]).
-export([throwing_loop/2]).
-export([linked/2]).
-export([loop/2]).
-export([last_words/2]).
-export([streamed/2]).
-export([bare_reply/2]).
-export([text_status/2]).
-export([bad_header/2]).
-export([missing_key/2]).
-export([swapped_reply/2]).
-export([no_server/2]).
-export([stream_without_fun/2]).
-export([handle_info/3]).
-export([check/2]).
-export([refuse/2]).
-export([fine/2]).

-spec no_clause(never, term()) -> ok.
no_clause(never, _Ctx) -> ok.

-spec bad_match(term(), term()) -> no_return().
bad_match(Req, _Ctx) -> error({badmatch, {Req, [{seen, Req}]}}).

-spec thrown(term(), term()) -> no_return().
thrown(Req, _Ctx) -> throw({refused, Req}).

%% For a middleware of the app's to answer with.
-spec thrown_reply(term(), term()) -> no_return().
thrown_reply(_Req, _Ctx) -> throw({respond, 302, [{~"set-cookie", ~"sid=S3CRETCOOKIE"}]}).

-spec thrown_text(term(), term()) -> no_return().
thrown_text(_Req, _Ctx) -> throw({respond, 422, ~"name is taken"}).

-spec thrown_request(term(), term()) -> no_return().
thrown_request(Req, _Ctx) -> throw({go, ~"/in", Req}).

%% Once the response has begun, nobody can answer with it any more.
-spec throwing_stream(Req, term()) -> {arizona_controller:reply(), Req} when
    Req :: arizona_req:request().
throwing_stream(Req, _Ctx) ->
    {
        {stream, 200, [], fun(_Send) ->
            throw({respond, 302, [{~"set-cookie", ~"S3CRETCOOKIE"}]})
        end},
        Req
    }.

-spec throwing_loop(Req, term()) -> {arizona_controller:reply(), Req} when
    Req :: arizona_req:request().
throwing_loop(Req, _Ctx) ->
    self() ! throw,
    {{loop, 200, [], thrower}, Req}.

%% The reason of a process that crashed elsewhere: it brings a stack trace of its own.
-spec linked(term(), term()) -> no_return().
linked(Req, _Ctx) -> exit({function_clause, [{?MODULE, no_clause, [Req, #{}], []}]}).

-spec loop(Req, term()) -> {arizona_controller:reply(), Req} when Req :: arizona_req:request().
loop(Req, _Ctx) ->
    %% The second one is still in the mailbox when the first one crashes.
    self() ! crash,
    self() ! {chat, ~"S3CRETBODY"},
    _ = put(seen, ~"S3CRETAUTH"),
    {{loop, 200, [], Req}, Req}.

%% Without the request beside it.
-spec bare_reply(term(), term()) -> term().
bare_reply(_Req, _Ctx) -> {200, [], ~"S3CRETBODY"}.

-spec text_status(term(), term()) -> term().
text_status(Req, _Ctx) -> {{~"200", [], ~"S3CRETBODY"}, Req}.

-spec bad_header(term(), term()) -> term().
bad_header(Req, _Ctx) -> {{200, [{~"x-count", nope}], ~"S3CRETBODY"}, Req}.

-spec no_server(term(), term()) -> term().
no_server(Req, _Ctx) -> gen_server:call(no_such_server, {login, Req, ~"S3CRETBODY"}).

-spec stream_without_fun(term(), term()) -> term().
stream_without_fun(Req, _Ctx) -> {{stream, 200, [], ~"S3CRETBODY"}, Req}.

-spec swapped_reply(term(), term()) -> term().
swapped_reply(Req, _Ctx) -> {{~"S3CRETBODY", 200}, Req}.

-spec missing_key(term(), term()) -> term().
missing_key(_Req, _Ctx) -> arizona_template:get(nmae, #{name => ~"S3CRETBODY"}).

%% The reply's fun may run after the action has returned.
-spec streamed(Req, term()) -> {arizona_controller:reply(), Req} when Req :: arizona_req:request().
streamed(Req, _Ctx) ->
    {{stream, 200, [], fun(_Send) -> error({badmatch, Req}) end}, Req}.

-spec last_words(Req, term()) -> {arizona_controller:reply(), Req} when
    Req :: arizona_req:request().
last_words(Req, _Ctx) ->
    self() ! tell,
    {{loop, 200, [], teller}, Req}.

-spec handle_info(term(), term(), term()) -> term().
handle_info(tell, _Push, teller) ->
    error({told, binary:copy(~"x", 3000)});
%% `arizona_cowboy_catching_middleware` sent it before the loop began.
handle_info(for_the_middleware, _Push, State) ->
    {ok, State};
handle_info(throw, _Push, thrower) ->
    throw({respond, 302, [{~"set-cookie", ~"S3CRETCOOKIE"}]});
handle_info({arizona_disconnect, _Reason}, _Push, thrower) ->
    {stop, thrower};
handle_info({arizona_disconnect, Reason}, _Push, teller) ->
    _ = [
        Pid ! {last_words, Reason}
     || Pid <- [whereis(crashed_loop_hears_its_own_reason)], is_pid(Pid)
    ],
    {stop, teller};
handle_info(never, _Push, State) ->
    {ok, State}.

-spec check(never, term()) -> term().
check(never, Bindings) -> Bindings.

-spec refuse(term(), term()) -> no_return().
refuse(Req, _Bindings) -> error({badmatch, Req}).

-spec fine(Req, term()) -> {arizona_controller:reply(), Req} when Req :: arizona_req:request().
fine(Req, _Ctx) -> {{200, [], ~"fine"}, Req}.
