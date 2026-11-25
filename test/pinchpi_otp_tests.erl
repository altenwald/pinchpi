-module(pinchpi_otp_tests).

-include_lib("eunit/include/eunit.hrl").

start_await_stop_test() ->
    {ok, Pid} = pinchpi:start(<<"<?php echo 'otp:', 2 + 3;">>),
    ?assert(is_pid(Pid)),
    ?assert(is_process_alive(Pid)),
    {ok, Out, _} = pinchpi:await(Pid),
    ?assertEqual(<<"otp:5">>, Out),
    ?assertEqual(ok, pinchpi:stop(Pid)),
    ?assertNot(is_process_alive(Pid)).

eval_convenience_with_opts_test() ->
    {ok, Out, _} = pinchpi:eval(
        <<"<?php echo file_get_contents('php://input'); ">>,
        #{stdin => <<"hello_otp">>}
    ),
    ?assertEqual(<<"hello_otp">>, Out).

stop_terminates_linked_fiber_test() ->
    Code =
        <<
            "<?php "
            "$f = new Fiber(function() { Fiber::suspend('waiting'); }); "
            "$f->start(); "
            "while (true) { $x = 1; }"
        >>,
    {ok, Pid} = pinchpi:start(Code),
    {links, LinksBefore} = erlang:process_info(Pid, links),
    timer:sleep(20),
    {links, LinksDuring} = erlang:process_info(Pid, links),
    ChildPids = [P || P <- LinksDuring -- LinksBefore, is_pid(P)],
    ?assertNotEqual([], ChildPids),
    ok = pinchpi:stop(Pid),
    timer:sleep(20),
    ?assertNot(is_process_alive(Pid)),
    lists:foreach(fun(CPid) -> ?assertNot(is_process_alive(CPid)) end, ChildPids).
