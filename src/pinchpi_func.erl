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
call(<<"usort">>, [FirstArg, CmpArg], Ctx) ->
    {EvalArgs, Ctx1} = eval_args([FirstArg, CmpArg], Ctx),
    case first_throw(EvalArgs) of
        {ok, Sig} ->
            {Sig, Ctx1};
        error ->
            {[{_, Arr}, {_, Cmp}], _} = {EvalArgs, ok},
            {Sorted, Ctx2} = pinchpi_lib_array:usort_with(Arr, Cmp, Ctx1),
            {true, maybe_update_var(FirstArg, Sorted, Ctx2)}
    end;
call(Name, [FirstArg | _] = ArgNodes, Ctx) when
    Name =:= <<"array_splice">> orelse Name =:= <<"array_push">> orelse
        Name =:= <<"array_pop">> orelse Name =:= <<"array_shift">> orelse
        Name =:= <<"sort">> orelse Name =:= <<"rsort">> orelse
        Name =:= <<"ksort">> orelse Name =:= <<"krsort">> orelse
        Name =:= <<"asort">> orelse Name =:= <<"arsort">>
->
    {EvalArgs, Ctx1} = eval_args(ArgNodes, Ctx),
    case first_throw(EvalArgs) of
        {ok, Sig} ->
            {Sig, Ctx1};
        error ->
            {PosArgs, _Named} = split_args(EvalArgs),
            {Res, NewArr} = pinchpi_lib_array:mutate_array(Name, PosArgs),
            {Res, maybe_update_var(FirstArg, NewArr, Ctx1)}
    end;
call(Name, ArgNodes, Ctx) when is_binary(Name) ->
    {EvalArgs, Ctx1} = eval_args(ArgNodes, Ctx),
    invoke_callable(Name, EvalArgs, Ctx1);
call(CalleeNode, ArgNodes, Ctx) ->
    case pinchpi_eval:eval_expr(CalleeNode, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Callee, Ctx1} ->
            {EvalArgs, Ctx2} = eval_args(ArgNodes, Ctx1),
            invoke_callable(Callee, EvalArgs, Ctx2)
    end.

%% Internal helpers

-spec maybe_update_var(pinchpi_struct:struct_map(), term(), pinchpi_context:ctx()) ->
    pinchpi_context:ctx().
maybe_update_var(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.Arg',
        value := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := VarName}
    },
    Val,
    Ctx
) ->
    pinchpi_context:set_var(Ctx, VarName, Val);
maybe_update_var(_, _, Ctx) ->
    Ctx.

-spec invoke_callable(term(), [{binary() | undefined, term()}], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
invoke_callable(Callee, EvalArgs, Ctx) ->
    case first_throw(EvalArgs) of
        {ok, Sig} -> {Sig, Ctx};
        error -> do_invoke_callable(Callee, EvalArgs, Ctx)
    end.

-spec do_invoke_callable(term(), [{binary() | undefined, term()}], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
do_invoke_callable(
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
do_invoke_callable(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = Obj, EvalArgs, Ctx) ->
    {PosArgs, _Named} = split_args(EvalArgs),
    ArgNodes = [
        pinchpi_struct:ast(arg, #{value => pinchpi_struct:ast(literal, #{value => V, kind => raw})})
     || V <- PosArgs
    ],
    pinchpi_object:call_method(Obj, <<"__invoke">>, ArgNodes, false, Ctx);
do_invoke_callable(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr, EvalArgs, Ctx) ->
    {PosArgs, _Named} = split_args(EvalArgs),
    ArgNodes = [
        pinchpi_struct:ast(arg, #{value => pinchpi_struct:ast(literal, #{value => V, kind => raw})})
     || V <- PosArgs
    ],
    case pinchpi_array:values(Arr) of
        [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = Obj, Method] when is_binary(Method) ->
            pinchpi_object:call_method(Obj, Method, ArgNodes, false, Ctx);
        [Cls, Method] when is_binary(Cls) andalso is_binary(Method) ->
            pinchpi_object:call_static(Cls, Method, ArgNodes, Ctx);
        _ ->
            erlang:error({undefined_function, <<"Array">>})
    end;
do_invoke_callable(Name, EvalArgs, Ctx) when is_binary(Name) ->
    case pinchpi_context:get_func(Ctx, Name) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', params := Params, body := Body}} ->
            invoke_body(Params, #{}, Body, EvalArgs, Ctx);
        error ->
            {PosArgs, _Named} = split_args(EvalArgs),
            case pinchpi_lib:call(Name, PosArgs, Ctx) of
                {ok, Res, Ctx1} -> {Res, Ctx1};
                error -> erlang:error({undefined_function, Name})
            end
    end;
do_invoke_callable(_Other, _EvalArgs, Ctx) ->
    Arg = pinchpi_struct:ast(arg, #{
        value => pinchpi_struct:ast(literal, #{
            value => <<"Value is not callable">>, kind => string
        })
    }),
    {ErrObj, Ctx1} = pinchpi_object:new_instance(<<"Error">>, [Arg], Ctx),
    {{throw, ErrObj}, Ctx1}.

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
    PrevYields = erlang:put(pinchpi_yields, not_generator),
    {Res, Ctx4} =
        try
            pinchpi_eval:eval_expr(Body, Ctx3)
        after
            ok
        end,
    Yields = erlang:put(pinchpi_yields, PrevYields),
    Ctx5 = pinchpi_context:pop_frame(Ctx4),
    case Yields of
        L when is_list(L) ->
            GenArr = build_yield_array(lists:reverse(L)),
            {GenArr, Ctx5};
        _ ->
            case Res of
                {return, Val} -> {Val, Ctx5};
                {throw, _} = Sig -> {Sig, Ctx5};
                _ -> {unwrap_arrow_or_block(Body, Res), Ctx5}
            end
    end.

-spec build_yield_array([{auto, term()} | {kv, term(), term()}]) -> pinchpi_array:php_array().
build_yield_array(Items) ->
    lists:foldl(
        fun
            ({auto, V}, Acc) -> pinchpi_array:append(Acc, V);
            ({kv, K, V}, Acc) -> pinchpi_array:put(Acc, K, V)
        end,
        pinchpi_array:new(),
        Items
    ).

-spec unwrap_arrow_or_block(pinchpi_struct:struct_map(), term()) -> term().
unwrap_arrow_or_block(#{'__struct__' := 'Elixir.PinchPi.AST.Block'}, _Res) ->
    undefined;
unwrap_arrow_or_block(_Expr, Res) ->
    Res.

-spec eval_args([pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {[{binary() | undefined, term()}], pinchpi_context:ctx()}.
eval_args(ArgNodes, Ctx) ->
    eval_arg_list(ArgNodes, [], Ctx).

-spec eval_arg_list(
    [pinchpi_struct:struct_map()],
    [{binary() | undefined, term()}],
    pinchpi_context:ctx()
) -> {[{binary() | undefined, term()}], pinchpi_context:ctx()}.
eval_arg_list([], Acc, Ctx) ->
    {lists:reverse(Acc), Ctx};
eval_arg_list([Arg | Rest], Acc, Ctx) ->
    case eval_single_arg(Arg, Acc, Ctx) of
        {[{undefined, {throw, _}} = Sig], Ctx1} ->
            {[Sig], Ctx1};
        {Acc1, Ctx1} ->
            eval_arg_list(Rest, Acc1, Ctx1)
    end.

-spec first_throw([{binary() | undefined, term()}]) -> {ok, {throw, term()}} | error.
first_throw([]) ->
    error;
first_throw([{_, {throw, _} = Sig} | _]) ->
    {ok, Sig};
first_throw([_ | Rest]) ->
    first_throw(Rest).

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
    case pinchpi_eval:eval_expr(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {[{undefined, Sig}], Ctx1};
        {Arr, Ctx1} ->
            Expanded = [{undefined, V} || V <- pinchpi_array:values(Arr)],
            {lists:reverse(Expanded) ++ Acc, Ctx1}
    end;
eval_single_arg(
    #{'__struct__' := 'Elixir.PinchPi.AST.Arg', name := Name, value := Expr},
    Acc,
    Ctx
) ->
    case pinchpi_eval:eval_expr(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {[{undefined, Sig}], Ctx1};
        {Val, Ctx1} -> {[{Name, Val} | Acc], Ctx1}
    end.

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
