-module(pinchpi_array).

-export([
    new/0,
    from_list/1,
    from_map/1,
    init_superglobals/2,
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

-spec from_map(term()) -> php_array().
from_map(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr) ->
    Arr;
from_map({ordered, Pairs}) when is_list(Pairs) ->
    lists:foldl(
        fun({K, Val}, Acc) ->
            Item =
                case Val of
                    {ordered, _} -> from_map(Val);
                    M when is_map(M) andalso not is_map_key('__struct__', M) -> from_map(M);
                    _ -> Val
                end,
            put(Acc, K, Item)
        end,
        new(),
        Pairs
    );
from_map(Map) when is_map(Map) ->
    lists:foldl(
        fun({K, Val}, Acc) ->
            Item =
                case is_map(Val) andalso not pinchpi_struct:is_struct(Val) of
                    true -> from_map(Val);
                    false -> Val
                end,
            put(Acc, K, Item)
        end,
        new(),
        lists:sort(maps:to_list(Map))
    );
from_map(_) ->
    new().

-spec init_superglobals(map(), map()) -> #{binary() => php_array() | non_neg_integer()}.
init_superglobals(Opts, Env) ->
    Get = from_map(maps:get(get, Opts, #{})),
    Post = from_map(maps:get(post, Opts, #{})),
    Cookie = from_map(maps:get(cookie, Opts, #{})),
    Files = from_map(maps:get(files, Opts, #{})),
    VO = maps:get(variables_order, Opts, <<"EGPCS">>),
    EnvArr =
        case binary:match(VO, <<"E">>) of
            nomatch -> new();
            _ -> from_map(Env)
        end,
    ArgvList = maps:get(argv, Opts, []),
    ArgvArr = lists:foldl(fun(A, Acc) -> append(Acc, A) end, new(), ArgvList),
    ArgcVal = length(ArgvList),
    DefaultServer0 = #{<<"PHP_SELF">> => <<"/eval">>, <<"REQUEST_METHOD">> => <<"GET">>},
    DefaultServer = maybe_put_argv(DefaultServer0, ArgvList, ArgcVal, ArgvArr),
    ServerRaw = maps:get(server, Opts, #{}),
    ServerIn =
        case ServerRaw of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} ->
                maps:from_list(to_list(ServerRaw));
            M when is_map(M) ->
                M;
            _ ->
                #{}
        end,
    Server =
        case binary:match(VO, <<"S">>) of
            nomatch -> new();
            _ -> from_map(maps:merge(DefaultServer, ServerIn))
        end,
    Request =
        case maps:find(request, Opts) of
            {ok, R} -> from_map(R);
            error -> merge(merge(Get, Post), Cookie)
        end,
    BaseGlobals = #{
        <<"_GET">> => Get,
        <<"_POST">> => Post,
        <<"_COOKIE">> => Cookie,
        <<"_FILES">> => Files,
        <<"_ENV">> => EnvArr,
        <<"_SERVER">> => Server,
        <<"_REQUEST">> => Request
    },
    maybe_put_argv(BaseGlobals, ArgvList, ArgcVal, ArgvArr).

maybe_put_argv(Map, [], _Argc, _Argv) ->
    Map;
maybe_put_argv(Map, _List, Argc, Argv) ->
    Map#{<<"argc">> => Argc, <<"argv">> => Argv}.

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
maybe_bin_to_int(<<C, _/binary>> = Bin) when C >= $0, C =< $9; C =:= $- ->
    try binary_to_integer(Bin) of
        Int ->
            case integer_to_binary(Int) =:= Bin of
                true -> Int;
                false -> Bin
            end
    catch
        error:badarg -> Bin
    end;
maybe_bin_to_int(Bin) ->
    Bin.
