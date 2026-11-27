-module(pinchpi_lib).

-export([call/3, has_builtin/1, register_builtins/1, ns_op/4, handler_op/2]).

-spec call(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
call(Name, Args, Ctx) when is_binary(Name) ->
    Lower = string:trim(string:lowercase(Name), leading, [$\\]),
    dispatch_chain(Lower, Args, Ctx).

-spec dispatch_chain(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch_chain(Name, Args, Ctx) ->
    case pinchpi_lib_stream:is_stream_builtin(Name) of
        true ->
            pinchpi_lib_stream:dispatch(Name, Args, Ctx);
        false ->
            case dispatch_ctx(Name, Args, Ctx) of
                {ok, _, _} = Hit -> Hit;
                error -> dispatch_stateless(Name, Args, Ctx)
            end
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

list_to_php_array(Items) ->
    lists:foldl(fun(V, Acc) -> pinchpi_array:append(Acc, V) end, pinchpi_array:new(), Items).

throw_lib_error(Cls, Msg, Ctx) ->
    Arg = pinchpi_struct:ast(arg, #{
        value => pinchpi_struct:ast(literal, #{value => Msg, kind => string})
    }),
    {ErrObj, Ctx1} = pinchpi_object:new_instance(Cls, [Arg], Ctx),
    _ =
        case ErrObj of
            #{properties := Ref} ->
                case pinchpi_context:read_heap(Ctx1, Ref) of
                    {ok, Props} when is_map(Props) ->
                        pinchpi_context:write_heap(
                            Ctx1,
                            Ref,
                            Props#{<<"file">> => pinchpi_eval:current_file()}
                        );
                    _ ->
                        ok
                end;
            _ ->
                ok
        end,
    {throw, ErrObj}.

format_eval_parse_err({syntax_error, _Line, Msg}) when is_binary(Msg) ->
    Msg;
format_eval_parse_err({unexpected_char, C, _Line}) ->
    list_to_binary(io_lib:format("syntax error, unexpected character 0x~2.16.0B", [C]));
format_eval_parse_err(Other) ->
    list_to_binary(io_lib:format("~p", [Other])).

read_call_stack() ->
    case erlang:get(pinchpi_call_stack) of
        L when is_list(L) -> L;
        _ -> []
    end.

run_ob_cb(undefined, Buf, _Flags, Ctx) ->
    {Buf, Ctx};
run_ob_cb(Cb, Buf, Flags, Ctx) ->
    Res = pinchpi_func:with_internal_call(fun() ->
        pinchpi_func:invoke_callable(Cb, [{undefined, Buf}, {undefined, Flags}], Ctx)
    end),
    case Res of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {Val, Ctx1} -> {pinchpi_eval:to_php_string(Val), Ctx1}
    end.

-spec dispatch_ctx(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch_ctx(<<"var_dump">>, Args, Ctx) ->
    pinchpi_lib_misc:var_dump(Args, Ctx);
dispatch_ctx(<<"ob_start">>, Args, Ctx) ->
    Stack =
        case erlang:get(pinchpi_ob_stack) of
            L when is_list(L) -> L;
            _ -> []
        end,
    Cb =
        case Args of
            [F | _] -> F;
            [] -> undefined
        end,
    erlang:put(pinchpi_ob_stack, [{pinchpi_context:get_output(Ctx), Cb, true} | Stack]),
    {ok, true, pinchpi_context:io_op({set_stdout, <<>>}, Ctx)};
dispatch_ctx(<<"ob_get_clean">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [{Prev, _Cb, _} | Rest] ->
            Cur = pinchpi_context:get_output(Ctx),
            erlang:put(pinchpi_ob_stack, Rest),
            {ok, Cur, pinchpi_context:io_op({set_stdout, Prev}, Ctx)};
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
        [{Prev, Cb, IsStart} | Rest] ->
            Cur = pinchpi_context:get_output(Ctx),
            Flags =
                case IsStart of
                    true -> 11;
                    false -> 10
                end,
            case run_ob_cb(Cb, Cur, Flags, Ctx) of
                {{throw, _} = Sig, Ctx1} ->
                    erlang:put(pinchpi_ob_stack, Rest),
                    {ok, Sig, pinchpi_context:io_op({set_stdout, Prev}, Ctx1)};
                {_, Ctx1} ->
                    erlang:put(pinchpi_ob_stack, Rest),
                    {ok, true, pinchpi_context:io_op({set_stdout, Prev}, Ctx1)}
            end;
        _ ->
            {ok, false, Ctx}
    end;
dispatch_ctx(<<"ob_clean">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [{Prev, Cb, _IsStart} | Rest] ->
            erlang:put(pinchpi_ob_stack, [{Prev, Cb, false} | Rest]),
            {ok, true, pinchpi_context:io_op({set_stdout, <<>>}, Ctx)};
        _ ->
            {ok, false, Ctx}
    end;
dispatch_ctx(<<"ob_flush">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [{Prev, Cb, IsStart} | Rest] ->
            Cur = pinchpi_context:get_output(Ctx),
            Flags =
                case IsStart of
                    true -> 1;
                    false -> 0
                end,
            {Out, Ctx1} = run_ob_cb(Cb, Cur, Flags, Ctx),
            erlang:put(pinchpi_ob_stack, [{<<Prev/binary, Out/binary>>, Cb, false} | Rest]),
            {ok, true, pinchpi_context:io_op({set_stdout, <<>>}, Ctx1)};
        _ ->
            {ok, false, Ctx}
    end;
dispatch_ctx(<<"ob_end_flush">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [{Prev, Cb, IsStart} | Rest] ->
            Cur = pinchpi_context:get_output(Ctx),
            Flags =
                case IsStart of
                    true -> 9;
                    false -> 8
                end,
            {Out, Ctx1} = run_ob_cb(Cb, Cur, Flags, Ctx),
            erlang:put(pinchpi_ob_stack, Rest),
            {ok, true, pinchpi_context:io_op({set_stdout, <<Prev/binary, Out/binary>>}, Ctx1)};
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
    Out = pinchpi_lib_misc:format_print_r(Val, 0, Ctx),
    {ok, true, pinchpi_context:write_output(Ctx, Out)};
dispatch_ctx(<<"print_r">>, [Val, Ret], Ctx) ->
    return_or_output(pinchpi_lib_misc:format_print_r(Val, 0, Ctx), Ret, Ctx);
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
    do_printf(Fmt, Args, Ctx);
dispatch_ctx(<<"vprintf">>, [Fmt, Args], Ctx) when is_binary(Fmt) ->
    do_printf(Fmt, pinchpi_array:values(Args), Ctx);
dispatch_ctx(<<"fprintf">>, [Fp, Fmt | Args], Ctx) when is_binary(Fmt) ->
    case do_sprintf(Fmt, Args, Ctx) of
        {ok, Bin} -> pinchpi_lib_stream:dispatch(<<"fwrite">>, [Fp, Bin], Ctx);
        {throw, _} = Err -> {ok, Err, Ctx}
    end;
dispatch_ctx(<<"sprintf">>, [Fmt | Args], Ctx) when is_binary(Fmt) ->
    do_sprintf_ctx(Fmt, Args, Ctx);
dispatch_ctx(<<"vsprintf">>, [Fmt, Args], Ctx) when is_binary(Fmt) ->
    do_sprintf_ctx(Fmt, pinchpi_array:values(Args), Ctx);
dispatch_ctx(<<"class_exists">>, [Name | _], Ctx) when is_binary(Name) ->
    {ok, pinchpi_context:get_class(Ctx, Name) =/= error, Ctx};
dispatch_ctx(<<"get_declared_classes">>, [], Ctx) ->
    {ok, list_to_php_array(pinchpi_context:io_op(list_classes, Ctx)), Ctx};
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
    PrevFile = pinchpi_eval:current_file(),
    LineBin = integer_to_binary(pinchpi_eval:current_line()),
    EvalFile = <<PrevFile/binary, "(", LineBin/binary, ") : eval()'d code">>,
    erlang:put(pinchpi_current_file, EvalFile),
    try
        case pinchpi_parser:parse(<<"<?php ", Code/binary>>) of
            {ok, AST} ->
                {Res, Ctx1} = pinchpi_eval:eval_ast(AST, Ctx),
                Val =
                    case Res of
                        {return, V} -> V;
                        _ -> undefined
                    end,
                {ok, Val, Ctx1};
            {error, Err} ->
                Msg = format_eval_parse_err(Err),
                {ok, throw_lib_error(<<"ParseError">>, Msg, Ctx), Ctx}
        end
    after
        erlang:put(pinchpi_current_file, PrevFile)
    end;
dispatch_ctx(<<"func_num_args">>, [], Ctx) ->
    case find_frame_args(Ctx) of
        {ok, Args} ->
            {ok, length(Args), Ctx};
        error ->
            Msg = <<"func_num_args() must be called from a function context">>,
            {ok, throw_lib_error(<<"Error">>, Msg, Ctx), Ctx}
    end;
dispatch_ctx(<<"func_get_arg">>, [Idx], Ctx) when is_integer(Idx) ->
    case find_frame_args(Ctx) of
        error ->
            Msg = <<"func_get_arg() cannot be called from the global scope">>,
            {ok, throw_lib_error(<<"Error">>, Msg, Ctx), Ctx};
        {ok, _Args} when Idx < 0 ->
            Msg =
                <<"func_get_arg(): Argument #1 ($position) must be greater than or equal to 0">>,
            {ok, throw_lib_error(<<"ValueError">>, Msg, Ctx), Ctx};
        {ok, Args} when Idx >= length(Args) ->
            Msg =
                <<
                    "func_get_arg(): Argument #1 ($position) must be less than "
                    "the number of the arguments passed to the currently executed function"
                >>,
            {ok, throw_lib_error(<<"ValueError">>, Msg, Ctx), Ctx};
        {ok, Args} ->
            {ok, lists:nth(Idx + 1, Args), Ctx}
    end;
dispatch_ctx(<<"func_get_args">>, [], Ctx) ->
    case find_frame_args(Ctx) of
        {ok, Args} ->
            {ok, list_to_php_array(Args), Ctx};
        error ->
            Msg = <<"func_get_args() cannot be called from the global scope">>,
            {ok, throw_lib_error(<<"Error">>, Msg, Ctx), Ctx}
    end;
dispatch_ctx(<<"define">>, [Name, Val], Ctx) when is_binary(Name) ->
    case binary:match(Name, <<"::">>) of
        nomatch ->
            {ok, true, pinchpi_context:define_const(Ctx, Name, Val)};
        _ ->
            Msg = <<"define(): Argument #1 ($constant_name) cannot be a class constant">>,
            {ok, throw_lib_error(<<"ValueError">>, Msg, Ctx), Ctx}
    end;
dispatch_ctx(<<"defined">>, [Name], Ctx) when is_binary(Name) ->
    {ok, pinchpi_context:get_const(Ctx, Name) =/= error, Ctx};
dispatch_ctx(<<"set_exception_handler">>, [Cb], Ctx) ->
    {ok, handler_op({push, Cb}, exception), Ctx};
dispatch_ctx(<<"restore_exception_handler">>, [], Ctx) ->
    _ = handler_op(pop, exception),
    {ok, true, Ctx};
dispatch_ctx(<<"set_error_handler">>, [Cb], Ctx) ->
    {ok, handler_op({push, Cb}, error), Ctx};
dispatch_ctx(<<"restore_error_handler">>, [], Ctx) ->
    _ = handler_op(pop, error),
    {ok, true, Ctx};
dispatch_ctx(<<"date_default_timezone_set">>, [_Tz], Ctx) ->
    {ok, true, Ctx};
dispatch_ctx(<<"ini_parse_quantity">>, [Val], Ctx) ->
    pinchpi_lib_misc:ini_parse_quantity(Val, Ctx);
dispatch_ctx(<<"ini_set">>, [Key, Val], Ctx) ->
    pinchpi_lib_misc:ini_set_ctx(Key, Val, Ctx);
dispatch_ctx(<<"ini_alter">>, [Key, Val], Ctx) ->
    pinchpi_lib_misc:ini_set_ctx(Key, Val, Ctx);
dispatch_ctx(<<"ini_restore">>, [Key], Ctx) ->
    pinchpi_lib_misc:ini_restore_ctx(Key, Ctx);
dispatch_ctx(<<"rename">>, [From, To | _], Ctx) ->
    FromBin = pinchpi_eval:to_php_string(From),
    ToBin = pinchpi_eval:to_php_string(To),
    Msg = <<"rename(", FromBin/binary, ",", ToBin/binary, "): No such file or directory">>,
    Ctx1 = pinchpi_eval:emit_php_error(2, Msg, pinchpi_eval:current_line(), Ctx),
    {ok, false, Ctx1};
dispatch_ctx(<<"get_defined_functions">>, Args, Ctx) ->
    Ctx1 =
        case Args of
            [_ | _] ->
                pinchpi_eval:emit_php_error(
                    8192,
                    <<"get_defined_functions(): The $exclude_disabled parameter ",
                        "has no effect since PHP 8.0">>,
                    pinchpi_eval:current_line(),
                    Ctx
                );
            [] ->
                Ctx
        end,
    Internal = list_to_php_array(builtin_names()),
    Res = pinchpi_array:from_map(#{
        <<"internal">> => Internal, <<"user">> => pinchpi_array:new()
    }),
    {ok, Res, Ctx1};
dispatch_ctx(<<"highlight_string">>, [Code], Ctx) when is_binary(Code) ->
    Out = pinchpi_lib_string:highlight_php(Code),
    {ok, true, pinchpi_context:write_output(Ctx, Out)};
dispatch_ctx(<<"highlight_string">>, [Code, Return], Ctx) when is_binary(Code) ->
    return_or_output(pinchpi_lib_string:highlight_php(Code), Return, Ctx);
dispatch_ctx(<<"header_register_callback">>, [Cb], Ctx) ->
    HeadersSent =
        case {pinchpi_context:get_output(Ctx), erlang:get(pinchpi_ob_stack)} of
            {Out, [_ | _]} when is_binary(Out) -> false;
            {Out, _} when byte_size(Out) > 0 -> true;
            _ -> false
        end,
    case HeadersSent of
        true ->
            {ok, false, Ctx};
        false ->
            erlang:put(pinchpi_header_callback, Cb),
            {ok, true, Ctx}
    end;
dispatch_ctx(<<"trigger_error">>, [Msg], Ctx) when is_binary(Msg) ->
    do_trigger_error(Msg, 1024, Ctx);
dispatch_ctx(<<"trigger_error">>, [Msg, Level], Ctx) when
    is_binary(Msg) andalso is_integer(Level)
->
    do_trigger_error(Msg, Level, Ctx);
dispatch_ctx(<<"assert">>, [Cond | Rest], Ctx) ->
    case pinchpi_eval:to_php_bool(Cond) of
        true ->
            {ok, true, Ctx};
        false ->
            Msg =
                case Rest of
                    [M | _] when is_binary(M) -> M;
                    _ -> <<"assert(false)">>
                end,
            {ok, throw_lib_error(<<"AssertionError">>, Msg, Ctx), Ctx}
    end;
dispatch_ctx(<<"debug_backtrace">>, _Args, Ctx) ->
    Stack = read_call_stack(),
    Frames = [
        pinchpi_array:from_map(#{
            <<"function">> => Fn, <<"line">> => Line, <<"file">> => <<"/eval">>
        })
     || {Fn, Line} <- Stack
    ],
    {ok, list_to_php_array(Frames), Ctx};
dispatch_ctx(<<"debug_print_backtrace">>, _Args, Ctx) ->
    OutBin =
        case {read_call_stack(), pinchpi_func:get_call_args()} of
            {[_ | Stack], [_ | Args]} ->
                pinchpi_eval:format_trace_entries(Stack, Args, false);
            {[_ | Stack], _} ->
                pinchpi_eval:format_trace_entries(Stack, undefined, false);
            _ ->
                <<>>
        end,
    {ok, undefined, pinchpi_context:write_output(Ctx, OutBin)};
dispatch_ctx(<<"getenv">>, [], Ctx) ->
    Env = pinchpi_context:io_op(get_env, Ctx),
    Arr = maps:fold(
        fun(K, V, Acc) -> pinchpi_array:put(Acc, K, V) end,
        pinchpi_array:new(),
        Env
    ),
    {ok, Arr, Ctx};
dispatch_ctx(<<"getenv">>, [Name], Ctx) when is_binary(Name) ->
    Res =
        case maps:find(Name, pinchpi_context:io_op(get_env, Ctx)) of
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
dispatch_ctx(Name, Args, Ctx) when Name =:= <<"exit">> orelse Name =:= <<"die">> ->
    Ctx1 =
        case Args of
            [Msg | _] when is_binary(Msg) -> pinchpi_context:write_output(Ctx, Msg);
            _ -> Ctx
        end,
    {ok, undefined, Ctx1};
dispatch_ctx(Name, [], Ctx) when Name =:= <<"get_called_class">> orelse Name =:= <<"get_class">> ->
    Res =
        case pinchpi_context:get_current_class(Ctx) of
            undefined -> false;
            Cls -> Cls
        end,
    {ok, Res, Ctx};
dispatch_ctx(
    <<"get_object_vars">>,
    [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Ref}],
    Ctx
) ->
    Arr =
        case pinchpi_context:read_heap(Ctx, Ref) of
            {ok, Map} when is_map(Map) ->
                maps:fold(
                    fun
                        (<<"__", _/binary>>, _, Acc) -> Acc;
                        (K, V, Acc) -> pinchpi_array:put(Acc, K, V)
                    end,
                    pinchpi_array:new(),
                    Map
                );
            _ ->
                pinchpi_array:new()
        end,
    {ok, Arr, Ctx};
dispatch_ctx(<<"get_class_vars">>, [ClsName], Ctx) when is_binary(ClsName) ->
    Arr =
        case pinchpi_context:get_class(Ctx, ClsName) of
            {ok, #{members := Members}} ->
                lists:foldl(
                    fun
                        (#{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N}, Acc) ->
                            pinchpi_array:put(Acc, N, undefined);
                        (_, Acc) ->
                            Acc
                    end,
                    pinchpi_array:new(),
                    Members
                );
            _ ->
                pinchpi_array:new()
        end,
    {ok, Arr, Ctx};
dispatch_ctx(<<"get_class_methods">>, [ClsOrObj], Ctx) ->
    ClsName =
        case ClsOrObj of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := C} -> C;
            B when is_binary(B) -> B;
            _ -> <<>>
        end,
    Arr =
        case pinchpi_context:get_class(Ctx, ClsName) of
            {ok, #{members := Members}} ->
                lists:foldl(
                    fun
                        (#{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', name := N}, Acc) ->
                            pinchpi_array:append(Acc, N);
                        (_, Acc) ->
                            Acc
                    end,
                    pinchpi_array:new(),
                    Members
                );
            _ ->
                pinchpi_array:new()
        end,
    {ok, Arr, Ctx};
dispatch_ctx(<<"property_exists">>, [ClsOrObj, Prop], Ctx) when is_binary(Prop) ->
    Found =
        case ClsOrObj of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := C, properties := Ref} ->
                case pinchpi_context:read_heap(Ctx, Ref) of
                    {ok, Map} when is_map(Map) andalso is_map_key(Prop, Map) -> true;
                    _ -> has_class_prop(C, Prop, Ctx)
                end;
            B when is_binary(B) ->
                has_class_prop(B, Prop, Ctx);
            _ ->
                false
        end,
    {ok, Found, Ctx};
dispatch_ctx(<<"extract">>, [#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr], Ctx) ->
    {Count, Ctx1} = lists:foldl(
        fun
            ({K, V}, {Cnt, AccCtx}) when is_binary(K) andalso K =/= <<>> ->
                {Cnt + 1, pinchpi_context:set_var(AccCtx, K, V)};
            (_, Acc) ->
                Acc
        end,
        {0, Ctx},
        pinchpi_array:to_list(Arr)
    ),
    {ok, Count, Ctx1};
dispatch_ctx(<<"constant">>, [Name], Ctx) when is_binary(Name) ->
    case binary:split(Name, <<"::">>) of
        [Cls, Const] ->
            {Val, Ctx1} = pinchpi_object:static_access(Cls, Const, Ctx),
            {ok, Val, Ctx1};
        [_] ->
            case pinchpi_context:get_const(Ctx, Name) of
                {ok, Val} -> {ok, Val, Ctx};
                error -> {ok, undefined, Ctx}
            end
    end;
dispatch_ctx(_, _, _) ->
    error.

has_class_prop(ClsName, Prop, Ctx) ->
    case pinchpi_context:get_class(Ctx, ClsName) of
        {ok, #{members := Members}} ->
            lists:any(
                fun
                    (#{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N}) -> N =:= Prop;
                    (_) -> false
                end,
                Members
            );
        _ ->
            false
    end.

-spec has_builtin(binary()) -> boolean().
has_builtin(Name) when is_binary(Name) ->
    Lower = string:lowercase(Name),
    pinchpi_lib_stream:is_stream_builtin(Lower) orelse lists:member(Lower, builtin_names()).

builtin_names() ->
    [
        <<"var_dump">>,
        <<"var_export">>,
        <<"print_r">>,
        <<"printf">>,
        <<"vprintf">>,
        <<"fprintf">>,
        <<"sprintf">>,
        <<"vsprintf">>,
        <<"class_exists">>,
        <<"get_declared_classes">>,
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
        <<"set_exception_handler">>,
        <<"restore_exception_handler">>,
        <<"set_error_handler">>,
        <<"restore_error_handler">>,
        <<"trigger_error">>,
        <<"debug_backtrace">>,
        <<"debug_print_backtrace">>,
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
        <<"join">>,
        <<"str_repeat">>,
        <<"str_split">>,
        <<"strrev">>,
        <<"strcmp">>,
        <<"strcasecmp">>,
        <<"strncmp">>,
        <<"strncasecmp">>,
        <<"strtok">>,
        <<"strrchr">>,
        <<"rawurlencode">>,
        <<"rawurldecode">>,
        <<"quotemeta">>,
        <<"strtr">>,
        <<"addslashes">>,
        <<"stripslashes">>,
        <<"uniqid">>,
        <<"usleep">>,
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
        <<"htmlentities">>,
        <<"html_entity_decode">>,
        <<"highlight_string">>,
        <<"memory_get_usage">>,
        <<"ob_get_clean">>,
        <<"ob_get_contents">>,
        <<"ob_end_clean">>,
        <<"ob_clean">>,
        <<"ob_flush">>,
        <<"ob_end_flush">>,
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
        <<"ini_alter">>,
        <<"ini_restore">>,
        <<"ini_get">>,
        <<"ini_parse_quantity">>,
        <<"sys_get_temp_dir">>,
        <<"is_uploaded_file">>,
        <<"realpath">>,
        <<"rename">>,
        <<"error_log">>,
        <<"phpversion">>,
        <<"set_time_limit">>,
        <<"get_defined_functions">>,
        <<"header_register_callback">>,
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
        <<"date_default_timezone_set">>,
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
        <<"dechex">>,
        <<"decbin">>,
        <<"decoct">>,
        <<"hexdec">>,
        <<"bindec">>,
        <<"octdec">>,
        <<"intdiv">>,
        <<"fdiv">>,
        <<"sin">>,
        <<"cos">>,
        <<"tan">>,
        <<"log">>,
        <<"exp">>,
        <<"base_convert">>
    ].

do_trigger_error(Msg, Level, Ctx) ->
    case pinchpi_eval:emit_php_error_or_throw(Level, Msg, pinchpi_eval:current_line(), Ctx) of
        {{throw, _} = Sig, Ctx1} -> {ok, Sig, Ctx1};
        {ok, Ctx1} -> {ok, true, Ctx1}
    end.

-spec find_frame_args(pinchpi_context:ctx()) -> {ok, [term()]} | error.
find_frame_args(Ctx) ->
    case pinchpi_context:find_var(Ctx, <<"__pinchpi_args__">>) of
        {ok, Args} when is_list(Args) ->
            ParamNames =
                case pinchpi_context:find_var(Ctx, <<"__pinchpi_param_names__">>) of
                    {ok, PNs} when is_list(PNs) -> PNs;
                    _ -> []
                end,
            {ok, resolve_frame_args(Args, ParamNames, Ctx)};
        _ ->
            error
    end.

resolve_frame_args([], _ParamNames, _Ctx) ->
    [];
resolve_frame_args([_Arg | ARest], [PName | PRest], Ctx) ->
    [pinchpi_context:get_var(Ctx, PName) | resolve_frame_args(ARest, PRest, Ctx)];
resolve_frame_args([{pinchpi_by_ref, Ref} | ARest], [], Ctx) ->
    Val =
        case pinchpi_context:read_heap(Ctx, Ref) of
            {ok, V} -> V;
            error -> undefined
        end,
    [Val | resolve_frame_args(ARest, [], Ctx)];
resolve_frame_args([Arg | ARest], [], Ctx) ->
    [Arg | resolve_frame_args(ARest, [], Ctx)].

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

-spec register_builtins(pinchpi_context:ctx()) -> pinchpi_context:ctx().
register_builtins(Ctx) ->
    StdClass = pinchpi_struct:ast(class_def, #{name => <<"stdClass">>}),
    Throwable = pinchpi_struct:ast(interface_def, #{name => <<"Throwable">>}),
    {ok, RcMembers} = pinchpi_parser:parse(
        <<"<?php function __construct(public string|object $target = '') {}">>
    ),
    RcClass = pinchpi_struct:ast(class_def, #{
        name => <<"ReflectionClass">>, members => RcMembers
    }),
    {ok, RfMembers} = pinchpi_parser:parse(
        <<"<?php function __construct(public mixed $target = '') {}">>
    ),
    RfClass = pinchpi_struct:ast(class_def, #{
        name => <<"ReflectionFunction">>, members => RfMembers
    }),
    {ok, RpMembers} = pinchpi_parser:parse(
        <<"<?php function __construct(",
            "public string|object $class = '', public string $name = '') {}">>
    ),
    RpClass = pinchpi_struct:ast(class_def, #{
        name => <<"ReflectionProperty">>, members => RpMembers
    }),
    {ok, RaMembers} = pinchpi_parser:parse(
        <<"<?php function __construct(public string $name = '', public array $arguments = []) {}">>
    ),
    RaClass = pinchpi_struct:ast(class_def, #{
        name => <<"ReflectionAttribute">>, members => RaMembers
    }),
    {ok, RmMembers} = pinchpi_parser:parse(
        <<
            "<?php function __construct(",
            "public string|object $class = '', public string $name = '') {}"
        >>
    ),
    RmClass = pinchpi_struct:ast(class_def, #{
        name => <<"ReflectionMethod">>, members => RmMembers
    }),
    {ok, RpmMembers} = pinchpi_parser:parse(
        <<
            "<?php function __construct(",
            "public mixed $fn = '', public int|string $param = 0) {}"
        >>
    ),
    RpmClass = pinchpi_struct:ast(class_def, #{
        name => <<"ReflectionParameter">>, members => RpmMembers
    }),
    RConstClass = pinchpi_struct:ast(class_def, #{name => <<"ReflectionConstant">>}),
    {ok, RntMembers} = pinchpi_parser:parse(
        <<"<?php class __RNT { public function __construct(public string $name = '') {} ",
            "public function getName(): string { return $this->name; } ",
            "public function __toString(): string { return $this->name; } }">>
    ),
    [#{'__struct__' := 'Elixir.PinchPi.AST.ClassDef', members := RntM}] = RntMembers,
    RntClass = pinchpi_struct:ast(class_def, #{
        name => <<"ReflectionNamedType">>, members => RntM
    }),
    WrClass = pinchpi_struct:ast(class_def, #{name => <<"WeakReference">>}),
    {ok, FiberMembers} = pinchpi_parser:parse(
        <<"<?php function __construct(public mixed $callback = null) {}">>
    ),
    FiberClass = pinchpi_struct:ast(class_def, #{
        name => <<"Fiber">>, members => FiberMembers
    }),
    {ok, ExcMembers} = pinchpi_parser:parse(
        <<
            "<?php "
            "function __construct("
            "public string $message = '', public int $code = 0, public ?Throwable $previous = null"
            ") {} "
            "function getMessage(): string { return $this->message; } "
            "function getCode(): int { return $this->code; } "
            "function getFile(): string { return '/eval'; } "
            "function getLine(): int { return $this->line ?? 1; } "
            "function getTrace(): array { return $this->__trace ?? []; } "
            "function getTraceAsString(): string { return ''; } "
            "function getPrevious(): ?Throwable { return $this->previous; } "
            "function __toString(): string { return get_class($this) . ': ' . $this->message; }"
        >>
    ),
    ExcClass = pinchpi_struct:ast(class_def, #{name => <<"Exception">>, members => ExcMembers}),
    {ok, SpvMembers} = pinchpi_parser:parse(
        <<
            "<?php "
            "function __construct(private mixed $value) {} "
            "function getValue(): mixed { return $this->value; }"
        >>
    ),
    SpvClass = pinchpi_struct:ast(class_def, #{
        name => <<"SensitiveParameterValue">>, members => SpvMembers
    }),
    WeakMapClass = pinchpi_struct:ast(class_def, #{name => <<"WeakMap">>}),
    DateTimeClass = pinchpi_struct:ast(class_def, #{name => <<"DateTime">>}),
    Ctx1 = pinchpi_context:register_class(Ctx, <<"stdClass">>, StdClass),
    Ctx1a = pinchpi_context:register_class(Ctx1, <<"ReflectionClass">>, RcClass),
    Ctx1a1 = pinchpi_context:register_class(Ctx1a, <<"ReflectionFunction">>, RfClass),
    Ctx1a2 = pinchpi_context:register_class(Ctx1a1, <<"ReflectionProperty">>, RpClass),
    Ctx1a3 = pinchpi_context:register_class(Ctx1a2, <<"ReflectionAttribute">>, RaClass),
    Ctx1a4 = pinchpi_context:register_class(Ctx1a3, <<"ReflectionMethod">>, RmClass),
    Ctx1a5 = pinchpi_context:register_class(Ctx1a4, <<"ReflectionParameter">>, RpmClass),
    Ctx1a5b = pinchpi_context:register_class(Ctx1a5, <<"ReflectionConstant">>, RConstClass),
    Ctx1a5c = pinchpi_context:register_class(Ctx1a5b, <<"ReflectionNamedType">>, RntClass),
    Ctx1a6 = pinchpi_context:register_class(Ctx1a5c, <<"WeakReference">>, WrClass),
    Ctx1b = pinchpi_context:register_class(Ctx1a6, <<"Fiber">>, FiberClass),
    Ctx1c = pinchpi_context:register_class(Ctx1b, <<"SensitiveParameterValue">>, SpvClass),
    Ctx1d = pinchpi_context:register_class(Ctx1c, <<"WeakMap">>, WeakMapClass),
    ArrIterClass = pinchpi_struct:ast(class_def, #{name => <<"ArrayIterator">>}),
    InfIterClass = pinchpi_struct:ast(class_def, #{name => <<"InfiniteIterator">>}),
    ArrObjClass = pinchpi_struct:ast(class_def, #{name => <<"ArrayObject">>}),
    GenClass = pinchpi_struct:ast(class_def, #{name => <<"Generator">>}),
    Ctx1e0 = pinchpi_context:register_class(Ctx1d, <<"InfiniteIterator">>, InfIterClass),
    Ctx1e = pinchpi_context:register_class(Ctx1e0, <<"ArrayIterator">>, ArrIterClass),
    Ctx1f = pinchpi_context:register_class(Ctx1e, <<"ArrayObject">>, ArrObjClass),
    Ctx1g = pinchpi_context:register_class(Ctx1f, <<"Generator">>, GenClass),
    Ctx1g1 = pinchpi_context:register_class(Ctx1g, <<"DateTime">>, DateTimeClass),
    Ctx2 = pinchpi_context:register_class(Ctx1g1, <<"Throwable">>, Throwable),
    ExcDefs = [
        {<<"Exception">>, undefined, [<<"Throwable">>]},
        {<<"Error">>, undefined, [<<"Throwable">>]},
        {<<"TypeError">>, <<"Error">>, []},
        {<<"ArgumentCountError">>, <<"TypeError">>, []},
        {<<"ValueError">>, <<"Error">>, []},
        {<<"AssertionError">>, <<"Error">>, []},
        {<<"ParseError">>, <<"Error">>, []},
        {<<"ArithmeticError">>, <<"Error">>, []},
        {<<"DivisionByZeroError">>, <<"Error">>, []},
        {<<"FiberError">>, <<"Error">>, []},
        {<<"LogicException">>, <<"Exception">>, []},
        {<<"RuntimeException">>, <<"Exception">>, []},
        {<<"InvalidArgumentException">>, <<"LogicException">>, []},
        {<<"OutOfBoundsException">>, <<"RuntimeException">>, []},
        {<<"RangeException">>, <<"RuntimeException">>, []},
        {<<"BadMethodCallException">>, <<"LogicException">>, []}
    ],
    Ctx3 = lists:foldl(
        fun({N, Ext, Impl}, Acc) ->
            pinchpi_context:register_class(
                Acc, N, ExcClass#{name := N, extends => Ext, implements => Impl}
            )
        end,
        Ctx2,
        ExcDefs
    ),
    Consts = [
        {<<"PHP_INT_MAX">>, 9223372036854775807},
        {<<"PHP_INT_MIN">>, -9223372036854775808},
        {<<"PHP_INT_SIZE">>, 8},
        {<<"PHP_FLOAT_MAX">>, 1.7976931348623157e308},
        {<<"PHP_FLOAT_MIN">>, 2.2250738585072014e-308},
        {<<"INF">>, 1.7976931348623157e308},
        {<<"NAN">>, nan},
        {<<"M_PI">>, 3.141592653589793},
        {<<"M_E">>, 2.718281828459045},
        {<<"PHP_EOL">>, <<"\n">>},
        {<<"PHP_VERSION">>, <<"8.4.0">>},
        {<<"PHP_MAJOR_VERSION">>, 8},
        {<<"PHP_MINOR_VERSION">>, 4},
        {<<"PHP_OS">>, <<"Darwin">>},
        {<<"PHP_OS_FAMILY">>, <<"Darwin">>},
        {<<"PHP_BINARY">>, <<"/usr/bin/php">>},
        {<<"ZEND_THREAD_SAFE">>, false},
        {<<"DIRECTORY_SEPARATOR">>, <<"/">>},
        {<<"LC_ALL">>, 0},
        {<<"LC_CTYPE">>, 1},
        {<<"LC_NUMERIC">>, 2},
        {<<"LC_TIME">>, 3},
        {<<"LC_COLLATE">>, 4},
        {<<"LC_MONETARY">>, 5},
        {<<"SEEK_SET">>, 0},
        {<<"SEEK_CUR">>, 1},
        {<<"SEEK_END">>, 2},
        {<<"ENT_NOQUOTES">>, 0},
        {<<"ENT_COMPAT">>, 2},
        {<<"ENT_QUOTES">>, 3},
        {<<"ENT_HTML401">>, 0},
        {<<"ENT_XML1">>, 16},
        {<<"ENT_XHTML">>, 32},
        {<<"ENT_HTML5">>, 48},
        {<<"E_ALL">>, 32767},
        {<<"E_ERROR">>, 1},
        {<<"E_WARNING">>, 2},
        {<<"E_PARSE">>, 4},
        {<<"E_NOTICE">>, 8},
        {<<"E_CORE_ERROR">>, 16},
        {<<"E_CORE_WARNING">>, 32},
        {<<"E_COMPILE_ERROR">>, 64},
        {<<"E_COMPILE_WARNING">>, 128},
        {<<"E_USER_ERROR">>, 256},
        {<<"E_USER_WARNING">>, 512},
        {<<"E_USER_NOTICE">>, 1024},
        {<<"E_STRICT">>, 2048},
        {<<"E_RECOVERABLE_ERROR">>, 4096},
        {<<"E_DEPRECATED">>, 8192},
        {<<"E_USER_DEPRECATED">>, 16384},
        {<<"SORT_ASC">>, 4},
        {<<"SORT_DESC">>, 3},
        {<<"SORT_REGULAR">>, 0},
        {<<"SORT_NUMERIC">>, 1},
        {<<"SORT_STRING">>, 2},
        {<<"SORT_NATURAL">>, 6},
        {<<"SORT_FLAG_CASE">>, 8},
        {<<"CASE_LOWER">>, 0},
        {<<"PHP_OUTPUT_HANDLER_WRITE">>, 0},
        {<<"PHP_OUTPUT_HANDLER_CONT">>, 0},
        {<<"PHP_OUTPUT_HANDLER_START">>, 1},
        {<<"PHP_OUTPUT_HANDLER_CLEAN">>, 2},
        {<<"PHP_OUTPUT_HANDLER_FLUSH">>, 4},
        {<<"PHP_OUTPUT_HANDLER_END">>, 8},
        {<<"CASE_UPPER">>, 1},
        {<<"COUNT_NORMAL">>, 0},
        {<<"COUNT_RECURSIVE">>, 1},
        {<<"ASSERT_ACTIVE">>, 1},
        {<<"ASSERT_CALLBACK">>, 2},
        {<<"ASSERT_BAIL">>, 3},
        {<<"ASSERT_WARNING">>, 4},
        {<<"ASSERT_EXCEPTION">>, 5},
        {<<"M_PI">>, 3.141592653589793},
        {<<"M_E">>, 2.718281828459045},
        {<<"PHP_SAPI">>, <<"cli">>},
        {<<"PHP_OS">>, <<"Linux">>},
        {<<"PHP_OS_FAMILY">>, <<"Linux">>},
        {<<"ZEND_THREAD_SAFE">>, false},
        {<<"ZEND_DEBUG_BUILD">>, false}
    ],
    lists:foldl(fun({K, V}, Acc) -> pinchpi_context:define_const(Acc, K, V) end, Ctx3, Consts).

-spec ns_op(qualify | lookup, binary(), binary(), term()) -> term().
ns_op(qualify, Name, <<>>, _) ->
    string:trim(Name, leading, [$\\]);
ns_op(qualify, <<"\\", Rest/binary>>, _Ns, _) ->
    Rest;
ns_op(qualify, Name, Ns, _) ->
    <<Ns/binary, "\\", Name/binary>>;
ns_op(lookup, <<"\\", Rest/binary>>, _Ns, Map) ->
    maps:find(string:lowercase(Rest), Map);
ns_op(lookup, Name, <<>>, Map) ->
    maps:find(string:lowercase(Name), Map);
ns_op(lookup, Name, Ns, Map) ->
    Qualified = string:lowercase(<<Ns/binary, "\\", Name/binary>>),
    case maps:find(Qualified, Map) of
        {ok, _} = Hit -> Hit;
        error -> maps:find(string:lowercase(Name), Map)
    end.

-spec handler_op({push, term()} | pop | get | clear, exception | error) -> term().
handler_op(clear, Kind) ->
    erlang:erase({pinchpi_handler, Kind}),
    ok;
handler_op({push, Handler}, Kind) ->
    Key = {pinchpi_handler, Kind},
    Stack =
        case erlang:get(Key) of
            L when is_list(L) -> L;
            _ -> []
        end,
    Prev =
        case Stack of
            [H | _] -> H;
            [] -> undefined
        end,
    erlang:put(Key, [Handler | Stack]),
    Prev;
handler_op(pop, Kind) ->
    Key = {pinchpi_handler, Kind},
    case erlang:get(Key) of
        [_ | Rest] -> erlang:put(Key, Rest);
        _ -> ok
    end,
    ok;
handler_op(get, Kind) ->
    case erlang:get({pinchpi_handler, Kind}) of
        [H | _] when H =/= undefined -> {ok, H};
        _ -> error
    end.

do_printf(Fmt, Args, Ctx) ->
    case do_sprintf(Fmt, Args, Ctx) of
        {ok, Bin} -> {ok, byte_size(Bin), pinchpi_context:write_output(Ctx, Bin)};
        {throw, _} = Err -> {ok, Err, Ctx}
    end.

do_sprintf_ctx(Fmt, Args, Ctx) ->
    case do_sprintf(Fmt, Args, Ctx) of
        {ok, Bin} -> {ok, Bin, Ctx};
        {throw, _} = Err -> {ok, Err, Ctx}
    end.

return_or_output(Out, Ret, Ctx) ->
    case to_bool(Ret) of
        true -> {ok, Out, Ctx};
        false -> {ok, true, pinchpi_context:write_output(Ctx, Out)}
    end.

do_sprintf(Fmt, Args, Ctx) ->
    try
        {ok, pinchpi_lib_string:sprintf(Fmt, Args)}
    catch
        error:{value_error, Msg} -> throw_lib_error(<<"ValueError">>, Msg, Ctx)
    end.
