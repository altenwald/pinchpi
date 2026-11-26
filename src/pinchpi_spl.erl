-module(pinchpi_spl).

-export([
    invoke_array_iter/4,
    invoke_array_obj/4,
    to_pairs/2
]).

-spec invoke_array_iter(
    binary(),
    pinchpi_struct:struct_map() | undefined,
    [term()],
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
invoke_array_iter(
    Method, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, Args, Ctx
) ->
    State = read_state(Ref, Ctx),
    Arr = maps:get(<<"__spl_arr">>, State, pinchpi_array:new()),
    Idx = maps:get(<<"__spl_idx">>, State, 0),
    Pairs = pinchpi_array:to_list(Arr),
    case string:lowercase(Method) of
        <<"__construct">> ->
            InitArr = first_arr(Args),
            write_state(Ref, State#{<<"__spl_arr">> => InitArr, <<"__spl_idx">> => 0}, Ctx);
        <<"rewind">> ->
            write_state(Ref, State#{<<"__spl_idx">> => 0}, Ctx);
        <<"valid">> ->
            {Idx >= 0 andalso Idx < length(Pairs), Ctx};
        <<"current">> ->
            Val =
                case Idx >= 0 andalso Idx < length(Pairs) of
                    true -> element(2, lists:nth(Idx + 1, Pairs));
                    false -> undefined
                end,
            {Val, Ctx};
        <<"key">> ->
            Key =
                case Idx >= 0 andalso Idx < length(Pairs) of
                    true -> element(1, lists:nth(Idx + 1, Pairs));
                    false -> undefined
                end,
            {Key, Ctx};
        <<"next">> ->
            write_state(Ref, State#{<<"__spl_idx">> => Idx + 1}, Ctx);
        <<"seek">> ->
            Pos = first_int(Args, 0),
            write_state(Ref, State#{<<"__spl_idx">> => Pos}, Ctx);
        <<"count">> ->
            {length(Pairs), Ctx};
        <<"getarraycopy">> ->
            {Arr, Ctx};
        _ ->
            array_access_op(Method, Ref, State, Arr, Args, Ctx)
    end;
invoke_array_iter(_, _, _, Ctx) ->
    {undefined, Ctx}.

-spec invoke_array_obj(
    binary(),
    pinchpi_struct:struct_map() | undefined,
    [term()],
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
invoke_array_obj(
    Method, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, Args, Ctx
) ->
    State = read_state(Ref, Ctx),
    Arr = maps:get(<<"__spl_arr">>, State, pinchpi_array:new()),
    case string:lowercase(Method) of
        <<"__construct">> ->
            InitArr = first_arr(Args),
            write_state(Ref, State#{<<"__spl_arr">> => InitArr}, Ctx);
        <<"count">> ->
            {pinchpi_array:size(Arr), Ctx};
        <<"getarraycopy">> ->
            {Arr, Ctx};
        <<"getiterator">> ->
            Arg = pinchpi_struct:ast(arg, #{
                value => pinchpi_struct:ast(literal, #{value => Arr, kind => raw})
            }),
            pinchpi_object:new_instance(<<"ArrayIterator">>, [Arg], Ctx);
        _ ->
            array_access_op(Method, Ref, State, Arr, Args, Ctx)
    end;
invoke_array_obj(_, _, _, Ctx) ->
    {undefined, Ctx}.

-spec to_pairs(pinchpi_struct:struct_map(), pinchpi_context:ctx()) -> [{term(), term()}].
to_pairs(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, Ctx) ->
    State = read_state(Ref, Ctx),
    Arr = maps:get(<<"__spl_arr">>, State, pinchpi_array:new()),
    pinchpi_array:to_list(Arr).

array_access_op(Method, Ref, State, Arr, Args, Ctx) ->
    case string:lowercase(Method) of
        <<"append">> ->
            Val = first_val(Args),
            NewArr = pinchpi_array:append(Arr, Val),
            write_state(Ref, State#{<<"__spl_arr">> => NewArr}, Ctx);
        <<"offsetexists">> ->
            Key = first_val(Args),
            {pinchpi_array:exists(Arr, Key), Ctx};
        <<"offsetget">> ->
            Key = first_val(Args),
            case pinchpi_array:find(Arr, Key) of
                {ok, V} -> {V, Ctx};
                error -> {undefined, Ctx}
            end;
        <<"offsetset">> ->
            case Args of
                [undefined, V | _] ->
                    NewArr = pinchpi_array:append(Arr, V),
                    write_state(Ref, State#{<<"__spl_arr">> => NewArr}, Ctx);
                [K, V | _] ->
                    NewArr = pinchpi_array:put(Arr, K, V),
                    write_state(Ref, State#{<<"__spl_arr">> => NewArr}, Ctx);
                _ ->
                    {undefined, Ctx}
            end;
        <<"offsetunset">> ->
            Key = first_val(Args),
            NewArr = pinchpi_array:delete(Arr, Key),
            write_state(Ref, State#{<<"__spl_arr">> => NewArr}, Ctx);
        _ ->
            {undefined, Ctx}
    end.

first_arr([#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = A | _]) -> A;
first_arr(_) -> pinchpi_array:new().

first_val([V | _]) -> V;
first_val([]) -> undefined.

first_int([I | _], _) when is_integer(I) -> I;
first_int(_, Default) -> Default.

read_state(Ref, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, Map} when is_map(Map) -> Map;
        _ -> #{}
    end.

write_state(Ref, NewState, Ctx) ->
    ok = pinchpi_context:write_heap(Ctx, Ref, NewState),
    {undefined, Ctx}.
