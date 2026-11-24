-module(pinchpi_mem).

-export([
    new/0,
    destroy/1,
    alloc/2,
    read/2,
    write/3,
    delete/2,
    size/1
]).

-export_type([heap/0]).

-type heap() :: ets:table().

-define(COUNTER_KEY, '__next_id__').

-spec new() -> heap().
new() ->
    T = ets:new(pinchpi_heap, [set, private]),
    true = ets:insert(T, {?COUNTER_KEY, 0}),
    T.

-spec destroy(heap()) -> ok.
destroy(Heap) ->
    true = ets:delete(Heap),
    ok.

-spec alloc(heap(), term()) -> pinchpi_struct:struct_map().
alloc(Heap, Value) ->
    Id = ets:update_counter(Heap, ?COUNTER_KEY, 1),
    true = ets:insert(Heap, {Id, Value}),
    pinchpi_struct:runtime(mem_ref, #{id => Id}).

-spec read(heap(), pinchpi_struct:struct_map()) -> {ok, term()} | error.
read(Heap, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef', id := Id}) ->
    case ets:lookup(Heap, Id) of
        [{Id, Val}] -> {ok, Val};
        [] -> error
    end.

-spec write(heap(), pinchpi_struct:struct_map(), term()) -> ok.
write(Heap, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef', id := Id}, Value) ->
    true = ets:insert(Heap, {Id, Value}),
    ok.

-spec delete(heap(), pinchpi_struct:struct_map()) -> ok.
delete(Heap, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef', id := Id}) ->
    true = ets:delete(Heap, Id),
    ok.

-spec size(heap()) -> non_neg_integer().
size(Heap) ->
    max(0, ets:info(Heap, size) - 1).
