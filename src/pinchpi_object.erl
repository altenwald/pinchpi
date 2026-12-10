-module(pinchpi_object).

-export([
    new_instance/3,
    get_prop/4,
    set_prop/4,
    call_method/5,
    call_static/4,
    clone_instance/2,
    static_access/3,
    set_static/4,
    instance_of/3,
    to_string/2,
    method_exists/3,
    find_method/3,
    find_method_owner/3,
    try_autoload/2,
    run_destructors/1,
    maybe_destruct/2,
    isset_prop/3,
    check_instance_prop_access/3,
    check_visibility/4,
    offset_get_by_ref/2,
    object_to_php_array/2,
    get_object_vars/2,
    validate_class_inheritance/3,
    is_subclass_or_impl/3,
    init_hierarchy_props/2,
    bind_prop_ref/4,
    index_class_members/1
]).

-spec new_instance(binary(), [pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {
        pinchpi_struct:struct_map() | {throw, term()} | {fatal, binary(), pos_integer()},
        pinchpi_context:ctx()
    }.
new_instance(RawClassName, ArgNodes, Ctx0) ->
    ClassName = resolve_class_ref(RawClassName, Ctx0),
    {_, Ctx} = try_autoload(ClassName, Ctx0),
    case pinchpi_context:get_class(Ctx, ClassName) of
        {ok, #{
            '__struct__' := 'Elixir.PinchPi.AST.InterfaceDef',
            name := CanonName
        }} ->
            throw_obj_error(<<"Cannot instantiate interface ", CanonName/binary>>, Ctx);
        {ok, #{
            '__struct__' := 'Elixir.PinchPi.AST.ClassDef',
            name := CanonName,
            is_abstract := true
        }} ->
            throw_obj_error(<<"Cannot instantiate abstract class ", CanonName/binary>>, Ctx);
        {ok,
            #{
                '__struct__' := 'Elixir.PinchPi.AST.ClassDef',
                name := CanonName
            } = ClassDef} ->
            case find_abstract_hook(CanonName, ClassDef) of
                {ok, Msg} ->
                    {{fatal, Msg, pinchpi_eval:current_line()}, Ctx};
                none ->
                    instantiate_class_def(CanonName, ClassDef, ArgNodes, Ctx)
            end;
        error ->
            throw_obj_error(<<"Class \"", ClassName/binary, "\" not found">>, Ctx)
    end.

instantiate_class_def(CanonName, ClassDef, ArgNodes, Ctx) ->
    case resolve_class_consts(CanonName, maps:get(members, ClassDef, []), Ctx) of
        {{throw, _} = Sig, CtxErr} ->
            {Sig, CtxErr};
        {ok, CtxConst} ->
            instantiate_class_def_ready(CanonName, ClassDef, ArgNodes, CtxConst)
    end.

resolve_class_consts(_CanonName, [], Ctx) ->
    {ok, Ctx};
resolve_class_consts(
    CanonName,
    [#{'__struct__' := 'Elixir.PinchPi.AST.ConstDef', value := ValExpr} = C | Rest],
    Ctx
) ->
    CLine = maps:get(line, C, pinchpi_eval:current_line()),
    PrevCls = pinchpi_context:get_current_class(Ctx),
    Ctx1 = pinchpi_context:set_current_class(Ctx, CanonName),
    Res = pinchpi_func:with_call_stack(<<"[constant expression]">>, CLine, fun() ->
        pinchpi_eval:eval_expr(ValExpr, Ctx1)
    end),
    case Res of
        {{throw, _} = Sig, CtxErr} ->
            {Sig, pinchpi_context:set_current_class(CtxErr, PrevCls)};
        {_, Ctx2} ->
            resolve_class_consts(CanonName, Rest, pinchpi_context:set_current_class(Ctx2, PrevCls))
    end;
resolve_class_consts(CanonName, [_ | Rest], Ctx) ->
    resolve_class_consts(CanonName, Rest, Ctx).

instantiate_class_def_ready(CanonName, ClassDef, ArgNodes, Ctx) ->
    {InitProps0, Ctx0} = init_hierarchy_props(ClassDef, Ctx),
    InitProps =
        case is_subclass_or_impl(CanonName, <<"Throwable">>, Ctx0) of
            true -> InitProps0#{<<"__trace">> => build_trace()};
            false -> InitProps0
        end,
    Ref = pinchpi_context:alloc_heap(Ctx0, InitProps),
    Obj = pinchpi_struct:runtime(object, #{
        class => CanonName,
        properties => Ref,
        id => alloc_obj_id()
    }),
    case run_constructor(ClassDef, Obj, ArgNodes, Ctx0) of
        {{throw, _} = Sig, CtxErr} ->
            {Sig, CtxErr};
        {Obj1, Ctx1} ->
            case find_method(CanonName, <<"__destruct">>, Ctx1) of
                {ok, _} ->
                    PrevD =
                        case erlang:get(pinchpi_destructors) of
                            L when is_list(L) -> L;
                            _ -> []
                        end,
                    erlang:put(pinchpi_destructors, [Obj1 | PrevD]);
                error ->
                    ok
            end,
            {Obj1, Ctx1}
    end.

find_abstract_hook(CanonName, #{members := Members}) ->
    AbsHooks = [
        {PName, HName}
     || #{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := PName, hooks := Hooks} <- Members,
        #{name := HName, body := undefined} <- Hooks
    ],
    case AbsHooks of
        [{PName, HName} | _] ->
            ClsLabel =
                case CanonName of
                    <<"class@anonymous", _/binary>> -> <<"class@anonymous\0", CanonName/binary>>;
                    _ -> CanonName
                end,
            {ok,
                <<"Class ", ClsLabel/binary, " must implement 1 abstract method (", ClsLabel/binary,
                    "::$", PName/binary, "::", HName/binary, ")">>};
        [] ->
            none
    end;
find_abstract_hook(_, _) ->
    none.

-spec get_prop(term(), binary(), boolean(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
get_prop(undefined, _Prop, true, Ctx) ->
    {undefined, Ctx};
get_prop(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := ClassName, properties := Props} =
        Obj,
    Prop,
    _Nullsafe,
    Ctx0
) ->
    case check_instance_prop_access(ClassName, Prop, Ctx0) of
        {error_vis, VisStr, Owner} ->
            case find_method(ClassName, <<"__get">>, Ctx0) of
                {ok, _} ->
                    invoke_magic_get(ClassName, Obj, Prop, Ctx0);
                error ->
                    throw_obj_error(
                        <<"Cannot access ", VisStr/binary, " property ", Owner/binary, "::$",
                            Prop/binary>>,
                        Ctx0
                    )
            end;
        {ok, Ctx} ->
            get_prop_checked(ClassName, Obj, Props, Prop, Ctx)
    end;
get_prop(_, _Prop, _Nullsafe, Ctx) ->
    {undefined, Ctx}.

invoke_magic_get(ClassName, Obj, Prop, Ctx) ->
    invoke_magic_prop(ClassName, <<"__get">>, Obj, [{undefined, Prop}], undefined, Ctx).

get_prop_checked(ClassName, Obj, Props, Prop, Ctx) ->
    PropDef = find_prop_def(ClassName, Prop, Ctx),
    case find_prop_hook(<<"get">>, PropDef) of
        {ok, Params, Body} ->
            run_prop_hook(ClassName, Obj, Params, Body, [], Ctx);
        error ->
            PropMap = read_props(Props, Ctx),
            case find_prop_value(Prop, PropMap, Ctx) of
                {ok, Val} ->
                    {deref_prop_val(Val, Ctx), Ctx};
                error ->
                    case find_method(ClassName, <<"__get">>, Ctx) of
                        {ok, _} ->
                            invoke_magic_get(ClassName, Obj, Prop, Ctx);
                        error ->
                            Msg = <<"Undefined property: ", ClassName/binary, "::$", Prop/binary>>,
                            Line = pinchpi_eval:current_line(),
                            {undefined, pinchpi_eval:emit_php_error(2, Msg, Line, Ctx)}
                    end
            end
    end.

-spec set_prop(term(), binary(), term(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
set_prop(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := ClassName, properties := Ref} = Obj,
    Prop,
    Val,
    Ctx0
) when is_map(Ref) ->
    case check_instance_prop_access(ClassName, Prop, Ctx0) of
        {error_vis, <<"private">>, Owner} when Owner =/= ClassName ->
            PropMap0 = read_props(Ref, Ctx0),
            case maps:is_key(priv_prop_key(Owner, Prop), PropMap0) of
                false ->
                    set_prop_checked(ClassName, Obj, Ref, Prop, Val, Ctx0);
                true ->
                    throw_obj_error(
                        <<"Cannot access private property ", Owner/binary, "::$", Prop/binary>>,
                        Ctx0
                    )
            end;
        {error_vis, VisStr, Owner} ->
            case find_method(ClassName, <<"__set">>, Ctx0) of
                {ok, #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', params := P, body := B}} ->
                    invoke_magic_set(ClassName, Obj, P, B, Prop, Val, Ctx0);
                _ ->
                    throw_obj_error(
                        <<"Cannot access ", VisStr/binary, " property ", Owner/binary, "::$",
                            Prop/binary>>,
                        Ctx0
                    )
            end;
        {ok, Ctx} ->
            set_prop_checked(ClassName, Obj, Ref, Prop, Val, Ctx)
    end;
set_prop(_, _Prop, Val, Ctx) ->
    {Val, Ctx}.

set_prop_checked(ClassName, Obj, Ref, Prop, Val, Ctx) ->
    PropDef = find_prop_def(ClassName, Prop, Ctx),
    PropMap = read_props(Ref, Ctx),
    case
        maps:get(readonly, PropDef, false) andalso maps:get(Prop, PropMap, undefined) =/= undefined
    of
        true ->
            throw_obj_error(
                <<"Cannot modify readonly property ", ClassName/binary, "::$", Prop/binary>>, Ctx
            );
        false ->
            case find_prop_hook(<<"set">>, PropDef) of
                {ok, Params, Body} ->
                    HookParams =
                        case Params of
                            [] -> [pinchpi_struct:ast(param, #{name => <<"value">>})];
                            _ -> Params
                        end,
                    {_Res, Ctx1} = run_prop_hook(
                        ClassName, Obj, HookParams, Body, [{undefined, Val}], Ctx
                    ),
                    {Val, Ctx1};
                error ->
                    set_normal_prop(ClassName, Obj, Ref, PropMap, Prop, Val, Ctx)
            end
    end.

-spec call_method(
    term(), binary(), [pinchpi_struct:struct_map()], boolean(), pinchpi_context:ctx()
) ->
    {term(), pinchpi_context:ctx()}.
call_method(undefined, _Method, _ArgNodes, true, Ctx) ->
    {undefined, Ctx};
call_method(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := <<"Generator">>} = Gen,
    MethodName,
    ArgNodes,
    _Nullsafe,
    Ctx
) ->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    Args = [V || {_, V} <- EvalArgs],
    pinchpi_generator:call_method(Gen, MethodName, Args, Ctx1);
call_method(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := ClassName} = Obj,
    MethodName,
    ArgNodes,
    _Nullsafe,
    Ctx
) ->
    TargetCls = resolve_private_dispatch_class(ClassName, MethodName, Ctx),
    case TargetCls =:= ClassName of
        true ->
            invoke_in_class(TargetCls, MethodName, #{<<"this">> => Obj}, ArgNodes, Ctx);
        false ->
            invoke_in_class_called(
                TargetCls, ClassName, MethodName, #{<<"this">> => Obj}, ArgNodes, Ctx
            )
    end;
call_method(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Closure', params := P, env := Env, body := Body} =
        Closure,
    MethodName,
    ArgNodes,
    _Nullsafe,
    Ctx
) ->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    case pinchpi_lib:ascii_lower(MethodName) of
        <<"__invoke">> ->
            pinchpi_func:invoke_callable(Closure, EvalArgs, Ctx1);
        <<"bindto">> ->
            Env1 = bind_closure_this(first_arg_val(EvalArgs), Env),
            {Closure#{env := Env1}, Ctx1};
        <<"call">> ->
            case EvalArgs of
                [{_, NewThis} | RestArgs] ->
                    Env1 = bind_closure_this(NewThis, Env),
                    pinchpi_func:invoke_body(P, Env1, Body, RestArgs, Ctx1);
                [] ->
                    {undefined, Ctx1}
            end;
        _ ->
            throw_obj_error(<<"Call to undefined method Closure::", MethodName/binary, "()">>, Ctx1)
    end;
call_method(_, MethodName, _ArgNodes, _Nullsafe, Ctx) ->
    throw_obj_error(<<"Call to a member function ", MethodName/binary, "() on null">>, Ctx).

bind_closure_this(undefined, Env) ->
    maps:remove(<<"this">>, Env);
bind_closure_this(NewThis, Env) ->
    Env#{<<"this">> => NewThis}.

-spec clone_instance(term(), pinchpi_context:ctx()) ->
    {
        pinchpi_struct:struct_map() | {throw, term()} | {fatal, term(), term()},
        pinchpi_context:ctx()
    }.
clone_instance(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := ClassName, properties := Props},
    Ctx
) ->
    PropMap = read_props(Props, Ctx),
    Ref = pinchpi_context:alloc_heap(Ctx, PropMap),
    Obj = pinchpi_struct:runtime(object, #{
        class => ClassName,
        properties => Ref,
        id => alloc_obj_id()
    }),
    case find_method(ClassName, <<"__clone">>, Ctx) of
        {ok, _} ->
            case invoke_in_class(ClassName, <<"__clone">>, #{<<"this">> => Obj}, [], Ctx) of
                {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
                {{fatal, _, _} = Sig, Ctx1} -> {Sig, Ctx1};
                {_, Ctx1} -> {Obj, Ctx1}
            end;
        error ->
            {Obj, Ctx}
    end;
clone_instance(#{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'} = C, Ctx) ->
    {C, Ctx};
clone_instance(_, Ctx) ->
    throw_obj_error(<<"__clone method called on non-object">>, Ctx).

-spec call_static(
    binary() | pinchpi_struct:struct_map(),
    binary() | pinchpi_struct:struct_map(),
    [pinchpi_struct:struct_map()],
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
call_static(RawClassRef, MethodExpr, ArgNodes, Ctx) when is_map(MethodExpr) ->
    case pinchpi_eval:eval_expr(MethodExpr, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {MethodVal, Ctx1} ->
            call_static(RawClassRef, pinchpi_eval:to_php_string(MethodVal), ArgNodes, Ctx1)
    end;
call_static(RawClassRef, MethodName, first_class_callable, Ctx) when is_binary(RawClassRef) ->
    ClassName = resolve_class_ref(RawClassRef, Ctx),
    P = pinchpi_struct:ast(param, #{name => <<"__a">>, variadic => true}),
    Call = pinchpi_struct:ast(static_call, #{
        class => ClassName,
        method => MethodName,
        args => [
            pinchpi_struct:ast(arg, #{
                unpack => true,
                value => pinchpi_struct:ast(variable, #{name => <<"__a">>})
            })
        ]
    }),
    {pinchpi_struct:runtime(closure, #{params => [P], env => #{}, body => Call}), Ctx};
call_static(RawClassRef, MethodName, ArgNodes, Ctx) when is_binary(RawClassRef) ->
    ClassName = resolve_class_ref(RawClassRef, Ctx),
    case
        {
            pinchpi_lib:ascii_lower(string:trim(ClassName, leading, [$\\])),
            pinchpi_lib:ascii_lower(MethodName)
        }
    of
        {<<"fiber">>, <<"suspend">>} ->
            {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
            Val = first_arg_val(EvalArgs),
            case erlang:get(pinchpi_fiber_parent) of
                undefined ->
                    throw_fiber_error(<<"Cannot suspend outside of a fiber">>, Ctx1);
                Parent ->
                    Parent ! {fiber_suspend, self(), Val, Ctx1},
                    receive
                        {fiber_resume, ResumeVal} -> {ResumeVal, Ctx1};
                        {fiber_throw, ExcObj} -> {{throw, ExcObj}, Ctx1}
                    after 5000 ->
                        {undefined, Ctx1}
                    end
            end;
        {<<"fiber">>, <<"getcurrent">>} ->
            case erlang:get(pinchpi_current_fiber) of
                undefined -> {undefined, Ctx};
                FiberObj -> {FiberObj, Ctx}
            end;
        {<<"closure">>, <<"fromcallable">>} ->
            {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
            case first_arg_val(EvalArgs) of
                #{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'} = C ->
                    {C, Ctx1};
                Cb ->
                    P = pinchpi_struct:ast(param, #{name => <<"__a">>, variadic => true}),
                    Call = pinchpi_struct:ast(call, #{
                        name => pinchpi_struct:ast(literal, #{
                            value => <<"call_user_func_array">>, kind => const
                        }),
                        args => [
                            pinchpi_struct:ast(arg, #{
                                value => pinchpi_struct:ast(variable, #{name => <<"__cb">>})
                            }),
                            pinchpi_struct:ast(arg, #{
                                value => pinchpi_struct:ast(variable, #{name => <<"__a">>})
                            })
                        ]
                    }),
                    {
                        pinchpi_struct:runtime(closure, #{
                            params => [P],
                            env => #{<<"__cb">> => Cb},
                            body => Call
                        }),
                        Ctx1
                    }
            end;
        {<<"weakreference">>, <<"create">>} ->
            {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
            TargetObj = first_arg_val(EvalArgs),
            {WrObj, Ctx2} = new_instance(<<"WeakReference">>, [], Ctx1),
            case WrObj of
                #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref} ->
                    ok = pinchpi_context:write_heap(Ctx2, Ref, #{<<"__target">> => TargetObj}),
                    {WrObj, Ctx2};
                _ ->
                    {WrObj, Ctx2}
            end;
        _ ->
            Env =
                case pinchpi_context:find_var(Ctx, <<"this">>) of
                    {ok, ThisObj} -> #{<<"this">> => ThisObj};
                    error -> #{}
                end,
            invoke_in_class(ClassName, MethodName, Env, ArgNodes, Ctx)
    end;
call_static(ClassExpr, MethodName, ArgNodes, Ctx) ->
    {Target, Ctx1} = pinchpi_eval:eval_expr(ClassExpr, Ctx),
    case Target of
        #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := ClassName} ->
            invoke_in_class(ClassName, MethodName, #{}, ArgNodes, Ctx1);
        Bin when is_binary(Bin) ->
            ClassName = resolve_class_ref(Bin, Ctx1),
            invoke_in_class(ClassName, MethodName, #{}, ArgNodes, Ctx1)
    end.

-spec invoke_in_class(
    binary(),
    binary(),
    #{binary() => term()},
    [pinchpi_struct:struct_map()],
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
invoke_in_class(<<"ReflectionClass">>, MethodName, Env, ArgNodes, Ctx) when
    MethodName =/= <<"__construct">>
->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    Args = [V || {_, V} <- EvalArgs],
    invoke_reflection(MethodName, maps:get(<<"this">>, Env, undefined), Args, Ctx1);
invoke_in_class(<<"ReflectionClassConstant">>, MethodName, Env, ArgNodes, Ctx) when
    MethodName =/= <<"__construct">>
->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    Args = [V || {_, V} <- EvalArgs],
    invoke_refl_const(MethodName, maps:get(<<"this">>, Env, undefined), Args, Ctx1);
invoke_in_class(<<"ReflectionFunction">>, MethodName, Env, ArgNodes, Ctx) when
    MethodName =/= <<"__construct">>
->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    Args = [V || {_, V} <- EvalArgs],
    invoke_refl_fn(MethodName, maps:get(<<"this">>, Env, undefined), Args, Ctx1);
invoke_in_class(<<"ReflectionProperty">>, MethodName, Env, ArgNodes, Ctx) when
    MethodName =/= <<"__construct">>
->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    Args = [V || {_, V} <- EvalArgs],
    invoke_refl_prop(MethodName, maps:get(<<"this">>, Env, undefined), Args, Ctx1);
invoke_in_class(<<"ReflectionAttribute">>, MethodName, Env, ArgNodes, Ctx) when
    MethodName =/= <<"__construct">>
->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    Args = [V || {_, V} <- EvalArgs],
    invoke_refl_attr(MethodName, maps:get(<<"this">>, Env, undefined), Args, Ctx1);
invoke_in_class(<<"ReflectionMethod">>, MethodName, Env, ArgNodes, Ctx) when
    MethodName =/= <<"__construct">>
->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    Args = [V || {_, V} <- EvalArgs],
    invoke_refl_method(MethodName, maps:get(<<"this">>, Env, undefined), Args, Ctx1);
invoke_in_class(<<"ReflectionParameter">>, MethodName, Env, ArgNodes, Ctx) when
    MethodName =/= <<"__construct">>
->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    Args = [V || {_, V} <- EvalArgs],
    invoke_refl_param(MethodName, maps:get(<<"this">>, Env, undefined), Args, Ctx1);
invoke_in_class(<<"WeakReference">>, <<"get">>, Env, _ArgNodes, Ctx) ->
    case maps:get(<<"this">>, Env, undefined) of
        #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref} ->
            {maps:get(<<"__target">>, read_props(Ref, Ctx), undefined), Ctx};
        _ ->
            {undefined, Ctx}
    end;
invoke_in_class(<<"Fiber">>, MethodName, Env, ArgNodes, Ctx) when
    MethodName =/= <<"__construct">>
->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    invoke_fiber(MethodName, maps:get(<<"this">>, Env, undefined), EvalArgs, Ctx1);
invoke_in_class(<<"WeakMap">>, MethodName, Env, ArgNodes, Ctx) when
    MethodName =/= <<"__construct">>
->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    invoke_weakmap(MethodName, maps:get(<<"this">>, Env, undefined), EvalArgs, Ctx1);
invoke_in_class(<<"ArrayIterator">>, MethodName, Env, ArgNodes, Ctx) ->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    Args = [V || {_, V} <- EvalArgs],
    pinchpi_spl:invoke_array_iter(MethodName, maps:get(<<"this">>, Env, undefined), Args, Ctx1);
invoke_in_class(<<"ArrayObject">>, MethodName, Env, ArgNodes, Ctx) ->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    Args = [V || {_, V} <- EvalArgs],
    pinchpi_spl:invoke_array_obj(MethodName, maps:get(<<"this">>, Env, undefined), Args, Ctx1);
invoke_in_class(ClassName, MethodName, Env, ArgNodes, Ctx0) ->
    invoke_in_class_called(ClassName, ClassName, MethodName, Env, ArgNodes, Ctx0).

invoke_in_class_called(ClassName, CalledClass, MethodName, Env, ArgNodes, Ctx0) ->
    {_, Ctx} = try_autoload(ClassName, Ctx0),
    case find_method_owner(ClassName, MethodName, Ctx) of
        {ok,
            #{
                '__struct__' := 'Elixir.PinchPi.AST.FunctionDef',
                body := undefined,
                visibility := Vis
            },
            OwnerClass} ->
            PrevClass = pinchpi_context:get_current_class(Ctx),
            case check_visibility(Vis, OwnerClass, PrevClass, Ctx) of
                ok ->
                    throw_obj_error(
                        <<"Cannot call abstract method ", OwnerClass/binary, "::",
                            MethodName/binary, "()">>,
                        Ctx
                    );
                {error, VisStr} ->
                    throw_method_vis_err(
                        VisStr, ClassName, OwnerClass, MethodName, PrevClass, Ctx
                    )
            end;
        {ok,
            #{
                '__struct__' := 'Elixir.PinchPi.AST.FunctionDef',
                params := Params,
                body := Body,
                visibility := Vis
            } = MethodDef,
            OwnerClass} ->
            ByRef = maps:get(by_ref, MethodDef, false),
            PrevClass = pinchpi_context:get_current_class(Ctx),
            case check_visibility(Vis, OwnerClass, PrevClass, Ctx) of
                ok ->
                    CallName = <<ClassName/binary, "::", MethodName/binary>>,
                    {EvalArgs, Ctx1} = pinchpi_func:eval_args_for_params(
                        CallName, Params, ArgNodes, Ctx
                    ),
                    case pinchpi_func:first_throw(EvalArgs) of
                        {ok, Sig} ->
                            {Sig, Ctx1};
                        error ->
                            run_checked_method(
                                CalledClass,
                                OwnerClass,
                                MethodName,
                                Params,
                                Env,
                                Body,
                                ByRef,
                                EvalArgs,
                                PrevClass,
                                Ctx1
                            )
                    end;
                {error, VisStr} ->
                    throw_method_vis_err(
                        VisStr, ClassName, OwnerClass, MethodName, PrevClass, Ctx
                    )
            end;
        error ->
            case pinchpi_context:get_class(Ctx, ClassName) of
                {ok, _} ->
                    invoke_magic_call(ClassName, MethodName, Env, ArgNodes, Ctx);
                error ->
                    throw_obj_error(<<"Class \"", ClassName/binary, "\" not found">>, Ctx)
            end
    end.

run_checked_method(
    ClassName, OwnerClass, MethodName, Params, Env, Body, ByRef, EvalArgs, PrevClass, Ctx
) ->
    PrevCalled = erlang:put(pinchpi_called_class, ClassName),
    PrevMethod = erlang:put(
        pinchpi_current_method, <<OwnerClass/binary, "::", MethodName/binary>>
    ),
    PrevInRef = erlang:put(pinchpi_in_ref_func, ByRef),
    Ctx1 = pinchpi_context:set_current_class(Ctx, OwnerClass),
    {Res, Ctx2} =
        try
            Sep =
                case maps:is_key(<<"this">>, Env) of
                    true -> <<"->">>;
                    false -> <<"::">>
                end,
            FullMethod = <<OwnerClass/binary, Sep/binary, MethodName/binary>>,
            PlainArgs = [V || {_, V} <- EvalArgs],
            pinchpi_func:with_call_stack(
                FullMethod, pinchpi_eval:current_line(), PlainArgs, fun() ->
                    pinchpi_func:invoke_body(Params, Env, Body, EvalArgs, Ctx1)
                end
            )
        after
            erlang:put(pinchpi_called_class, PrevCalled),
            erlang:put(pinchpi_current_method, PrevMethod),
            erlang:put(pinchpi_in_ref_func, PrevInRef)
        end,
    {Res, pinchpi_context:set_current_class(Ctx2, PrevClass)}.

-spec throw_obj_error(binary(), pinchpi_context:ctx()) ->
    {{throw, term()}, pinchpi_context:ctx()}.
throw_obj_error(Msg, Ctx) ->
    pinchpi_eval:throw_php_error(<<"Error">>, Msg, Ctx).

scope_suffix(undefined) -> <<" from global scope">>;
scope_suffix(Cls) when is_binary(Cls) -> <<" from scope ", Cls/binary>>.

throw_method_vis_err(VisStr, _ClassName, OwnerClass, <<"__construct">>, PrevClass, Ctx) when
    PrevClass =/= undefined
->
    Msg = <<"Cannot call ", VisStr/binary, " ", OwnerClass/binary, "::__construct()">>,
    throw_obj_error(Msg, Ctx);
throw_method_vis_err(VisStr, ClassName, _OwnerClass, <<"__destruct">>, PrevClass, Ctx) ->
    ScopeSuffix = scope_suffix(PrevClass),
    Msg =
        <<"Call to ", VisStr/binary, " ", ClassName/binary, "::__destruct()", ScopeSuffix/binary>>,
    throw_obj_error(Msg, Ctx);
throw_method_vis_err(VisStr, _ClassName, OwnerClass, MethodName, PrevClass, Ctx) ->
    ScopeSuffix = scope_suffix(PrevClass),
    Msg =
        <<"Call to ", VisStr/binary, " method ", OwnerClass/binary, "::", MethodName/binary, "()",
            ScopeSuffix/binary>>,
    throw_obj_error(Msg, Ctx).

-spec check_visibility(
    public | protected | private, binary(), binary() | undefined, pinchpi_context:ctx()
) ->
    ok | {error, binary()}.
check_visibility(public, _, _, _) ->
    ok;
check_visibility(private, DefCls, CurCls, _Ctx) when
    CurCls =/= undefined
->
    case string:lowercase(DefCls) =:= string:lowercase(CurCls) of
        true -> ok;
        false -> {error, <<"private">>}
    end;
check_visibility(private, _, _, _) ->
    {error, <<"private">>};
check_visibility(protected, DefCls, CurCls, Ctx) when is_binary(CurCls) ->
    case is_subclass_or_same(CurCls, DefCls, Ctx) orelse is_subclass_or_same(DefCls, CurCls, Ctx) of
        true -> ok;
        false -> {error, <<"protected">>}
    end;
check_visibility(protected, _, _, _) ->
    {error, <<"protected">>}.

-spec is_subclass_or_same(binary(), binary(), pinchpi_context:ctx()) -> boolean().
is_subclass_or_same(Sub, Target, Ctx) ->
    case string:lowercase(Sub) =:= string:lowercase(Target) of
        true ->
            true;
        false ->
            case pinchpi_context:get_class(Ctx, Sub) of
                {ok, #{extends := Ext}} when is_binary(Ext) ->
                    is_subclass_or_same(Ext, Target, Ctx);
                _ ->
                    false
            end
    end.

-spec invoke_magic_call(
    binary(),
    binary(),
    #{binary() => term()},
    [pinchpi_struct:struct_map()],
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
invoke_magic_call(ClassName, MethodName, Env, ArgNodes, Ctx) when
    MethodName =/= <<"__call">>
->
    case maps:find(<<"this">>, Env) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := ThisCls}} ->
            case find_method_owner(ThisCls, <<"__call">>, Ctx) of
                {ok, #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', params := P, body := B},
                    Owner} ->
                    PrevClass = pinchpi_context:get_current_class(Ctx),
                    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
                    ArgsArr = lists:foldl(
                        fun({_, V}, Acc) -> pinchpi_array:append(Acc, V) end,
                        pinchpi_array:new(),
                        EvalArgs
                    ),
                    Ctx2 = pinchpi_context:set_current_class(Ctx1, Owner),
                    {Res, Ctx3} = with_current_method(
                        <<Owner/binary, "::__call">>,
                        fun() ->
                            pinchpi_func:invoke_body(
                                P,
                                Env,
                                B,
                                [{undefined, MethodName}, {undefined, ArgsArr}],
                                Ctx2
                            )
                        end
                    ),
                    {Res, pinchpi_context:set_current_class(Ctx3, PrevClass)};
                error ->
                    throw_obj_error(
                        <<"Call to undefined method ", ClassName/binary, "::", MethodName/binary,
                            "()">>,
                        Ctx
                    )
            end;
        _ ->
            throw_obj_error(
                <<"Call to undefined method ", ClassName/binary, "::", MethodName/binary, "()">>,
                Ctx
            )
    end;
invoke_magic_call(ClassName, MethodName, _Env, _ArgNodes, Ctx) ->
    throw_obj_error(
        <<"Call to undefined method ", ClassName/binary, "::", MethodName/binary, "()">>, Ctx
    ).

-spec to_string(pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
to_string(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := ClassName} = Obj, Ctx) ->
    case find_method_owner(ClassName, <<"__toString">>, Ctx) of
        {ok, _, Owner} when Owner =:= <<"Exception">> orelse Owner =:= <<"Error">> ->
            Props = read_props(maps:get(properties, Obj), Ctx),
            Msg = maps:get(<<"message">>, Props, <<>>),
            File = maps:get(<<"file">>, Props, pinchpi_eval:current_file()),
            Line = maps:get(<<"line">>, Props, 1),
            TraceBin = format_throwable_trace(erlang:get(pinchpi_last_trace)),
            Str =
                <<ClassName/binary, ": ", Msg/binary, " in ", File/binary, ":",
                    (integer_to_binary(Line))/binary, "\nStack trace:\n", TraceBin/binary>>,
            {ok, Str, Ctx};
        {ok, _, _} ->
            {Res, Ctx1} = invoke_in_class(
                ClassName, <<"__toString">>, #{<<"this">> => Obj}, [], Ctx
            ),
            {ok, Res, Ctx1};
        error ->
            error
    end.

format_throwable_trace(Trace) ->
    string:trim(pinchpi_eval:format_trace(Trace), trailing, "\n").

-spec method_exists(term(), binary(), pinchpi_context:ctx()) -> boolean().
method_exists(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}, Method, Ctx) ->
    find_method(Cls, Method, Ctx) =/= error;
method_exists(Cls, Method, Ctx) when is_binary(Cls) ->
    find_method(Cls, Method, Ctx) =/= error;
method_exists(_, _, _) ->
    false.

-spec invoke_reflection(binary(), term(), [term()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
invoke_reflection(
    MethodName, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, Args, Ctx
) ->
    TargetRaw = maps:get(<<"target">>, read_props(Ref, Ctx), <<>>),
    TargetCls = extract_class_name(TargetRaw),
    case MethodName of
        <<"getName">> ->
            {TargetCls, Ctx};
        <<"getShortName">> ->
            {lists:last(binary:split(TargetCls, <<"\\">>, [global])), Ctx};
        <<"hasMethod">> ->
            [M | _] = Args,
            {method_exists(TargetCls, M, Ctx), Ctx};
        <<"hasConstant">> ->
            [K | _] = Args,
            {find_const(TargetCls, K, Ctx) =/= error, Ctx};
        <<"getConstant">> ->
            [K | _] = Args,
            case find_const(TargetCls, K, Ctx) of
                {ok, ValExpr} -> pinchpi_eval:eval_expr(ValExpr, Ctx);
                error -> {false, Ctx}
            end;
        <<"isInterface">> ->
            IsIface =
                case pinchpi_context:get_class(Ctx, TargetCls) of
                    {ok, #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef'}} -> true;
                    _ -> false
                end,
            {IsIface, Ctx};
        <<"newInstance">> ->
            new_instance(TargetCls, raw_arg_nodes(Args), Ctx);
        <<"newInstanceArgs">> ->
            new_instance(TargetCls, raw_arg_nodes(first_array_values(Args)), Ctx);
        <<"getParentClass">> ->
            case pinchpi_context:get_class(Ctx, TargetCls) of
                {ok, #{extends := Ext}} when is_binary(Ext) ->
                    Arg = pinchpi_struct:ast(arg, #{
                        value => pinchpi_struct:ast(literal, #{value => Ext, kind => string})
                    }),
                    new_instance(<<"ReflectionClass">>, [Arg], Ctx);
                _ ->
                    {false, Ctx}
            end;
        <<"getAttributes">> ->
            Attrs =
                case pinchpi_context:get_class(Ctx, TargetCls) of
                    {ok, #{attributes := A}} -> A;
                    _ -> []
                end,
            build_refl_attrs(Attrs, Args, Ctx);
        <<"getMethod">> ->
            [MName | _] = Args,
            new_refl_member(<<"ReflectionMethod">>, TargetCls, MName, Ctx);
        <<"getProperty">> ->
            [PName | _] = Args,
            new_refl_member(<<"ReflectionProperty">>, TargetCls, PName, Ctx);
        <<"getReflectionConstants">> ->
            Consts = collect_refl_consts(TargetCls, Ctx, #{}, []),
            Arr = lists:foldl(
                fun(#{name := CName} = CDef, Acc) ->
                    Doc = maps:get(doc_comment, CDef, false),
                    Ref0 = pinchpi_context:alloc_heap(Ctx, #{
                        <<"name">> => CName, <<"__doc_comment">> => Doc
                    }),
                    Obj = pinchpi_struct:runtime(object, #{
                        class => <<"ReflectionClassConstant">>,
                        properties => Ref0,
                        id => maps:get(id, Ref0)
                    }),
                    pinchpi_array:append(Acc, Obj)
                end,
                pinchpi_array:new(),
                Consts
            ),
            {Arr, Ctx};
        <<"implementsInterface">> ->
            [Iface | _] = Args,
            Clean = string:trim(Iface, leading, [$\\]),
            {_, Ctx1} = try_autoload(Clean, Ctx),
            case pinchpi_context:get_class(Ctx1, Clean) of
                {ok, #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef'}} ->
                    {is_subclass_or_impl(TargetCls, Clean, Ctx1), Ctx1};
                _ ->
                    Msg = <<"Interface \"", Clean/binary, "\" does not exist">>,
                    pinchpi_eval:throw_php_error(<<"ReflectionException">>, Msg, Ctx1)
            end;
        _ ->
            {undefined, Ctx}
    end;
invoke_reflection(_, _, _, Ctx) ->
    {undefined, Ctx}.

new_refl_member(ReflCls, TargetCls, MemberName, Ctx) ->
    Pair =
        case binary:split(MemberName, <<"::">>) of
            [C, M] -> [C, M];
            _ -> [TargetCls, MemberName]
        end,
    new_instance(ReflCls, raw_arg_nodes(Pair), Ctx).

collect_refl_consts(Cls, Ctx, Seen, Acc) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, #{members := Members} = Def} ->
            {Seen1, Acc1} = lists:foldl(
                fun
                    (#{'__struct__' := 'Elixir.PinchPi.AST.ConstDef', name := N} = C, {S, A}) ->
                        case maps:is_key(N, S) of
                            true -> {S, A};
                            false -> {S#{N => true}, [C | A]}
                        end;
                    (_, SA) ->
                        SA
                end,
                {Seen, Acc},
                Members
            ),
            case maps:get(extends, Def, undefined) of
                P when is_binary(P) -> collect_refl_consts(P, Ctx, Seen1, Acc1);
                _ -> lists:reverse(Acc1)
            end;
        error ->
            lists:reverse(Acc)
    end.

invoke_refl_const(
    MethodName, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, _Args, Ctx
) ->
    Props = read_props(Ref, Ctx),
    case MethodName of
        <<"getName">> -> {maps:get(<<"name">>, Props, <<>>), Ctx};
        <<"getDocComment">> -> {maps:get(<<"__doc_comment">>, Props, false), Ctx};
        _ -> {undefined, Ctx}
    end;
invoke_refl_const(_, _, _, Ctx) ->
    {undefined, Ctx}.

-spec build_refl_attrs([pinchpi_struct:struct_map()], [term()], pinchpi_context:ctx()) ->
    {pinchpi_array:php_array(), pinchpi_context:ctx()}.
build_refl_attrs(Attrs, Args, Ctx) ->
    Filter =
        case Args of
            [F | _] when is_binary(F) -> string:lowercase(F);
            _ -> undefined
        end,
    lists:foldl(
        fun(#{name := AName, args := AArgs}, {Arr, AccCtx}) ->
            Match = Filter =:= undefined orelse string:lowercase(AName) =:= Filter,
            case Match of
                false ->
                    {Arr, AccCtx};
                true ->
                    {EvalA, Ctx1} = pinchpi_func:eval_args(AArgs, AccCtx),
                    ArgArr = lists:foldl(
                        fun({_, V}, A) -> pinchpi_array:append(A, V) end,
                        pinchpi_array:new(),
                        EvalA
                    ),
                    N1 = pinchpi_struct:ast(arg, #{
                        value => pinchpi_struct:ast(literal, #{value => AName, kind => string})
                    }),
                    N2 = pinchpi_struct:ast(arg, #{
                        value => pinchpi_struct:ast(literal, #{value => ArgArr, kind => raw})
                    }),
                    {Obj, Ctx2} = new_instance(<<"ReflectionAttribute">>, [N1, N2], Ctx1),
                    {pinchpi_array:append(Arr, Obj), Ctx2}
            end
        end,
        {pinchpi_array:new(), Ctx},
        Attrs
    ).

-spec invoke_refl_fn(binary(), term(), [term()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
invoke_refl_fn(
    MethodName, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, Args, Ctx
) ->
    Target = maps:get(<<"target">>, read_props(Ref, Ctx), <<>>),
    case MethodName of
        <<"getName">> when is_binary(Target) ->
            {Target, Ctx};
        <<"getName">> ->
            {<<"{closure}">>, Ctx};
        <<"isClosure">> ->
            {pinchpi_struct:is_struct(Target, 'Elixir.PinchPi.Runtime.Closure'), Ctx};
        <<"getNumberOfParameters">> ->
            {length(refl_fn_params(Target, Ctx)), Ctx};
        <<"getNumberOfRequiredParameters">> ->
            Req = [
                P
             || #{default := undefined, variadic := false} = P <- refl_fn_params(Target, Ctx)
            ],
            {length(Req), Ctx};
        <<"invoke">> ->
            pinchpi_func:invoke_callable(Target, [{undefined, A} || A <- Args], Ctx);
        <<"invokeArgs">> ->
            pinchpi_func:invoke_callable(
                Target, [{undefined, V} || V <- first_array_values(Args)], Ctx
            );
        <<"getAttributes">> ->
            {pinchpi_array:new(), Ctx};
        <<"getParameters">> ->
            build_refl_params(Target, refl_fn_params(Target, Ctx), Ctx);
        _ ->
            {undefined, Ctx}
    end;
invoke_refl_fn(_, _, _, Ctx) ->
    {undefined, Ctx}.

-spec refl_fn_params(term(), pinchpi_context:ctx()) -> [pinchpi_struct:struct_map()].
refl_fn_params(#{'__struct__' := 'Elixir.PinchPi.Runtime.Closure', params := P}, _Ctx) ->
    P;
refl_fn_params(Name, Ctx) when is_binary(Name) ->
    case pinchpi_context:get_func(Ctx, Name) of
        {ok, #{params := P}} -> P;
        error -> []
    end;
refl_fn_params(_, _) ->
    [].

-spec invoke_refl_prop(binary(), term(), [term()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
invoke_refl_prop(
    MethodName, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, Args, Ctx
) ->
    Props = read_props(Ref, Ctx),
    Cls = extract_class_name(maps:get(<<"class">>, Props, <<>>)),
    PropName = maps:get(<<"name">>, Props, <<>>),
    PropDef = find_prop_def(Cls, PropName, Ctx),
    case MethodName of
        <<"getName">> ->
            {PropName, Ctx};
        <<"getValue">> ->
            case Args of
                [Obj | _] when is_map(Obj) -> get_prop(Obj, PropName, false, Ctx);
                _ -> {undefined, Ctx}
            end;
        <<"setValue">> ->
            case Args of
                [Obj, Val | _] when is_map(Obj) -> set_prop(Obj, PropName, Val, Ctx);
                _ -> {undefined, Ctx}
            end;
        <<"isPublic">> ->
            {maps:get(visibility, PropDef, public) =:= public, Ctx};
        <<"isProtected">> ->
            {maps:get(visibility, PropDef, public) =:= protected, Ctx};
        <<"isPrivate">> ->
            {maps:get(visibility, PropDef, public) =:= private, Ctx};
        <<"isStatic">> ->
            {maps:get(static, PropDef, false), Ctx};
        <<"isReadOnly">> ->
            {maps:get(readonly, PropDef, false), Ctx};
        <<"hasDefaultValue">> ->
            {maps:get(default, PropDef, undefined) =/= undefined, Ctx};
        _ ->
            {undefined, Ctx}
    end;
invoke_refl_prop(_, _, _, Ctx) ->
    {undefined, Ctx}.

-spec find_prop_def(binary(), binary(), pinchpi_context:ctx()) -> map().
find_prop_def(Cls, PropName, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, Def} ->
            case lookup_prop_in_def(PropName, Def) of
                {ok, H} ->
                    H;
                error ->
                    case maps:get(extends, Def, undefined) of
                        Parent when is_binary(Parent) -> find_prop_def(Parent, PropName, Ctx);
                        _ -> #{}
                    end
            end;
        error ->
            #{}
    end.

lookup_prop_in_def(PropName, #{prop_map := PropMap}) ->
    maps:find(PropName, PropMap);
lookup_prop_in_def(PropName, #{members := Members}) ->
    case
        [
            M
         || #{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N} = M <- Members,
            N =:= PropName
        ]
    of
        [H | _] -> {ok, H};
        [] -> error
    end;
lookup_prop_in_def(_PropName, _Def) ->
    error.

-spec invoke_refl_attr(binary(), term(), [term()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
invoke_refl_attr(
    MethodName, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, _Args, Ctx
) ->
    Props = read_props(Ref, Ctx),
    Name = maps:get(<<"name">>, Props, <<>>),
    AttrArgs = maps:get(<<"arguments">>, Props, pinchpi_array:new()),
    case MethodName of
        <<"getName">> ->
            {Name, Ctx};
        <<"getArguments">> ->
            {AttrArgs, Ctx};
        <<"newInstance">> ->
            new_instance(Name, raw_arg_nodes(pinchpi_array:values(AttrArgs)), Ctx);
        _ ->
            {undefined, Ctx}
    end;
invoke_refl_attr(_, _, _, Ctx) ->
    {undefined, Ctx}.

-spec extract_class_name(term()) -> binary().
extract_class_name(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := C}) -> C;
extract_class_name(B) when is_binary(B) -> B;
extract_class_name(_) -> <<>>.

-spec raw_arg_nodes([term()]) -> [pinchpi_struct:struct_map()].
raw_arg_nodes(Vals) ->
    [
        pinchpi_struct:ast(arg, #{value => pinchpi_struct:ast(literal, #{value => V, kind => raw})})
     || V <- Vals
    ].

-spec first_array_values([term()]) -> [term()].
first_array_values([A | _]) ->
    pinchpi_array:values(A);
first_array_values([]) ->
    [].

-spec build_refl_params(term(), [pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {pinchpi_array:php_array(), pinchpi_context:ctx()}.
build_refl_params(FnRef, Params, Ctx) ->
    {_, Arr, CtxOut} = lists:foldl(
        fun(_P, {Idx, Acc, AccCtx}) ->
            {Obj, Ctx1} = new_instance(
                <<"ReflectionParameter">>, raw_arg_nodes([FnRef, Idx]), AccCtx
            ),
            {Idx + 1, pinchpi_array:append(Acc, Obj), Ctx1}
        end,
        {0, pinchpi_array:new(), Ctx},
        Params
    ),
    {Arr, CtxOut}.

-spec invoke_refl_method(binary(), term(), [term()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
invoke_refl_method(
    MethodName, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, Args, Ctx
) ->
    Props = read_props(Ref, Ctx),
    Cls = extract_class_name(maps:get(<<"class">>, Props, <<>>)),
    MName = maps:get(<<"name">>, Props, <<>>),
    MDef =
        case find_method(Cls, MName, Ctx) of
            {ok, Def} -> Def;
            error -> #{}
        end,
    case MethodName of
        <<"getName">> ->
            {MName, Ctx};
        <<"isPublic">> ->
            {maps:get(visibility, MDef, public) =:= public, Ctx};
        <<"isProtected">> ->
            {maps:get(visibility, MDef, public) =:= protected, Ctx};
        <<"isPrivate">> ->
            {maps:get(visibility, MDef, public) =:= private, Ctx};
        <<"isAbstract">> ->
            {maps:get(body, MDef, []) =:= undefined, Ctx};
        <<"getNumberOfParameters">> ->
            {length(maps:get(params, MDef, [])), Ctx};
        <<"getParameters">> ->
            Arr = pinchpi_array:from_list([
                {0, Cls},
                {1, MName}
            ]),
            build_refl_params(Arr, maps:get(params, MDef, []), Ctx);
        <<"invoke">> ->
            case Args of
                [Obj | CallArgs] when is_map(Obj) ->
                    call_method(Obj, MName, raw_arg_nodes(CallArgs), false, Ctx);
                [_ | CallArgs] ->
                    call_static(Cls, MName, raw_arg_nodes(CallArgs), Ctx);
                [] ->
                    {undefined, Ctx}
            end;
        <<"invokeArgs">> ->
            case Args of
                [Obj, ArgArr | _] when is_map(Obj) ->
                    call_method(
                        Obj, MName, raw_arg_nodes(pinchpi_array:values(ArgArr)), false, Ctx
                    );
                [_, ArgArr | _] ->
                    call_static(Cls, MName, raw_arg_nodes(pinchpi_array:values(ArgArr)), Ctx);
                _ ->
                    {undefined, Ctx}
            end;
        _ ->
            {undefined, Ctx}
    end;
invoke_refl_method(_, _, _, Ctx) ->
    {undefined, Ctx}.

-spec invoke_refl_param(binary(), term(), [term()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
invoke_refl_param(
    MethodName, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, _Args, Ctx
) ->
    Props = read_props(Ref, Ctx),
    FnRef = maps:get(<<"fn">>, Props, <<>>),
    ParamKey = maps:get(<<"param">>, Props, 0),
    Params =
        case FnRef of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} ->
                case pinchpi_array:values(FnRef) of
                    [Cls, MName] ->
                        case find_method(extract_class_name(Cls), MName, Ctx) of
                            {ok, #{params := Ps}} -> Ps;
                            error -> []
                        end;
                    _ ->
                        []
                end;
            _ ->
                refl_fn_params(FnRef, Ctx)
        end,
    PDef =
        case ParamKey of
            Idx when is_integer(Idx), Idx >= 0, Idx < length(Params) ->
                lists:nth(Idx + 1, Params);
            PName when is_binary(PName) ->
                case [P || #{name := N} = P <- Params, N =:= PName] of
                    [H | _] -> H;
                    [] -> #{}
                end;
            _ ->
                #{}
        end,
    case MethodName of
        <<"getName">> ->
            {maps:get(name, PDef, <<>>), Ctx};
        <<"isOptional">> ->
            {
                maps:get(default, PDef, undefined) =/= undefined orelse
                    maps:get(variadic, PDef, false),
                Ctx
            };
        <<"isDefaultValueAvailable">> ->
            {maps:get(default, PDef, undefined) =/= undefined, Ctx};
        <<"getDefaultValue">> ->
            case maps:get(default, PDef, undefined) of
                undefined -> {undefined, Ctx};
                DefExpr -> pinchpi_eval:eval_expr(DefExpr, Ctx)
            end;
        <<"isPassedByReference">> ->
            {maps:get(by_ref, PDef, false), Ctx};
        <<"isVariadic">> ->
            {maps:get(variadic, PDef, false), Ctx};
        <<"hasType">> ->
            {maps:get(type, PDef, undefined) =/= undefined, Ctx};
        <<"getType">> ->
            case maps:get(type, PDef, undefined) of
                undefined ->
                    {undefined, Ctx};
                T ->
                    Arg = pinchpi_struct:ast(arg, #{
                        value => pinchpi_struct:ast(literal, #{value => T, kind => string})
                    }),
                    new_instance(<<"ReflectionNamedType">>, [Arg], Ctx)
            end;
        <<"allowsNull">> ->
            Type = maps:get(type, PDef, undefined),
            Allows =
                Type =:= undefined orelse
                    binary:match(Type, <<"?">>) =/= nomatch orelse
                    binary:match(string:lowercase(Type), <<"null">>) =/= nomatch orelse
                    string:lowercase(Type) =:= <<"mixed">>,
            {Allows, Ctx};
        _ ->
            {undefined, Ctx}
    end;
invoke_refl_param(_, _, _, Ctx) ->
    {undefined, Ctx}.

-spec find_prop_hook(binary(), map()) ->
    {ok, [pinchpi_struct:struct_map()], pinchpi_struct:struct_map()} | error.
find_prop_hook(Kind, #{hooks := Hooks}) when is_list(Hooks) ->
    case lists:keyfind(Kind, 1, Hooks) of
        {Kind, Params, Body} -> {ok, Params, Body};
        false -> error
    end;
find_prop_hook(_, _) ->
    error.

-spec run_prop_hook(
    binary(),
    pinchpi_struct:struct_map(),
    [pinchpi_struct:struct_map()],
    pinchpi_struct:struct_map(),
    [{binary() | undefined, term()}],
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
run_prop_hook(ClassName, Obj, Params, Body, Args, Ctx) ->
    PrevClass = pinchpi_context:get_current_class(Ctx),
    Ctx1 = pinchpi_context:set_current_class(Ctx, ClassName),
    {Res, Ctx2} = pinchpi_func:invoke_body(Params, #{<<"this">> => Obj}, Body, Args, Ctx1),
    {Res, pinchpi_context:set_current_class(Ctx2, PrevClass)}.

-spec invoke_magic_prop(
    binary(),
    binary(),
    pinchpi_struct:struct_map(),
    [{binary() | undefined, term()}],
    term(),
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
invoke_magic_prop(ClassName, Method, Obj, Args, Fallback, Ctx) ->
    ObjId = maps:get(id, Obj, 0),
    PropKey =
        case Args of
            [{_, PropArg} | _] -> PropArg;
            _ -> <<>>
        end,
    GuardKey = {pinchpi_magic_guard, ObjId, Method, PropKey},
    case erlang:get(GuardKey) of
        true ->
            {Fallback, Ctx};
        _ ->
            case find_method(ClassName, Method, Ctx) of
                {ok, #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', params := P, body := B}} ->
                    erlang:put(GuardKey, true),
                    try
                        with_current_method(
                            <<ClassName/binary, "::", Method/binary>>,
                            fun() -> run_prop_hook(ClassName, Obj, P, B, Args, Ctx) end
                        )
                    after
                        erlang:erase(GuardKey)
                    end;
                error ->
                    {Fallback, Ctx}
            end
    end.

invoke_magic_set(ClassName, Obj, P, B, Prop, Val, Ctx) ->
    {_, Ctx1} = with_current_method(
        <<ClassName/binary, "::__set">>,
        fun() ->
            run_prop_hook(ClassName, Obj, P, B, [{undefined, Prop}, {undefined, Val}], Ctx)
        end
    ),
    {Val, Ctx1}.

-spec set_normal_prop(
    binary(),
    pinchpi_struct:struct_map(),
    pinchpi_struct:struct_map(),
    map(),
    binary(),
    term(),
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
set_normal_prop(ClassName, Obj, Ref, PropMap, Prop, Val, Ctx) ->
    Key = resolve_write_prop_key(ClassName, Prop, PropMap, Ctx),
    GuardKey = {pinchpi_magic_guard, maps:get(id, Obj, 0), <<"__set">>, Prop},
    UseMagic =
        (not maps:is_key(Key, PropMap)) andalso
            erlang:get(GuardKey) =:= undefined,
    case UseMagic andalso find_method(ClassName, <<"__set">>, Ctx) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', params := P, body := B}} ->
            erlang:put(GuardKey, true),
            try
                invoke_magic_set(ClassName, Obj, P, B, Prop, Val, Ctx)
            after
                erlang:erase(GuardKey)
            end;
        _ ->
            Ctx1 =
                case
                    (not maps:is_key(Key, PropMap)) andalso
                        find_prop_def(ClassName, Prop, Ctx) =:= #{}
                of
                    true ->
                        case {ClassName, erlang:get(pinchpi_log_errors)} of
                            {<<"class@anonymous", _/binary>>, true} ->
                                ClsLabel = <<"class@anonymous\0", ClassName/binary>>,
                                Msg =
                                    <<"Creation of dynamic property ", ClsLabel/binary, "::$",
                                        Prop/binary, " is deprecated">>,
                                pinchpi_eval:emit_php_error(
                                    8192, Msg, pinchpi_eval:current_line(), Ctx
                                );
                            _ ->
                                Ctx
                        end;
                    false ->
                        Ctx
                end,
            case maps:find(Key, PropMap) of
                {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = PropRef} ->
                    ok = pinchpi_context:write_heap(Ctx1, PropRef, Val);
                _ ->
                    ok = pinchpi_context:write_heap(Ctx1, Ref, PropMap#{Key => Val})
            end,
            {Val, Ctx1}
    end.

-spec bind_prop_ref(
    term(), binary(), pinchpi_struct:struct_map(), pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
bind_prop_ref(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := ClassName, properties := Ref},
    PropName,
    TargetRef,
    Ctx
) ->
    case check_instance_prop_access(ClassName, PropName, Ctx) of
        {error_vis, VisStr, OwnerCls} ->
            Msg =
                <<"Cannot access ", VisStr/binary, " property ", OwnerCls/binary, "::$",
                    PropName/binary>>,
            throw_obj_error(Msg, Ctx);
        {ok, Ctx1} ->
            PropMap = read_props(Ref, Ctx1),
            Key = resolve_write_prop_key(ClassName, PropName, PropMap, Ctx1),
            ok = pinchpi_context:write_heap(Ctx1, Ref, PropMap#{Key => TargetRef}),
            {deref_prop_val(TargetRef, Ctx1), Ctx1}
    end;
bind_prop_ref(_, _PropName, TargetRef, Ctx) ->
    {deref_prop_val(TargetRef, Ctx), Ctx}.

deref_prop_val(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, V} -> V;
        error -> undefined
    end;
deref_prop_val(V, _Ctx) ->
    V.

-spec find_const(binary(), binary(), pinchpi_context:ctx()) ->
    {ok, pinchpi_struct:struct_map()} | error.
find_const(ClassName, ConstName, Ctx) ->
    case pinchpi_context:get_class(Ctx, ClassName) of
        {ok, #{members := Members} = Def} ->
            case
                [
                    ValExpr
                 || #{'__struct__' := 'Elixir.PinchPi.AST.ConstDef', name := N, value := ValExpr} <-
                        Members,
                    N =:= ConstName
                ]
            of
                [ValExpr | _] ->
                    {ok, ValExpr};
                [] ->
                    case maps:get(extends, Def, undefined) of
                        Parent when is_binary(Parent) -> find_const(Parent, ConstName, Ctx);
                        _ -> error
                    end
            end;
        _ ->
            error
    end.

-spec static_access(
    binary() | pinchpi_struct:struct_map(),
    binary(),
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
static_access(RawClassName, <<"class">>, Ctx) when is_binary(RawClassName) ->
    ClassName = resolve_class_ref(RawClassName, Ctx),
    case pinchpi_context:get_class(Ctx, ClassName) of
        {ok, #{name := CanonName}} -> {CanonName, Ctx};
        error -> {ClassName, Ctx}
    end;
static_access(ClassExpr, <<"class">>, Ctx) ->
    case pinchpi_eval:eval_expr(ClassExpr, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := ClassName}, Ctx1} ->
            {ClassName, Ctx1};
        {Bin, Ctx1} when is_binary(Bin) ->
            static_access(Bin, <<"class">>, Ctx1)
    end;
static_access(ClassExpr, Member, Ctx) when is_map(ClassExpr) ->
    case pinchpi_eval:eval_expr(ClassExpr, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {Target, Ctx1} -> static_access(extract_class_name(Target), Member, Ctx1)
    end;
static_access(RawClassName, <<"$", PropName/binary>>, Ctx0) when is_binary(RawClassName) ->
    ClassName = resolve_class_ref(RawClassName, Ctx0),
    {_, Ctx} = try_autoload(ClassName, Ctx0),
    case find_static_prop_owner(ClassName, PropName, Ctx) of
        {ok, OwnerCls, DefaultExpr} ->
            case erlang:get({pinchpi_static_prop, string:lowercase(OwnerCls), PropName}) of
                {ok, StoredVal} ->
                    {StoredVal, Ctx};
                undefined ->
                    PrevCls = pinchpi_context:get_current_class(Ctx),
                    Ctx1 = pinchpi_context:set_current_class(Ctx, OwnerCls),
                    {Val, Ctx2} = eval_opt_expr(DefaultExpr, Ctx1),
                    {Val, pinchpi_context:set_current_class(Ctx2, PrevCls)}
            end;
        not_found ->
            throw_obj_error(
                <<"Access to undeclared static property ", ClassName/binary, "::$",
                    PropName/binary>>,
                Ctx
            );
        no_class ->
            throw_obj_error(<<"Class \"", ClassName/binary, "\" not found">>, Ctx)
    end;
static_access(RawEnumName, CaseName, Ctx0) ->
    EnumName = resolve_class_ref(RawEnumName, Ctx0),
    {_, Ctx} = try_autoload(EnumName, Ctx0),
    case pinchpi_context:get_class(Ctx, EnumName) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.AST.EnumDef', name := CanonName, cases := Cases}} ->
            resolve_enum_case(CanonName, CaseName, Cases, Ctx);
        {ok, #{members := Members} = Def} ->
            case
                [
                    ConstDef
                 || #{'__struct__' := 'Elixir.PinchPi.AST.ConstDef', name := N} = ConstDef <-
                        Members,
                    N =:= CaseName
                ]
            of
                [#{value := ValExpr} = ConstDef | _] ->
                    case check_const_vis(ConstDef, EnumName, CaseName, Ctx) of
                        ok ->
                            PrevCls = pinchpi_context:get_current_class(Ctx),
                            Ctx1 = pinchpi_context:set_current_class(Ctx, EnumName),
                            {Val, Ctx2} = pinchpi_eval:eval_expr(ValExpr, Ctx1),
                            {Val, pinchpi_context:set_current_class(Ctx2, PrevCls)};
                        {throw, _} = ErrSig ->
                            {ErrSig, Ctx}
                    end;
                [] ->
                    Parents = def_parents(Def),
                    try
                        find_const_in_parents(Parents, CaseName, EnumName, Ctx)
                    catch
                        error:{undefined_class_constant, OrigCls, CName} ->
                            throw_obj_error(
                                <<"Undefined constant ", OrigCls/binary, "::", CName/binary>>, Ctx
                            )
                    end
            end;
        _ ->
            throw_obj_error(<<"Class \"", EnumName/binary, "\" not found">>, Ctx)
    end.

set_static(ClassExpr, Member, Val, Ctx) when is_map(ClassExpr) ->
    {Target, Ctx1} = pinchpi_eval:eval_expr(ClassExpr, Ctx),
    set_static(extract_class_name(Target), Member, Val, Ctx1);
set_static(RawClassName, <<"$", PropName/binary>>, Val, Ctx) when is_binary(RawClassName) ->
    ClassName = resolve_class_ref(RawClassName, Ctx),
    case find_static_prop_owner(ClassName, PropName, Ctx) of
        {ok, OwnerCls, _DefaultExpr} ->
            Key = {pinchpi_static_prop, string:lowercase(OwnerCls), PropName},
            Prev = erlang:get(Key),
            erlang:put(Key, {ok, Val}),
            Ctx1 =
                case Prev of
                    {ok, OldObj} -> maybe_destruct(OldObj, Ctx);
                    _ -> Ctx
                end,
            {Val, Ctx1};
        not_found ->
            throw_obj_error(
                <<"Access to undeclared static property ", ClassName/binary, "::$",
                    PropName/binary>>,
                Ctx
            );
        no_class ->
            throw_obj_error(<<"Class \"", ClassName/binary, "\" not found">>, Ctx)
    end;
set_static(_RawClassName, _Member, Val, Ctx) ->
    {Val, Ctx}.

find_static_prop_owner(ClassName, PropName, Ctx) ->
    case pinchpi_context:get_class(Ctx, ClassName) of
        {ok, #{name := Canon, members := Members} = Def} ->
            StaticDefs = [
                maps:get(default, M, undefined)
             || #{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N, static := true} = M <-
                    Members,
                N =:= PropName
            ],
            case StaticDefs of
                [Default | _] -> {ok, Canon, Default};
                [] -> find_static_prop_parent(maps:get(extends, Def, undefined), PropName, Ctx)
            end;
        error ->
            no_class
    end.

find_static_prop_parent(P, PropName, Ctx) when is_binary(P) ->
    case find_static_prop_owner(P, PropName, Ctx) of
        {ok, _, _} = Hit -> Hit;
        _ -> not_found
    end;
find_static_prop_parent(_, _PropName, _Ctx) ->
    not_found.

def_parents(Def) ->
    Ext =
        case maps:get(extends, Def, undefined) of
            P when is_binary(P) -> [P];
            L when is_list(L) -> L;
            _ -> []
        end,
    Ext ++ maps:get(implements, Def, []).

find_const_in_parents([], CaseName, OrigCls, _Ctx) ->
    erlang:error({undefined_class_constant, OrigCls, CaseName});
find_const_in_parents([P | Rest], CaseName, OrigCls, Ctx) ->
    case find_non_priv_const(P, CaseName, Ctx) of
        {ok, ConstDef, OwnerCls} ->
            case check_const_vis(ConstDef, OwnerCls, CaseName, Ctx) of
                ok ->
                    PrevCls = pinchpi_context:get_current_class(Ctx),
                    Ctx1 = pinchpi_context:set_current_class(Ctx, OwnerCls),
                    {Val, Ctx2} = pinchpi_eval:eval_expr(maps:get(value, ConstDef), Ctx1),
                    {Val, pinchpi_context:set_current_class(Ctx2, PrevCls)};
                {throw, _} = ErrSig ->
                    {ErrSig, Ctx}
            end;
        error ->
            find_const_in_parents(Rest, CaseName, OrigCls, Ctx)
    end.

find_non_priv_const(Cls, CaseName, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, #{name := Canon, members := Members} = Def} ->
            case
                [
                    C
                 || #{'__struct__' := 'Elixir.PinchPi.AST.ConstDef', name := N} = C <- Members,
                    N =:= CaseName
                ]
            of
                [#{visibility := private} | _] ->
                    error;
                [C | _] ->
                    {ok, C, Canon};
                [] ->
                    find_non_priv_const_list(def_parents(Def), CaseName, Ctx)
            end;
        error ->
            error
    end.

find_non_priv_const_list([], _CaseName, _Ctx) ->
    error;
find_non_priv_const_list([P | Rest], CaseName, Ctx) ->
    case find_non_priv_const(P, CaseName, Ctx) of
        {ok, _, _} = Hit -> Hit;
        error -> find_non_priv_const_list(Rest, CaseName, Ctx)
    end.

check_const_vis(ConstDef, OwnerCls, ConstName, Ctx) ->
    Vis = maps:get(visibility, ConstDef, public),
    CallerCls = pinchpi_context:get_current_class(Ctx),
    case Vis of
        public ->
            ok;
        private ->
            case
                is_binary(CallerCls) andalso
                    string:lowercase(CallerCls) =:= string:lowercase(OwnerCls)
            of
                true -> ok;
                false -> throw_const_vis_err(<<"private">>, OwnerCls, ConstName, Ctx)
            end;
        protected ->
            Ok =
                case CallerCls of
                    Cls when is_binary(Cls) ->
                        is_subclass_or_impl(Cls, OwnerCls, Ctx) orelse
                            is_subclass_or_impl(OwnerCls, Cls, Ctx);
                    _ ->
                        false
                end,
            case Ok of
                true -> ok;
                false -> throw_const_vis_err(<<"protected">>, OwnerCls, ConstName, Ctx)
            end
    end.

throw_const_vis_err(VisBin, OwnerCls, ConstName, Ctx) ->
    Msg =
        <<"Cannot access ", VisBin/binary, " constant ", OwnerCls/binary, "::", ConstName/binary>>,
    {Sig, _} = throw_obj_error(Msg, Ctx),
    Sig.

-spec instance_of(term(), binary(), pinchpi_context:ctx()) -> boolean().
instance_of(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := ObjClass}, Target, Ctx) ->
    is_subclass_or_impl(ObjClass, Target, Ctx);
instance_of(_, _, _) ->
    false.

%% Internal helpers

-spec run_destructors(pinchpi_context:ctx()) ->
    pinchpi_context:ctx() | {{throw, term()}, pinchpi_context:ctx()}.
run_destructors(Ctx) ->
    case erlang:erase(pinchpi_destructors) of
        Objs when is_list(Objs) ->
            run_dtor_list(Objs, Ctx);
        _ ->
            Ctx
    end.

run_dtor_list([], Ctx) ->
    Ctx;
run_dtor_list([Obj | Rest], Ctx) ->
    case call_method(Obj, <<"__destruct">>, [], false, Ctx) of
        {{throw, _} = Sig, NextCtx} ->
            case is_dtor_vis_err(Obj, NextCtx) of
                true -> run_dtor_list(Rest, emit_shutdown_dtor_warn(Obj, NextCtx));
                false -> {Sig, NextCtx}
            end;
        {_, NextCtx} ->
            run_dtor_list(Rest, NextCtx)
    end.

is_dtor_vis_err(#{class := Cls}, Ctx) ->
    case find_method_owner(Cls, <<"__destruct">>, Ctx) of
        {ok, #{visibility := Vis}, _Owner} when Vis =/= public -> true;
        _ -> false
    end;
is_dtor_vis_err(_, _) ->
    false.

emit_shutdown_dtor_warn(#{class := Cls}, Ctx) ->
    case find_method_owner(Cls, <<"__destruct">>, Ctx) of
        {ok, #{visibility := Vis}, _Owner} when Vis =/= public ->
            VisBin = atom_to_binary(Vis, utf8),
            Msg =
                <<"Call to ", VisBin/binary, " ", Cls/binary,
                    "::__destruct() from global scope during shutdown ignored">>,
            PrevFile = erlang:put(pinchpi_current_file, <<"Unknown">>),
            try
                pinchpi_eval:emit_php_error(2, Msg, 0, Ctx)
            after
                case PrevFile of
                    undefined -> erlang:erase(pinchpi_current_file);
                    _ -> erlang:put(pinchpi_current_file, PrevFile)
                end
            end;
        _ ->
            Ctx
    end;
emit_shutdown_dtor_warn(_, Ctx) ->
    Ctx.

-spec isset_prop(term(), binary(), pinchpi_context:ctx()) -> {boolean(), pinchpi_context:ctx()}.
isset_prop(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls, properties := Props} = Obj,
    PropName,
    Ctx
) ->
    PropMap = read_props(Props, Ctx),
    Visible = is_prop_visible(Cls, PropName, Ctx),
    case Visible andalso find_prop_value(PropName, PropMap, Ctx) of
        {ok, Val} ->
            {deref_prop_val(Val, Ctx) =/= undefined, Ctx};
        _ ->
            {Res, Ctx1} = invoke_magic_prop(
                Cls, <<"__isset">>, Obj, [{undefined, PropName}], false, Ctx
            ),
            {pinchpi_eval:to_php_bool(Res), Ctx1}
    end;
isset_prop(_, _PropName, Ctx) ->
    {false, Ctx}.

is_prop_visible(Cls, PropName, Ctx) ->
    case find_prop_def_owner(Cls, PropName, Ctx) of
        {ok, Owner, #{visibility := Vis}} ->
            CurCls = pinchpi_context:get_current_class(Ctx),
            check_visibility(Vis, Owner, CurCls, Ctx) =:= ok;
        error ->
            true
    end.

-spec check_instance_prop_access(binary(), binary(), pinchpi_context:ctx()) ->
    {ok, pinchpi_context:ctx()} | {error_vis, binary(), binary()}.
check_instance_prop_access(Cls, PropName, Ctx) ->
    CurCls = pinchpi_context:get_current_class(Ctx),
    OwnerRes =
        case is_binary(CurCls) of
            true ->
                case find_prop_def_owner(CurCls, PropName, Ctx) of
                    {ok, CurCls, #{visibility := private} = PDef} -> {ok, CurCls, PDef};
                    _ -> find_prop_def_owner(Cls, PropName, Ctx)
                end;
            false ->
                find_prop_def_owner(Cls, PropName, Ctx)
        end,
    case OwnerRes of
        {ok, Owner, #{visibility := private}} when
            is_binary(CurCls) andalso Owner =/= Cls andalso CurCls =/= Owner
        ->
            {ok, Ctx};
        {ok, Owner, #{visibility := Vis} = Def} ->
            case check_visibility(Vis, Owner, CurCls, Ctx) of
                ok ->
                    case maps:get(static, Def, false) of
                        true ->
                            Msg =
                                <<"Accessing static property ", Owner/binary, "::$",
                                    PropName/binary, " as non static">>,
                            Ctx1 = pinchpi_eval:emit_php_error(
                                8, Msg, pinchpi_eval:current_line(), Ctx
                            ),
                            {ok, Ctx1};
                        false ->
                            {ok, Ctx}
                    end;
                {error, VisStr} ->
                    {error_vis, VisStr, Owner}
            end;
        error ->
            {ok, Ctx}
    end.

-spec offset_get_by_ref(binary(), pinchpi_context:ctx()) -> boolean().
offset_get_by_ref(ClassName, Ctx) ->
    case find_method(ClassName, <<"offsetGet">>, Ctx) of
        {ok, #{by_ref := true}} -> true;
        _ -> false
    end.

find_prop_def_owner(Cls, PropName, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, #{name := Canon} = Def} ->
            case lookup_prop_in_def(PropName, Def) of
                {ok, P} ->
                    {ok, Canon, P};
                error ->
                    case maps:get(extends, Def, undefined) of
                        Parent when is_binary(Parent) -> find_prop_def_owner(Parent, PropName, Ctx);
                        _ -> error
                    end
            end;
        error ->
            error
    end.

-spec maybe_destruct(term(), pinchpi_context:ctx()) ->
    pinchpi_context:ctx() | {{throw, term()}, pinchpi_context:ctx()}.
maybe_destruct(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', id := ObjId} = Obj, Ctx
) when is_integer(ObjId), ObjId > 0 ->
    case has_pending_dtor(ObjId) andalso (not obj_is_referenced(ObjId, Ctx)) of
        true ->
            CtxOut = maybe_run_dtor(ObjId, Obj, Ctx),
            free_obj_id(ObjId),
            CtxOut;
        false ->
            Ctx
    end;
maybe_destruct(_, Ctx) ->
    Ctx.

has_pending_dtor(ObjId) ->
    case erlang:get(pinchpi_destructors) of
        Objs when is_list(Objs), Objs =/= [] ->
            lists:any(fun(#{id := Id}) -> Id =:= ObjId end, Objs);
        _ ->
            false
    end.

maybe_run_dtor(ObjId, Obj, Ctx) ->
    case erlang:get(pinchpi_destructors) of
        Objs when is_list(Objs) ->
            case lists:any(fun(#{id := Id}) -> Id =:= ObjId end, Objs) of
                true ->
                    Rest = [O || #{id := Id} = O <- Objs, Id =/= ObjId],
                    erlang:put(pinchpi_destructors, Rest),
                    case call_method(Obj, <<"__destruct">>, [], false, Ctx) of
                        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
                        {_, Ctx1} -> Ctx1
                    end;
                false ->
                    Ctx
            end;
        _ ->
            Ctx
    end.

alloc_obj_id() ->
    case erlang:get(pinchpi_free_obj_ids) of
        [Id | Rest] ->
            erlang:put(pinchpi_free_obj_ids, Rest),
            Id;
        _ ->
            Next =
                case erlang:get(pinchpi_obj_id_counter) of
                    N when is_integer(N) -> N + 1;
                    _ -> 1
                end,
            erlang:put(pinchpi_obj_id_counter, Next),
            Next
    end.

free_obj_id(ObjId) ->
    Free =
        case erlang:get(pinchpi_free_obj_ids) of
            L when is_list(L) -> L;
            _ -> []
        end,
    case lists:member(ObjId, Free) of
        true -> ok;
        false -> erlang:put(pinchpi_free_obj_ids, [ObjId | Free])
    end.

obj_is_referenced(ObjId, Ctx) ->
    StaticVals = [V || {{pinchpi_static_prop, _, _}, {ok, V}} <- erlang:get()],
    Roots = [pinchpi_context:io_op(runtime_roots, Ctx), StaticVals],
    {Found, _} = has_obj_id(ObjId, Roots, Ctx, #{}),
    Found.

has_obj_id(ObjId, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', id := ObjId}, _Ctx, Vis) ->
    {true, Vis};
has_obj_id(
    ObjId, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}, Ctx, Vis
) ->
    has_obj_id(ObjId, Ref, Ctx, Vis);
has_obj_id(_ObjId, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object'}, _Ctx, Vis) ->
    {false, Vis};
has_obj_id(
    ObjId, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef', id := RefId} = Ref, Ctx, Vis
) ->
    case maps:is_key(RefId, Vis) of
        true ->
            {false, Vis};
        false ->
            Vis1 = Vis#{RefId => true},
            case pinchpi_context:read_heap(Ctx, Ref) of
                {ok, HeapVal} -> has_obj_id(ObjId, HeapVal, Ctx, Vis1);
                _ -> {false, Vis1}
            end
    end;
has_obj_id(ObjId, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array', elements := Elems}, Ctx, Vis) ->
    has_obj_id_map(ObjId, maps:iterator(Elems), Ctx, Vis);
has_obj_id(ObjId, Map, Ctx, Vis) when is_map(Map) ->
    has_obj_id_map(ObjId, maps:iterator(Map), Ctx, Vis);
has_obj_id(ObjId, List, Ctx, Vis) when is_list(List) ->
    has_obj_id_list(ObjId, List, Ctx, Vis);
has_obj_id(ObjId, Tuple, Ctx, Vis) when is_tuple(Tuple) ->
    has_obj_id_list(ObjId, tuple_to_list(Tuple), Ctx, Vis);
has_obj_id(_, _, _Ctx, Vis) ->
    {false, Vis}.

has_obj_id_list(_ObjId, [], _Ctx, Vis) ->
    {false, Vis};
has_obj_id_list(ObjId, [H | T], Ctx, Vis) ->
    case has_obj_id(ObjId, H, Ctx, Vis) of
        {true, Vis1} -> {true, Vis1};
        {false, Vis1} -> has_obj_id_list(ObjId, T, Ctx, Vis1)
    end.

has_obj_id_map(ObjId, Iter, Ctx, Vis) ->
    case maps:next(Iter) of
        none ->
            {false, Vis};
        {_K, V, Next} ->
            case has_obj_id(ObjId, V, Ctx, Vis) of
                {true, Vis1} -> {true, Vis1};
                {false, Vis1} -> has_obj_id_map(ObjId, Next, Ctx, Vis1)
            end
    end.

-spec run_constructor(
    pinchpi_struct:struct_map(),
    pinchpi_struct:struct_map(),
    [pinchpi_struct:struct_map()],
    pinchpi_context:ctx()
) -> {pinchpi_struct:struct_map(), pinchpi_context:ctx()}.
run_constructor(#{name := ClassName} = ClassDef, Obj, ArgNodes, Ctx) when
    ClassName =:= <<"ReflectionClass">> orelse
        ClassName =:= <<"ReflectionMethod">> orelse
        ClassName =:= <<"ReflectionProperty">>
->
    {EvalArgs, Ctx1} = pinchpi_func:eval_args(ArgNodes, Ctx),
    case EvalArgs of
        [{_, Target} | _] when is_binary(Target) ->
            Clean = string:trim(Target, leading, [$\\]),
            {_, Ctx2} = try_autoload(Clean, Ctx1),
            case pinchpi_context:get_class(Ctx2, Clean) of
                {ok, _} ->
                    run_std_constructor(ClassDef, Obj, ArgNodes, Ctx2);
                error ->
                    Msg = <<"Class \"", Clean/binary, "\" does not exist">>,
                    pinchpi_eval:throw_php_error(<<"ReflectionException">>, Msg, Ctx2)
            end;
        _ ->
            run_std_constructor(ClassDef, Obj, ArgNodes, Ctx1)
    end;
run_constructor(ClassDef, Obj, ArgNodes, Ctx) ->
    run_std_constructor(ClassDef, Obj, ArgNodes, Ctx).

run_std_constructor(#{name := ClassName}, Obj, ArgNodes, Ctx) ->
    case find_method_owner(ClassName, <<"__construct">>, Ctx) of
        {ok,
            #{
                '__struct__' := 'Elixir.PinchPi.AST.FunctionDef',
                params := Params,
                body := Body,
                visibility := Vis
            } = MethodDef,
            OwnerClass} ->
            PrevClass = pinchpi_context:get_current_class(Ctx),
            case check_visibility(Vis, OwnerClass, PrevClass, Ctx) of
                ok ->
                    {EvalArgs, Ctx1} = pinchpi_func:eval_args_for_params(
                        <<ClassName/binary, "::__construct">>, Params, ArgNodes, Ctx
                    ),
                    case pinchpi_func:first_throw(EvalArgs) of
                        {ok, Sig} ->
                            {Sig, Ctx1};
                        error ->
                            run_std_ctor_with_args(
                                ClassName, OwnerClass, Obj, MethodDef, Params, Body, EvalArgs, Ctx1
                            )
                    end;
                {error, VisStr} ->
                    Msg =
                        <<"Call to ", VisStr/binary, " ", OwnerClass/binary, "::__construct()",
                            (scope_suffix(PrevClass))/binary>>,
                    throw_obj_error(Msg, Ctx)
            end;
        error ->
            {Obj, Ctx}
    end.

run_checked_ctor(ClassName, OwnerClass, Obj, Params, Body, EvalArgs, Ctx) ->
    PlainArgs = [V || {_, V} <- EvalArgs],
    PrevCalled = erlang:put(pinchpi_called_class, ClassName),
    try
        with_current_method(
            <<OwnerClass/binary, "::__construct">>,
            fun() ->
                pinchpi_func:with_call_stack(
                    <<OwnerClass/binary, "->__construct">>,
                    pinchpi_eval:current_line(),
                    PlainArgs,
                    fun() -> invoke_ctor_body(OwnerClass, Obj, Params, Body, EvalArgs, Ctx) end
                )
            end
        )
    after
        erlang:put(pinchpi_called_class, PrevCalled)
    end.

run_std_ctor_with_args(ClassName, OwnerClass, Obj, MethodDef, Params, Body, EvalArgs, Ctx1) ->
    Ctx2 = promote_params(Params, EvalArgs, Obj, Ctx1),
    with_def_line(maps:get(line, MethodDef, undefined), fun() ->
        run_checked_ctor(ClassName, OwnerClass, Obj, Params, Body, EvalArgs, Ctx2)
    end).

with_def_line(DefLine, Fun) ->
    PrevDefL = erlang:put(pinchpi_def_line, DefLine),
    try
        Fun()
    after
        case PrevDefL of
            undefined -> erlang:erase(pinchpi_def_line);
            _ -> erlang:put(pinchpi_def_line, PrevDefL)
        end
    end.

invoke_ctor_body(ClassName, Obj, Params, Body, EvalArgs, Ctx) ->
    case run_prop_hook(ClassName, Obj, Params, Body, EvalArgs, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {_, Ctx1} -> {Obj, Ctx1}
    end.

-spec promote_params(
    [pinchpi_struct:struct_map()],
    [{binary() | undefined, term()}],
    pinchpi_struct:struct_map(),
    pinchpi_context:ctx()
) -> pinchpi_context:ctx().
promote_params(Params, EvalArgs, Obj, Ctx) ->
    PromotedNames = [
        maps:get(name, P)
     || P <- Params,
        maps:get(visibility, P) =/= undefined
    ],
    bind_promoted(PromotedNames, Params, EvalArgs, Obj, Ctx).

-spec bind_promoted(
    [binary()],
    [pinchpi_struct:struct_map()],
    [{binary() | undefined, term()}],
    pinchpi_struct:struct_map(),
    pinchpi_context:ctx()
) -> pinchpi_context:ctx().
bind_promoted([], _Params, _EvalArgs, _Obj, Ctx) ->
    Ctx;
bind_promoted(Names, Params, EvalArgs, Obj, Ctx) ->
    %% Resolve parameter values cleanly by evaluating defaults in a temp frame
    {Vals, Ctx1} = resolve_param_values(Params, EvalArgs, Ctx),
    lists:foldl(
        fun(Name, AccCtx) ->
            Val = maps:get(Name, Vals, undefined),
            {_, NextCtx} = set_prop(Obj, Name, Val, AccCtx),
            NextCtx
        end,
        Ctx1,
        Names
    ).

-spec resolve_param_values(
    [pinchpi_struct:struct_map()],
    [{binary() | undefined, term()}],
    pinchpi_context:ctx()
) -> {#{binary() => term()}, pinchpi_context:ctx()}.
resolve_param_values(Params, EvalArgs, Ctx) ->
    {Pos, Named} = lists:foldr(
        fun
            ({undefined, V}, {P, N}) -> {[V | P], N};
            ({K, V}, {P, N}) -> {P, N#{K => V}}
        end,
        {[], #{}},
        EvalArgs
    ),
    resolve_plist(Params, Pos, Named, #{}, Ctx).

-spec resolve_plist(
    [pinchpi_struct:struct_map()],
    [term()],
    #{binary() => term()},
    #{binary() => term()},
    pinchpi_context:ctx()
) -> {#{binary() => term()}, pinchpi_context:ctx()}.
resolve_plist([], _Pos, _Named, Acc, Ctx) ->
    {Acc, Ctx};
resolve_plist([#{name := Name, default := Def} | Rest], Pos, Named, Acc, Ctx) ->
    case maps:find(Name, Named) of
        {ok, V} ->
            resolve_plist(Rest, Pos, Named, Acc#{Name => V}, Ctx);
        error ->
            case Pos of
                [V | PosRest] ->
                    resolve_plist(Rest, PosRest, Named, Acc#{Name => V}, Ctx);
                [] when Def =/= undefined ->
                    {V, Ctx1} = pinchpi_eval:eval_expr(Def, Ctx),
                    resolve_plist(Rest, [], Named, Acc#{Name => V}, Ctx1);
                [] ->
                    resolve_plist(Rest, [], Named, Acc#{Name => undefined}, Ctx)
            end
    end.

-spec find_method(binary(), binary(), pinchpi_context:ctx()) ->
    {ok, pinchpi_struct:struct_map()} | error.
find_method(ClassName, MethodName, Ctx) ->
    case find_method_owner(ClassName, MethodName, Ctx) of
        {ok, FnDef, _Owner} -> {ok, FnDef};
        error -> error
    end.

find_method_owner(ClassName, MethodName, Ctx) ->
    Target = pinchpi_lib:ascii_lower(MethodName),
    case pinchpi_context:get_class(Ctx, ClassName) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.AST.ClassDef', extends := Parent} = Def} ->
            case lookup_method_in_def(Target, Def, Ctx) of
                {ok, FnDef} ->
                    {ok, FnDef, ClassName};
                error when Parent =/= undefined ->
                    find_method_owner(Parent, MethodName, Ctx);
                error ->
                    error
            end;
        _ ->
            error
    end.

lookup_method_in_def(Target, #{method_map := MethodMap, trait_uses := Traits}, Ctx) ->
    case maps:find(Target, MethodMap) of
        {ok, _} = Hit -> Hit;
        error -> find_in_traits(Traits, Target, Ctx)
    end;
lookup_method_in_def(Target, #{members := Members}, Ctx) ->
    find_in_members(Members, Target, Ctx);
lookup_method_in_def(_Target, _Def, _Ctx) ->
    error.

-spec index_class_members(pinchpi_struct:struct_map()) -> pinchpi_struct:struct_map().
index_class_members(#{members := Members} = Def) when is_list(Members) ->
    {PropMap, MethodMap, TraitsRev} = lists:foldl(
        fun
            (#{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N} = M, {PM, MM, Ts}) ->
                case maps:is_key(N, PM) of
                    true -> {PM, MM, Ts};
                    false -> {PM#{N => M}, MM, Ts}
                end;
            (#{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', name := N} = M, {PM, MM, Ts}) ->
                Low = pinchpi_lib:ascii_lower(N),
                case maps:is_key(Low, MM) of
                    true -> {PM, MM, Ts};
                    false -> {PM, MM#{Low => M}, Ts}
                end;
            (#{'__struct__' := 'Elixir.PinchPi.AST.TraitUse', traits := TList}, {PM, MM, Ts}) when
                is_list(TList)
            ->
                {PM, MM, lists:reverse(TList) ++ Ts};
            (_, Acc) ->
                Acc
        end,
        {#{}, #{}, []},
        Members
    ),
    Def#{
        prop_map => PropMap,
        method_map => MethodMap,
        trait_uses => lists:reverse(TraitsRev)
    };
index_class_members(Def) ->
    Def.

-spec invoke_fiber(
    binary(),
    term(),
    [{binary() | undefined, term()}],
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
invoke_fiber(
    <<"start">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref} = Obj,
    EvalArgs,
    Ctx0
) ->
    Ctx = pinchpi_context:io_op(promote_heap, Ctx0),
    PropMap = read_props(Ref, Ctx),
    case maps:get(<<"__state">>, PropMap, <<"init">>) of
        <<"init">> ->
            Cb = maps:get(<<"callback">>, PropMap, undefined),
            Parent = self(),
            {Pid, MonRef} = spawn_opt(
                fun() ->
                    erlang:put(pinchpi_fiber_parent, Parent),
                    erlang:put(pinchpi_current_fiber, Obj),
                    try pinchpi_func:invoke_callable(Cb, EvalArgs, Ctx) of
                        {{throw, ExcObj}, ErrCtx} ->
                            Parent ! {fiber_exception, self(), ExcObj, ErrCtx};
                        {Res, FiberCtx} ->
                            Parent ! {fiber_done, self(), Res, FiberCtx}
                    catch
                        _Class:Reason ->
                            Parent ! {fiber_crash, self(), Reason}
                    end
                end,
                [link, monitor]
            ),
            await_fiber(Pid, MonRef, Ref, Ctx);
        _ ->
            throw_fiber_error(<<"Cannot start a fiber that has already been started">>, Ctx)
    end;
invoke_fiber(
    <<"resume">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    EvalArgs,
    Ctx
) ->
    PropMap = read_props(Ref, Ctx),
    case maps:get(<<"__state">>, PropMap, <<"init">>) of
        <<"suspended">> ->
            Pid = maps:get(<<"__pid">>, PropMap),
            MonRef = maps:get(<<"__mon">>, PropMap),
            Val = first_arg_val(EvalArgs),
            Pid ! {fiber_resume, Val},
            await_fiber(Pid, MonRef, Ref, Ctx);
        _ ->
            throw_fiber_error(<<"Cannot resume a fiber that is not suspended">>, Ctx)
    end;
invoke_fiber(
    <<"throw">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    EvalArgs,
    Ctx
) ->
    PropMap = read_props(Ref, Ctx),
    case maps:get(<<"__state">>, PropMap, <<"init">>) of
        <<"suspended">> ->
            Pid = maps:get(<<"__pid">>, PropMap),
            MonRef = maps:get(<<"__mon">>, PropMap),
            ExcObj = first_arg_val(EvalArgs),
            Pid ! {fiber_throw, ExcObj},
            await_fiber(Pid, MonRef, Ref, Ctx);
        _ ->
            throw_fiber_error(<<"Cannot resume a fiber that is not suspended">>, Ctx)
    end;
invoke_fiber(
    <<"isTerminated">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    _Args,
    Ctx
) ->
    {maps:get(<<"__state">>, read_props(Ref, Ctx), <<"init">>) =:= <<"terminated">>, Ctx};
invoke_fiber(
    <<"isSuspended">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    _Args,
    Ctx
) ->
    {maps:get(<<"__state">>, read_props(Ref, Ctx), <<"init">>) =:= <<"suspended">>, Ctx};
invoke_fiber(
    <<"isStarted">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    _Args,
    Ctx
) ->
    {maps:get(<<"__state">>, read_props(Ref, Ctx), <<"init">>) =/= <<"init">>, Ctx};
invoke_fiber(
    <<"getReturn">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    _Args,
    Ctx
) ->
    PropMap = read_props(Ref, Ctx),
    case maps:get(<<"__state">>, PropMap, <<"init">>) of
        <<"terminated">> -> {maps:get(<<"__ret">>, PropMap, undefined), Ctx};
        _ -> throw_fiber_error(<<"Cannot get fiber return value: The fiber has not returned">>, Ctx)
    end;
invoke_fiber(_, _, _, Ctx) ->
    {undefined, Ctx}.

-spec await_fiber(pid(), reference(), pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
await_fiber(Pid, MonRef, Ref, Ctx) ->
    receive
        {fiber_suspend, Pid, Val, _FiberCtx} ->
            Props1 = (read_props(Ref, Ctx))#{
                <<"__pid">> => Pid, <<"__mon">> => MonRef, <<"__state">> => <<"suspended">>
            },
            ok = pinchpi_context:write_heap(Ctx, Ref, Props1),
            {Val, Ctx};
        {fiber_done, Pid, RetVal, _FiberCtx} ->
            erlang:demonitor(MonRef, [flush]),
            Props1 = (read_props(Ref, Ctx))#{
                <<"__state">> => <<"terminated">>, <<"__ret">> => RetVal
            },
            ok = pinchpi_context:write_heap(Ctx, Ref, Props1),
            {undefined, Ctx};
        {fiber_exception, Pid, ExcObj, _ErrCtx} ->
            erlang:demonitor(MonRef, [flush]),
            Props1 = (read_props(Ref, Ctx))#{<<"__state">> => <<"terminated">>},
            ok = pinchpi_context:write_heap(Ctx, Ref, Props1),
            {{throw, ExcObj}, Ctx};
        {fiber_crash, Pid, Reason} ->
            erlang:demonitor(MonRef, [flush]),
            Props1 = (read_props(Ref, Ctx))#{<<"__state">> => <<"terminated">>},
            ok = pinchpi_context:write_heap(Ctx, Ref, Props1),
            erlang:error(Reason);
        {'DOWN', MonRef, process, Pid, Reason} ->
            Props1 = (read_props(Ref, Ctx))#{<<"__state">> => <<"terminated">>},
            ok = pinchpi_context:write_heap(Ctx, Ref, Props1),
            erlang:error(Reason)
    after 5000 ->
        {undefined, Ctx}
    end.

-spec throw_fiber_error(binary(), pinchpi_context:ctx()) ->
    {{throw, term()}, pinchpi_context:ctx()}.
throw_fiber_error(Msg, Ctx) ->
    MsgNode = pinchpi_struct:ast(literal, #{value => Msg, kind => string, line => 1}),
    ArgNode = pinchpi_struct:ast(arg, #{value => MsgNode, line => 1}),
    {ExcObj, Ctx1} = new_instance(<<"FiberError">>, [ArgNode], Ctx),
    {{throw, ExcObj}, Ctx1}.

-spec invoke_weakmap(
    binary(),
    term(),
    [{binary() | undefined, term()}],
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
invoke_weakmap(
    <<"offsetSet">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    [{_, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', id := ObjId}}, {_, Val} | _],
    Ctx
) ->
    Props = read_props(Ref, Ctx),
    Entries = maps:get(<<"__wm">>, Props, #{}),
    ok = pinchpi_context:write_heap(Ctx, Ref, Props#{<<"__wm">> => Entries#{ObjId => Val}}),
    {undefined, Ctx};
invoke_weakmap(
    <<"offsetGet">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    [{_, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', id := ObjId}} | _],
    Ctx
) ->
    Entries = maps:get(<<"__wm">>, read_props(Ref, Ctx), #{}),
    {maps:get(ObjId, Entries, undefined), Ctx};
invoke_weakmap(
    <<"offsetExists">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    [{_, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', id := ObjId}} | _],
    Ctx
) ->
    Entries = maps:get(<<"__wm">>, read_props(Ref, Ctx), #{}),
    {maps:is_key(ObjId, Entries), Ctx};
invoke_weakmap(
    <<"offsetUnset">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    [{_, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', id := ObjId}} | _],
    Ctx
) ->
    Props = read_props(Ref, Ctx),
    Entries = maps:get(<<"__wm">>, Props, #{}),
    ok = pinchpi_context:write_heap(Ctx, Ref, Props#{<<"__wm">> => maps:remove(ObjId, Entries)}),
    {undefined, Ctx};
invoke_weakmap(
    <<"count">>,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref},
    _Args,
    Ctx
) ->
    Entries = maps:get(<<"__wm">>, read_props(Ref, Ctx), #{}),
    {maps:size(Entries), Ctx};
invoke_weakmap(_, _, _, Ctx) ->
    {undefined, Ctx}.

-spec first_arg_val([{binary() | undefined, term()}]) -> term().
first_arg_val([{_, V} | _]) -> V;
first_arg_val([]) -> undefined.

-spec find_in_members([pinchpi_struct:struct_map()], binary(), pinchpi_context:ctx()) ->
    {ok, pinchpi_struct:struct_map()} | error.
find_in_members([], _Target, _Ctx) ->
    error;
find_in_members(
    [#{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', name := Name} = M | Rest],
    Target,
    Ctx
) ->
    case string:lowercase(Name) =:= Target of
        true -> {ok, M};
        false -> find_in_members(Rest, Target, Ctx)
    end;
find_in_members(
    [#{'__struct__' := 'Elixir.PinchPi.AST.TraitUse', traits := Traits} | Rest], Target, Ctx
) ->
    case find_in_traits(Traits, Target, Ctx) of
        {ok, _} = Hit -> Hit;
        error -> find_in_members(Rest, Target, Ctx)
    end;
find_in_members([_ | Rest], Target, Ctx) ->
    find_in_members(Rest, Target, Ctx).

-spec find_in_traits([binary()], binary(), pinchpi_context:ctx()) ->
    {ok, pinchpi_struct:struct_map()} | error.
find_in_traits([], _Target, _Ctx) ->
    error;
find_in_traits([TraitName | Rest], Target, Ctx) ->
    case pinchpi_context:get_class(Ctx, TraitName) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.AST.TraitDef', members := Members}} ->
            case find_in_members(Members, Target, Ctx) of
                {ok, _} = Hit -> Hit;
                error -> find_in_traits(Rest, Target, Ctx)
            end;
        _ ->
            find_in_traits(Rest, Target, Ctx)
    end.

-spec resolve_enum_case(binary(), binary(), [pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {pinchpi_struct:struct_map(), pinchpi_context:ctx()}.
resolve_enum_case(EnumName, CaseName, [], _Ctx) ->
    erlang:error({undefined_enum_case, EnumName, CaseName});
resolve_enum_case(
    EnumName,
    CaseName,
    [#{'__struct__' := 'Elixir.PinchPi.AST.EnumCase', name := CaseName, value := ValExpr} | _],
    Ctx
) ->
    {Val, Ctx1} = eval_opt_expr(ValExpr, Ctx),
    Obj = pinchpi_struct:runtime(object, #{
        class => EnumName,
        properties => #{<<"name">> => CaseName, <<"value">> => Val},
        id => 0
    }),
    {Obj, Ctx1};
resolve_enum_case(EnumName, CaseName, [_ | Rest], Ctx) ->
    resolve_enum_case(EnumName, CaseName, Rest, Ctx).

-spec is_subclass_or_impl(binary(), binary(), pinchpi_context:ctx()) -> boolean().
is_subclass_or_impl(ClassName, Target, Ctx) ->
    LowerTarget = pinchpi_lib:ascii_lower(string:trim(Target, leading, [$\\])),
    CleanClass = pinchpi_lib:ascii_lower(string:trim(ClassName, leading, [$\\])),
    case CleanClass =:= LowerTarget of
        true ->
            true;
        false ->
            case pinchpi_context:get_class(Ctx, ClassName) of
                {ok, #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef', extends := Exts}} when
                    is_list(Exts)
                ->
                    lists:any(fun(E) -> is_subclass_or_impl(E, Target, Ctx) end, Exts);
                {ok, #{extends := Parent, implements := Impls}} ->
                    lists:any(fun(I) -> is_subclass_or_impl(I, Target, Ctx) end, Impls) orelse
                        (Parent =/= undefined andalso is_subclass_or_impl(Parent, Target, Ctx));
                _ ->
                    false
            end
    end.

-spec read_props(pinchpi_struct:struct_map() | map(), pinchpi_context:ctx()) -> map().
read_props(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, M} -> M;
        error -> #{}
    end;
read_props(M, _Ctx) when is_map(M) ->
    M.

-spec init_hierarchy_props(pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    {map(), pinchpi_context:ctx()}.
init_hierarchy_props(#{name := CanonName, members := Members} = ClassDef, Ctx) ->
    {ParentProps, Ctx0} =
        case maps:get(extends, ClassDef, undefined) of
            Parent when is_binary(Parent) ->
                case pinchpi_context:get_class(Ctx, Parent) of
                    {ok, ParentDef} -> init_hierarchy_props(ParentDef, Ctx);
                    error -> {#{}, Ctx}
                end;
            _ ->
                {#{}, Ctx}
        end,
    init_prop_defaults(Members, CanonName, ParentProps, Ctx0).

-spec init_prop_defaults(
    [pinchpi_struct:struct_map()], binary(), map(), pinchpi_context:ctx()
) -> {map(), pinchpi_context:ctx()}.
init_prop_defaults([], _OwnerCls, Acc, Ctx) ->
    {Acc, Ctx};
init_prop_defaults(
    [#{'__struct__' := 'Elixir.PinchPi.AST.PropDef', static := true} | Rest],
    OwnerCls,
    Acc,
    Ctx
) ->
    init_prop_defaults(Rest, OwnerCls, Acc, Ctx);
init_prop_defaults(
    [
        #{
            '__struct__' := 'Elixir.PinchPi.AST.PropDef',
            name := Name,
            default := Def,
            visibility := Vis
        }
        | Rest
    ],
    OwnerCls,
    Acc,
    Ctx
) ->
    PrevCls = pinchpi_context:get_current_class(Ctx),
    Ctx0 = pinchpi_context:set_current_class(Ctx, OwnerCls),
    {Val, Ctx1} = eval_opt_expr(Def, Ctx0),
    Ctx2 = pinchpi_context:set_current_class(Ctx1, PrevCls),
    Key =
        case Vis of
            private -> priv_prop_key(OwnerCls, Name);
            _ -> Name
        end,
    init_prop_defaults(Rest, OwnerCls, Acc#{Key => Val}, Ctx2);
init_prop_defaults([_ | Rest], OwnerCls, Acc, Ctx) ->
    init_prop_defaults(Rest, OwnerCls, Acc, Ctx).

-spec priv_prop_key(binary(), binary()) -> binary().
priv_prop_key(OwnerCls, Name) ->
    <<"__priv:", OwnerCls/binary, ":", Name/binary>>.

-spec find_prop_value(binary(), map(), pinchpi_context:ctx()) -> {ok, term()} | error.
find_prop_value(Prop, PropMap, Ctx) ->
    case pinchpi_context:get_current_class(Ctx) of
        CurCls when is_binary(CurCls) ->
            case maps:find(priv_prop_key(CurCls, Prop), PropMap) of
                {ok, _} = Hit -> Hit;
                error -> maps:find(Prop, PropMap)
            end;
        undefined ->
            maps:find(Prop, PropMap)
    end.

-spec resolve_write_prop_key(binary(), binary(), map(), pinchpi_context:ctx()) -> binary().
resolve_write_prop_key(ObjCls, Prop, PropMap, Ctx) ->
    case pinchpi_context:get_current_class(Ctx) of
        CurCls when is_binary(CurCls) ->
            PrivKey = priv_prop_key(CurCls, Prop),
            case maps:is_key(PrivKey, PropMap) of
                true ->
                    PrivKey;
                false ->
                    case
                        is_subclass_or_impl(ObjCls, CurCls, Ctx) andalso
                            find_prop_def_owner(CurCls, Prop, Ctx)
                    of
                        {ok, CurCls, #{visibility := private}} -> PrivKey;
                        _ -> Prop
                    end
            end;
        undefined ->
            Prop
    end.

-spec object_to_php_array(pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    pinchpi_array:php_array().
object_to_php_array(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls, properties := Props}, Ctx
) ->
    PropMap = read_props(Props, Ctx),
    VisMap = collect_prop_vis_map(Cls, Ctx),
    Order = collect_prop_order(Cls, Ctx),
    OrderMap = maps:from_list(lists:zip(Order, lists:seq(1, length(Order)))),
    Raw = [
        {maps:get(K, OrderMap, 1000000), format_cast_prop_key(K, VisMap), deref_prop_val(V, Ctx)}
     || {K, V} <- maps:to_list(PropMap),
        is_cast_visible_key(K)
    ],
    build_ordered_prop_array(Raw).

-spec get_object_vars(pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    pinchpi_array:php_array().
get_object_vars(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls, properties := Props}, Ctx
) ->
    PropMap = read_props(Props, Ctx),
    VisMap = collect_prop_vis_map(Cls, Ctx),
    Order = collect_prop_order(Cls, Ctx),
    OrderMap = maps:from_list(lists:zip(Order, lists:seq(1, length(Order)))),
    CurCls = pinchpi_context:get_current_class(Ctx),
    Raw = [
        {maps:get(K, OrderMap, 1000000), unmangle_prop_key(K), deref_prop_val(V, Ctx)}
     || {K, V} <- maps:to_list(PropMap),
        is_cast_visible_key(K),
        is_prop_accessible(K, Cls, CurCls, VisMap, Ctx)
    ],
    build_ordered_prop_array(Raw).

build_ordered_prop_array(Raw) ->
    Sorted = lists:sort(fun({O1, K1, _}, {O2, K2, _}) -> {O1, K1} =< {O2, K2} end, Raw),
    lists:foldl(
        fun({_, K, V}, Arr) -> pinchpi_array:put(Arr, K, V) end,
        pinchpi_array:new(),
        Sorted
    ).

unmangle_prop_key(<<"__priv:", Rest/binary>>) ->
    case binary:split(Rest, <<":">>) of
        [_Owner, Name] -> Name;
        _ -> Rest
    end;
unmangle_prop_key(K) ->
    K.

is_prop_accessible(<<"__priv:", Rest/binary>>, _Cls, CurCls, _VisMap, _Ctx) ->
    case {CurCls, binary:split(Rest, <<":">>)} of
        {undefined, _} -> false;
        {C, [Owner, _]} -> pinchpi_lib:ascii_lower(C) =:= pinchpi_lib:ascii_lower(Owner);
        _ -> false
    end;
is_prop_accessible(K, Cls, CurCls, VisMap, Ctx) ->
    case maps:get(K, VisMap, public) of
        public ->
            true;
        protected ->
            CurCls =/= undefined andalso
                (pinchpi_lib:ascii_lower(CurCls) =:= pinchpi_lib:ascii_lower(Cls) orelse
                    is_subclass_or_impl(CurCls, Cls, Ctx) orelse
                    is_subclass_or_impl(Cls, CurCls, Ctx));
        private ->
            CurCls =/= undefined andalso
                pinchpi_lib:ascii_lower(CurCls) =:= pinchpi_lib:ascii_lower(Cls)
    end.

is_cast_visible_key(<<"__priv:", _/binary>>) -> true;
is_cast_visible_key(<<"__", _/binary>>) -> false;
is_cast_visible_key(_) -> true.

format_cast_prop_key(<<"__priv:", Rest/binary>>, _VisMap) ->
    case binary:split(Rest, <<":">>) of
        [Owner, Name] -> <<0, Owner/binary, 0, Name/binary>>;
        _ -> Rest
    end;
format_cast_prop_key(K, VisMap) ->
    case maps:get(K, VisMap, public) of
        protected -> <<0, "*", 0, K/binary>>;
        _ -> K
    end.

collect_prop_order(Cls, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, #{members := Ms} = Def} ->
            ParentOrder =
                case maps:get(extends, Def, undefined) of
                    P when is_binary(P) -> collect_prop_order(P, Ctx);
                    _ -> []
                end,
            Own = [
                case maps:get(visibility, M, public) of
                    private -> priv_prop_key(Cls, N);
                    _ -> N
                end
             || #{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N} = M <- Ms,
                not maps:get(static, M, false)
            ],
            ParentOrder ++ Own;
        error ->
            []
    end.

collect_prop_vis_map(Cls, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, #{members := Ms} = Def} ->
            ParentVis =
                case maps:get(extends, Def, undefined) of
                    P when is_binary(P) -> collect_prop_vis_map(P, Ctx);
                    _ -> #{}
                end,
            lists:foldl(
                fun
                    (#{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N} = M, Acc) ->
                        Acc#{N => maps:get(visibility, M, public)};
                    (_, Acc) ->
                        Acc
                end,
                ParentVis,
                Ms
            );
        error ->
            #{}
    end.

-spec build_trace() -> pinchpi_struct:struct_map().
build_trace() ->
    Stack =
        case erlang:get(pinchpi_call_stack) of
            L when is_list(L) -> L;
            _ -> []
        end,
    Frames = [
        pinchpi_array:from_map(#{
            <<"function">> => Fn, <<"line">> => Line, <<"file">> => <<"/eval">>
        })
     || {Fn, Line} <- Stack
    ],
    lists:foldl(fun(F, Acc) -> pinchpi_array:append(Acc, F) end, pinchpi_array:new(), Frames).

-spec eval_opt_expr(pinchpi_struct:struct_map() | undefined, pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_opt_expr(undefined, Ctx) -> {undefined, Ctx};
eval_opt_expr(Expr, Ctx) -> pinchpi_eval:eval_expr(Expr, Ctx).

-spec resolve_class_ref(binary(), pinchpi_context:ctx()) -> binary().
resolve_class_ref(Name, Ctx) ->
    case string:lowercase(Name) of
        <<"self">> ->
            cur_class_or(Name, Ctx);
        <<"static">> ->
            case erlang:get(pinchpi_called_class) of
                Called when is_binary(Called) -> Called;
                _ -> cur_class_or(Name, Ctx)
            end;
        <<"parent">> ->
            parent_of_current(Name, Ctx);
        _ ->
            Name
    end.

-spec cur_class_or(binary(), pinchpi_context:ctx()) -> binary().
cur_class_or(Fallback, Ctx) ->
    case pinchpi_context:get_current_class(Ctx) of
        undefined -> Fallback;
        Cls -> Cls
    end.

-spec parent_of_current(binary(), pinchpi_context:ctx()) -> binary().
parent_of_current(Fallback, Ctx) ->
    case pinchpi_context:get_current_class(Ctx) of
        undefined ->
            Fallback;
        Cls ->
            case pinchpi_context:get_class(Ctx, Cls) of
                {ok, #{extends := Parent}} when Parent =/= undefined -> Parent;
                _ -> Fallback
            end
    end.

-spec try_autoload(binary(), pinchpi_context:ctx()) -> {boolean(), pinchpi_context:ctx()}.
try_autoload(ClassName, Ctx) when is_binary(ClassName) ->
    CleanName = string:trim(ClassName, leading, [$\\]),
    case is_valid_autoload_name(CleanName) of
        false ->
            {false, Ctx};
        true ->
            try_autoload_valid(CleanName, Ctx)
    end.

is_valid_autoload_name(<<>>) ->
    false;
is_valid_autoload_name(Name) ->
    binary:match(Name, [<<"/">>, <<".">>, <<0>>]) =:= nomatch.

try_autoload_valid(CleanName, Ctx) ->
    case pinchpi_context:get_class(Ctx, CleanName) of
        {ok, _} ->
            {true, Ctx};
        error ->
            Loaders =
                case erlang:get(pinchpi_autoloaders) of
                    L when is_list(L) -> L;
                    _ -> []
                end,
            Active =
                case erlang:get(pinchpi_autoloading) of
                    M when is_map(M) -> M;
                    _ -> #{}
                end,
            Low = string:lowercase(CleanName),
            case Loaders =/= [] andalso (not maps:is_key(Low, Active)) of
                true ->
                    erlang:put(pinchpi_autoloading, Active#{Low => true}),
                    try
                        run_autoloaders(Loaders, CleanName, Ctx)
                    after
                        CurActive =
                            case erlang:get(pinchpi_autoloading) of
                                M2 when is_map(M2) -> maps:remove(Low, M2);
                                _ -> #{}
                            end,
                        erlang:put(pinchpi_autoloading, CurActive)
                    end;
                false ->
                    {false, Ctx}
            end
    end.

run_autoloaders([], _ClassName, Ctx) ->
    {false, Ctx};
run_autoloaders([Cb | Rest], ClassName, Ctx) ->
    {_Res, Ctx1} = pinchpi_func:with_internal_call(fun() ->
        pinchpi_func:invoke_callable(Cb, [{undefined, ClassName}], Ctx)
    end),
    case pinchpi_context:get_class(Ctx1, ClassName) of
        {ok, _} -> {true, Ctx1};
        error -> run_autoloaders(Rest, ClassName, Ctx1)
    end.

with_current_method(FullName, Fun) ->
    Prev = erlang:put(pinchpi_current_method, FullName),
    try
        Fun()
    after
        case Prev of
            undefined -> erlang:erase(pinchpi_current_method);
            _ -> erlang:put(pinchpi_current_method, Prev)
        end
    end.

-spec validate_class_inheritance(binary(), pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    ok | {fatal, binary(), pos_integer()}.
validate_class_inheritance(ClassName, ClassDef, Ctx) ->
    Members = maps:get(members, ClassDef, []),
    ClsLine = maps:get(line, ClassDef, 1),
    Parent = maps:get(extends, ClassDef, undefined),
    Ifaces = collect_all_ifaces(ClassDef, Ctx),
    IsAbs = maps:get(is_abstract, ClassDef, false),
    Checks = [
        fun() -> check_dup_consts(ClassName, Members, #{}) end,
        fun() -> check_prop_overrides(ClassName, ClsLine, Members, Parent, Ctx) end,
        fun() -> check_method_overrides(ClassName, Members, Parent, Ctx) end,
        fun() -> check_const_overrides(ClassName, ClsLine, Members, Parent, Ctx) end,
        fun() -> check_iface_method_vis(ClassName, Members, Ifaces, Ctx) end,
        fun() -> check_traversable(ClassName, ClsLine, ClassDef, Ctx) end,
        fun() -> check_datetime_interface(ClassName, ClsLine, ClassDef, Ctx) end,
        fun() -> check_unimplemented_abstracts(IsAbs, ClassName, ClsLine, ClassDef, Ctx) end
    ],
    run_checks(Checks).

run_checks([]) ->
    ok;
run_checks([F | Rest]) ->
    case F() of
        ok -> run_checks(Rest);
        Err -> Err
    end.

resolve_private_dispatch_class(ClassName, MethodName, Ctx) ->
    case pinchpi_context:get_current_class(Ctx) of
        CurCls when is_binary(CurCls) ->
            case pinchpi_context:get_class(Ctx, CurCls) of
                {ok, #{members := Members}} ->
                    Low = string:lowercase(MethodName),
                    HasPriv = lists:any(
                        fun
                            (
                                #{
                                    '__struct__' := 'Elixir.PinchPi.AST.FunctionDef',
                                    name := N,
                                    visibility := private
                                }
                            ) ->
                                string:lowercase(N) =:= Low;
                            (_) ->
                                false
                        end,
                        Members
                    ),
                    case HasPriv of
                        true -> CurCls;
                        false -> ClassName
                    end;
                _ ->
                    ClassName
            end;
        _ ->
            ClassName
    end.

check_dup_consts(_Cls, [], _Seen) ->
    ok;
check_dup_consts(
    Cls,
    [#{'__struct__' := 'Elixir.PinchPi.AST.ConstDef', name := N, line := L} | Rest],
    Seen
) ->
    case maps:is_key(N, Seen) of
        true ->
            {fatal, <<"Cannot redefine class constant ", Cls/binary, "::", N/binary>>, L};
        false ->
            check_dup_consts(Cls, Rest, Seen#{N => true})
    end;
check_dup_consts(Cls, [_ | Rest], Seen) ->
    check_dup_consts(Cls, Rest, Seen).

check_const_overrides(_Cls, _ClsLine, _Members, undefined, _Ctx) ->
    ok;
check_const_overrides(Cls, ClsLine, Members, Parent, Ctx) ->
    Consts = [M || #{'__struct__' := 'Elixir.PinchPi.AST.ConstDef'} = M <- Members],
    check_each_const_override(Cls, ClsLine, Consts, Parent, Ctx).

check_each_const_override(_Cls, _ClsLine, [], _Parent, _Ctx) ->
    ok;
check_each_const_override(Cls, ClsLine, [C | Rest], Parent, Ctx) ->
    CName = maps:get(name, C),
    case find_non_priv_const(Parent, CName, Ctx) of
        {ok, AncC, AncCls} ->
            Vis = maps:get(visibility, C, public),
            AncVis = maps:get(visibility, AncC, public),
            case check_const_vis_rule(Cls, CName, ClsLine, Vis, AncCls, AncVis) of
                ok -> check_each_const_override(Cls, ClsLine, Rest, Parent, Ctx);
                Err -> Err
            end;
        error ->
            check_each_const_override(Cls, ClsLine, Rest, Parent, Ctx)
    end.

check_const_vis_rule(Cls, CName, Line, Vis, AncCls, public) when Vis =/= public ->
    {fatal,
        <<"Access level to ", Cls/binary, "::", CName/binary, " must be public (as in class ",
            AncCls/binary, ")">>,
        Line};
check_const_vis_rule(Cls, CName, Line, private, AncCls, protected) ->
    {fatal,
        <<"Access level to ", Cls/binary, "::", CName/binary, " must be protected (as in class ",
            AncCls/binary, ") or weaker">>,
        Line};
check_const_vis_rule(_Cls, _CName, _Line, _Vis, _AncCls, _AncVis) ->
    ok.

check_datetime_interface(_ClassName, ClsLine, ClassDef, Ctx) ->
    Ifaces = collect_all_ifaces(ClassDef, Ctx),
    case lists:member(<<"DateTimeInterface">>, Ifaces) of
        true ->
            Parent = maps:get(extends, ClassDef, undefined),
            IsBuiltInDt =
                Parent =/= undefined andalso
                    (is_subclass_or_impl(Parent, <<"DateTime">>, Ctx) orelse
                        is_subclass_or_impl(Parent, <<"DateTimeImmutable">>, Ctx)),
            case IsBuiltInDt of
                true ->
                    ok;
                false ->
                    {fatal, <<"DateTimeInterface can't be implemented by user classes">>, ClsLine}
            end;
        false ->
            ok
    end.

check_traversable(Cls, ClsLine, Def, Ctx) ->
    Ifaces = [string:lowercase(I) || I <- maps:get(implements, Def, [])],
    HasTrav = lists:member(<<"traversable">>, Ifaces),
    HasIter =
        is_subclass_or_impl(Cls, <<"Iterator">>, Ctx) orelse
            is_subclass_or_impl(Cls, <<"IteratorAggregate">>, Ctx) orelse
            lists:member(<<"iterator">>, Ifaces) orelse
            lists:member(<<"iteratoraggregate">>, Ifaces),
    case HasTrav andalso (not HasIter) of
        true ->
            {fatal,
                <<"Class ", Cls/binary, " must implement interface Traversable as part of either ",
                    "Iterator or IteratorAggregate">>,
                ClsLine};
        false ->
            ok
    end.

check_unimplemented_abstracts(true, _Cls, _ClsLine, _Def, _Ctx) ->
    ok;
check_unimplemented_abstracts(false, Cls, ClsLine, Def, Ctx) ->
    Concrete = collect_concrete_methods(Def, Ctx, #{}),
    Req = collect_required_methods(Def, Ctx, []),
    Missing = [
        {Owner, MName}
     || {Owner, MName} <- Req,
        not maps:is_key(string:lowercase(MName), Concrete)
    ],
    case Missing of
        [] ->
            ok;
        [{FirstOwner, FirstM} | _] ->
            Count = length(Missing),
            S =
                case Count of
                    1 -> <<>>;
                    _ -> <<"s">>
                end,
            CountBin = integer_to_binary(Count),
            Msg =
                <<"Class ", Cls/binary, " contains ", CountBin/binary, " abstract method", S/binary,
                    " and must therefore be declared abstract or implement the remaining method (",
                    FirstOwner/binary, "::", FirstM/binary, ")">>,
            {fatal, Msg, ClsLine}
    end.

collect_concrete_methods(Def, Ctx, Acc) ->
    Ms = maps:get(members, Def, []),
    Acc1 = lists:foldl(
        fun
            (#{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', name := N, body := B}, M) when
                B =/= undefined
            ->
                M#{string:lowercase(N) => true};
            (_, M) ->
                M
        end,
        Acc,
        Ms
    ),
    case maps:get(extends, Def, undefined) of
        P when is_binary(P) ->
            case pinchpi_context:get_class(Ctx, P) of
                {ok, PDef} -> collect_concrete_methods(PDef, Ctx, Acc1);
                error -> Acc1
            end;
        _ ->
            Acc1
    end.

collect_required_methods(Def, Ctx, Acc) ->
    Ifaces = maps:get(implements, Def, []),
    Acc1 = lists:foldl(
        fun(Iface, A) -> collect_iface_methods(Iface, Ctx, A) end,
        Acc,
        Ifaces
    ),
    case maps:get(extends, Def, undefined) of
        P when is_binary(P) ->
            case pinchpi_context:get_class(Ctx, P) of
                {ok,
                    #{
                        '__struct__' := 'Elixir.PinchPi.AST.ClassDef',
                        name := PName,
                        members := PMs
                    } = PDef} ->
                    Abs = [
                        {PName, N}
                     || #{
                            '__struct__' := 'Elixir.PinchPi.AST.FunctionDef',
                            name := N,
                            body := undefined
                        } <-
                            PMs
                    ],
                    collect_required_methods(PDef, Ctx, Acc1 ++ Abs);
                _ ->
                    Acc1
            end;
        _ ->
            Acc1
    end.

collect_iface_methods(Iface, Ctx, Acc) ->
    case pinchpi_context:get_class(Ctx, Iface) of
        {ok,
            #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef', name := Canon, members := Ms} =
                IDef} ->
            Own = [
                {Canon, N}
             || #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', name := N} <- Ms
            ],
            Ext =
                case maps:get(extends, IDef, []) of
                    L when is_list(L) -> L;
                    P when is_binary(P) -> [P];
                    _ -> []
                end,
            lists:foldl(fun(E, A) -> collect_iface_methods(E, Ctx, A) end, Acc ++ Own, Ext);
        _ ->
            Acc
    end.

check_prop_overrides(_Cls, _ClsLine, _Members, undefined, _Ctx) ->
    ok;
check_prop_overrides(Cls, ClsLine, Members, Parent, Ctx) ->
    Props = [M || #{'__struct__' := 'Elixir.PinchPi.AST.PropDef'} = M <- Members],
    check_each_prop_override(Cls, ClsLine, Props, Parent, Ctx).

check_each_prop_override(_Cls, _ClsLine, [], _Parent, _Ctx) ->
    ok;
check_each_prop_override(Cls, ClsLine, [Prop | Rest], Parent, Ctx) ->
    case find_ancestor_prop(maps:get(name, Prop), Parent, Ctx) of
        {ok, AncCls, AncProp} ->
            case check_single_prop_override(Cls, ClsLine, Prop, AncCls, AncProp) of
                ok -> check_each_prop_override(Cls, ClsLine, Rest, Parent, Ctx);
                Err -> Err
            end;
        error ->
            check_each_prop_override(Cls, ClsLine, Rest, Parent, Ctx)
    end.

find_ancestor_prop(_Name, undefined, _Ctx) ->
    error;
find_ancestor_prop(Name, Cls, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok,
            #{
                '__struct__' := 'Elixir.PinchPi.AST.ClassDef', name := Canon, members := Ms
            } = Def} ->
            case
                [
                    M
                 || #{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N} = M <- Ms, N =:= Name
                ]
            of
                [Prop | _] -> {ok, Canon, Prop};
                [] -> find_ancestor_prop(Name, maps:get(extends, Def, undefined), Ctx)
            end;
        _ ->
            error
    end.

check_single_prop_override(Cls, ClsLine, Prop, AncCls, AncProp) ->
    PName = maps:get(name, Prop),
    Vis = maps:get(visibility, Prop, public),
    IsStat = maps:get(static, Prop, false),
    AncVis = maps:get(visibility, AncProp, public),
    AncStat = maps:get(static, AncProp, false),
    check_prop_rules(Cls, PName, ClsLine, Vis, IsStat, AncCls, AncVis, AncStat).

check_prop_rules(_Cls, _PName, _Line, _Vis, _IsStat, _AncCls, private, _AncStat) ->
    ok;
check_prop_rules(Cls, PName, Line, _Vis, false, AncCls, _AncVis, true) ->
    {fatal,
        <<"Cannot redeclare static ", AncCls/binary, "::$", PName/binary, " as non static ",
            Cls/binary, "::$", PName/binary>>,
        Line};
check_prop_rules(Cls, PName, Line, _Vis, true, AncCls, _AncVis, false) ->
    {fatal,
        <<"Cannot redeclare non static ", AncCls/binary, "::$", PName/binary, " as static ",
            Cls/binary, "::$", PName/binary>>,
        Line};
check_prop_rules(Cls, PName, Line, Vis, _IsStat, AncCls, public, _AncStat) when
    Vis =/= public
->
    {fatal,
        <<"Access level to ", Cls/binary, "::$", PName/binary, " must be public (as in class ",
            AncCls/binary, ")">>,
        Line};
check_prop_rules(Cls, PName, Line, private, _IsStat, AncCls, protected, _AncStat) ->
    {fatal,
        <<"Access level to ", Cls/binary, "::$", PName/binary, " must be protected (as in class ",
            AncCls/binary, ") or weaker">>,
        Line};
check_prop_rules(_Cls, _PName, _Line, _Vis, _IsStat, _AncCls, _AncVis, _AncStat) ->
    ok.

check_method_overrides(_Cls, _Members, undefined, _Ctx) ->
    ok;
check_method_overrides(Cls, Members, Parent, Ctx) ->
    Methods = [M || #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef'} = M <- Members],
    check_each_method_override(Cls, Methods, Parent, Ctx).

check_each_method_override(_Cls, [], _Parent, _Ctx) ->
    ok;
check_each_method_override(Cls, [M | Rest], Parent, Ctx) ->
    case find_ancestor_method(maps:get(name, M), Parent, Ctx) of
        {ok, AncCls, AncM} ->
            case check_single_method_override(Cls, M, AncCls, AncM) of
                ok -> check_each_method_override(Cls, Rest, Parent, Ctx);
                Err -> Err
            end;
        error ->
            check_each_method_override(Cls, Rest, Parent, Ctx)
    end.

find_ancestor_method(_Name, undefined, _Ctx) ->
    error;
find_ancestor_method(Name, Cls, Ctx) ->
    Low = string:lowercase(Name),
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok,
            #{
                '__struct__' := 'Elixir.PinchPi.AST.ClassDef', name := Canon, members := Ms
            } = Def} ->
            case
                [
                    M
                 || #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', name := N} = M <- Ms,
                    string:lowercase(N) =:= Low
                ]
            of
                [M | _] -> {ok, Canon, M};
                [] -> find_ancestor_method(Name, maps:get(extends, Def, undefined), Ctx)
            end;
        _ ->
            error
    end.

check_single_method_override(Cls, M, AncCls, AncM) ->
    MName = maps:get(name, M),
    Line = maps:get(line, M, 1),
    Vis = maps:get(visibility, M, public),
    Stat = maps:get(static, M, false),
    AncName = maps:get(name, AncM),
    AncVis = maps:get(visibility, AncM, public),
    AncStat = maps:get(static, AncM, false),
    AncFinal = maps:get(is_final, AncM, false),
    IsCtor = string:lowercase(MName) =:= <<"__construct">>,
    case check_method_static_rule(Cls, MName, Line, Stat, AncCls, AncName, AncStat, AncVis) of
        ok ->
            case
                check_method_rules(Cls, MName, Line, Vis, AncCls, AncName, AncVis, AncFinal, IsCtor)
            of
                ok when not IsCtor andalso AncVis =/= private ->
                    check_sig_compat(Cls, M, AncCls, AncM, Line);
                ok ->
                    ok;
                Err ->
                    Err
            end;
        Err ->
            Err
    end.

check_method_static_rule(_Cls, _MName, _Line, _Stat, _AncCls, _AncName, _AncStat, private) ->
    ok;
check_method_static_rule(Cls, _MName, Line, false, AncCls, AncName, true, _AncVis) ->
    {fatal,
        <<"Cannot make static method ", AncCls/binary, "::", AncName/binary,
            "() non static in class ", Cls/binary>>,
        Line};
check_method_static_rule(Cls, _MName, Line, true, AncCls, AncName, false, _AncVis) ->
    {fatal,
        <<"Cannot make non static method ", AncCls/binary, "::", AncName/binary,
            "() static in class ", Cls/binary>>,
        Line};
check_method_static_rule(_Cls, _MName, _Line, _Stat, _AncCls, _AncName, _AncStat, _AncVis) ->
    ok.

check_sig_compat(Cls, M, AncCls, AncM, Line) ->
    Params = maps:get(params, M, []),
    AncParams = maps:get(params, AncM, []),
    {Req, Tot} = param_counts(Params),
    {AncReq, AncTot} = param_counts(AncParams),
    case Req =< AncReq andalso Tot >= AncTot of
        true ->
            ok;
        false ->
            MName = maps:get(name, M),
            AncName = maps:get(name, AncM),
            PStr = format_params_sig(Params),
            AncPStr = format_params_sig(AncParams),
            {fatal,
                <<"Declaration of ", Cls/binary, "::", MName/binary, "(", PStr/binary,
                    ") must be compatible with ", AncCls/binary, "::", AncName/binary, "(",
                    AncPStr/binary, ")">>,
                Line}
    end.

format_params_sig(Params) ->
    iolist_to_binary(lists:join(<<", ">>, [format_one_param(P) || P <- Params])).

format_one_param(P) ->
    Name = maps:get(name, P, <<>>),
    Prefix =
        case maps:get(by_ref, P, false) of
            true -> <<"&$">>;
            false -> <<"$">>
        end,
    Base = <<Prefix/binary, Name/binary>>,
    case maps:get(default, P, undefined) of
        undefined ->
            Base;
        #{'__struct__' := 'Elixir.PinchPi.AST.Literal', value := V} ->
            VBin = format_param_lit(V),
            <<Base/binary, " = ", VBin/binary>>;
        _ ->
            <<Base/binary, " = ...">>
    end.

format_param_lit(undefined) -> <<"null">>;
format_param_lit(true) -> <<"true">>;
format_param_lit(false) -> <<"false">>;
format_param_lit(V) when is_integer(V) -> integer_to_binary(V);
format_param_lit(V) when is_binary(V) -> <<"'", V/binary, "'">>;
format_param_lit(_) -> <<"...">>.

param_counts(Params) ->
    lists:foldl(
        fun(P, {Req, Tot}) ->
            HasDef = maps:get(default, P, undefined) =/= undefined,
            IsVar = maps:get(variadic, P, false),
            Tot1 =
                case IsVar of
                    true -> 1000000;
                    false -> Tot + 1
                end,
            Req1 =
                case HasDef orelse IsVar of
                    true -> Req;
                    false -> Req + 1
                end,
            {Req1, Tot1}
        end,
        {0, 0},
        Params
    ).

check_method_rules(_Cls, _MName, Line, _Vis, AncCls, AncName, AncVis, true, IsCtor) when
    AncVis =/= private orelse IsCtor
->
    {fatal, <<"Cannot override final method ", AncCls/binary, "::", AncName/binary, "()">>, Line};
check_method_rules(_Cls, _MName, _Line, _Vis, _AncCls, _AncName, private, _AncFinal, _IsCtor) ->
    ok;
check_method_rules(Cls, MName, Line, Vis, AncCls, _AncName, public, _AncFinal, _IsCtor) when
    Vis =/= public
->
    {fatal,
        <<"Access level to ", Cls/binary, "::", MName/binary, "() must be public (as in class ",
            AncCls/binary, ")">>,
        Line};
check_method_rules(Cls, MName, Line, private, AncCls, _AncName, protected, _AncFinal, _IsCtor) ->
    {fatal,
        <<"Access level to ", Cls/binary, "::", MName/binary, "() must be protected (as in class ",
            AncCls/binary, ") or weaker">>,
        Line};
check_method_rules(_Cls, _MName, _Line, _Vis, _AncCls, _AncName, _AncVis, _AncFinal, _IsCtor) ->
    ok.

check_iface_method_vis(_Cls, _Members, [], _Ctx) ->
    ok;
check_iface_method_vis(Cls, Members, [Iface | Rest], Ctx) ->
    case check_one_iface_vis(Cls, Members, Iface, Ctx) of
        ok -> check_iface_method_vis(Cls, Members, Rest, Ctx);
        Err -> Err
    end.

collect_all_ifaces(Def, Ctx) ->
    Own = maps:get(implements, Def, []),
    ParentIfaces =
        case maps:get(extends, Def, undefined) of
            P when is_binary(P) ->
                case pinchpi_context:get_class(Ctx, P) of
                    {ok, PDef} -> collect_all_ifaces(PDef, Ctx);
                    error -> []
                end;
            _ ->
                []
        end,
    expand_iface_parents(Own ++ ParentIfaces, Ctx, []).

expand_iface_parents([], _Ctx, Acc) ->
    lists:reverse(Acc);
expand_iface_parents([Iface | Rest], Ctx, Acc) ->
    case pinchpi_context:get_class(Ctx, Iface) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef', extends := Exts}} when
            is_list(Exts)
        ->
            expand_iface_parents(Exts ++ Rest, Ctx, [Iface | Acc]);
        _ ->
            expand_iface_parents(Rest, Ctx, [Iface | Acc])
    end.

check_one_iface_vis(Cls, Members, Iface, Ctx) ->
    case pinchpi_context:get_class(Ctx, Iface) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef', name := Canon, members := IMs}} ->
            IMap =
                #{
                    string:lowercase(maps:get(name, M)) => M
                 || #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef'} = M <- IMs
                },
            check_iface_member_list(Cls, Members, Canon, IMap);
        _ ->
            ok
    end.

check_iface_member_list(_Cls, [], _Canon, _IMap) ->
    ok;
check_iface_member_list(
    Cls,
    [
        #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', name := N, visibility := V, line := L} =
            M
        | Rest
    ],
    Canon,
    IMap
) ->
    case maps:find(string:lowercase(N), IMap) of
        {ok, _IM} when V =/= public ->
            {fatal,
                <<"Access level to ", Cls/binary, "::", N/binary,
                    "() must be public (as in interface ", Canon/binary, ")">>,
                L};
        {ok, IM} ->
            case check_sig_compat(Cls, M, Canon, IM, L) of
                ok -> check_iface_member_list(Cls, Rest, Canon, IMap);
                Err -> Err
            end;
        error ->
            check_iface_member_list(Cls, Rest, Canon, IMap)
    end;
check_iface_member_list(Cls, [_ | Rest], Canon, IMap) ->
    check_iface_member_list(Cls, Rest, Canon, IMap).
