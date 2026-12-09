-module(pinchpi_mem).

-export([
    new/0,
    destroy/1,
    promote_to_ets/1,
    alloc/2,
    read/2,
    deref/2,
    ensure_ref/3,
    write/3,
    delete/2,
    size/1,
    snapshot/1,
    restore/1
]).

-export_type([heap/0]).

-type heap() :: {pdict, reference()} | ets:table().

-define(COUNTER_KEY, '__next_id__').

-spec new() -> heap().
new() ->
    Ref = make_ref(),
    erlang:put({Ref, counter}, 0),
    erlang:put({Ref, count}, 0),
    {pdict, Ref}.

-spec destroy(heap()) -> ok.
destroy({pdict, Ref}) ->
    [erlang:erase(K) || {H, _} = K <- erlang:get_keys(), H =:= Ref],
    ok;
destroy(Heap) ->
    true = ets:delete(Heap),
    ok.

-spec snapshot(heap()) -> {integer(), integer(), [{integer(), term()}]}.
snapshot({pdict, Ref}) ->
    Counter =
        case erlang:get({Ref, counter}) of
            C when is_integer(C) -> C;
            _ -> 0
        end,
    Count =
        case erlang:get({Ref, count}) of
            N when is_integer(N) -> N;
            _ -> 0
        end,
    Entries = [
        {Id, Val}
     || {{H, Id}, {val, Val}} <- erlang:get(), H =:= Ref, is_integer(Id)
    ],
    {Counter, Count, Entries};
snapshot(Tab) ->
    Counter =
        case ets:lookup(Tab, ?COUNTER_KEY) of
            [{_, C}] when is_integer(C) -> C;
            _ -> 0
        end,
    Entries = [{Id, Val} || {Id, Val} <- ets:tab2list(Tab), is_integer(Id)],
    {Counter, length(Entries), Entries}.

-spec restore({non_neg_integer(), non_neg_integer(), [{pos_integer(), term()}]}) -> heap().
restore({Counter, Count, Entries}) ->
    Ref = make_ref(),
    erlang:put({Ref, counter}, Counter),
    erlang:put({Ref, count}, Count),
    lists:foreach(
        fun({Id, Val}) -> erlang:put({Ref, Id}, {val, Val}) end,
        Entries
    ),
    {pdict, Ref}.

-spec promote_to_ets(heap()) -> ets:table().
promote_to_ets({pdict, Ref}) ->
    T = ets:new(pinchpi_heap, [set, public]),
    Counter =
        case erlang:erase({Ref, counter}) of
            C when is_integer(C) -> C;
            _ -> 0
        end,
    _ = erlang:erase({Ref, count}),
    true = ets:insert(T, {?COUNTER_KEY, Counter}),
    lists:foreach(
        fun
            ({H, Id} = K) when H =:= Ref, is_integer(Id) ->
                {val, Val} = erlang:erase(K),
                true = ets:insert(T, {Id, Val});
            (_) ->
                ok
        end,
        erlang:get_keys()
    ),
    T;
promote_to_ets(Heap) ->
    Heap.

-spec alloc(heap(), term()) -> pinchpi_struct:struct_map().
alloc({pdict, Ref}, Value) ->
    Id = erlang:get({Ref, counter}) + 1,
    erlang:put({Ref, counter}, Id),
    bump_count(Ref, 1),
    erlang:put({Ref, Id}, {val, Value}),
    pinchpi_struct:runtime(mem_ref, #{id => Id});
alloc(Heap, Value) ->
    Id = ets:update_counter(Heap, ?COUNTER_KEY, 1),
    true = ets:insert(Heap, {Id, Value}),
    pinchpi_struct:runtime(mem_ref, #{id => Id}).

-spec read(heap(), pinchpi_struct:struct_map()) -> {ok, term()} | error.
read({pdict, Ref}, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef', id := Id}) ->
    case erlang:get({Ref, Id}) of
        {val, Val} -> {ok, Val};
        undefined -> error
    end;
read(Heap, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef', id := Id}) ->
    case ets:lookup(Heap, Id) of
        [{Id, Val}] -> {ok, Val};
        [] -> error
    end.

-spec deref(heap(), term()) -> term().
deref(Heap, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref) ->
    case read(Heap, Ref) of
        {ok, Val} -> Val;
        error -> undefined
    end;
deref(_Heap, Val) ->
    Val.

-spec ensure_ref(heap(), #{binary() => term()}, binary()) ->
    {pinchpi_struct:struct_map(), #{binary() => term()}}.
ensure_ref(Heap, Frame, Name) ->
    case maps:find(Name, Frame) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref} ->
            {Ref, Frame};
        {ok, Val} ->
            Ref = alloc(Heap, Val),
            {Ref, Frame#{Name => Ref}};
        error ->
            Ref = alloc(Heap, undefined),
            {Ref, Frame#{Name => Ref}}
    end.

-spec write(heap(), pinchpi_struct:struct_map(), term()) -> ok.
write({pdict, Ref}, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef', id := Id}, Value) ->
    case erlang:put({Ref, Id}, {val, Value}) of
        undefined -> bump_count(Ref, 1);
        _ -> ok
    end,
    ok;
write(Heap, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef', id := Id}, Value) ->
    true = ets:insert(Heap, {Id, Value}),
    ok.

-spec delete(heap(), pinchpi_struct:struct_map()) -> ok.
delete({pdict, Ref}, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef', id := Id}) ->
    case erlang:erase({Ref, Id}) of
        undefined -> ok;
        _ -> bump_count(Ref, -1)
    end,
    ok;
delete(Heap, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef', id := Id}) ->
    true = ets:delete(Heap, Id),
    ok.

-spec size(heap()) -> non_neg_integer().
size({pdict, Ref}) ->
    case erlang:get({Ref, count}) of
        N when is_integer(N), N >= 0 -> N;
        _ -> 0
    end;
size(Heap) ->
    max(0, ets:info(Heap, size) - 1).

bump_count(Ref, Delta) ->
    erlang:put({Ref, count}, erlang:get({Ref, count}) + Delta).
