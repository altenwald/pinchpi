-module(pinchpi_array).

-export([
    new/0,
    from_list/1,
    append/2,
    put/3,
    find/2,
    get/2,
    exists/2,
    delete/2,
    size/1,
    keys/1,
    values/1,
    to_list/1,
    merge/2
]).

-export_type([php_array/0, array_key/0]).

-type array_key() :: integer() | binary().
-type php_array() :: pinchpi_struct:struct_map().

-spec new() -> php_array().
new() ->
    pinchpi_struct:runtime(array, #{}).

-spec from_list([{term(), term()}]) -> php_array().
from_list(Pairs) when is_list(Pairs) ->
    lists:foldl(fun({K, V}, Acc) -> put(Acc, K, V) end, new(), Pairs).

-spec append(php_array(), term()) -> php_array().
append(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array', next_index := NextIdx} = Arr, Value) ->
    insert_entry(Arr, NextIdx, Value, NextIdx + 1).

-spec put(php_array(), term(), term()) -> php_array().
put(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array', next_index := NextIdx} = Arr, RawKey, Value
) ->
    Key = normalize_key(RawKey),
    NewNext =
        case is_integer(Key) andalso Key >= NextIdx of
            true -> Key + 1;
            false -> NextIdx
        end,
    insert_entry(Arr, Key, Value, NewNext).

-spec insert_entry(php_array(), array_key(), term(), integer()) -> php_array().
insert_entry(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array', elements := Elems, order := Order} = Arr,
    Key,
    Value,
    NewNext
) ->
    NewOrder =
        case maps:is_key(Key, Elems) of
            true -> Order;
            false -> [Key | Order]
        end,
    Arr#{
        elements := Elems#{Key => Value},
        order := NewOrder,
        next_index := NewNext
    }.

-spec find(php_array(), term()) -> {ok, term()} | error.
find(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array', elements := Elems}, RawKey) ->
    maps:find(normalize_key(RawKey), Elems).

-spec get(php_array(), term()) -> term().
get(Arr, RawKey) ->
    case find(Arr, RawKey) of
        {ok, Val} -> Val;
        error -> undefined
    end.

-spec exists(php_array(), term()) -> boolean().
exists(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array', elements := Elems}, RawKey) ->
    maps:is_key(normalize_key(RawKey), Elems).

-spec delete(php_array(), term()) -> php_array().
delete(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array', elements := Elems, order := Order} = Arr,
    RawKey
) ->
    Key = normalize_key(RawKey),
    case maps:is_key(Key, Elems) of
        true ->
            Arr#{
                elements := maps:remove(Key, Elems),
                order := lists:delete(Key, Order)
            };
        false ->
            Arr
    end.

-spec size(term()) -> non_neg_integer().
size(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array', elements := Elems}) ->
    maps:size(Elems);
size(_) ->
    0.

-spec keys(term()) -> [array_key()].
keys(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array', order := Order}) ->
    lists:reverse(Order);
keys(_) ->
    [].

-spec values(term()) -> [term()].
values(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array', elements := Elems, order := Order}) ->
    [maps:get(K, Elems) || K <- lists:reverse(Order)];
values(_) ->
    [].

-spec to_list(term()) -> [{array_key(), term()}].
to_list(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array', elements := Elems, order := Order}) ->
    [{K, maps:get(K, Elems)} || K <- lists:reverse(Order)];
to_list(_) ->
    [].

-spec merge(php_array(), php_array()) -> php_array().
merge(Arr1, Arr2) ->
    Items = to_list(Arr1) ++ to_list(Arr2),
    lists:foldl(
        fun
            ({K, V}, Acc) when is_integer(K) -> append(Acc, V);
            ({K, V}, Acc) -> put(Acc, K, V)
        end,
        new(),
        Items
    ).

%% Internal helpers

-spec normalize_key(term()) -> array_key().
normalize_key(K) when is_integer(K) -> K;
normalize_key(F) when is_float(F) -> trunc(F);
normalize_key(true) ->
    1;
normalize_key(false) ->
    0;
normalize_key(undefined) ->
    <<>>;
normalize_key(Bin) when is_binary(Bin) ->
    maybe_bin_to_int(Bin);
normalize_key(_) ->
    <<>>.

-spec maybe_bin_to_int(binary()) -> array_key().
maybe_bin_to_int(Bin) ->
    try binary_to_integer(Bin) of
        Int ->
            case integer_to_binary(Int) =:= Bin of
                true -> Int;
                false -> Bin
            end
    catch
        error:badarg -> Bin
    end.
