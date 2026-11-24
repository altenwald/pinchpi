-module(pinchpi_tests).

-include_lib("eunit/include/eunit.hrl").

version_test() ->
    ok = application:load(pinchpi),
    ?assertEqual(<<"0.1.0">>, pinchpi:version()).
