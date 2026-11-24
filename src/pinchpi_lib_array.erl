-module(pinchpi_lib_array).

-export([dispatch/3]).

-spec dispatch(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch(<<"count">>, [Arr], Ctx) ->
    {ok, pinchpi_array:size(Arr), Ctx};
dispatch(<<"array_keys">>, [Arr], Ctx) ->
    {ok, from_values(pinchpi_array:keys(Arr)), Ctx};
dispatch(<<"array_values">>, [Arr], Ctx) ->
    {ok, from_values(pinchpi_array:values(Arr)), Ctx};
dispatch(<<"array_merge">>, [A, B], Ctx) ->
    {ok, pinchpi_array:merge(A, B), Ctx};
dispatch(<<"array_key_exists">>, [Key, Arr], Ctx) ->
    {ok, pinchpi_array:exists(Arr, Key), Ctx};
dispatch(<<"in_array">>, [Needle, Arr], Ctx) ->
    {ok, in_array(Needle, Arr, false), Ctx};
dispatch(<<"in_array">>, [Needle, Arr, Strict], Ctx) ->
    {ok, in_array(Needle, Arr, is_truthy(Strict)), Ctx};
dispatch(<<"array_map">>, [Fn, Arr], Ctx) ->
    fold_arr(Fn, fun(K, _V, Res, Acc) -> [{K, Res} | Acc] end, Arr, Ctx);
dispatch(<<"array_filter">>, [Arr, Fn], Ctx) ->
    fold_arr(
        Fn,
        fun(K, V, Res, Acc) ->
            case is_truthy(Res) of
                true -> [{K, V} | Acc];
                false -> Acc
            end
        end,
        Arr,
        Ctx
    );
dispatch(_, _, _) ->
    error.

%% Internal helpers

-spec fold_arr(
    term(),
    fun(
        (
            pinchpi_array:array_key(),
            term(),
            term(),
            [{pinchpi_array:array_key(), term()}]
        ) -> [{pinchpi_array:array_key(), term()}]
    ),
    pinchpi_array:php_array(),
    pinchpi_context:ctx()
) -> {ok, pinchpi_array:php_array(), pinchpi_context:ctx()}.
fold_arr(Fn, CombineFun, Arr, Ctx) ->
    {Pairs, Ctx1} = lists:foldl(
        fun({K, V}, {Acc, CurCtx}) ->
            {Res, NextCtx} = pinchpi_func:invoke_callable(Fn, [{undefined, V}], CurCtx),
            {CombineFun(K, V, Res, Acc), NextCtx}
        end,
        {[], Ctx},
        pinchpi_array:to_list(Arr)
    ),
    {ok, pinchpi_array:from_list(lists:reverse(Pairs)), Ctx1}.

-spec from_values([term()]) -> pinchpi_array:php_array().
from_values(Vals) ->
    lists:foldl(fun(V, Acc) -> pinchpi_array:append(Acc, V) end, pinchpi_array:new(), Vals).

-spec in_array(term(), pinchpi_array:php_array(), boolean()) -> boolean().
in_array(Needle, Arr, true) ->
    lists:any(fun(V) -> V =:= Needle end, pinchpi_array:values(Arr));
in_array(Needle, Arr, false) ->
    lists:any(fun(V) -> loose_match(V, Needle) end, pinchpi_array:values(Arr)).

-spec loose_match(term(), term()) -> boolean().
loose_match(A, B) when is_number(A) andalso is_binary(B) ->
    to_num(A) == to_num(B);
loose_match(A, B) when is_binary(A) andalso is_number(B) ->
    to_num(A) == to_num(B);
loose_match(A, B) ->
    A == B.

-spec to_num(term()) -> number().
to_num(N) when is_number(N) -> N;
to_num(B) when is_binary(B) ->
    try
        binary_to_integer(B)
    catch
        error:badarg -> 0
    end.

-spec is_truthy(term()) -> boolean().
is_truthy(false) -> false;
is_truthy(0) -> false;
is_truthy(<<>>) -> false;
is_truthy(undefined) -> false;
is_truthy(_) -> true.
