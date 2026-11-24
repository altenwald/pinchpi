-module(pinchpi_zend_sprint_tests).

-include_lib("eunit/include/eunit.hrl").

var_dump_scalars_and_array_test() ->
    Code =
        <<
            "<?php "
            "var_dump(null, true, false, 42, 1.5, 'hi', [1, 'a' => 'b']);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    Expected =
        <<
            "NULL\n"
            "bool(true)\n"
            "bool(false)\n"
            "int(42)\n"
            "float(1.5)\n"
            "string(2) \"hi\"\n"
            "array(2) {\n"
            "  [0]=>\n"
            "  int(1)\n"
            "  [\"a\"]=>\n"
            "  string(1) \"b\"\n"
            "}\n"
        >>,
    ?assertEqual(Expected, Out).

builtin_stdclass_exception_and_str_repeat_test() ->
    Code =
        <<
            "<?php "
            "$o = new stdClass(); "
            "$o->x = 10; "
            "try { throw new Exception('oops', 7); } catch (Exception $e) { "
            "  echo $o->x, '|', $e->getMessage(), ':', $e->getCode(), '|', str_repeat('ab', 3); "
            "}"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"10|oops:7|ababab">>, Out).
