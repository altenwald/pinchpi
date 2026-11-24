-module(pinchpi_stdlib_tests).

-include_lib("proper/include/proper.hrl").
-include_lib("eunit/include/eunit.hrl").

string_functions_test() ->
    Code =
        <<
            "<?php "
            "$s = '  PinchPi 8  '; "
            "echo strlen(trim($s)), '|', strtolower('ABC'), '|', strtoupper('abc'), '|', "
            "substr('abcdef', 1, 3), '|', substr('abcdef', -2), '|', "
            "(str_contains($s, 'Pi') ? '1' : '0'), "
            "(str_starts_with(trim($s), 'Pinch') ? '1' : '0'), "
            "(str_ends_with(trim($s), '8') ? '1' : '0'), '|', "
            "str_replace('8', '8.3', trim($s)), '|', "
            "implode('-', explode(',', 'a,b,c'));"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"9|abc|ABC|bcd|ef|111|PinchPi 8.3|a-b-c">>, Out).

array_functions_test() ->
    Code =
        <<
            "<?php "
            "$a = ['k' => 1, 'm' => 2, 'n' => 3]; "
            "$doubled = array_map(fn($x) => $x * 2, $a); "
            "$even = array_filter([1, 2, 3, 4], fn($x) => $x % 2 === 0); "
            "echo count($a), '|', implode(',', array_keys($a)), '|', "
            "implode(',', array_values($doubled)), '|', implode(',', $even), '|', "
            "(in_array('2', [1, 2], false) ? '1' : '0'), "
            "(in_array('2', [1, 2], true) ? '1' : '0'), "
            "(array_key_exists('k', $a) ? '1' : '0');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"3|k,m,n|2,4,6|2,4|101">>, Out).

math_functions_test() ->
    Code =
        <<
            "<?php "
            "echo abs(-7), '|', min(3, 1, 2), '|', max(3, 1, 2), '|', "
            "round(3.14159, 2), '|', floor(3.9), '|', ceil(3.1), '|', "
            "pow(2, 5), '|', intdiv(7, 2), '|', sqrt(9);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"7|1|3|3.14|3.0|4.0|32|3|3.0">>, Out).

type_predicates_and_pcre_test() ->
    Code =
        <<
            "<?php "
            "class C {} "
            "echo gettype(null), '|', gettype(true), '|', gettype(1), '|', "
            "gettype(1.5), '|', gettype('s'), '|', gettype([]), '|', gettype(new C()), '|', "
            "(is_int(5) && is_string('a') && is_array([]) && is_null(null) ? '1' : '0'), '|', "
            "preg_match('/^p.+8$/', 'pinchpi8'), '|', preg_match('/xyz/', 'abc');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"NULL|boolean|integer|double|string|array|object|1|1|0">>, Out).

explode_implode_prop_test() ->
    ?assert(proper:quickcheck(prop_explode_implode(), [{numtests, 100}, {to_file, user}])).

prop_explode_implode() ->
    ?FORALL(
        Parts,
        proper_types:non_empty(proper_types:list(gen_alpha_bin())),
        check_explode_implode(Parts)
    ).

check_explode_implode(Parts) ->
    Joined = pinchpi_lib_string:implode(<<":">>, list_to_php_arr(Parts)),
    Split = pinchpi_lib_string:explode(<<":">>, Joined),
    pinchpi_array:values(Split) =:= Parts.

gen_alpha_bin() ->
    ?LET(Cs, proper_types:list(proper_types:range($a, $z)), list_to_binary(Cs)).

list_to_php_arr(Items) ->
    lists:foldl(fun(V, Acc) -> pinchpi_array:append(Acc, V) end, pinchpi_array:new(), Items).
