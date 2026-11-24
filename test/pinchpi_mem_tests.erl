-module(pinchpi_mem_tests).

-include_lib("proper/include/proper.hrl").
-include_lib("eunit/include/eunit.hrl").

heap_alloc_read_write_delete_test() ->
    Heap = pinchpi_mem:new(),
    Ref1 = pinchpi_mem:alloc(Heap, 42),
    ?assert(pinchpi_struct:is_struct(Ref1, 'Elixir.PinchPi.Runtime.MemRef')),
    ?assertEqual({ok, 42}, pinchpi_mem:read(Heap, Ref1)),
    ok = pinchpi_mem:write(Heap, Ref1, 99),
    ?assertEqual({ok, 99}, pinchpi_mem:read(Heap, Ref1)),
    ?assertEqual(1, pinchpi_mem:size(Heap)),
    ok = pinchpi_mem:delete(Heap, Ref1),
    ?assertEqual(error, pinchpi_mem:read(Heap, Ref1)),
    ?assertEqual(0, pinchpi_mem:size(Heap)),
    ok = pinchpi_mem:destroy(Heap).

context_vars_and_frames_test() ->
    Ctx0 = pinchpi_context:new(),
    ?assertEqual(undefined, pinchpi_context:get_var(Ctx0, <<"x">>)),
    ?assertNot(pinchpi_context:isset_var(Ctx0, <<"x">>)),
    Ctx1 = pinchpi_context:set_var(Ctx0, <<"x">>, 10),
    ?assertEqual(10, pinchpi_context:get_var(Ctx1, <<"x">>)),
    ?assert(pinchpi_context:isset_var(Ctx1, <<"x">>)),

    Ctx2 = pinchpi_context:push_frame(Ctx1),
    ?assertEqual(undefined, pinchpi_context:get_var(Ctx2, <<"x">>)),
    Ctx3 = pinchpi_context:set_var(Ctx2, <<"x">>, 20),
    ?assertEqual(20, pinchpi_context:get_var(Ctx3, <<"x">>)),
    Ctx4 = pinchpi_context:pop_frame(Ctx3),
    ?assertEqual(10, pinchpi_context:get_var(Ctx4, <<"x">>)),

    Ctx5 = pinchpi_context:unset_var(Ctx4, <<"x">>),
    ?assertNot(pinchpi_context:isset_var(Ctx5, <<"x">>)),
    ok = pinchpi_context:destroy(Ctx5).

context_references_and_globals_test() ->
    Ctx0 = pinchpi_context:new(),
    Ctx1 = pinchpi_context:set_var(Ctx0, <<"a">>, 1),
    Ctx2 = pinchpi_context:bind_ref(Ctx1, <<"b">>, <<"a">>),
    Ctx3 = pinchpi_context:set_var(Ctx2, <<"b">>, 99),
    ?assertEqual(99, pinchpi_context:get_var(Ctx3, <<"a">>)),
    ?assertEqual(99, pinchpi_context:get_var(Ctx3, <<"b">>)),

    Ctx4 = pinchpi_context:push_frame(Ctx3),
    Ctx5 = pinchpi_context:bind_global(Ctx4, <<"a">>),
    ?assertEqual(99, pinchpi_context:get_var(Ctx5, <<"a">>)),
    Ctx6 = pinchpi_context:set_var(Ctx5, <<"a">>, 123),
    Ctx7 = pinchpi_context:pop_frame(Ctx6),
    ?assertEqual(123, pinchpi_context:get_var(Ctx7, <<"a">>)),

    Ctx8 = pinchpi_context:define_const(Ctx7, <<"APP_ENV">>, <<"prod">>),
    ?assertEqual({ok, <<"prod">>}, pinchpi_context:get_const(Ctx8, <<"APP_ENV">>)),
    ?assertEqual(error, pinchpi_context:get_const(Ctx8, <<"MISSING">>)),
    ok = pinchpi_context:destroy(Ctx8).

context_frame_isolation_and_ref_prop_test() ->
    ?assert(proper:quickcheck(prop_context_frames(), [{numtests, 100}, {to_file, user}])).

prop_context_frames() ->
    ?FORALL(
        {OuterVal, InnerVal, RefVal},
        {proper_types:integer(), proper_types:integer(), proper_types:integer()},
        check_context_prop(OuterVal, InnerVal, RefVal)
    ).

check_context_prop(OuterVal, InnerVal, RefVal) ->
    Ctx0 = pinchpi_context:new(),
    try
        Ctx1 = pinchpi_context:set_var(Ctx0, <<"x">>, OuterVal),
        Ctx2 = pinchpi_context:push_frame(Ctx1),
        Ctx3 = pinchpi_context:set_var(Ctx2, <<"x">>, InnerVal),
        InnerOk = pinchpi_context:get_var(Ctx3, <<"x">>) =:= InnerVal,
        Ctx4 = pinchpi_context:pop_frame(Ctx3),
        OuterOk = pinchpi_context:get_var(Ctx4, <<"x">>) =:= OuterVal,
        Ctx5 = pinchpi_context:bind_ref(Ctx4, <<"alias">>, <<"x">>),
        Ctx6 = pinchpi_context:set_var(Ctx5, <<"alias">>, RefVal),
        RefOk =
            pinchpi_context:get_var(Ctx6, <<"x">>) =:= RefVal andalso
                pinchpi_context:get_var(Ctx6, <<"alias">>) =:= RefVal,
        InnerOk andalso OuterOk andalso RefOk
    after
        pinchpi_context:destroy(Ctx0)
    end.
