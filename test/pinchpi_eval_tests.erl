-module(pinchpi_eval_tests).

-include_lib("eunit/include/eunit.hrl").

eval_echo_and_html_test() ->
    {ok, Out, _Res} = pinchpi_eval:run(<<"Hi <?php echo 'Pinch', 'Pi'; ?>! <?= 1 + 2 ?>">>),
    ?assertEqual(<<"Hi PinchPi! 3">>, Out).

eval_arithmetic_and_comparisons_test() ->
    {ok, Out, _} = pinchpi_eval:run(
        <<
            "<?php "
            "$a = 10; $b = 3; "
            "echo $a + $b, ',', $a - $b, ',', $a * $b, ',', $a % $b, ',', 2 ** 4, ',', "
            "($a <=> $b), ',', (1 == '1' ? 'y' : 'n'), ',', (1 === '1' ? 'y' : 'n');"
        >>
    ),
    ?assertEqual(<<"13,7,30,1,16,1,y,n">>, Out).

eval_control_flow_and_loops_test() ->
    Code =
        <<
            "<?php "
            "$sum = 0; "
            "for ($i = 1; $i <= 5; $i++) { $sum += $i; } "
            "if ($sum === 15) { echo 'ok:'; } else { echo 'fail:'; } "
            "$n = 3; while ($n > 0) { echo $n--; }"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"ok:321">>, Out).

eval_null_coalesce_and_try_catch_test() ->
    Code =
        <<
            "<?php "
            "$x = $missing ?? 'fallback'; "
            "echo $x, '|'; "
            "try { throw 'boom'; } catch (Exception $e) { echo $e; } finally { echo '|fin'; }"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"fallback|boom|fin">>, Out).

eval_return_and_parse_error_test() ->
    {ok, <<"before">>, 42} = pinchpi_eval:run(<<"<?php echo 'before'; return 42; echo 'after';">>),
    ?assertMatch({error, {syntax_error, 1, _}}, pinchpi_eval:run(<<"<?php $x = ;">>)).

eval_extra_operators_and_coercions_test() ->
    Code =
        <<
            "<?php "
            "$f = 10 / 4; "
            "$s = 'a' . 'b' . true . false . null; "
            "$logic = (!false && (1 || 0) and true or false xor false); "
            "$bit = (6 & 3) | (1 ^ 2) | (1 << 2) | (8 >> 1); "
            "$x = 5; $p1 = ++$x; $p2 = --$x; $p3 = $x++; "
            "$u = -3 + +4 + ~0 + @1; "
            "$cmp = (1 != 2) && (1 < 2) && (3 > 2) && (3 >= 3) && (2 <=> 2); "
            "echo $f, '|', $s, '|', $bit, '|', $p1, $p2, $p3, '|', $u, '|', $logic, '|', $cmp;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"2.5|ab1|7|655|1|1|">>, Out).

eval_arrays_and_foreach_test() ->
    Code =
        <<
            "<?php "
            "$a = [10, 'k' => 20]; "
            "$a[] = 30; "
            "$b = [0, ...$a]; "
            "$a['nested']['x'] = 99; "
            "$out = ''; "
            "foreach ($b as $k => $v) { $out .= $k . ':' . $v . ','; } "
            "echo $out, $a['nested']['x'];"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"0:0,1:10,k:20,2:30,99">>, Out).
