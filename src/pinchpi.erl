-module(pinchpi).

-export([
    version/0,
    start/1,
    start/2,
    stop/1,
    await/1,
    await/2,
    eval/1,
    eval/2,
    eval_io/2,
    eval_http/2,
    snapshot/1,
    snapshot/2,
    eval_snapshot/2,
    eval_snapshot/3,
    eval_snapshot_http/3,
    new_cache/0,
    clear_cache/1,
    default_cache/0
]).

-spec version() -> binary().
version() ->
    {ok, Vsn} = application:get_key(pinchpi, vsn),
    list_to_binary(Vsn).

-spec start(binary()) -> {ok, pid()} | {error, term()}.
start(Code) when is_binary(Code) ->
    start(Code, #{}).

-spec start(binary() | tuple(), map()) -> {ok, pid()} | {error, term()}.
start(Code, Opts) when (is_binary(Code) orelse is_tuple(Code)) andalso is_map(Opts) ->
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
    case do_eval(Code, Opts) of
        {ok, Out, Res} -> {ok, Out, Res};
        {error, _} = Err -> Err
    end.

-spec eval_io(binary(), map()) -> {ok, binary(), binary(), term()} | {error, term()}.
eval_io(Code, Opts) when is_binary(Code) andalso is_map(Opts) ->
    case do_eval(Code, Opts#{capture_stderr => true}) of
        {ok, Out, Err, Res} when is_binary(Err) -> {ok, Out, Err, Res};
        {error, _} = Err -> Err
    end.

-spec eval_http(binary(), map()) -> {ok, binary(), map(), term()} | {error, term()}.
eval_http(Code, Opts) when is_binary(Code) andalso is_map(Opts) ->
    case do_eval(Code, Opts#{capture_http => true}) of
        {ok, Out, Meta, Res} when is_map(Meta) -> {ok, Out, Meta, Res};
        {error, _} = Err -> Err
    end.

-spec snapshot(binary()) ->
    {ok, binary(), term()} | {ok, binary(), binary() | map(), term()} | {error, term()}.
snapshot(Code) when is_binary(Code) ->
    snapshot(Code, #{}).

-spec snapshot(binary(), map()) ->
    {ok, binary(), term()} | {ok, binary(), binary() | map(), term()} | {error, term()}.
snapshot(Code, Opts) when is_binary(Code) andalso is_map(Opts) ->
    do_eval({snapshot, Code}, Opts).

-spec eval_snapshot(term(), binary()) ->
    {ok, binary(), term()} | {ok, binary(), binary() | map(), term()} | {error, term()}.
eval_snapshot(Snap, Code) when is_binary(Code) ->
    eval_snapshot(Snap, Code, #{}).

-spec eval_snapshot(term(), binary(), map()) ->
    {ok, binary(), term()} | {ok, binary(), binary() | map(), term()} | {error, term()}.
eval_snapshot(Snap, Code, Opts) when is_binary(Code) andalso is_map(Opts) ->
    do_eval({eval_snapshot, Snap, Code}, Opts).

-spec eval_snapshot_http(term(), binary(), map()) ->
    {ok, binary(), map(), term()} | {error, term()}.
eval_snapshot_http(Snap, Code, Opts) when is_binary(Code) andalso is_map(Opts) ->
    case do_eval({eval_snapshot, Snap, Code}, Opts#{capture_http => true}) of
        {ok, Out, Meta, Res} when is_map(Meta) -> {ok, Out, Meta, Res};
        {error, _} = Err -> Err
    end.

-spec do_eval(binary() | tuple(), map()) ->
    {ok, binary(), term()}
    | {ok, binary(), binary() | map(), term()}
    | {error, term()}.
do_eval(Code, Opts) ->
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

-spec new_cache() -> ets:tid().
new_cache() ->
    ets:new(pinchpi_code_cache, [set, public, {read_concurrency, true}]).

-spec clear_cache(ets:tid() | atom()) -> ok.
clear_cache(Cache) ->
    true = ets:delete_all_objects(Cache),
    case Cache =:= pinchpi_default_code_cache of
        true ->
            [
                persistent_term:erase(K)
             || {pinchpi_ast, _} = K <- proplists:get_keys(persistent_term:get())
            ];
        false ->
            ok
    end,
    ok.

-spec default_cache() -> ets:tid() | atom().
default_cache() ->
    case ets:whereis(pinchpi_default_code_cache) of
        undefined ->
            try
                ets:new(pinchpi_default_code_cache, [
                    named_table, set, public, {read_concurrency, true}
                ])
            catch
                error:badarg -> pinchpi_default_code_cache
            end;
        _ ->
            pinchpi_default_code_cache
    end.
