-module(pinchpi_array_tests).

-include_lib("proper/include/proper.hrl").
-include_lib("eunit/include/eunit.hrl").

new_and_append_test() ->
    A0 = pinchpi_array:new(),
    ?assert(pinchpi_struct:is_struct(A0, 'Elixir.PinchPi.Runtime.Array')),
    ?assertEqual(0, pinchpi_array:size(A0)),
    A1 = pinchpi_array:append(A0, <<"a">>),
    A2 = pinchpi_array:append(A1, <<"b">>),
    ?assertEqual(2, pinchpi_array:size(A2)),
    ?assertEqual([{0, <<"a">>}, {1, <<"b">>}], pinchpi_array:to_list(A2)),
    ?assertEqual([0, 1], pinchpi_array:keys(A2)),
    ?assertEqual([<<"a">>, <<"b">>], pinchpi_array:values(A2)).

insertion_order_and_update_test() ->
    A0 = pinchpi_array:from_list([{<<"z">>, 1}, {<<"a">>, 2}, {5, 3}]),
    A1 = pinchpi_array:put(A0, <<"z">>, 99),
    A2 = pinchpi_array:append(A1, 4),
    ?assertEqual([{<<"z">>, 99}, {<<"a">>, 2}, {5, 3}, {6, 4}], pinchpi_array:to_list(A2)),
    ?assertEqual({ok, 99}, pinchpi_array:find(A2, <<"z">>)),
    ?assertEqual(99, pinchpi_array:get(A2, <<"z">>)),
    ?assertEqual(undefined, pinchpi_array:get(A2, <<"missing">>)),
    ?assert(pinchpi_array:exists(A2, 5)),
    ?assertNot(pinchpi_array:exists(A2, 99)).

key_coercion_test() ->
    A0 = pinchpi_array:new(),
    A1 = pinchpi_array:put(A0, <<"0">>, <<"zero">>),
    A2 = pinchpi_array:put(A1, <<"01">>, <<"str01">>),
    A3 = pinchpi_array:put(A2, 2.9, <<"float2">>),
    A4 = pinchpi_array:put(A3, true, <<"bool1">>),
    A5 = pinchpi_array:put(A4, false, <<"bool0">>),
    A6 = pinchpi_array:put(A5, undefined, <<"null_key">>),
    ?assertEqual(<<"bool0">>, pinchpi_array:get(A6, 0)),
    ?assertEqual(<<"str01">>, pinchpi_array:get(A6, <<"01">>)),
    ?assertEqual(<<"float2">>, pinchpi_array:get(A6, 2)),
    ?assertEqual(<<"bool1">>, pinchpi_array:get(A6, 1)),
    ?assertEqual(<<"null_key">>, pinchpi_array:get(A6, <<>>)).

delete_and_merge_test() ->
    A = pinchpi_array:from_list([{0, <<"a">>}, {<<"k">>, 1}, {1, <<"b">>}]),
    A1 = pinchpi_array:delete(A, 0),
    ?assertEqual([{<<"k">>, 1}, {1, <<"b">>}], pinchpi_array:to_list(A1)),
    B = pinchpi_array:from_list([{<<"k">>, 2}, {10, <<"c">>}]),
    Merged = pinchpi_array:merge(A1, B),
    ?assertEqual([{<<"k">>, 2}, {0, <<"b">>}, {1, <<"c">>}], pinchpi_array:to_list(Merged)).

array_invariants_prop_test() ->
    ?assert(proper:quickcheck(prop_array_invariants(), [{numtests, 150}, {to_file, user}])).

prop_array_invariants() ->
    ?FORALL(
        Ops,
        proper_types:list(
            proper_types:oneof([
                {append, proper_types:integer()},
                {put,
                    proper_types:oneof([proper_types:integer(-5, 10), <<"a">>, <<"b">>, <<"01">>]),
                    proper_types:integer()},
                {delete, proper_types:oneof([0, 1, <<"a">>, <<"b">>])}
            ])
        ),
        check_array_ops(Ops)
    ).

check_array_ops(Ops) ->
    Arr = lists:foldl(fun apply_array_op/2, pinchpi_array:new(), Ops),
    Keys = pinchpi_array:keys(Arr),
    Vals = pinchpi_array:values(Arr),
    Pairs = pinchpi_array:to_list(Arr),
    Sz = pinchpi_array:size(Arr),
    Sz =:= length(Keys) andalso
        Sz =:= length(Vals) andalso
        Pairs =:= lists:zip(Keys, Vals) andalso
        length(lists:usort(Keys)) =:= Sz.

apply_array_op({append, V}, Arr) ->
    pinchpi_array:append(Arr, V);
apply_array_op({put, K, V}, Arr) ->
    Arr1 = pinchpi_array:put(Arr, K, V),
    case pinchpi_array:exists(Arr, K) of
        true ->
            true = (pinchpi_array:keys(Arr1) =:= pinchpi_array:keys(Arr)),
            Arr1;
        false ->
            Arr1
    end;
apply_array_op({delete, K}, Arr) ->
    Arr1 = pinchpi_array:delete(Arr, K),
    false = pinchpi_array:exists(Arr1, K),
    Arr1.
