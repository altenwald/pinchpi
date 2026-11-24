-module(pinchpi_json_tests).

-include_lib("proper/include/proper.hrl").
-include_lib("eunit/include/eunit.hrl").

json_encode_and_decode_test() ->
    Code =
        <<
            "<?php "
            "$arr = [1, 2, 'three']; "
            "$assoc = ['name' => 'PinchPi', 'v' => 8, 'ok' => true, 'nil' => null]; "
            "$e1 = json_encode($arr); "
            "$e2 = json_encode($assoc); "
            "$d = json_decode($e2, true); "
            "echo $e1, '|', $e2, '|', $d['name'], ':', $d['v'];"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(
        <<"[1,2,\"three\"]|{\"name\":\"PinchPi\",\"v\":8,\"ok\":true,\"nil\":null}|PinchPi:8">>,
        Out
    ).

json_decode_object_and_invalid_test() ->
    Code =
        <<
            "<?php "
            "$obj = json_decode('{\"x\":42}'); "
            "$bad = json_decode('{invalid'); "
            "echo $obj->x, '|', ($bad === null ? 'null' : 'ok');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"42|null">>, Out).

json_validate_test() ->
    Code =
        <<
            "<?php "
            "echo (json_validate('{\"a\":[1,true]}') ? '1' : '0'), '|', "
            "(json_validate('{bad') ? '1' : '0');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"1|0">>, Out).

json_roundtrip_prop_test() ->
    ?assert(proper:quickcheck(prop_json_roundtrip(), [{numtests, 150}, {to_file, user}])).

prop_json_roundtrip() ->
    ?FORALL(Val, gen_php_json_val(3), check_roundtrip(Val)).

check_roundtrip(Val) ->
    Encoded = pinchpi_lib_json:encode(Val),
    pinchpi_lib_json:validate(Encoded) andalso
        pinchpi_lib_json:decode(Encoded, true) =:= Val.

gen_php_json_val(0) ->
    proper_types:oneof([
        proper_types:integer(),
        proper_types:boolean(),
        undefined,
        gen_safe_bin()
    ]);
gen_php_json_val(Depth) ->
    proper_types:oneof([
        gen_php_json_val(0),
        ?LET(
            Items,
            proper_types:list(gen_php_json_val(Depth - 1)),
            lists:foldl(fun(V, Acc) -> pinchpi_array:append(Acc, V) end, pinchpi_array:new(), Items)
        ),
        ?LET(
            Pairs,
            proper_types:list({gen_non_int_key(), gen_php_json_val(Depth - 1)}),
            lists:foldl(
                fun({K, V}, Acc) -> pinchpi_array:put(Acc, K, V) end,
                pinchpi_array:new(),
                Pairs
            )
        )
    ]).

gen_safe_bin() ->
    ?LET(Chars, proper_types:list(proper_types:range($a, $z)), list_to_binary(Chars)).

gen_non_int_key() ->
    ?LET(
        Chars,
        proper_types:non_empty(proper_types:list(proper_types:range($a, $z))),
        list_to_binary(Chars)
    ).
