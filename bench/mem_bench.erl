#!/usr/bin/env escript
%%! -pa _build/default/lib/pinchpi/ebin

-mode(compile).

-define(MAX_LARGE_VALUES, 300).
-define(OPS_SAMPLE, 50000).

main(_Args) ->
    io:format("PinchPi Memory Benchmark (OTP ~s)~n", [erlang:system_info(otp_release)]),
    io:format("Strategies: pdict | ets | map | hybrid~n~n", []),
    Scenarios = [
        {500, flat, small_100b},
        {500, arrays, small_100b},
        {500, deep, small_100b},
        {500, flat, med_1kb},
        {500, deep, large_1mb},
        {50000, flat, small_100b},
        {50000, arrays, small_100b},
        {50000, deep, small_100b},
        {50000, flat, med_1kb},
        {50000, deep, large_1mb},
        {5000000, flat, small_100b},
        {5000000, arrays, small_100b},
        {5000000, deep, small_100b},
        {5000000, flat, med_1kb},
        {5000000, deep, large_1mb}
    ],
    io:format(
        "~-9s | ~-6s | ~-10s | ~-9s | ~10s | ~10s | ~10s | ~10s~n",
        ["Count", "Depth", "ValueSize", "Strategy", "Write(ms)", "Read(ms)", "Mut(ms)", "Mem(MB)"]
    ),
    io:format("~s~n", [lists:duplicate(92, $-)]),
    lists:foreach(fun run_scenario/1, Scenarios).

run_scenario({N, Depth, ValKind}) ->
    Strategies = [pdict, ets, map, hybrid],
    lists:foreach(
        fun(Strategy) ->
            {WriteMs, ReadMs, MutMs, MemBytes} = run_isolated(Strategy, N, Depth, ValKind),
            io:format(
                "~-9B | ~-6s | ~-10s | ~-9s | ~10.2f | ~10.2f | ~10.2f | ~10.2f~n",
                [
                    N,
                    atom_to_list(Depth),
                    atom_to_list(ValKind),
                    atom_to_list(Strategy),
                    WriteMs,
                    ReadMs,
                    MutMs,
                    MemBytes / (1024 * 1024)
                ]
            )
        end,
        Strategies
    ),
    io:format("~s~n", [lists:duplicate(92, $-)]).

run_isolated(Strategy, N, Depth, ValKind) ->
    Parent = self(),
    {Pid, Ref} = spawn_monitor(fun() ->
        erlang:garbage_collect(),
        Res = exec_bench(Strategy, N, Depth, ValKind),
        Parent ! {bench_done, self(), Res}
    end),
    receive
        {bench_done, Pid, Res} ->
            receive
                {'DOWN', Ref, process, Pid, _} -> ok
            end,
            erlang:garbage_collect(),
            Res;
        {'DOWN', Ref, process, Pid, Reason} ->
            erlang:error({bench_crashed, Strategy, N, Depth, ValKind, Reason})
    end.

exec_bench(Strategy, N, Depth, ValKind) ->
    SmallVal = binary:copy(<<"a">>, 100),
    MedVal = binary:copy(<<"b">>, 1024),
    LargeVal = binary:copy(<<"c">>, 1048576),
    LargeStride = max(1, N div ?MAX_LARGE_VALUES),
    SampleCount = min(N, ?OPS_SAMPLE),
    ReadStride = max(1, N div SampleCount),

    MemBefore = measure_mem(Strategy, undefined),
    {TWrite, Handle1} = timer:tc(fun() ->
        populate(Strategy, N, Depth, ValKind, SmallVal, MedVal, LargeVal, LargeStride)
    end),
    MemAfter = measure_mem(Strategy, Handle1),

    {TRead, Handle2} = timer:tc(fun() ->
        read_sample(Strategy, Handle1, N, Depth, ReadStride)
    end),

    MutVal = binary:copy(<<"m">>, 100),
    {TMut, Handle3} = timer:tc(fun() ->
        mutate_sample(Strategy, Handle2, N, Depth, ReadStride, MutVal)
    end),

    cleanup(Strategy, Handle3),
    {TWrite / 1000.0, TRead / 1000.0, TMut / 1000.0, max(0, MemAfter - MemBefore)}.

make_key(I, flat) ->
    I;
make_key(I, arrays) ->
    {arr, I div 16, I rem 16};
make_key(I, deep) ->
    {root, I div 1024, <<"mid">>, (I div 32) rem 32, <<"leaf">>, I rem 32}.

pick_val(I, small_100b, SmallVal, _Med, _Large, _Stride) ->
    %% Perturb first byte slightly to avoid identical literal sharing if needed,
    %% while keeping off-heap binary size > 64B.
    <<((I rem 26) + $a), SmallVal/binary>>;
pick_val(I, med_1kb, _Small, MedVal, _Large, _Stride) ->
    <<((I rem 26) + $a), MedVal/binary>>;
pick_val(I, large_1mb, SmallVal, _Med, LargeVal, Stride) ->
    case (I rem Stride) =:= 0 andalso (I div Stride) < ?MAX_LARGE_VALUES of
        true -> <<((I rem 26) + $a), LargeVal/binary>>;
        false -> <<((I rem 26) + $a), SmallVal/binary>>
    end.

%% Populate

populate(pdict, N, Depth, ValKind, Small, Med, Large, Stride) ->
    populate_pdict(1, N, Depth, ValKind, Small, Med, Large, Stride),
    pdict;
populate(ets, N, Depth, ValKind, Small, Med, Large, Stride) ->
    T = ets:new(pinchpi_bench, [set, private]),
    populate_ets(1, N, Depth, ValKind, Small, Med, Large, Stride, T),
    T;
populate(map, N, Depth, ValKind, Small, Med, Large, Stride) ->
    populate_map(1, N, Depth, ValKind, Small, Med, Large, Stride, #{});
populate(hybrid, N, flat, ValKind, Small, Med, Large, Stride) when N =< 500 ->
    {map_only, populate_map(1, N, flat, ValKind, Small, Med, Large, Stride, #{})};
populate(hybrid, N, Depth, ValKind, Small, Med, Large, Stride) ->
    T = ets:new(pinchpi_hybrid_heap, [set, private]),
    populate_ets(1, N, Depth, ValKind, Small, Med, Large, Stride, T),
    {hybrid_ets, #{heap => T}, T}.

populate_pdict(I, N, _D, _VK, _S, _M, _L, _St) when I > N ->
    ok;
populate_pdict(I, N, D, VK, S, M, L, St) ->
    put(make_key(I, D), pick_val(I, VK, S, M, L, St)),
    populate_pdict(I + 1, N, D, VK, S, M, L, St).

populate_ets(I, N, _D, _VK, _S, _M, _L, _St, _T) when I > N ->
    ok;
populate_ets(I, N, D, VK, S, M, L, St, T) ->
    ets:insert(T, {make_key(I, D), pick_val(I, VK, S, M, L, St)}),
    populate_ets(I + 1, N, D, VK, S, M, L, St, T).

populate_map(I, N, _D, _VK, _S, _M, _L, _St, Map) when I > N ->
    Map;
populate_map(I, N, D, VK, S, M, L, St, Map) ->
    Map1 = Map#{make_key(I, D) => pick_val(I, VK, S, M, L, St)},
    populate_map(I + 1, N, D, VK, S, M, L, St, Map1).

%% Read sample

read_sample(pdict, Handle, N, Depth, Stride) ->
    read_pdict(1, N, Depth, Stride),
    Handle;
read_sample(ets, T, N, Depth, Stride) ->
    read_ets(1, N, Depth, Stride, T),
    T;
read_sample(map, Map, N, Depth, Stride) ->
    read_map(1, N, Depth, Stride, Map),
    Map;
read_sample(hybrid, {map_only, Map}, N, Depth, Stride) ->
    read_map(1, N, Depth, Stride, Map),
    {map_only, Map};
read_sample(hybrid, {hybrid_ets, #{heap := T} = Frame, T}, N, Depth, Stride) ->
    read_ets(1, N, Depth, Stride, T),
    {hybrid_ets, Frame, T}.

read_pdict(I, N, _D, _St) when I > N ->
    ok;
read_pdict(I, N, D, St) ->
    _ = get(make_key(I, D)),
    read_pdict(I + St, N, D, St).

read_ets(I, N, _D, _St, _T) when I > N ->
    ok;
read_ets(I, N, D, St, T) ->
    _ = ets:lookup(T, make_key(I, D)),
    read_ets(I + St, N, D, St, T).

read_map(I, N, _D, _St, _Map) when I > N ->
    ok;
read_map(I, N, D, St, Map) ->
    _ = maps:get(make_key(I, D), Map),
    read_map(I + St, N, D, St, Map).

%% Mutate sample

mutate_sample(pdict, Handle, N, Depth, Stride, Val) ->
    mut_pdict(1, N, Depth, Stride, Val),
    Handle;
mutate_sample(ets, T, N, Depth, Stride, Val) ->
    mut_ets(1, N, Depth, Stride, T, Val),
    T;
mutate_sample(map, Map, N, Depth, Stride, Val) ->
    mut_map(1, N, Depth, Stride, Map, Val);
mutate_sample(hybrid, {map_only, Map}, N, Depth, Stride, Val) ->
    {map_only, mut_map(1, N, Depth, Stride, Map, Val)};
mutate_sample(hybrid, {hybrid_ets, #{heap := T} = Frame, T}, N, Depth, Stride, Val) ->
    mut_ets(1, N, Depth, Stride, T, Val),
    {hybrid_ets, Frame, T}.

mut_pdict(I, N, _D, _St, _Val) when I > N ->
    ok;
mut_pdict(I, N, D, St, Val) ->
    put(make_key(I, D), Val),
    mut_pdict(I + St, N, D, St, Val).

mut_ets(I, N, _D, _St, _T, _Val) when I > N ->
    ok;
mut_ets(I, N, D, St, T, Val) ->
    ets:insert(T, {make_key(I, D), Val}),
    mut_ets(I + St, N, D, St, T, Val).

mut_map(I, N, _D, _St, Map, _Val) when I > N ->
    Map;
mut_map(I, N, D, St, Map, Val) ->
    Map1 = Map#{make_key(I, D) := Val},
    mut_map(I + St, N, D, St, Map1, Val).

%% Memory & cleanup

measure_mem(hybrid, undefined) ->
    {memory, ProcMem} = process_info(self(), memory),
    ProcMem + erlang:memory(binary);
measure_mem(hybrid, {map_only, _}) ->
    {memory, ProcMem} = process_info(self(), memory),
    ProcMem + erlang:memory(binary);
measure_mem(hybrid, {hybrid_ets, _, T}) ->
    {memory, ProcMem} = process_info(self(), memory),
    ProcMem + ets:info(T, memory) * erlang:system_info(wordsize) + erlang:memory(binary);
measure_mem(ets, undefined) ->
    erlang:memory(ets) + erlang:memory(binary);
measure_mem(ets, T) ->
    ets:info(T, memory) * erlang:system_info(wordsize) + erlang:memory(binary);
measure_mem(_, _) ->
    {memory, ProcMem} = process_info(self(), memory),
    ProcMem + erlang:memory(binary).

cleanup(ets, T) ->
    ets:delete(T);
cleanup(pdict, _) ->
    erase(),
    ok;
cleanup(map, _) ->
    ok;
cleanup(hybrid, {map_only, _}) ->
    ok;
cleanup(hybrid, {hybrid_ets, _, T}) ->
    ets:delete(T).
