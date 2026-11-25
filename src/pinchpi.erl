-module(pinchpi).

-export([
    version/0,
    start/1,
    start/2,
    stop/1,
    await/1,
    await/2,
    eval/1,
    eval/2
]).

-spec version() -> binary().
version() ->
    {ok, Vsn} = application:get_key(pinchpi, vsn),
    list_to_binary(Vsn).

-spec start(binary()) -> {ok, pid()} | {error, term()}.
start(Code) when is_binary(Code) ->
    start(Code, #{}).

-spec start(binary(), map()) -> {ok, pid()} | {error, term()}.
start(Code, Opts) when is_binary(Code) andalso is_map(Opts) ->
    {ok, _} = application:ensure_all_started(pinchpi),
    pinchpi_eval_sup:start_child(Code, Opts).

-spec stop(pid()) -> ok | {error, term()}.
stop(Pid) when is_pid(Pid) ->
    pinchpi_eval_sup:stop_child(Pid).

-spec await(pid()) -> {ok, binary(), term()} | {error, term()}.
await(Pid) when is_pid(Pid) ->
    await(Pid, 5000).

-spec await(pid(), timeout()) -> {ok, binary(), term()} | {error, term()}.
await(Pid, Timeout) when is_pid(Pid) ->
    pinchpi_worker:await(Pid, Timeout).

-spec eval(binary()) -> {ok, binary(), term()} | {error, term()}.
eval(Code) when is_binary(Code) ->
    eval(Code, #{}).

-spec eval(binary(), map()) -> {ok, binary(), term()} | {error, term()}.
eval(Code, Opts) when is_binary(Code) andalso is_map(Opts) ->
    Timeout = maps:get(timeout, Opts, 5000),
    case start(Code, Opts) of
        {ok, Pid} ->
            try
                await(Pid, Timeout)
            after
                _ = stop(Pid)
            end;
        {error, _} = Err ->
            Err
    end.
