-module(pinchpi_lib_array).

-export([dispatch/3, array_splice_mut/1, mutate_array/2, usort_with/3]).

-spec dispatch(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch(
    <<"count">>, [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} = Obj], Ctx
) ->
    case Cls =:= <<"ArrayIterator">> orelse Cls =:= <<"ArrayObject">> of
        true ->
            {ok, length(pinchpi_spl:to_pairs(Obj, Ctx)), Ctx};
        false ->
            case pinchpi_object:call_method(Obj, <<"count">>, [], false, Ctx) of
                {{throw, _}, Ctx1} -> {ok, 1, Ctx1};
                {Res, Ctx1} when is_integer(Res) -> {ok, Res, Ctx1};
                {_, Ctx1} -> {ok, 1, Ctx1}
            end
    end;
dispatch(<<"count">>, [Arr], Ctx) ->
    {ok, pinchpi_array:size(Arr), Ctx};
dispatch(<<"range">>, [Start, End], Ctx) ->
    {ok, php_range(Start, End, 1), Ctx};
dispatch(<<"range">>, [Start, End, Step], Ctx) ->
    {ok, php_range(Start, End, Step), Ctx};
dispatch(<<"current">>, [Arr], Ctx) when is_map(Arr) ->
    Pos = maps:get(pos, Arr, 0),
    {ok, nth_or(pinchpi_array:values(Arr), Pos, false), Ctx};
dispatch(<<"reset">>, [Arr], Ctx) when is_map(Arr) ->
    {ok, first_or(pinchpi_array:values(Arr), false), Ctx};
dispatch(<<"end">>, [Arr], Ctx) when is_map(Arr) ->
    {ok, last_or(pinchpi_array:values(Arr), false), Ctx};
dispatch(<<"key">>, [Arr], Ctx) when is_map(Arr) ->
    Pos = maps:get(pos, Arr, 0),
    {ok, nth_or(pinchpi_array:keys(Arr), Pos, undefined), Ctx};
dispatch(<<"array_slice">>, [Arr, Offset], Ctx) when is_integer(Offset) ->
    {ok, array_slice(Arr, Offset, undefined), Ctx};
dispatch(<<"array_slice">>, [Arr, Offset, Len], Ctx) when is_integer(Offset) ->
    {ok, array_slice(Arr, Offset, Len), Ctx};
dispatch(<<"array_unique">>, [Arr], Ctx) ->
    {ok, array_unique(Arr), Ctx};
dispatch(<<"array_search">>, [Needle, Arr], Ctx) ->
    {ok, array_search(Needle, Arr, false), Ctx};
dispatch(<<"array_search">>, [Needle, Arr, Strict], Ctx) ->
    {ok, array_search(Needle, Arr, is_truthy(Strict)), Ctx};
dispatch(<<"array_flip">>, [Arr], Ctx) ->
    Res = lists:foldl(
        fun({K, V}, Acc) -> pinchpi_array:put(Acc, V, K) end,
        pinchpi_array:new(),
        pinchpi_array:to_list(Arr)
    ),
    {ok, Res, Ctx};
dispatch(<<"array_combine">>, [Keys, Vals], Ctx) ->
    Res = lists:foldl(
        fun({K, V}, Acc) -> pinchpi_array:put(Acc, K, V) end,
        pinchpi_array:new(),
        lists:zip(pinchpi_array:values(Keys), pinchpi_array:values(Vals))
    ),
    {ok, Res, Ctx};
dispatch(<<"array_chunk">>, [Arr, Size], Ctx) when is_integer(Size), Size > 0 ->
    {ok, from_values(chunk_vals(pinchpi_array:values(Arr), Size)), Ctx};
dispatch(<<"array_fill">>, [Start, Num, Val], Ctx) when
    is_integer(Start), is_integer(Num), Num >= 0
->
    Res = lists:foldl(
        fun(I, Acc) -> pinchpi_array:put(Acc, Start + I, Val) end,
        pinchpi_array:new(),
        lists:seq(0, Num - 1)
    ),
    {ok, Res, Ctx};
dispatch(<<"iterator_to_array">>, [Arr | _], Ctx) ->
    {ok, Arr, Ctx};
dispatch(<<"array_pad">>, [Arr, Size, Val], Ctx) when is_integer(Size) ->
    Pairs = pinchpi_array:to_list(Arr),
    Need = abs(Size) - length(Pairs),
    Res =
        case Need =< 0 of
            true ->
                Arr;
            false ->
                Pad = lists:duplicate(Need, {0, Val}),
                NewPairs =
                    case Size >= 0 of
                        true -> Pairs ++ Pad;
                        false -> Pad ++ Pairs
                    end,
                rekey_splice(NewPairs)
        end,
    {ok, Res, Ctx};
dispatch(<<"array_keys">>, [Arr], Ctx) ->
    {ok, from_values(pinchpi_array:keys(Arr)), Ctx};
dispatch(<<"array_values">>, [Arr], Ctx) ->
    {ok, from_values(pinchpi_array:values(Arr)), Ctx};
dispatch(<<"array_merge">>, Args, Ctx) ->
    Res = lists:foldl(
        fun(A, Acc) -> pinchpi_array:merge(Acc, A) end,
        pinchpi_array:new(),
        Args
    ),
    {ok, Res, Ctx};
dispatch(<<"array_key_first">>, [Arr], Ctx) ->
    {ok, first_or(pinchpi_array:keys(Arr), undefined), Ctx};
dispatch(<<"array_key_last">>, [Arr], Ctx) ->
    {ok, last_or(pinchpi_array:keys(Arr), undefined), Ctx};
dispatch(<<"array_sum">>, [Arr], Ctx) ->
    Sum = lists:foldl(fun(V, Acc) -> Acc + to_num(V) end, 0, pinchpi_array:values(Arr)),
    {ok, Sum, Ctx};
dispatch(<<"array_product">>, [Arr], Ctx) ->
    Prod = lists:foldl(fun(V, Acc) -> Acc * to_num(V) end, 1, pinchpi_array:values(Arr)),
    {ok, Prod, Ctx};
dispatch(<<"array_count_values">>, [Arr], Ctx) ->
    Res = lists:foldl(
        fun(V, Acc) ->
            Cur =
                case pinchpi_array:find(Acc, V) of
                    {ok, N} -> N;
                    error -> 0
                end,
            pinchpi_array:put(Acc, V, Cur + 1)
        end,
        pinchpi_array:new(),
        pinchpi_array:values(Arr)
    ),
    {ok, Res, Ctx};
dispatch(<<"array_diff">>, [Arr | Others], Ctx) ->
    Excl = sets:from_list(lists:flatmap(fun pinchpi_array:values/1, Others), [{version, 2}]),
    Res = lists:foldl(
        fun({K, V}, Acc) ->
            case sets:is_element(V, Excl) of
                true -> Acc;
                false -> pinchpi_array:put(Acc, K, V)
            end
        end,
        pinchpi_array:new(),
        pinchpi_array:to_list(Arr)
    ),
    {ok, Res, Ctx};
dispatch(<<"array_intersect">>, [Arr | Others], Ctx) ->
    OtherSets = [sets:from_list(pinchpi_array:values(O), [{version, 2}]) || O <- Others],
    Res = lists:foldl(
        fun({K, V}, Acc) ->
            case lists:all(fun(S) -> sets:is_element(V, S) end, OtherSets) of
                true -> pinchpi_array:put(Acc, K, V);
                false -> Acc
            end
        end,
        pinchpi_array:new(),
        pinchpi_array:to_list(Arr)
    ),
    {ok, Res, Ctx};
dispatch(<<"array_key_exists">>, [undefined, Arr], Ctx) ->
    Ctx1 = pinchpi_eval:emit_php_error(
        8192,
        <<"Using null as the key parameter for array_key_exists() is deprecated, ",
            "use an empty string instead">>,
        pinchpi_eval:current_line(),
        Ctx
    ),
    {ok, pinchpi_array:exists(Arr, <<>>), Ctx1};
dispatch(<<"array_key_exists">>, [Key, Arr], Ctx) ->
    {ok, pinchpi_array:exists(Arr, Key), Ctx};
dispatch(<<"in_array">>, [Needle, Arr], Ctx) ->
    {ok, in_array(Needle, Arr, false), Ctx};
dispatch(<<"in_array">>, [Needle, Arr, Strict], Ctx) ->
    {ok, in_array(Needle, Arr, is_truthy(Strict)), Ctx};
dispatch(<<"array_map">>, [Fn, Arr], Ctx) ->
    fold_arr(Fn, fun(K, _V, Res, Acc) -> [{K, Res} | Acc] end, Arr, Ctx);
dispatch(<<"array_reverse">>, [Arr], Ctx) ->
    {ok, array_reverse(Arr, false), Ctx};
dispatch(<<"array_reverse">>, [Arr, Preserve], Ctx) ->
    {ok, array_reverse(Arr, is_truthy(Preserve)), Ctx};
dispatch(<<"array_filter">>, [Arr], Ctx) ->
    Res = lists:foldl(
        fun({K, V}, Acc) ->
            case is_truthy(V) of
                true -> pinchpi_array:put(Acc, K, V);
                false -> Acc
            end
        end,
        pinchpi_array:new(),
        pinchpi_array:to_list(Arr)
    ),
    {ok, Res, Ctx};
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
dispatch(<<"array_reduce">>, [Arr, Fn], Ctx) ->
    reduce_arr(pinchpi_array:values(Arr), Fn, undefined, Ctx);
dispatch(<<"array_reduce">>, [Arr, Fn, Init], Ctx) ->
    reduce_arr(pinchpi_array:values(Arr), Fn, Init, Ctx);
dispatch(_, _, _) ->
    error.

%% Internal helpers

-spec first_or([term()], term()) -> term().
first_or([V | _], _Default) -> V;
first_or([], Default) -> Default.

-spec last_or([term()], term()) -> term().
last_or([], Default) -> Default;
last_or(List, _Default) -> lists:last(List).

-spec chunk_vals([term()], pos_integer()) -> [pinchpi_array:php_array()].
chunk_vals([], _Size) ->
    [];
chunk_vals(Vals, Size) when length(Vals) =< Size ->
    [from_values(Vals)];
chunk_vals(Vals, Size) ->
    {Chunk, Rest} = lists:split(Size, Vals),
    [from_values(Chunk) | chunk_vals(Rest, Size)].

-spec array_splice_mut([term()]) -> {pinchpi_array:php_array(), pinchpi_array:php_array()}.
array_splice_mut([Arr, Offset | Rest]) ->
    Pairs = pinchpi_array:to_list(Arr),
    Total = length(Pairs),
    Start = clamp_offset(Offset, Total),
    {Len, Repl} =
        case Rest of
            [] -> {Total - Start, []};
            [L] -> {max(0, L), []};
            [L, R | _] -> {max(0, L), pinchpi_array:to_list(R)}
        end,
    {Before, Tail} = lists:split(Start, Pairs),
    Take = min(Len, length(Tail)),
    {Removed, After} = lists:split(Take, Tail),
    {rekey_splice(Removed), rekey_splice(Before ++ Repl ++ After)};
array_splice_mut(_) ->
    {pinchpi_array:new(), pinchpi_array:new()}.

-spec clamp_offset(integer(), non_neg_integer()) -> non_neg_integer().
clamp_offset(Offset, Total) when Offset < 0 ->
    max(0, Total + Offset);
clamp_offset(Offset, Total) ->
    min(Total, Offset).

-spec rekey_splice([{pinchpi_array:array_key(), term()}]) -> pinchpi_array:php_array().
rekey_splice(Pairs) ->
    lists:foldl(
        fun
            ({K, V}, Acc) when is_integer(K) -> pinchpi_array:append(Acc, V);
            ({K, V}, Acc) -> pinchpi_array:put(Acc, K, V)
        end,
        pinchpi_array:new(),
        Pairs
    ).

-spec mutate_array(binary(), [term()]) -> {term(), pinchpi_array:php_array()}.
mutate_array(<<"array_splice">>, Args) ->
    array_splice_mut(Args);
mutate_array(<<"array_push">>, [Arr | Vals]) ->
    NewArr = lists:foldl(fun(V, Acc) -> pinchpi_array:append(Acc, V) end, Arr, Vals),
    {pinchpi_array:size(NewArr), NewArr};
mutate_array(<<"array_pop">>, [Arr]) ->
    case lists:reverse(pinchpi_array:to_list(Arr)) of
        [] ->
            {undefined, Arr};
        [{K, V} | _] ->
            {V, pinchpi_array:delete(Arr, K)}
    end;
mutate_array(<<"array_shift">>, [Arr]) ->
    case pinchpi_array:to_list(Arr) of
        [] ->
            {undefined, Arr};
        [{_K, V} | Rest] ->
            {V, rekey_splice(Rest)}
    end;
mutate_array(<<"array_unshift">>, [Arr | Vals]) ->
    Prefix = [{I, V} || {I, V} <- lists:enumerate(0, Vals)],
    NewArr = rekey_splice(Prefix ++ pinchpi_array:to_list(Arr)),
    {pinchpi_array:size(NewArr), NewArr};
mutate_array(<<"sort">>, [Arr]) ->
    Sorted = lists:sort(pinchpi_array:values(Arr)),
    {true, from_values(Sorted)};
mutate_array(<<"rsort">>, [Arr]) ->
    Sorted = lists:reverse(lists:sort(pinchpi_array:values(Arr))),
    {true, from_values(Sorted)};
mutate_array(<<"ksort">>, [Arr]) ->
    Sorted = lists:keysort(1, pinchpi_array:to_list(Arr)),
    {true, put_pairs(Sorted)};
mutate_array(<<"krsort">>, [Arr]) ->
    Sorted = lists:reverse(lists:keysort(1, pinchpi_array:to_list(Arr))),
    {true, put_pairs(Sorted)};
mutate_array(<<"asort">>, [Arr]) ->
    Sorted = lists:keysort(2, pinchpi_array:to_list(Arr)),
    {true, put_pairs(Sorted)};
mutate_array(<<"arsort">>, [Arr]) ->
    Sorted = lists:reverse(lists:keysort(2, pinchpi_array:to_list(Arr))),
    {true, put_pairs(Sorted)};
mutate_array(<<"reset">>, [Arr]) when is_map(Arr) ->
    Vals = pinchpi_array:values(Arr),
    {first_or(Vals, false), Arr#{pos => 0}};
mutate_array(<<"end">>, [Arr]) when is_map(Arr) ->
    Vals = pinchpi_array:values(Arr),
    NewPos = max(0, length(Vals) - 1),
    {last_or(Vals, false), Arr#{pos => NewPos}};
mutate_array(<<"next">>, [Arr]) when is_map(Arr) ->
    Vals = pinchpi_array:values(Arr),
    NewPos = maps:get(pos, Arr, 0) + 1,
    {nth_or(Vals, NewPos, false), Arr#{pos => NewPos}};
mutate_array(<<"prev">>, [Arr]) when is_map(Arr) ->
    Vals = pinchpi_array:values(Arr),
    NewPos = maps:get(pos, Arr, 0) - 1,
    {nth_or(Vals, NewPos, false), Arr#{pos => NewPos}};
mutate_array(_, [Arr | _]) ->
    {false, Arr};
mutate_array(_, _) ->
    {false, pinchpi_array:new()}.

-spec array_reverse(pinchpi_array:php_array(), boolean()) -> pinchpi_array:php_array().
array_reverse(Arr, true) ->
    lists:foldl(
        fun({K, V}, Acc) -> pinchpi_array:put(Acc, K, V) end,
        pinchpi_array:new(),
        lists:reverse(pinchpi_array:to_list(Arr))
    );
array_reverse(Arr, false) ->
    rekey_splice(lists:reverse(pinchpi_array:to_list(Arr))).

-spec put_pairs([{pinchpi_array:array_key(), term()}]) -> pinchpi_array:php_array().
put_pairs(Pairs) ->
    lists:foldl(fun({K, V}, Acc) -> pinchpi_array:put(Acc, K, V) end, pinchpi_array:new(), Pairs).

nth_or(List, Pos, _Default) when Pos >= 0 andalso Pos < length(List) ->
    lists:nth(Pos + 1, List);
nth_or(_, _, Default) ->
    Default.

-spec reduce_arr([term()], term(), term(), pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()}.
reduce_arr([], _Fn, Acc, Ctx) ->
    {ok, Acc, Ctx};
reduce_arr([V | Rest], Fn, Acc, Ctx) ->
    {NextAcc, Ctx1} = invoke_pair(Fn, Acc, V, Ctx),
    reduce_arr(Rest, Fn, NextAcc, Ctx1).

-spec usort_with(pinchpi_array:php_array(), term(), pinchpi_context:ctx()) ->
    {pinchpi_array:php_array(), pinchpi_context:ctx()}.
usort_with(Arr, Cmp, Ctx) ->
    {Sorted, Ctx1} = ins_sort(pinchpi_array:values(Arr), Cmp, [], Ctx),
    {from_values(Sorted), Ctx1}.

-spec ins_sort([term()], term(), [term()], pinchpi_context:ctx()) ->
    {[term()], pinchpi_context:ctx()}.
ins_sort([], _Cmp, Acc, Ctx) ->
    {Acc, Ctx};
ins_sort([X | Xs], Cmp, Acc, Ctx) ->
    {Acc1, Ctx1} = insert_cmp(X, Acc, Cmp, Ctx),
    ins_sort(Xs, Cmp, Acc1, Ctx1).

-spec insert_cmp(term(), [term()], term(), pinchpi_context:ctx()) ->
    {[term()], pinchpi_context:ctx()}.
insert_cmp(X, [], _Cmp, Ctx) ->
    {[X], Ctx};
insert_cmp(X, [Y | Ys], Cmp, Ctx) ->
    {Res, Ctx1} = invoke_pair(Cmp, X, Y, Ctx),
    case Res =< 0 of
        true ->
            {[X, Y | Ys], Ctx1};
        false ->
            {Tail, Ctx2} = insert_cmp(X, Ys, Cmp, Ctx1),
            {[Y | Tail], Ctx2}
    end.

-spec invoke_pair(term(), term(), term(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
invoke_pair(Fn, A, B, Ctx) ->
    pinchpi_func:invoke_callable(Fn, [{undefined, A}, {undefined, B}], Ctx).

-spec array_slice(pinchpi_array:php_array(), integer(), integer() | undefined) ->
    pinchpi_array:php_array().
array_slice(Arr, Offset, Len) ->
    Pairs = pinchpi_array:to_list(Arr),
    Total = length(Pairs),
    Start = clamp_offset(Offset, Total),
    Tail = lists:nthtail(Start, Pairs),
    Sliced =
        case Len of
            undefined -> Tail;
            N when is_integer(N), N >= 0 -> lists:sublist(Tail, N);
            N when is_integer(N), N < 0 -> lists:sublist(Tail, max(0, length(Tail) + N));
            _ -> Tail
        end,
    rekey_splice(Sliced).

-spec array_unique(pinchpi_array:php_array()) -> pinchpi_array:php_array().
array_unique(Arr) ->
    {_, Res} = lists:foldl(
        fun({K, V}, {Seen, Acc}) ->
            case sets:is_element(V, Seen) of
                true -> {Seen, Acc};
                false -> {sets:add_element(V, Seen), pinchpi_array:put(Acc, K, V)}
            end
        end,
        {sets:new([{version, 2}]), pinchpi_array:new()},
        pinchpi_array:to_list(Arr)
    ),
    Res.

-spec array_search(term(), pinchpi_array:php_array(), boolean()) ->
    pinchpi_array:array_key() | false.
array_search(Needle, Arr, Strict) ->
    search_pairs(Needle, pinchpi_array:to_list(Arr), Strict).

-spec search_pairs(term(), [{pinchpi_array:array_key(), term()}], boolean()) ->
    pinchpi_array:array_key() | false.
search_pairs(_Needle, [], _Strict) ->
    false;
search_pairs(Needle, [{K, V} | Rest], true) ->
    case Needle =:= V of
        true -> K;
        false -> search_pairs(Needle, Rest, true)
    end;
search_pairs(Needle, [{K, V} | Rest], false) ->
    case Needle == V of
        true -> K;
        false -> search_pairs(Needle, Rest, false)
    end.

-spec php_range(term(), term(), term()) -> pinchpi_array:php_array().
php_range(Start, End, Step) when is_integer(Start), is_integer(End), is_integer(Step), Step > 0 ->
    Vals =
        case Start =< End of
            true -> lists:seq(Start, End, Step);
            false -> lists:seq(Start, End, -Step)
        end,
    from_values(Vals);
php_range(<<S, _/binary>>, <<E, _/binary>>, Step) when is_integer(Step), Step > 0 ->
    Vals =
        case S =< E of
            true -> [<<C>> || C <- lists:seq(S, E, Step)];
            false -> [<<C>> || C <- lists:seq(S, E, -Step)]
        end,
    from_values(Vals);
php_range(_, _, _) ->
    pinchpi_array:new().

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
