-module(pinchpi_func).

-export([
    make_closure/2,
    make_arrow/2,
    call/3,
    invoke_callable/3,
    eval_args/2,
    eval_args_for_params/4,
    first_throw/1,
    with_call_stack/3,
    with_call_stack/4,
    with_internal_call/1,
    get_call_stack/0,
    get_call_args/0,
    invoke_body/5
]).

-spec make_closure(pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    {pinchpi_struct:struct_map(), pinchpi_context:ctx()}.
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
    {Env, Ctx1} = lists:foldl(
        fun
            (
                #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name, by_ref := true},
                {Acc, CtxAcc}
            ) ->
                {Ref, CtxNext} = pinchpi_context:ensure_var_ref(CtxAcc, Name),
                {Acc#{Name => {closure_ref, Ref}}, CtxNext};
            (#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name}, {Acc, CtxAcc}) ->
                {Acc#{Name => pinchpi_context:get_var(CtxAcc, Name)}, CtxAcc}
        end,
        {#{}, Ctx},
        UseVars
    ),
    Env1 =
        case Static of
            false ->
                case pinchpi_context:get_var(Ctx, <<"this">>) of
                    undefined -> Env;
                    ThisVal -> maps:merge(#{<<"this">> => ThisVal}, Env)
                end;
            true ->
                Env
        end,
    Closure = pinchpi_struct:runtime(closure, #{
        params => Params,
        use_vars => UseVars,
        body => Body,
        static => Static,
        line => Line,
        env => Env1,
        scope_class => pinchpi_context:get_current_class(Ctx)
    }),
    {Closure, Ctx1}.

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
        line => Line,
        scope_class => pinchpi_context:get_current_class(Ctx)
    }).

-spec call(term(), [pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
call(<<"settype">>, [VarArg, TypeArg], Ctx) ->
    eval_no_throw([VarArg, TypeArg], Ctx, fun([{_, Val}, {_, TypeBin}], Ctx1) ->
        case cast_settype(string:lowercase(pinchpi_eval:to_php_string(TypeBin)), Val, Ctx1) of
            {ok, NewVal} -> {true, maybe_update_var(VarArg, NewVal, Ctx1)};
            error -> {false, Ctx1}
        end
    end);
call(<<"array_walk">>, [ArrArg, CbArg | Rest], Ctx) ->
    eval_no_throw([ArrArg, CbArg | Rest], Ctx, fun([{_, Arr}, {_, Cb} | Extra], Ctx1) ->
        with_call_stack(<<"array_walk">>, pinchpi_eval:current_line(), [Arr, Cb], fun() ->
            walk_array_items(pinchpi_array:to_list(Arr), Cb, Extra, false, Ctx1)
        end)
    end);
call(<<"array_walk_recursive">>, [ArrArg, CbArg | Rest], Ctx) ->
    eval_no_throw([ArrArg, CbArg | Rest], Ctx, fun([{_, Arr}, {_, Cb} | Extra], Ctx1) ->
        with_call_stack(<<"array_walk_recursive">>, pinchpi_eval:current_line(), [Arr, Cb], fun() ->
            walk_array_items(pinchpi_array:to_list(Arr), Cb, Extra, true, Ctx1)
        end)
    end);
call(Name, [PatArg, SubjArg, MatchesArg | RestArgs], Ctx) when
    Name =:= <<"preg_match">> orelse Name =:= <<"preg_match_all">>
->
    ExtraArgs = lists:sublist(RestArgs, 2),
    eval_no_throw([PatArg, SubjArg | ExtraArgs], Ctx, fun(Evaled, Ctx1) ->
        [{_, Pat}, {_, Subj} | ExtraVals] = Evaled,
        {Flags, Offset} =
            case ExtraVals of
                [{_, F}, {_, O}] -> {to_int_val(F), to_int_val(O)};
                [{_, F}] -> {to_int_val(F), 0};
                [] -> {0, 0}
            end,
        {Ret, Matches} =
            case {Name, is_binary(Pat), is_binary(Subj)} of
                {<<"preg_match">>, true, true} ->
                    pinchpi_lib_pcre:preg_match_with_matches(Pat, Subj, Flags, Offset);
                {<<"preg_match_all">>, true, true} ->
                    pinchpi_lib_pcre:preg_match_all_with_matches(Pat, Subj, Flags, Offset);
                _ ->
                    {false, pinchpi_array:new()}
            end,
        {Ret, maybe_update_var(MatchesArg, Matches, Ctx1)}
    end);
call(<<"preg_replace">>, [PatArg, RepArg, SubjArg, _LimArg, CountArg | _], Ctx) ->
    eval_no_throw([PatArg, RepArg, SubjArg], Ctx, fun([{_, P}, {_, R}, {_, S}], Ctx1) ->
        {Res, Cnt} = pinchpi_lib_pcre:preg_replace_with_count(P, R, S),
        {Res, maybe_update_var(CountArg, Cnt, Ctx1)}
    end);
call(<<"str_replace">>, [SearchArg, RepArg, SubjArg, CountArg | _], Ctx) ->
    eval_no_throw([SearchArg, RepArg, SubjArg], Ctx, fun([{_, S}, {_, R}, {_, Subj}], Ctx1) ->
        {Res, Cnt} = pinchpi_lib_string:str_replace_with_count(S, R, Subj),
        {Res, maybe_update_var(CountArg, Cnt, Ctx1)}
    end);
call(<<"parse_str">>, [StrArg, ResArg | _], Ctx) ->
    eval_no_throw([StrArg], Ctx, fun([{_, S}], Ctx1) ->
        Parsed = pinchpi_lib_string:parse_str(pinchpi_eval:to_php_string(S)),
        {undefined, maybe_update_var(ResArg, Parsed, Ctx1)}
    end);
call(<<"usort">>, [FirstArg, CmpArg], Ctx) ->
    eval_no_throw([FirstArg, CmpArg], Ctx, fun([{_, Arr}, {_, Cmp}], Ctx1) ->
        {Sorted, Ctx2} = pinchpi_lib_array:usort_with(Arr, Cmp, Ctx1),
        {true, maybe_update_var(FirstArg, Sorted, Ctx2)}
    end);
call(<<"uasort">>, [FirstArg, CmpArg], Ctx) ->
    eval_no_throw([FirstArg, CmpArg], Ctx, fun([{_, Arr}, {_, Cmp}], Ctx1) ->
        {Sorted, Ctx2} = pinchpi_lib_array:uasort_with(Arr, Cmp, Ctx1),
        {true, maybe_update_var(FirstArg, Sorted, Ctx2)}
    end);
call(<<"uksort">>, [FirstArg, CmpArg], Ctx) ->
    eval_no_throw([FirstArg, CmpArg], Ctx, fun([{_, Arr}, {_, Cmp}], Ctx1) ->
        {Sorted, Ctx2} = pinchpi_lib_array:uksort_with(Arr, Cmp, Ctx1),
        {true, maybe_update_var(FirstArg, Sorted, Ctx2)}
    end);
call(Name, [FirstArg | _] = ArgNodes, Ctx) when
    Name =:= <<"array_splice">> orelse Name =:= <<"array_push">> orelse
        Name =:= <<"array_pop">> orelse Name =:= <<"array_shift">> orelse
        Name =:= <<"array_unshift">> orelse
        Name =:= <<"sort">> orelse Name =:= <<"rsort">> orelse
        Name =:= <<"ksort">> orelse Name =:= <<"krsort">> orelse
        Name =:= <<"asort">> orelse Name =:= <<"arsort">> orelse
        Name =:= <<"shuffle">> orelse Name =:= <<"natsort">> orelse
        Name =:= <<"natcasesort">> orelse
        Name =:= <<"reset">> orelse Name =:= <<"next">> orelse
        Name =:= <<"prev">> orelse Name =:= <<"end">>
->
    Ctx0 = warn_if_non_var_arg(FirstArg, Ctx),
    {EvalArgs, Ctx1} = eval_args(ArgNodes, Ctx0),
    case first_throw(EvalArgs) of
        {ok, Sig} ->
            {Sig, Ctx1};
        error ->
            {PosArgs, _Named} = split_args(EvalArgs),
            {Res0, NewArr} = pinchpi_lib_array:mutate_array(Name, PosArgs),
            Ctx2 = maybe_update_var(FirstArg, NewArr, Ctx1),
            {deref_builtin_res(Res0, Ctx2), Ctx2}
    end;
call(Name, ArgNodes, Ctx) when is_binary(Name) ->
    case pinchpi_context:get_func(Ctx, Name) of
        {ok,
            #{
                '__struct__' := 'Elixir.PinchPi.AST.FunctionDef',
                params := Params,
                body := Body,
                line := DefLine
            } = FuncDef} ->
            ByRef = maps:get(by_ref, FuncDef, false),
            {EvalArgs, Ctx1} = eval_args_for_params(Name, Params, ArgNodes, Ctx),
            case first_throw(EvalArgs) of
                {ok, Sig} ->
                    {Sig, Ctx1};
                error ->
                    call_user_func_def(Name, DefLine, Params, Body, ByRef, EvalArgs, Ctx1)
            end;
        _ ->
            {EvalArgs, Ctx1} = eval_args(ArgNodes, Ctx),
            invoke_callable(Name, EvalArgs, Ctx1)
    end;
call(CalleeNode, ArgNodes, Ctx) ->
    case pinchpi_eval:eval_expr(CalleeNode, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Callee, Ctx1} when is_binary(Callee) ->
            call(Callee, ArgNodes, Ctx1);
        {Callee, Ctx1} ->
            {EvalArgs, Ctx2} = eval_args(ArgNodes, Ctx1),
            invoke_callable(Callee, EvalArgs, Ctx2)
    end.

%% Internal helpers

walk_array_items([], _Cb, _Extra, _Rec, Ctx) ->
    {true, Ctx};
walk_array_items([{K, V} | Rest], Cb, Extra, true = Rec, Ctx) ->
    case pinchpi_struct:is_struct(V, 'Elixir.PinchPi.Runtime.Array') of
        true ->
            walk_continue(
                walk_array_items(pinchpi_array:to_list(V), Cb, Extra, Rec, Ctx),
                Rest,
                Cb,
                Extra,
                Rec
            );
        false ->
            walk_array_leaf(K, V, Rest, Cb, Extra, Rec, Ctx)
    end;
walk_array_items([{K, V} | Rest], Cb, Extra, Rec, Ctx) ->
    walk_array_leaf(K, V, Rest, Cb, Extra, Rec, Ctx).

walk_array_leaf(K, V, Rest, Cb, Extra, Rec, Ctx) ->
    CallArgs = [{undefined, V}, {undefined, K}] ++ [{undefined, E} || {_, E} <- Extra],
    Res = with_internal_call(fun() ->
        invoke_callable(Cb, CallArgs, Ctx)
    end),
    walk_continue(Res, Rest, Cb, Extra, Rec).

walk_continue({{throw, _} = Sig, Ctx1}, _Rest, _Cb, _Extra, _Rec) ->
    {Sig, Ctx1};
walk_continue({_, Ctx1}, Rest, Cb, Extra, Rec) ->
    walk_array_items(Rest, Cb, Extra, Rec, Ctx1).

-spec maybe_update_var(pinchpi_struct:struct_map(), term(), pinchpi_context:ctx()) ->
    pinchpi_context:ctx().
maybe_update_var(#{'__struct__' := 'Elixir.PinchPi.AST.Arg', value := Expr}, Val, Ctx) ->
    write_lvalue(Expr, Val, Ctx);
maybe_update_var(_, _, Ctx) ->
    Ctx.

write_lvalue(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := VarName}, Val, Ctx) ->
    pinchpi_context:set_var(Ctx, VarName, Val);
write_lvalue(
    #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', target := Target, prop := Prop}, Val, Ctx
) when is_binary(Prop) ->
    case pinchpi_eval:eval_expr(Target, Ctx) of
        {{throw, _}, Ctx1} ->
            Ctx1;
        {Obj, Ctx1} ->
            {_, Ctx2} = pinchpi_object:set_prop(Obj, Prop, Val, Ctx1),
            Ctx2
    end;
write_lvalue(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := IdxExpr},
    Val,
    Ctx
) when IdxExpr =/= undefined ->
    case pinchpi_eval:eval_expr(Target, Ctx) of
        {{throw, _}, Ctx1} ->
            Ctx1;
        {Arr0, Ctx1} ->
            Arr =
                case pinchpi_struct:is_struct(Arr0, 'Elixir.PinchPi.Runtime.Array') of
                    true -> Arr0;
                    false -> pinchpi_array:new()
                end,
            case pinchpi_eval:eval_expr(IdxExpr, Ctx1) of
                {{throw, _}, Ctx2} -> Ctx2;
                {Key, Ctx2} -> write_lvalue(Target, pinchpi_array:put(Arr, Key, Val), Ctx2)
            end
    end;
write_lvalue(_, _, Ctx) ->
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
    } = Closure,
    EvalArgs,
    Ctx
) ->
    PrevClass = pinchpi_context:get_current_class(Ctx),
    Ctx1 =
        case maps:get(scope_class, Closure, undefined) of
            undefined -> Ctx;
            ScopeClass -> pinchpi_context:set_current_class(Ctx, ScopeClass)
        end,
    {Res, Ctx2} = invoke_body(Params, Env, Body, EvalArgs, Ctx1),
    {Res, pinchpi_context:set_current_class(Ctx2, PrevClass)};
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
            throw_func_error(<<"Error">>, <<"Value is not callable">>, Ctx)
    end;
do_invoke_callable(Name, EvalArgs, Ctx) when is_binary(Name) ->
    case binary:split(Name, <<"::">>) of
        [Cls, Method] ->
            {PosArgs, _} = split_args(EvalArgs),
            ArgNodes = [
                pinchpi_struct:ast(arg, #{
                    value => pinchpi_struct:ast(literal, #{value => V, kind => raw})
                })
             || V <- PosArgs
            ],
            pinchpi_object:call_static(Cls, Method, ArgNodes, Ctx);
        [_] ->
            case pinchpi_context:get_func(Ctx, Name) of
                {ok,
                    #{
                        '__struct__' := 'Elixir.PinchPi.AST.FunctionDef',
                        params := Params,
                        body := Body,
                        line := DefLine
                    } = FuncDef} ->
                    ByRef = maps:get(by_ref, FuncDef, false),
                    call_user_func_def(Name, DefLine, Params, Body, ByRef, EvalArgs, Ctx);
                error ->
                    call_builtin(Name, EvalArgs, Ctx)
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
    ParamNames = [maps:get(name, P) || P <- Params],
    Ctx1b = pinchpi_context:set_var(Ctx1a, <<"__pinchpi_param_names__">>, ParamNames),
    Ctx2 = maps:fold(
        fun
            (K, {closure_ref, _} = RefVal, Acc) -> pinchpi_context:bind_ref(Acc, K, RefVal);
            (K, V, Acc) -> pinchpi_context:set_var(Acc, K, V)
        end,
        Ctx1b,
        Env
    ),
    case bind_params(Params, EvalArgs, Body, Ctx2) of
        {{throw, _} = Sig, CtxErr} ->
            {Sig, pinchpi_context:pop_frame(CtxErr)};
        {ok, Ctx3} ->
            case Body of
                #{compiled_mfa := {Mod, FnAtom}} ->
                    {Res, Ctx4} = pinchpi_compiler:call_compiled(Mod, FnAtom, Ctx3),
                    finish_body_res(Body, Res, Ctx4);
                _ ->
                    eval_uncompiled_body(Body, Ctx3)
            end
    end.

eval_uncompiled_body(Body, Ctx3) ->
    case pinchpi_generator:has_yield(Body) of
        true ->
            {GenObj, Ctx4} = pinchpi_generator:create(Body, Ctx3),
            {GenObj, pinchpi_context:pop_frame(Ctx4)};
        false ->
            {Res, Ctx4} = pinchpi_eval:eval_expr(Body, Ctx3),
            finish_body_res(Body, Res, Ctx4)
    end.

finish_body_res(Body, Res, Ctx4) ->
    Ctx5 = pinchpi_context:pop_frame(Ctx4),
    case Res of
        {return, Val} -> {Val, Ctx5};
        {throw, _} = Sig -> {Sig, Ctx5};
        {fatal, _, _} = Sig -> {Sig, Ctx5};
        _ -> {unwrap_arrow_or_block(Body, Res), Ctx5}
    end.

-spec unwrap_arrow_or_block(pinchpi_struct:struct_map(), term()) -> term().
unwrap_arrow_or_block(#{'__struct__' := 'Elixir.PinchPi.AST.Block'}, _Res) ->
    undefined;
unwrap_arrow_or_block(_Expr, Res) ->
    Res.

-spec eval_args([pinchpi_struct:struct_map()] | first_class_callable, pinchpi_context:ctx()) ->
    {[{binary() | undefined, term()}], pinchpi_context:ctx()}.
eval_args(first_class_callable, Ctx) ->
    {[], Ctx};
eval_args(ArgNodes, Ctx) ->
    eval_arg_list(ArgNodes, [], Ctx).

eval_args_for_params(FuncName, Params, ArgNodes, Ctx) ->
    eval_args_by_params(FuncName, 1, Params, ArgNodes, [], Ctx).

eval_args_by_params(_FuncName, _Idx, _, [], Acc, Ctx) ->
    {lists:reverse(Acc), Ctx};
eval_args_by_params(
    FuncName,
    Idx,
    Params,
    [#{'__struct__' := 'Elixir.PinchPi.AST.Arg', unpack := true, value := Expr} | ARest],
    Acc,
    Ctx
) ->
    case pinchpi_eval:eval_expr(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {[{undefined, Sig}], Ctx1};
        {Arr, Ctx1} ->
            Expanded = [
                pinchpi_struct:ast(arg, #{
                    value => pinchpi_struct:ast(literal, #{value => V, kind => raw})
                })
             || V <- pinchpi_array:values(Arr)
            ],
            eval_args_by_params(FuncName, Idx, Params, Expanded ++ ARest, Acc, Ctx1)
    end;
eval_args_by_params(
    FuncName,
    Idx,
    [#{'__struct__' := 'Elixir.PinchPi.AST.Param', by_ref := true, name := PName} | PRest],
    [#{'__struct__' := 'Elixir.PinchPi.AST.Arg', name := AName, value := ArgExpr} | ARest],
    Acc,
    Ctx
) ->
    case pinchpi_eval:eval_pass_by_ref_arg(ArgExpr, FuncName, Idx, PName, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {[{undefined, Sig}], Ctx1};
        {ok, Ref, Ctx1} ->
            eval_args_by_params(
                FuncName, Idx + 1, PRest, ARest, [{AName, {pinchpi_by_ref, Ref}} | Acc], Ctx1
            );
        {val, Val, Ctx1} ->
            eval_args_by_params(FuncName, Idx + 1, PRest, ARest, [{AName, Val} | Acc], Ctx1)
    end;
eval_args_by_params(FuncName, Idx, Params, [Arg | ARest], Acc, Ctx) ->
    PRest =
        case Params of
            [_ | T] -> T;
            [] -> []
        end,
    case eval_single_arg(Arg, Acc, Ctx) of
        {[{undefined, {throw, _}} = Sig], Ctx1} ->
            {[Sig], Ctx1};
        {Acc1, Ctx1} ->
            eval_args_by_params(FuncName, Idx + 1, PRest, ARest, Acc1, Ctx1)
    end.

warn_if_non_var_arg(
    #{'__struct__' := 'Elixir.PinchPi.AST.Arg', value := #{'__struct__' := S}}, Ctx
) when
    S =:= 'Elixir.PinchPi.AST.Variable' orelse
        S =:= 'Elixir.PinchPi.AST.ArrayAccess' orelse
        S =:= 'Elixir.PinchPi.AST.PropAccess'
->
    Ctx;
warn_if_non_var_arg(_, Ctx) ->
    pinchpi_eval:emit_php_error(
        8,
        <<"Only variables should be passed by reference">>,
        pinchpi_eval:current_line(),
        Ctx
    ).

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
    end;
eval_single_arg(Expr, Acc, Ctx) when is_map(Expr) ->
    case pinchpi_eval:eval_expr(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {[{undefined, Sig}], Ctx1};
        {Val, Ctx1} -> {[{undefined, Val} | Acc], Ctx1}
    end.

-spec bind_params(
    [pinchpi_struct:struct_map()],
    [{binary() | undefined, term()}],
    pinchpi_struct:struct_map(),
    pinchpi_context:ctx()
) -> {ok, pinchpi_context:ctx()} | {{throw, term()}, pinchpi_context:ctx()}.
bind_params(Params, EvalArgs, Body, Ctx) ->
    ReqCount = length([
        P
     || P <- Params,
        maps:get(default, P, undefined) =:= undefined,
        not maps:get(variadic, P, false)
    ]),
    HasOpt = ReqCount < length(Params),
    DefLine = maps:get(line, Body, undefined),
    PrevMeta = erlang:put(pinchpi_bind_meta, {length(EvalArgs), ReqCount, HasOpt, DefLine}),
    {Positional, Named} = split_args(EvalArgs),
    try
        bind_param_list(Params, 1, Positional, Named, Ctx)
    after
        case PrevMeta of
            undefined -> erlang:erase(pinchpi_bind_meta);
            _ -> erlang:put(pinchpi_bind_meta, PrevMeta)
        end
    end.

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
    pos_integer(),
    [term()],
    #{binary() => term()},
    pinchpi_context:ctx()
) -> {ok, pinchpi_context:ctx()} | {{throw, term()}, pinchpi_context:ctx()}.
bind_param_list([], _Idx, _Pos, _Named, Ctx) ->
    {ok, Ctx};
bind_param_list(
    [#{'__struct__' := 'Elixir.PinchPi.AST.Param', name := Name, variadic := true} | Rest],
    Idx,
    Pos,
    Named,
    Ctx
) ->
    Arr = lists:foldl(fun(V, Acc) -> pinchpi_array:append(Acc, V) end, pinchpi_array:new(), Pos),
    bind_param_list(Rest, Idx + 1, [], Named, pinchpi_context:set_var(Ctx, Name, Arr));
bind_param_list(
    [
        #{
            '__struct__' := 'Elixir.PinchPi.AST.Param',
            name := Name,
            type := Type,
            default := Default
        }
        | Rest
    ],
    Idx,
    Pos,
    Named,
    Ctx
) ->
    case maps:find(Name, Named) of
        {ok, Val} ->
            bind_typed_param(Name, Idx, Type, Val, Rest, Pos, Named, Ctx);
        error ->
            bind_positional_or_default(Name, Idx, Type, Default, Rest, Pos, Named, Ctx)
    end.

-spec bind_positional_or_default(
    binary(),
    pos_integer(),
    binary() | undefined,
    pinchpi_struct:struct_map() | undefined,
    [pinchpi_struct:struct_map()],
    [term()],
    #{binary() => term()},
    pinchpi_context:ctx()
) -> {ok, pinchpi_context:ctx()} | {{throw, term()}, pinchpi_context:ctx()}.
bind_positional_or_default(Name, Idx, Type, _Default, Rest, [Val | PosRest], Named, Ctx) ->
    bind_typed_param(Name, Idx, Type, Val, Rest, PosRest, Named, Ctx);
bind_positional_or_default(Name, Idx, Type, Default, Rest, [], Named, Ctx) when
    Default =/= undefined
->
    {Val, Ctx1} = pinchpi_eval:eval_expr(Default, Ctx),
    bind_typed_param(Name, Idx, Type, Val, Rest, [], Named, Ctx1);
bind_positional_or_default(Name, _Idx, _Type, undefined, _Rest, [], _Named, Ctx) ->
    {Msg, CtxErr} = format_too_few_args(Name, Ctx),
    throw_func_error(<<"ArgumentCountError">>, Msg, CtxErr).

format_too_few_args(Name, Ctx) ->
    case {erlang:get(pinchpi_bind_meta), get_call_stack()} of
        {{Passed, Req, HasOpt, DefLine}, [{Fn, CallLine} | _]} ->
            FnBin = binary:replace(Fn, <<"->">>, <<"::">>, [global]),
            File = pinchpi_eval:current_file(),
            Quant =
                case HasOpt of
                    true -> <<"at least ">>;
                    false -> <<"exactly ">>
                end,
            Msg = iolist_to_binary(
                io_lib:format(
                    "Too few arguments to function ~s(), ~p passed in ~s on line ~p "
                    "and ~s~p expected",
                    [FnBin, Passed, File, CallLine, Quant, Req]
                )
            ),
            Ctx1 =
                case DefLine of
                    L when is_integer(L), L > 0 ->
                        erlang:put(pinchpi_current_line, L),
                        Ctx;
                    _ ->
                        Ctx
                end,
            {Msg, Ctx1};
        _ ->
            {<<"Too few arguments to function, missing $", Name/binary>>, Ctx}
    end.

-spec bind_typed_param(
    binary(),
    pos_integer(),
    binary() | undefined,
    term(),
    [pinchpi_struct:struct_map()],
    [term()],
    #{binary() => term()},
    pinchpi_context:ctx()
) -> {ok, pinchpi_context:ctx()} | {{throw, term()}, pinchpi_context:ctx()}.
bind_typed_param(Name, Idx, _Type, {pinchpi_by_ref, Ref}, Rest, Pos, Named, Ctx) ->
    bind_param_list(
        Rest, Idx + 1, Pos, Named, pinchpi_context:set_var(Ctx, Name, {pinchpi_bind_ref, Ref})
    );
bind_typed_param(Name, Idx, Type, Val, Rest, Pos, Named, Ctx) ->
    Res =
        case Type of
            undefined -> {ok, Val};
            T when is_binary(T) -> coerce_param_type(T, Val, Ctx)
        end,
    case Res of
        {ok, Coerced} ->
            bind_param_list(
                Rest, Idx + 1, Pos, Named, pinchpi_context:set_var(Ctx, Name, Coerced)
            );
        error ->
            Given = php_given_type(Val),
            File = pinchpi_eval:current_file(),
            CallLine = integer_to_binary(pinchpi_eval:current_line()),
            IsInternal =
                case get_call_args() of
                    [{<<"[internal function]">>, _} | _] -> true;
                    _ -> false
                end,
            {Prefix, LocInfo} =
                case {get_call_stack(), IsInternal} of
                    {[{Fn, _DefL} | _], true} ->
                        {<<Fn/binary, "(): ">>, <<>>};
                    {[{Fn, _DefL} | _], false} ->
                        {
                            <<Fn/binary, "(): ">>,
                            <<", called in ", File/binary, " on line ", CallLine/binary>>
                        };
                    {[], _} ->
                        {<<>>, <<", called in ", File/binary, " on line ", CallLine/binary>>}
                end,
            Msg =
                <<Prefix/binary, "Argument #", (integer_to_binary(Idx))/binary, " ($", Name/binary,
                    ") must be of type ", Type/binary, ", ", Given/binary, " given",
                    LocInfo/binary>>,
            throw_func_error(<<"TypeError">>, Msg, Ctx)
    end.

php_given_type(undefined) -> <<"null">>;
php_given_type(V) when is_integer(V) -> <<"int">>;
php_given_type(V) when is_float(V) -> <<"float">>;
php_given_type(V) when is_boolean(V) -> <<"bool">>;
php_given_type(V) when is_binary(V) -> <<"string">>;
php_given_type(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'}) -> <<"array">>;
php_given_type(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}) -> Cls;
php_given_type(#{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'}) -> <<"Closure">>;
php_given_type(_) -> <<"mixed">>.

-spec throw_func_error(binary(), binary(), pinchpi_context:ctx()) ->
    {{throw, term()}, pinchpi_context:ctx()}.
throw_func_error(Cls, Msg, Ctx) ->
    erlang:put(pinchpi_last_trace, get_call_stack()),
    erlang:put(pinchpi_last_trace_args, get_call_args()),
    Arg = pinchpi_struct:ast(arg, #{
        value => pinchpi_struct:ast(literal, #{value => Msg, kind => string})
    }),
    {ErrObj, Ctx1} = pinchpi_object:new_instance(Cls, [Arg], Ctx),
    ErrLine =
        case {Cls, erlang:get(pinchpi_def_line), get_call_stack()} of
            {<<"ArgumentCountError">>, DL, _} when is_integer(DL), DL > 0 -> DL;
            {_, _, [{_, DefL} | _]} when DefL > 1 -> DefL;
            _ -> pinchpi_eval:current_line()
        end,
    _ =
        case ErrObj of
            #{properties := Ref} ->
                case pinchpi_context:read_heap(Ctx1, Ref) of
                    {ok, Props} when is_map(Props) ->
                        pinchpi_context:write_heap(Ctx1, Ref, Props#{<<"line">> => ErrLine});
                    _ ->
                        ok
                end;
            _ ->
                ok
        end,
    {{throw, ErrObj}, Ctx1}.

call_user_func_def(Name, DefLine, Params, Body, ByRef, EvalArgs, Ctx) ->
    PlainArgs = [V || {_, V} <- EvalArgs],
    with_call_stack(Name, DefLine, PlainArgs, fun() ->
        PrevInRef = erlang:put(pinchpi_in_ref_func, ByRef),
        try
            invoke_body(Params, #{}, Body, EvalArgs, Ctx)
        after
            erlang:put(pinchpi_in_ref_func, PrevInRef)
        end
    end).

deref_builtin_res(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, V} -> V;
        error -> undefined
    end;
deref_builtin_res(Res, _Ctx) ->
    Res.

call_builtin(Name, EvalArgs, Ctx) ->
    {PosArgs, _Named} = split_args(EvalArgs),
    with_call_stack(Name, pinchpi_eval:current_line(), PosArgs, fun() ->
        case pinchpi_lib:call(Name, PosArgs, Ctx) of
            {ok, Res, Ctx1} ->
                {deref_builtin_res(Res, Ctx1), Ctx1};
            error ->
                erlang:error({undefined_function, Name})
        end
    end).

-spec with_call_stack(binary(), integer(), fun(() -> T)) -> T.
with_call_stack(Name, Line, Fun) ->
    with_call_stack(Name, Line, [], Fun).

-spec with_call_stack(binary(), integer(), [term()], fun(() -> T)) -> T.
with_call_stack(Name, Line, Args, Fun) ->
    PrevStack = get_call_stack(),
    PrevArgs = get_call_args(),
    FrameFile =
        case erlang:erase(pinchpi_next_call_internal) of
            true -> <<"[internal function]">>;
            _ -> pinchpi_eval:current_file()
        end,
    erlang:put(pinchpi_call_stack, [{Name, Line} | PrevStack]),
    erlang:put(pinchpi_call_args, [{FrameFile, Args} | PrevArgs]),
    try
        Fun()
    after
        erlang:put(pinchpi_call_stack, PrevStack),
        erlang:put(pinchpi_call_args, PrevArgs)
    end.

-spec with_internal_call(fun(() -> T)) -> T.
with_internal_call(Fun) ->
    Prev = erlang:put(pinchpi_next_call_internal, true),
    try
        Fun()
    after
        case Prev of
            undefined -> erlang:erase(pinchpi_next_call_internal);
            _ -> erlang:put(pinchpi_next_call_internal, Prev)
        end
    end.

get_call_stack() ->
    case erlang:get(pinchpi_call_stack) of
        L when is_list(L) -> L;
        _ -> []
    end.

get_call_args() ->
    case erlang:get(pinchpi_call_args) of
        L when is_list(L) -> L;
        _ -> []
    end.

-spec coerce_param_type(binary(), term(), pinchpi_context:ctx()) -> {ok, term()} | error.
coerce_param_type(<<"mixed">>, Val, _Ctx) ->
    {ok, Val};
coerce_param_type(<<"?", _/binary>>, undefined, _Ctx) ->
    {ok, undefined};
coerce_param_type(<<"?", Inner/binary>>, Val, Ctx) ->
    coerce_param_type(Inner, Val, Ctx);
coerce_param_type(Type, Val, Ctx) ->
    Alts = binary:split(Type, <<"|">>, [global]),
    coerce_union_type(Alts, Val, Ctx).

-spec coerce_union_type([binary()], term(), pinchpi_context:ctx()) -> {ok, term()} | error.
coerce_union_type([], _Val, _Ctx) ->
    error;
coerce_union_type([T | Rest], Val, Ctx) ->
    LowT = pinchpi_lib:ascii_lower(T),
    Res =
        case erlang:get(pinchpi_strict_types) of
            true -> coerce_strict_type(LowT, T, Val, Ctx);
            _ -> coerce_single_type(LowT, T, Val, Ctx)
        end,
    case Res of
        {ok, _} = Hit -> Hit;
        error -> coerce_union_type(Rest, Val, Ctx)
    end.

eval_no_throw(ArgNodes, Ctx, Fun) ->
    {EvalArgs, Ctx1} = eval_args(ArgNodes, Ctx),
    case first_throw(EvalArgs) of
        {ok, Sig} -> {Sig, Ctx1};
        error -> Fun(EvalArgs, Ctx1)
    end.

coerce_strict_type(<<"int">>, _, V, _) when is_integer(V) -> {ok, V};
coerce_strict_type(<<"float">>, _, V, _) when is_number(V) -> {ok, float(V)};
coerce_strict_type(<<"string">>, _, V, _) when is_binary(V) -> {ok, V};
coerce_strict_type(<<"bool">>, _, V, _) when is_boolean(V) -> {ok, V};
coerce_strict_type(<<"int">>, _, _, _) -> error;
coerce_strict_type(<<"float">>, _, _, _) -> error;
coerce_strict_type(<<"string">>, _, _, _) -> error;
coerce_strict_type(<<"bool">>, _, _, _) -> error;
coerce_strict_type(Lower, Orig, Val, Ctx) -> coerce_single_type(Lower, Orig, Val, Ctx).

cast_settype(T, V, Ctx) when T =:= <<"int">> orelse T =:= <<"integer">> ->
    case coerce_single_type(<<"int">>, <<"int">>, V, Ctx) of
        {ok, R} -> {ok, R};
        error -> {ok, 0}
    end;
cast_settype(T, V, Ctx) when T =:= <<"float">> orelse T =:= <<"double">> ->
    case coerce_single_type(<<"float">>, <<"float">>, V, Ctx) of
        {ok, R} -> {ok, R};
        error -> {ok, 0.0}
    end;
cast_settype(<<"string">>, V, _Ctx) ->
    {ok, pinchpi_eval:to_php_string(V)};
cast_settype(T, V, _Ctx) when T =:= <<"bool">> orelse T =:= <<"boolean">> ->
    {ok, pinchpi_eval:to_php_bool(V)};
cast_settype(<<"null">>, _, _Ctx) ->
    {ok, undefined};
cast_settype(<<"array">>, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = A, _Ctx) ->
    {ok, A};
cast_settype(<<"array">>, undefined, _Ctx) ->
    {ok, pinchpi_array:new()};
cast_settype(<<"array">>, V, _Ctx) ->
    {ok, pinchpi_array:append(pinchpi_array:new(), V)};
cast_settype(_, _, _Ctx) ->
    error.

-spec coerce_single_type(binary(), binary(), term(), pinchpi_context:ctx()) -> {ok, term()} | error.
coerce_single_type(<<"null">>, _Orig, undefined, _Ctx) ->
    {ok, undefined};
coerce_single_type(<<"false">>, _Orig, false, _Ctx) ->
    {ok, false};
coerce_single_type(<<"true">>, _Orig, true, _Ctx) ->
    {ok, true};
coerce_single_type(<<"int">>, _Orig, undefined, _Ctx) ->
    {ok, 0};
coerce_single_type(<<"int">>, _Orig, V, _Ctx) when is_integer(V) ->
    {ok, V};
coerce_single_type(<<"int">>, _Orig, V, _Ctx) when is_float(V) ->
    {ok, trunc(V)};
coerce_single_type(<<"int">>, _Orig, V, _Ctx) when is_boolean(V) ->
    {ok,
        case V of
            true -> 1;
            false -> 0
        end};
coerce_single_type(<<"int">>, _Orig, V, _Ctx) when is_binary(V) ->
    case string:to_integer(V) of
        {I, <<>>} -> {ok, I};
        _ -> error
    end;
coerce_single_type(<<"float">>, _Orig, undefined, _Ctx) ->
    {ok, 0.0};
coerce_single_type(<<"float">>, _Orig, V, _Ctx) when is_number(V) ->
    {ok, float(V)};
coerce_single_type(<<"float">>, _Orig, V, _Ctx) when is_boolean(V) ->
    {ok,
        case V of
            true -> 1.0;
            false -> 0.0
        end};
coerce_single_type(<<"string">>, _Orig, undefined, _Ctx) ->
    {ok, <<>>};
coerce_single_type(<<"string">>, _Orig, V, _Ctx) when is_binary(V) ->
    {ok, V};
coerce_single_type(<<"string">>, _Orig, V, _Ctx) when is_number(V) orelse is_boolean(V) ->
    {ok, pinchpi_eval:to_php_string(V)};
coerce_single_type(<<"bool">>, _Orig, undefined, _Ctx) ->
    {ok, false};
coerce_single_type(<<"bool">>, _Orig, V, _Ctx) when
    is_boolean(V) orelse is_number(V) orelse is_binary(V)
->
    {ok, pinchpi_eval:to_php_bool(V)};
coerce_single_type(
    <<"closure">>, _Orig, #{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'} = C, _Ctx
) ->
    {ok, C};
coerce_single_type(
    <<"array">>, _Orig, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = A, _Ctx
) ->
    {ok, A};
coerce_single_type(
    <<"object">>, _Orig, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = O, _Ctx
) ->
    {ok, O};
coerce_single_type(
    <<"object">>, _Orig, #{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'} = C, _Ctx
) ->
    {ok, C};
coerce_single_type(
    <<"iterable">>, _Orig, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = A, _Ctx
) ->
    {ok, A};
coerce_single_type(<<"callable">>, _Orig, V, _Ctx) when
    is_binary(V) orelse is_map(V)
->
    {ok, V};
coerce_single_type(_, Orig, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = Obj, Ctx) ->
    case pinchpi_object:instance_of(Obj, Orig, Ctx) of
        true -> {ok, Obj};
        false -> error
    end;
coerce_single_type(_, _, _, _) ->
    error.

to_int_val(I) when is_integer(I) -> I;
to_int_val(F) when is_float(F) -> trunc(F);
to_int_val(B) when is_binary(B) ->
    case string:to_integer(B) of
        {I, _} -> I;
        _ -> 0
    end;
to_int_val(_) ->
    0.
