-module(pinchpi_lib_json).

-export([
    encode/1,
    encode/2,
    decode/2,
    decode/3,
    validate/1
]).

-spec encode(term()) -> binary().
encode(Value) ->
    iolist_to_binary(json:encode(Value, fun(V, Enc) -> encode_val(V, Enc, undefined) end)).

-spec encode(term(), pinchpi_context:ctx()) -> binary().
encode(Value, Ctx) ->
    iolist_to_binary(json:encode(Value, fun(V, Enc) -> encode_val(V, Enc, Ctx) end)).

-spec decode(binary(), boolean()) -> term().
decode(Bin, Assoc) ->
    decode(Bin, Assoc, undefined).

-spec decode(binary(), boolean(), pinchpi_context:ctx() | undefined) -> term().
decode(Bin, Assoc, Ctx) when is_binary(Bin) ->
    Decoders = #{
        object_finish => fun(Acc, OldAcc) -> {{json_obj, lists:reverse(Acc)}, OldAcc} end
    },
    try json:decode(Bin, ok, Decoders) of
        {Decoded, ok, <<>>} -> from_json(Decoded, Assoc, Ctx);
        _ -> undefined
    catch
        error:_ -> undefined
    end;
decode(_, _Assoc, _Ctx) ->
    undefined.

-spec validate(term()) -> boolean().
validate(Bin) when is_binary(Bin) ->
    try json:decode(Bin) of
        _ -> true
    catch
        error:_ -> false
    end;
validate(_) ->
    false.

%% Internal helpers

-spec encode_val(term(), json:encoder(), pinchpi_context:ctx() | undefined) -> iodata().
encode_val(undefined, _Enc, _Ctx) ->
    <<"null">>;
encode_val(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr, Enc, _Ctx) ->
    Pairs = pinchpi_array:to_list(Arr),
    case is_sequential(Pairs, 0) of
        true ->
            json:encode_list([V || {_, V} <- Pairs], Enc);
        false ->
            KV = [{key_to_bin(K), V} || {K, V} <- Pairs],
            json:encode_key_value_list(KV, Enc)
    end;
encode_val(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Props}, Enc, Ctx) ->
    PropMap = read_obj_props(Props, Ctx),
    json:encode_map(PropMap, Enc);
encode_val(Other, Enc, _Ctx) ->
    json:encode_value(Other, Enc).

-spec read_obj_props(pinchpi_struct:struct_map() | map(), pinchpi_context:ctx() | undefined) ->
    map().
read_obj_props(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Ctx) when
    Ctx =/= undefined
->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, M} -> M;
        error -> #{}
    end;
read_obj_props(M, _Ctx) when is_map(M) ->
    M;
read_obj_props(_, _Ctx) ->
    #{}.

-spec is_sequential([{pinchpi_array:array_key(), term()}], non_neg_integer()) -> boolean().
is_sequential([], _Idx) ->
    true;
is_sequential([{Idx, _} | Rest], Idx) ->
    is_sequential(Rest, Idx + 1);
is_sequential(_, _Idx) ->
    false.

-spec key_to_bin(pinchpi_array:array_key()) -> binary().
key_to_bin(K) when is_binary(K) -> K;
key_to_bin(K) when is_integer(K) -> integer_to_binary(K).

-spec from_json(term(), boolean(), pinchpi_context:ctx() | undefined) -> term().
from_json(null, _Assoc, _Ctx) ->
    undefined;
from_json(List, Assoc, Ctx) when is_list(List) ->
    lists:foldl(
        fun(Item, Acc) -> pinchpi_array:append(Acc, from_json(Item, Assoc, Ctx)) end,
        pinchpi_array:new(),
        List
    );
from_json({json_obj, Pairs}, true, Ctx) ->
    lists:foldl(
        fun({K, V}, Acc) -> pinchpi_array:put(Acc, K, from_json(V, true, Ctx)) end,
        pinchpi_array:new(),
        Pairs
    );
from_json({json_obj, Pairs}, false, Ctx) ->
    Props = maps:from_list([{K, from_json(V, false, Ctx)} || {K, V} <- Pairs]),
    pinchpi_struct:runtime(object, #{
        class => <<"stdClass">>,
        properties => Props,
        id => 0
    });
from_json(Other, _Assoc, _Ctx) ->
    Other.
