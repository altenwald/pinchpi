-module(pinchpi_func_tests).

-include_lib("eunit/include/eunit.hrl").

function_def_defaults_and_case_insensitive_call_test() ->
    Code =
        <<
            "<?php "
            "function add(int $a, int $b = 10): int { return $a + $b; } "
            "echo add(5), ',', ADD(2, 3);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"15,5">>, Out).

recursion_test() ->
    Code =
        <<
            "<?php "
            "function fact(int $n): int { "
            "  if ($n <= 1) { return 1; } "
            "  return $n * fact($n - 1); "
            "} "
            "echo fact(5);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"120">>, Out).

named_args_and_unpack_test() ->
    Code =
        <<
            "<?php "
            "function fmt($a, $b, $c = '!') { return $a . '-' . $b . $c; } "
            "$pair = ['x', 'y']; "
            "echo fmt(b: 'B', a: 'A'), '|', fmt(...$pair);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"A-B!|x-y!">>, Out).

closure_and_use_capture_test() ->
    Code =
        <<
            "<?php "
            "$y = 10; "
            "$fn = function($x) use ($y) { $z = 1; return $x + $y + $z; }; "
            "$y = 999; "
            "echo $fn(5), '|', $z;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"16|\nWarning: Undefined variable $z in /eval on line 1\n">>, Out).

arrow_function_auto_capture_and_callback_test() ->
    Code =
        <<
            "<?php "
            "$factor = 3; "
            "$mul = fn(int $n): int => $n * $factor; "
            "function apply($f, $v) { return $f($v); } "
            "echo apply($mul, 4), '|', (fn($k) => $k + 1)(41);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"12|42">>, Out).
