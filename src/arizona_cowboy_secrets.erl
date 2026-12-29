-module(arizona_cowboy_secrets).
-moduledoc false.
%% Keeps a listener's TLS key and password, and other values of its options, out of what is
%% logged when it cannot start, and out of the error that start returns.
%%
%% `ssl` puts the value of an option it refuses into its error. Ranch logs that one, so
%% Ranch logs through this module (its `logger` option), and so do proc_lib and the
%% supervisor above, whose reports a filter of `logger` cleans during the start. The error is told
%% otherwise as it is, and which options are right is for `ssl` alone to say.

%% --------------------------------------------------------------------
%% API function exports
%% --------------------------------------------------------------------

-export([clean_reports/1]).
-export([error_reason/1]).

%% logger filter callback, which logger hands the event and the filter's argument
-export([filter/2]).
-hank([{unnecessary_function_arguments, [{filter, 2}]}]).

%% Ranch's logger
-export([emergency/2]).
-export([alert/2]).
-export([critical/2]).
-export([error/2]).
-export([warning/2]).
-export([notice/2]).
-export([info/2]).
-export([debug/2]).
-ignore_xref([emergency/2]).
-ignore_xref([alert/2]).
-ignore_xref([critical/2]).
-ignore_xref([error/2]).
-ignore_xref([warning/2]).
-ignore_xref([notice/2]).
-ignore_xref([info/2]).
-ignore_xref([debug/2]).

%% --------------------------------------------------------------------
%% Macros
%% --------------------------------------------------------------------

-define(HIDDEN, redacted).
-define(IS_SECRET(Name),
    (Name =:= key orelse Name =:= password orelse Name =:= certs_keys orelse
        Name =:= stateless_tickets_seed orelse Name =:= user_lookup_fun orelse
        Name =:= sni_hosts)
).
-define(IS_FILE(Name),
    (Name =:= certfile orelse Name =:= keyfile orelse Name =:= cacertfile orelse
        Name =:= dhfile)
).
%% Shown whole, texts included.
-define(IS_HARMLESS(Name),
    (Name =:= versions orelse Name =:= ciphers orelse Name =:= depth orelse
        Name =:= alpn_preferred_protocols orelse Name =:= signature_algs orelse
        Name =:= supported_groups orelse Name =:= verify orelse Name =:= port orelse
        Name =:= ip orelse Name =:= ifaddr orelse Name =:= bind_to_device orelse
        Name =:= netns)
).

%% --------------------------------------------------------------------
%% API Functions
%% --------------------------------------------------------------------

%% Runs `Start`, which starts a listener, with the reports of its supervisor cleaned. They
%% are logged before it returns. One start at a time, or the end of one would take the
%% filter from another. Not covered: options changed later, through Ranch itself.
-spec clean_reports(fun(() -> Result)) -> Result.
clean_reports(Start) ->
    ok = add_filter(),
    try
        Start()
    after
        %% Gone already when somebody set the primary config meanwhile.
        case logger:remove_primary_filter(?MODULE) of
            ok -> ok;
            {error, {not_found, _}} -> ok
        end
    end.

%% A filter that crashes is removed, and its event logged as it was.
-spec filter(logger:log_event(), term()) -> logger:filter_return().
filter(Event, _) ->
    try
        clean_event(Event)
    catch
        _:_ -> stop
    end.

%% An error of `ssl` or Ranch: its names, numbers and the paths of files.
-spec error_reason(term()) -> term().
error_reason({Name, _Value} = Opt) when ?IS_HARMLESS(Name) ->
    Opt;
error_reason({Name, _Value}) when ?IS_SECRET(Name) ->
    {Name, ?HIDDEN};
error_reason({Name, {File, Why}}) when ?IS_FILE(Name) ->
    {Name, {path(Name, File), error_reason(Why)}};
error_reason({Name, File}) when ?IS_FILE(Name) ->
    {Name, path(Name, File)};
error_reason(Tuple) when is_tuple(Tuple) ->
    list_to_tuple([error_reason(Element) || Element <- tuple_to_list(Tuple)]);
error_reason([{Module, Function, _Args, Location} | _] = Stacktrace) when
    is_atom(Module), is_atom(Function), is_list(Location)
->
    arizona_cowboy_crash:without_args(Stacktrace);
%% A text, or bytes.
error_reason([Head | _]) when is_integer(Head) ->
    ?HIDDEN;
error_reason([Head | Tail]) ->
    [error_reason(Head) | error_reason(Tail)];
error_reason(Bitstring) when is_bitstring(Bitstring) ->
    ?HIDDEN;
error_reason(#{}) ->
    ?HIDDEN;
error_reason(Term) ->
    Term.

-spec emergency(io:format(), [term()]) -> ok.
emergency(Format, Args) -> log(emergency, Format, Args).

-spec alert(io:format(), [term()]) -> ok.
alert(Format, Args) -> log(alert, Format, Args).

-spec critical(io:format(), [term()]) -> ok.
critical(Format, Args) -> log(critical, Format, Args).

-spec error(io:format(), [term()]) -> ok.
error(Format, Args) -> log(error, Format, Args).

-spec warning(io:format(), [term()]) -> ok.
warning(Format, Args) -> log(warning, Format, Args).

-spec notice(io:format(), [term()]) -> ok.
notice(Format, Args) -> log(notice, Format, Args).

-spec info(io:format(), [term()]) -> ok.
info(Format, Args) -> log(info, Format, Args).

-spec debug(io:format(), [term()]) -> ok.
debug(Format, Args) -> log(debug, Format, Args).

%% --------------------------------------------------------------------
%% Internal functions
%% --------------------------------------------------------------------

log(Level, "Transport option" ++ _ = Format, [Opt]) ->
    logger:log(Level, Format, [option(Opt)]);
log(Level, Format, Args) ->
    case lists:any(fun has_options/1, Args) of
        true -> log_options(Level, Format, Args);
        false -> logger:log(Level, Format, Args)
    end.

%% The line of a failed start. Its last argument is the reason as a text, an option's value
%% included, but for an atom, which it explains.
log_options(Level, Format, [Ref, Transport, TransOpts, Reason, Text]) when is_atom(Reason) ->
    logger:log(Level, Format, [Ref, Transport, trans_opts(TransOpts), Reason, Text]);
log_options(Level, _Format, [Ref, Transport, TransOpts, Reason, _Text]) ->
    logger:log(Level, "Failed to start Ranch listener ~p in ~p:listen(~0p) for reason ~0p~n", [
        Ref, Transport, trans_opts(TransOpts), error_reason(Reason)
    ]);
log_options(Level, Format, Args) ->
    logger:log(Level, Format, [error_reason(Arg) || Arg <- Args]).

has_options(#{socket_opts := _}) -> true;
has_options(_Arg) -> false.

trans_opts(#{socket_opts := SocketOpts} = TransOpts) ->
    TransOpts#{socket_opts := options(SocketOpts)}.

%% It is there already when a start was killed.
add_filter() ->
    case logger:add_primary_filter(?MODULE, {fun ?MODULE:filter/2, []}) of
        ok -> ok;
        {error, {already_exist, ?MODULE}} -> ok
    end.

clean_event(
    #{msg := {report, #{label := {proc_lib, crash}, report := [Info, Linked]} = Report}} = Event
) ->
    case Info of
        [{initial_call, {supervisor, ranch_acceptors_sup, _Args}} | _] ->
            Event#{msg := {report, Report#{report := [crash_info(Info), Linked]}}};
        _ ->
            ignore
    end;
clean_event(#{msg := {report, #{label := {supervisor, _}, report := Info} = Report}} = Event) ->
    case is_of_acceptors(Info) of
        true ->
            {reason, Reason} = lists:keyfind(reason, 1, Info),
            Cleaned = lists:keyreplace(reason, 1, Info, {reason, error_reason(Reason)}),
            Event#{msg := {report, Report#{report := Cleaned}}};
        false ->
            ignore
    end;
clean_event(_Event) ->
    ignore.

crash_info(Info) ->
    [
        case Entry of
            {error_info, {Class, Reason, Stacktrace}} ->
                {error_info, {
                    Class, error_reason(Reason), arizona_cowboy_crash:without_args(Stacktrace)
                }};
            _ ->
                Entry
        end
     || Entry <- Info
    ].

is_of_acceptors(Info) ->
    case is_list(Info) andalso lists:keyfind(offender, 1, Info) of
        {offender, [_ | _] = Child} -> lists:member({id, ranch_acceptors_sup}, Child);
        _ -> false
    end.

options([Opt | Opts]) -> [option(Opt) | options(Opts)];
options(_End) -> [].

option({Name, _} = Opt) when is_atom(Name) -> error_reason(Opt);
option(Opt) when is_atom(Opt) -> Opt;
option(Opt) when is_tuple(Opt), is_atom(element(1, Opt)) -> {element(1, Opt), ?HIDDEN};
option(_Opt) -> ?HIDDEN.

%% A path as it was given, and `redacted` for what may be the content of the file, or a
%% password in its place.
path(Name, File) when is_binary(File) ->
    case path(Name, unicode:characters_to_list(File)) of
        ?HIDDEN -> ?HIDDEN;
        _Path -> File
    end;
path(Name, [First | _] = File) when is_integer(length(File)) ->
    case
        lists:all(fun is_path_char/1, File) andalso
            string:find(File, "-----") =:= nomatch andalso
            (First =:= $/ orelse has_extension(File) orelse
                %% A key in base64 has slashes too.
                (Name =/= keyfile andalso lists:member($/, File)))
    of
        true -> File;
        false -> ?HIDDEN
    end;
path(_Name, _File) ->
    ?HIDDEN.

%% A dot alone is not enough: a password has one too.
has_extension(File) ->
    lists:member(string:lowercase(filename:extension(File)), [
        ".pem", ".crt", ".cer", ".cert", ".key", ".der", ".p8"
    ]).

is_path_char(Char) ->
    is_integer(Char) andalso Char >= $\s andalso Char =/= 127.
