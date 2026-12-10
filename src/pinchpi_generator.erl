-module(pinchpi_generator).

-export([
    has_yield/1,
    create/2,
    call_method/4,
    suspend_yield/3
]).

-spec has_yield(term()) -> boolean().
has_yield(#{has_yield := B}) ->
    B;
has_yield(#{'__struct__' := 'Elixir.PinchPi.AST.UnaryOp', op := yield}) ->
    true;
has_yield(#{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := yield_kv}) ->
    true;
has_yield(#{'__struct__' := Tag}) when
    Tag =:= 'Elixir.PinchPi.AST.ClosureExpr' orelse
        Tag =:= 'Elixir.PinchPi.AST.ArrowFn' orelse
        Tag =:= 'Elixir.PinchPi.AST.FunctionDef' orelse
        Tag =:= 'Elixir.PinchPi.AST.ClassDef'
->
    false;
has_yield(Map) when is_map(Map) ->
    lists:any(fun has_yield/1, maps:values(Map));
has_yield(List) when is_list(List) ->
    lists:any(fun has_yield/1, List);
has_yield(_) ->
    false.

-spec create(pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    {pinchpi_struct:struct_map(), pinchpi_context:ctx()}.
create(Body, GenCtx0) ->
    GenCtx = pinchpi_context:io_op(promote_heap, GenCtx0),
    PdictCopy = [
        {K, V}
     || {K, V} <- erlang:get(),
        is_pdict_inherited(K)
    ],
    Pid = spawn_link(fun() ->
        lists:foreach(fun({K, V}) -> erlang:put(K, V) end, PdictCopy),
        gen_entry(Body, GenCtx)
    end),
    State = #{
        <<"__gen_pid">> => Pid,
        <<"__gen_started">> => false,
        <<"__gen_valid">> => false,
        <<"__gen_key">> => undefined,
        <<"__gen_current">> => undefined,
        <<"__gen_return">> => undefined,
        <<"__gen_done">> => false
    },
    Ref = pinchpi_context:alloc_heap(GenCtx, State),
    Obj = pinchpi_struct:runtime(object, #{
        class => <<"Generator">>,
        properties => Ref,
        id => maps:get(id, Ref)
    }),
    {Obj, GenCtx}.

is_pdict_inherited({R, _}) when is_reference(R) -> false;
is_pdict_inherited(pinchpi_gen_parent) -> false;
is_pdict_inherited(pinchpi_gen_idx) -> false;
is_pdict_inherited(_) -> true.

gen_entry(Body, GenCtx) ->
    receive
        {gen_start, Parent, CallerCtx} ->
            erlang:put(pinchpi_gen_parent, Parent),
            erlang:put(pinchpi_gen_idx, 0),
            Ctx0 = sync_stdout(CallerCtx, GenCtx),
            try pinchpi_eval:eval_expr(Body, Ctx0) of
                {{throw, ExcObj}, ErrCtx} ->
                    CurParent = erlang:get(pinchpi_gen_parent),
                    CurParent ! {gen_exception, self(), ExcObj, ErrCtx};
                {{return, RetVal}, DoneCtx} ->
                    CurParent = erlang:get(pinchpi_gen_parent),
                    CurParent ! {gen_done, self(), RetVal, DoneCtx};
                {_Res, DoneCtx} ->
                    CurParent = erlang:get(pinchpi_gen_parent),
                    CurParent ! {gen_done, self(), undefined, DoneCtx}
            catch
                _Class:Reason ->
                    CurParent = erlang:get(pinchpi_gen_parent),
                    CurParent ! {gen_crash, self(), Reason}
            end;
        gen_stop ->
            ok
    after 30000 ->
        ok
    end.

-spec suspend_yield(auto | term(), term(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
suspend_yield(KeySpec, Val, Ctx) ->
    Parent = erlang:get(pinchpi_gen_parent),
    Idx =
        case erlang:get(pinchpi_gen_idx) of
            I when is_integer(I) -> I;
            _ -> 0
        end,
    {Key, NextIdx} =
        case KeySpec of
            auto -> {Idx, Idx + 1};
            K when is_integer(K) andalso K >= Idx -> {K, K + 1};
            K -> {K, Idx}
        end,
    erlang:put(pinchpi_gen_idx, NextIdx),
    Parent ! {gen_yield, self(), Key, Val, Ctx},
    receive
        {gen_next, NewParent, SendVal, CallerCtx} ->
            erlang:put(pinchpi_gen_parent, NewParent),
            {SendVal, sync_stdout(CallerCtx, Ctx)};
        {gen_throw, NewParent, ExcObj, CallerCtx} ->
            erlang:put(pinchpi_gen_parent, NewParent),
            {{throw, ExcObj}, sync_stdout(CallerCtx, Ctx)};
        gen_stop ->
            erlang:exit(normal)
    after 5000 ->
        {undefined, Ctx}
    end.

-spec call_method(pinchpi_struct:struct_map(), binary(), [term()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
call_method(#{properties := Ref} = Obj, MethodName, Args, Ctx) ->
    case string:lowercase(MethodName) of
        <<"rewind">> ->
            {State, Ctx1} = ensure_started(Ref, Ctx),
            _ = State,
            {undefined, Ctx1};
        <<"valid">> ->
            {State, Ctx1} = ensure_started(Ref, Ctx),
            {maps:get(<<"__gen_valid">>, State, false), Ctx1};
        <<"current">> ->
            {State, Ctx1} = ensure_started(Ref, Ctx),
            {maps:get(<<"__gen_current">>, State, undefined), Ctx1};
        <<"key">> ->
            {State, Ctx1} = ensure_started(Ref, Ctx),
            {maps:get(<<"__gen_key">>, State, undefined), Ctx1};
        <<"next">> ->
            {State, Ctx1} = ensure_started(Ref, Ctx),
            step_next(Ref, State, undefined, Ctx1);
        <<"send">> ->
            {State, Ctx1} = ensure_started(Ref, Ctx),
            SendVal =
                case Args of
                    [V | _] -> V;
                    [] -> undefined
                end,
            {_, Ctx2} = step_next(Ref, State, SendVal, Ctx1),
            State2 = read_state(Ref, Ctx2),
            {maps:get(<<"__gen_current">>, State2, undefined), Ctx2};
        <<"throw">> ->
            {State, Ctx1} = ensure_started(Ref, Ctx),
            ExcObj =
                case Args of
                    [E | _] -> E;
                    [] -> undefined
                end,
            step_throw(Ref, State, ExcObj, Ctx1);
        <<"getreturn">> ->
            State = read_state(Ref, Ctx),
            {maps:get(<<"__gen_return">>, State, undefined), Ctx};
        _ ->
            _ = Obj,
            {undefined, Ctx}
    end.

ensure_started(Ref, Ctx) ->
    State = read_state(Ref, Ctx),
    case maps:get(<<"__gen_started">>, State, false) of
        true ->
            {State, Ctx};
        false ->
            Pid = maps:get(<<"__gen_pid">>, State),
            Pid ! {gen_start, self(), Ctx},
            await_step(Pid, Ref, State#{<<"__gen_started">> => true}, Ctx)
    end.

step_next(Ref, State, SendVal, Ctx) ->
    case maps:get(<<"__gen_valid">>, State, false) of
        false ->
            {undefined, Ctx};
        true ->
            Pid = maps:get(<<"__gen_pid">>, State),
            Pid ! {gen_next, self(), SendVal, Ctx},
            {_, Ctx1} = await_step(Pid, Ref, State, Ctx),
            {undefined, Ctx1}
    end.

step_throw(Ref, State, ExcObj, Ctx) ->
    case maps:get(<<"__gen_valid">>, State, false) of
        false ->
            {{throw, ExcObj}, Ctx};
        true ->
            Pid = maps:get(<<"__gen_pid">>, State),
            Pid ! {gen_throw, self(), ExcObj, Ctx},
            {State1, Ctx1} = await_step(Pid, Ref, State, Ctx),
            case State1 of
                {throw, _} = Sig -> {Sig, Ctx1};
                _ -> {maps:get(<<"__gen_current">>, State1, undefined), Ctx1}
            end
    end.

await_step(Pid, Ref, State, Ctx) ->
    receive
        {gen_yield, Pid, Key, Val, GenCtx} ->
            State1 = State#{
                <<"__gen_valid">> => true,
                <<"__gen_key">> => Key,
                <<"__gen_current">> => Val
            },
            ok = pinchpi_context:write_heap(Ctx, Ref, State1),
            {State1, sync_stdout(GenCtx, Ctx)};
        {gen_done, Pid, RetVal, GenCtx} ->
            State1 = State#{
                <<"__gen_valid">> => false,
                <<"__gen_key">> => undefined,
                <<"__gen_current">> => undefined,
                <<"__gen_return">> => RetVal,
                <<"__gen_done">> => true
            },
            ok = pinchpi_context:write_heap(Ctx, Ref, State1),
            {State1, sync_stdout(GenCtx, Ctx)};
        {gen_exception, Pid, ExcObj, GenCtx} ->
            State1 = State#{
                <<"__gen_valid">> => false,
                <<"__gen_key">> => undefined,
                <<"__gen_current">> => undefined,
                <<"__gen_done">> => true
            },
            ok = pinchpi_context:write_heap(Ctx, Ref, State1),
            {{throw, ExcObj}, sync_stdout(GenCtx, Ctx)};
        {gen_crash, Pid, Reason} ->
            erlang:error(Reason)
    after 5000 ->
        {State, Ctx}
    end.

read_state(Ref, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, Map} when is_map(Map) -> Map;
        _ -> #{}
    end.

sync_stdout(SrcCtx, DstCtx) ->
    pinchpi_context:io_op({set_stdout, pinchpi_context:get_output(SrcCtx)}, DstCtx).
