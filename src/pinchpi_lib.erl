-module(pinchpi_lib).

-export([call/3, has_builtin/1]).

-spec call(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
call(Name, Args, Ctx) when is_binary(Name) ->
    Lower = string:lowercase(Name),
    dispatch_chain(Lower, Args, Ctx).

-spec dispatch_chain(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch_chain(Name, Args, Ctx) ->
    case dispatch_ctx(Name, Args, Ctx) of
        {ok, _, _} = Hit -> Hit;
        error -> dispatch_stateless(Name, Args, Ctx)
    end.

-spec dispatch_stateless(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch_stateless(Name, Args, Ctx) ->
    case
        try_stateless(
            [
                fun pinchpi_lib_string:dispatch/2,
                fun pinchpi_lib_math:dispatch/2,
                fun pinchpi_lib_misc:dispatch/2
            ],
            Name,
            Args
        )
    of
        {ok, Res} -> {ok, Res, Ctx};
        error -> pinchpi_lib_array:dispatch(Name, Args, Ctx)
    end.

-spec try_stateless([fun((binary(), [term()]) -> {ok, term()} | error)], binary(), [term()]) ->
    {ok, term()} | error.
try_stateless([], _Name, _Args) ->
    error;
try_stateless([Fun | Rest], Name, Args) ->
    case Fun(Name, Args) of
        {ok, _} = Hit -> Hit;
        error -> try_stateless(Rest, Name, Args)
    end.

-spec dispatch_ctx(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch_ctx(<<"var_dump">>, Args, Ctx) ->
    pinchpi_lib_misc:var_dump(Args, Ctx);
dispatch_ctx(<<"ob_start">>, _, Ctx) ->
    Stack =
        case erlang:get(pinchpi_ob_stack) of
            L when is_list(L) -> L;
            _ -> []
        end,
    erlang:put(pinchpi_ob_stack, [pinchpi_context:get_output(Ctx) | Stack]),
    {ok, true, pinchpi_context:set_output(Ctx, <<>>)};
dispatch_ctx(<<"ob_get_clean">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [Prev | Rest] ->
            Cur = pinchpi_context:get_output(Ctx),
            erlang:put(pinchpi_ob_stack, Rest),
            {ok, Cur, pinchpi_context:set_output(Ctx, Prev)};
        _ ->
            {ok, false, Ctx}
    end;
dispatch_ctx(<<"ob_get_contents">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [_ | _] -> {ok, pinchpi_context:get_output(Ctx), Ctx};
        _ -> {ok, false, Ctx}
    end;
dispatch_ctx(<<"ob_end_clean">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [Prev | Rest] ->
            erlang:put(pinchpi_ob_stack, Rest),
            {ok, true, pinchpi_context:set_output(Ctx, Prev)};
        _ ->
            {ok, false, Ctx}
    end;
dispatch_ctx(<<"ob_get_level">>, _, Ctx) ->
    Lvl =
        case erlang:get(pinchpi_ob_stack) of
            L when is_list(L) -> length(L);
            _ -> 0
        end,
    {ok, Lvl, Ctx};
dispatch_ctx(<<"print_r">>, [Val], Ctx) ->
    Out = pinchpi_lib_misc:format_print_r(Val, 0),
    {ok, true, pinchpi_context:write_output(Ctx, Out)};
dispatch_ctx(<<"print_r">>, [Val, Ret], Ctx) ->
    Out = pinchpi_lib_misc:format_print_r(Val, 0),
    case to_bool(Ret) of
        true -> {ok, Out, Ctx};
        false -> {ok, true, pinchpi_context:write_output(Ctx, Out)}
    end;
dispatch_ctx(<<"var_export">>, [Val], Ctx) ->
    Out = pinchpi_lib_misc:php_var_export(Val),
    {ok, undefined, pinchpi_context:write_output(Ctx, Out)};
dispatch_ctx(<<"var_export">>, [Val, Ret], Ctx) ->
    Out = pinchpi_lib_misc:php_var_export(Val),
    case to_bool(Ret) of
        true -> {ok, Out, Ctx};
        false -> {ok, undefined, pinchpi_context:write_output(Ctx, Out)}
    end;
dispatch_ctx(<<"is_callable">>, [Fn | _], Ctx) ->
    Ok =
        case Fn of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'} ->
                true;
            B when is_binary(B) ->
                pinchpi_context:get_func(Ctx, B) =/= error orelse has_builtin(B);
            _ ->
                false
        end,
    {ok, Ok, Ctx};
dispatch_ctx(<<"printf">>, [Fmt | Args], Ctx) when is_binary(Fmt) ->
    Bin = pinchpi_lib_string:sprintf(Fmt, Args),
    {ok, byte_size(Bin), pinchpi_context:write_output(Ctx, Bin)};
dispatch_ctx(<<"class_exists">>, [Name | _], Ctx) when is_binary(Name) ->
    {ok, pinchpi_context:get_class(Ctx, Name) =/= error, Ctx};
dispatch_ctx(<<"class_alias">>, [Orig, Alias | _], Ctx) when
    is_binary(Orig) andalso is_binary(Alias)
->
    case pinchpi_context:get_class(Ctx, Orig) of
        {ok, Def} -> {ok, true, pinchpi_context:register_class(Ctx, Alias, Def)};
        error -> {ok, false, Ctx}
    end;
dispatch_ctx(<<"function_exists">>, [Name], Ctx) when is_binary(Name) ->
    Exists = pinchpi_context:get_func(Ctx, Name) =/= error orelse has_builtin(Name),
    {ok, Exists, Ctx};
dispatch_ctx(<<"interface_exists">>, [Name | _], Ctx) when is_binary(Name) ->
    Exists =
        case pinchpi_context:get_class(Ctx, Name) of
            {ok, #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef'}} -> true;
            _ -> false
        end,
    {ok, Exists, Ctx};
dispatch_ctx(<<"trait_exists">>, [Name | _], Ctx) when is_binary(Name) ->
    Exists =
        case pinchpi_context:get_class(Ctx, Name) of
            {ok, #{'__struct__' := 'Elixir.PinchPi.AST.TraitDef'}} -> true;
            _ -> false
        end,
    {ok, Exists, Ctx};
dispatch_ctx(<<"get_parent_class">>, [Arg], Ctx) ->
    {ok, parent_class_of(Arg, Ctx), Ctx};
dispatch_ctx(<<"method_exists">>, [ObjOrCls, Method], Ctx) when is_binary(Method) ->
    {ok, pinchpi_object:method_exists(ObjOrCls, Method, Ctx), Ctx};
dispatch_ctx(<<"is_a">>, [Obj, Cls | _], Ctx) when is_binary(Cls) ->
    {ok, pinchpi_object:instance_of(Obj, Cls, Ctx), Ctx};
dispatch_ctx(<<"is_subclass_of">>, [ObjOrCls, Cls | _], Ctx) when is_binary(Cls) ->
    Ok =
        case ObjOrCls of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := C} ->
                C =/= Cls andalso pinchpi_object:instance_of(ObjOrCls, Cls, Ctx);
            C when is_binary(C) ->
                C =/= Cls andalso
                    pinchpi_object:instance_of(
                        pinchpi_struct:runtime(object, #{class => C, properties => #{}, id => 0}),
                        Cls,
                        Ctx
                    );
            _ ->
                false
        end,
    {ok, Ok, Ctx};
dispatch_ctx(<<"call_user_func">>, [Fn | Args], Ctx) ->
    invoke_user_func(Fn, Args, Ctx);
dispatch_ctx(<<"call_user_func_array">>, [Fn, Arr], Ctx) ->
    invoke_user_func(Fn, pinchpi_array:values(Arr), Ctx);
dispatch_ctx(<<"eval">>, [Code], Ctx) when is_binary(Code) ->
    case pinchpi_parser:parse(<<"<?php ", Code/binary>>) of
        {ok, AST} ->
            {Res, Ctx1} = pinchpi_eval:eval_ast(AST, Ctx),
            Val =
                case Res of
                    {return, V} -> V;
                    _ -> undefined
                end,
            {ok, Val, Ctx1};
        {error, _} ->
            {ok, false, Ctx}
    end;
dispatch_ctx(<<"func_num_args">>, [], Ctx) ->
    Args = get_frame_args(Ctx),
    {ok, length(Args), Ctx};
dispatch_ctx(<<"func_get_arg">>, [Idx], Ctx) when is_integer(Idx) ->
    Args = get_frame_args(Ctx),
    Val =
        case Idx >= 0 andalso Idx < length(Args) of
            true -> lists:nth(Idx + 1, Args);
            false -> false
        end,
    {ok, Val, Ctx};
dispatch_ctx(<<"func_get_args">>, [], Ctx) ->
    Args = get_frame_args(Ctx),
    Arr = lists:foldl(fun(V, Acc) -> pinchpi_array:append(Acc, V) end, pinchpi_array:new(), Args),
    {ok, Arr, Ctx};
dispatch_ctx(<<"define">>, [Name, Val], Ctx) when is_binary(Name) ->
    {ok, true, pinchpi_context:define_const(Ctx, Name, Val)};
dispatch_ctx(<<"defined">>, [Name], Ctx) when is_binary(Name) ->
    {ok, pinchpi_context:get_const(Ctx, Name) =/= error, Ctx};
dispatch_ctx(<<"getenv">>, [], Ctx) ->
    Env = pinchpi_context:get_env(Ctx),
    Arr = maps:fold(
        fun(K, V, Acc) -> pinchpi_array:put(Acc, K, V) end,
        pinchpi_array:new(),
        Env
    ),
    {ok, Arr, Ctx};
dispatch_ctx(<<"getenv">>, [Name], Ctx) when is_binary(Name) ->
    Res =
        case maps:find(Name, pinchpi_context:get_env(Ctx)) of
            {ok, Val} -> Val;
            error -> false
        end,
    {ok, Res, Ctx};
dispatch_ctx(<<"json_encode">>, [Val], Ctx) ->
    {ok, pinchpi_lib_json:encode(Val, Ctx), Ctx};
dispatch_ctx(<<"json_decode">>, [Bin], Ctx) ->
    {ok, pinchpi_lib_json:decode(Bin, false, Ctx), Ctx};
dispatch_ctx(<<"json_decode">>, [Bin, Assoc], Ctx) ->
    {ok, pinchpi_lib_json:decode(Bin, to_bool(Assoc), Ctx), Ctx};
dispatch_ctx(<<"json_validate">>, [Bin], Ctx) ->
    {ok, pinchpi_lib_json:validate(Bin), Ctx};
dispatch_ctx(_, _, _) ->
    error.

-spec has_builtin(binary()) -> boolean().
has_builtin(Name) when is_binary(Name) ->
    lists:member(string:lowercase(Name), [
        <<"var_dump">>,
        <<"var_export">>,
        <<"print_r">>,
        <<"printf">>,
        <<"sprintf">>,
        <<"class_exists">>,
        <<"class_alias">>,
        <<"interface_exists">>,
        <<"trait_exists">>,
        <<"get_parent_class">>,
        <<"method_exists">>,
        <<"is_a">>,
        <<"is_subclass_of">>,
        <<"function_exists">>,
        <<"call_user_func">>,
        <<"call_user_func_array">>,
        <<"eval">>,
        <<"func_num_args">>,
        <<"func_get_arg">>,
        <<"func_get_args">>,
        <<"define">>,
        <<"defined">>,
        <<"json_encode">>,
        <<"json_decode">>,
        <<"json_validate">>,
        <<"strlen">>,
        <<"strtolower">>,
        <<"strtoupper">>,
        <<"trim">>,
        <<"ltrim">>,
        <<"rtrim">>,
        <<"ucfirst">>,
        <<"lcfirst">>,
        <<"strpos">>,
        <<"stripos">>,
        <<"strrpos">>,
        <<"strstr">>,
        <<"substr">>,
        <<"str_contains">>,
        <<"str_starts_with">>,
        <<"str_ends_with">>,
        <<"str_replace">>,
        <<"explode">>,
        <<"implode">>,
        <<"str_repeat">>,
        <<"str_split">>,
        <<"strrev">>,
        <<"strcmp">>,
        <<"strcasecmp">>,
        <<"strncmp">>,
        <<"chr">>,
        <<"ord">>,
        <<"substr_count">>,
        <<"str_pad">>,
        <<"range">>,
        <<"current">>,
        <<"reset">>,
        <<"end">>,
        <<"key">>,
        <<"array_slice">>,
        <<"array_unique">>,
        <<"array_search">>,
        <<"array_flip">>,
        <<"array_combine">>,
        <<"array_chunk">>,
        <<"array_fill">>,
        <<"array_sum">>,
        <<"array_product">>,
        <<"array_count_values">>,
        <<"array_diff">>,
        <<"array_intersect">>,
        <<"rsort">>,
        <<"ksort">>,
        <<"krsort">>,
        <<"asort">>,
        <<"arsort">>,
        <<"ob_start">>,
        <<"ob_get_clean">>,
        <<"ob_get_contents">>,
        <<"ob_end_clean">>,
        <<"ob_get_level">>,
        <<"array_splice">>,
        <<"iterator_to_array">>,
        <<"array_pad">>,
        <<"is_null">>,
        <<"is_bool">>,
        <<"is_int">>,
        <<"is_float">>,
        <<"is_string">>,
        <<"is_array">>,
        <<"is_object">>,
        <<"is_numeric">>,
        <<"is_scalar">>,
        <<"is_callable">>,
        <<"intval">>,
        <<"floatval">>,
        <<"strval">>,
        <<"boolval">>,
        <<"get_class">>,
        <<"gettype">>,
        <<"preg_match">>,
        <<"error_reporting">>,
        <<"ini_set">>,
        <<"ini_get">>,
        <<"set_error_handler">>,
        <<"restore_error_handler">>,
        <<"gc_collect_cycles">>,
        <<"spl_autoload_register">>,
        <<"register_shutdown_function">>,
        <<"serialize">>,
        <<"unserialize">>,
        <<"time">>,
        <<"getenv">>,
        <<"assert">>,
        <<"count">>,
        <<"in_array">>,
        <<"array_key_exists">>,
        <<"array_keys">>,
        <<"array_key_first">>,
        <<"array_key_last">>,
        <<"array_values">>,
        <<"array_merge">>,
        <<"array_push">>,
        <<"array_pop">>,
        <<"array_shift">>,
        <<"array_reverse">>,
        <<"array_map">>,
        <<"array_filter">>,
        <<"array_reduce">>,
        <<"sort">>,
        <<"usort">>,
        <<"abs">>,
        <<"min">>,
        <<"max">>,
        <<"round">>,
        <<"floor">>,
        <<"ceil">>,
        <<"pow">>,
        <<"sqrt">>,
        <<"intdiv">>,
        <<"fdiv">>,
        <<"sin">>,
        <<"cos">>,
        <<"tan">>,
        <<"log">>,
        <<"exp">>,
        <<"base_convert">>
    ]).

-spec get_frame_args(pinchpi_context:ctx()) -> [term()].
get_frame_args(Ctx) ->
    case pinchpi_context:get_var(Ctx, <<"__pinchpi_args__">>) of
        Args when is_list(Args) -> Args;
        _ -> []
    end.

-spec invoke_user_func(term(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()}.
invoke_user_func(Fn, Args, Ctx) ->
    {Res, Ctx1} = pinchpi_func:invoke_callable(Fn, [{undefined, A} || A <- Args], Ctx),
    {ok, Res, Ctx1}.

-spec parent_class_of(term(), pinchpi_context:ctx()) -> binary() | false.
parent_class_of(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}, Ctx) ->
    parent_class_of(Cls, Ctx);
parent_class_of(Cls, Ctx) when is_binary(Cls) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, #{extends := Ext}} when is_binary(Ext) -> Ext;
        _ -> false
    end;
parent_class_of(_, _) ->
    false.

-spec to_bool(term()) -> boolean().
to_bool(false) -> false;
to_bool(0) -> false;
to_bool(<<>>) -> false;
to_bool(<<"0">>) -> false;
to_bool(undefined) -> false;
to_bool(_) -> true.
