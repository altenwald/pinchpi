-module(pinchpi_extension_tests).

-behaviour(pinchpi_extension).

-include_lib("eunit/include/eunit.hrl").

-export([name/0, functions/0, overridden/0, dispatch/3]).

name() ->
    <<"test_ext">>.

functions() ->
    [<<"ext_overridden">>, <<"ext_normal">>].

overridden() ->
    [<<"ext_overridden">>].

dispatch(<<"ext_overridden">>, _Args, Ctx) ->
    {ok, <<"from_erlang">>, Ctx};
dispatch(<<"ext_normal">>, _Args, Ctx) ->
    {ok, <<"from_erlang">>, Ctx};
dispatch(_Name, _Args, _Ctx) ->
    error.

overridden_ignores_php_redeclaration_test() ->
    Code =
        <<
            "<?php\n"
            "function ext_overridden() { return 'from_php'; }\n"
            "function ext_normal() { return 'from_php'; }\n"
            "echo ext_overridden(), '|', ext_normal(), '|', "
            "function_exists('ext_overridden') ? '1' : '0';\n"
        >>,
    {ok, Out, _} = pinchpi:eval(Code, #{extensions => [?MODULE]}),
    ?assertEqual(<<"from_erlang|from_php|1">>, Out).
