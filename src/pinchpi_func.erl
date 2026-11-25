-module(pinchpi_func).

-export([
    make_closure/2,
    make_arrow/2,
    call/3,
    invoke_callable/3,
    eval_args/2,
    invoke_body/5
]).

-spec make_closure(pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    pinchpi_struct:struct_map().
make_closure(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ClosureExpr',
        params := Params,
        use_vars := UseVars,
        body := Body,
        static := Static,
        line := Line
    },
    Ctx
) ->
    Env = lists:foldl(
        fun(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name}, Acc) ->
            Acc#{Name => pinchpi_context:get_var(Ctx, Name)}
        end,
        #{},
        UseVars
    ),
    pinchpi_struct:runtime(closure, #{
        params => Params,
        use_vars => UseVars,
        env => Env,
        body => Body,
        static => Static,
        line => Line
    }).

-spec make_arrow(pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    pinchpi_struct:struct_map().
make_arrow(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ArrowFn',
        params := Params,
        expr := Expr,
        static := Static,
        line := Line
    },
    Ctx
) ->
    Env = pinchpi_context:current_frame(Ctx),
    pinchpi_struct:runtime(closure, #{
        params => Params,
        use_vars => [],
        env => Env,
        body => Expr,
        static => Static,
        line => Line
    }).

-spec call(term(), [pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
call(Name, ArgNodes, Ctx) when is_binary(Name) ->
    {EvalArgs, Ctx1} = eval_args(ArgNodes, Ctx),
    invoke_callable(Name, EvalArgs, Ctx1);
call(CalleeNode, ArgNodes, Ctx) ->
    {Callee, Ctx1} = pinchpi_eval:eval_expr(CalleeNode, Ctx),
    {EvalArgs, Ctx2} = eval_args(ArgNodes, Ctx1),
    invoke_callable(Callee, EvalArgs, Ctx2).

%% Internal helpers

-spec invoke_callable(term(), [{binary() | undefined, term()}], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
invoke_callable(
    #{
        '__struct__' := 'Elixir.PinchPi.Runtime.Closure',
        params := Params,
        env := Env,
        body := Body
    },
    EvalArgs,
    Ctx
) ->
    invoke_body(Params, Env, Body, EvalArgs, Ctx);
invoke_callable(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = Obj, EvalArgs, Ctx) ->
    {PosArgs, _Named} = split_args(EvalArgs),
    ArgNodes = [
        pinchpi_struct:ast(arg, #{value => pinchpi_struct:ast(literal, #{value => V, kind => raw})})
     || V <- PosArgs
    ],
    pinchpi_object:call_method(Obj, <<"__invoke">>, ArgNodes, false, Ctx);
invoke_callable(Name, EvalArgs, Ctx) when is_binary(Name) ->
    case pinchpi_context:get_func(Ctx, Name) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', params := Params, body := Body}} ->
            invoke_body(Params, #{}, Body, EvalArgs, Ctx);
        error ->
            {PosArgs, _Named} = split_args(EvalArgs),
            case pinchpi_lib:call(Name, PosArgs, Ctx) of
                {ok, Res, Ctx1} -> {Res, Ctx1};
                error -> erlang:error({undefined_function, Name})
            end
    end.

-spec invoke_body(
    [pinchpi_struct:struct_map()],
    #{binary() => term()},
    pinchpi_struct:struct_map(),
    [{binary() | undefined, term()}],
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
invoke_body(Params, Env, Body, EvalArgs, Ctx) ->
    Ctx1 = pinchpi_context:push_frame(Ctx),
    {PosArgs, _} = split_args(EvalArgs),
    Ctx1a = pinchpi_context:set_var(Ctx1, <<"__pinchpi_args__">>, PosArgs),
    Ctx2 = maps:fold(fun(K, V, Acc) -> pinchpi_context:set_var(Acc, K, V) end, Ctx1a, Env),
    Ctx3 = bind_params(Params, EvalArgs, Ctx2),
    {Res, Ctx4} = pinchpi_eval:eval_expr(Body, Ctx3),
    Ctx5 = pinchpi_context:pop_frame(Ctx4),
    case Res of
        {return, Val} -> {Val, Ctx5};
        {throw, _} = Sig -> {Sig, Ctx5};
        _ -> {unwrap_arrow_or_block(Body, Res), Ctx5}
    end.

-spec unwrap_arrow_or_block(pinchpi_struct:struct_map(), term()) -> term().
unwrap_arrow_or_block(#{'__struct__' := 'Elixir.PinchPi.AST.Block'}, _Res) ->
    undefined;
unwrap_arrow_or_block(_Expr, Res) ->
    Res.

-spec eval_args([pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {[{binary() | undefined, term()}], pinchpi_context:ctx()}.
eval_args(ArgNodes, Ctx) ->
    {RevArgs, Ctx1} = lists:foldl(
        fun(Arg, {Acc, CurCtx}) -> eval_single_arg(Arg, Acc, CurCtx) end,
        {[], Ctx},
        ArgNodes
    ),
    {lists:reverse(RevArgs), Ctx1}.

-spec eval_single_arg(
    pinchpi_struct:struct_map(),
    [{binary() | undefined, term()}],
    pinchpi_context:ctx()
) -> {[{binary() | undefined, term()}], pinchpi_context:ctx()}.
eval_single_arg(
    #{'__struct__' := 'Elixir.PinchPi.AST.Arg', unpack := true, value := Expr},
    Acc,
    Ctx
) ->
    {Arr, Ctx1} = pinchpi_eval:eval_expr(Expr, Ctx),
    Expanded = [{undefined, V} || V <- pinchpi_array:values(Arr)],
    {lists:reverse(Expanded) ++ Acc, Ctx1};
eval_single_arg(
    #{'__struct__' := 'Elixir.PinchPi.AST.Arg', name := Name, value := Expr},
    Acc,
    Ctx
) ->
    {Val, Ctx1} = pinchpi_eval:eval_expr(Expr, Ctx),
    {[{Name, Val} | Acc], Ctx1}.

-spec bind_params(
    [pinchpi_struct:struct_map()],
    [{binary() | undefined, term()}],
    pinchpi_context:ctx()
) -> pinchpi_context:ctx().
bind_params(Params, EvalArgs, Ctx) ->
    {Positional, Named} = split_args(EvalArgs),
    bind_param_list(Params, Positional, Named, Ctx).

-spec split_args([{binary() | undefined, term()}]) -> {[term()], #{binary() => term()}}.
split_args(EvalArgs) ->
    lists:foldr(
        fun
            ({undefined, V}, {Pos, Nam}) -> {[V | Pos], Nam};
            ({K, V}, {Pos, Nam}) -> {Pos, Nam#{K => V}}
        end,
        {[], #{}},
        EvalArgs
    ).

-spec bind_param_list(
    [pinchpi_struct:struct_map()],
    [term()],
    #{binary() => term()},
    pinchpi_context:ctx()
) -> pinchpi_context:ctx().
bind_param_list([], _Pos, _Named, Ctx) ->
    Ctx;
bind_param_list(
    [#{'__struct__' := 'Elixir.PinchPi.AST.Param', name := Name, variadic := true} | Rest],
    Pos,
    Named,
    Ctx
) ->
    Arr = lists:foldl(fun(V, Acc) -> pinchpi_array:append(Acc, V) end, pinchpi_array:new(), Pos),
    bind_param_list(Rest, [], Named, pinchpi_context:set_var(Ctx, Name, Arr));
bind_param_list(
    [#{'__struct__' := 'Elixir.PinchPi.AST.Param', name := Name, default := Default} | Rest],
    Pos,
    Named,
    Ctx
) ->
    case maps:find(Name, Named) of
        {ok, Val} ->
            bind_param_list(Rest, Pos, Named, pinchpi_context:set_var(Ctx, Name, Val));
        error ->
            bind_positional_or_default(Name, Default, Rest, Pos, Named, Ctx)
    end.

-spec bind_positional_or_default(
    binary(),
    pinchpi_struct:struct_map() | undefined,
    [pinchpi_struct:struct_map()],
    [term()],
    #{binary() => term()},
    pinchpi_context:ctx()
) -> pinchpi_context:ctx().
bind_positional_or_default(Name, _Default, Rest, [Val | PosRest], Named, Ctx) ->
    bind_param_list(Rest, PosRest, Named, pinchpi_context:set_var(Ctx, Name, Val));
bind_positional_or_default(Name, Default, Rest, [], Named, Ctx) when Default =/= undefined ->
    {Val, Ctx1} = pinchpi_eval:eval_expr(Default, Ctx),
    bind_param_list(Rest, [], Named, pinchpi_context:set_var(Ctx1, Name, Val));
bind_positional_or_default(Name, undefined, Rest, [], Named, Ctx) ->
    bind_param_list(Rest, [], Named, pinchpi_context:set_var(Ctx, Name, undefined)).
