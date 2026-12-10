-module(pinchpi_lib).

-export([
    call/3,
    has_builtin/1,
    register_builtins/1,
    ns_op/4,
    handler_op/2,
    run_ob_cb/5,
    maybe_chunk_flush/1,
    ascii_lower/1,
    active_extensions/0
]).

-spec call(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
call(Name, Args, Ctx) when is_binary(Name) ->
    Lower = ascii_lower(trim_leading_bs(Name)),
    dispatch_chain(Lower, Args, Ctx).

trim_leading_bs(<<"\\", Rest/binary>>) -> trim_leading_bs(Rest);
trim_leading_bs(Bin) -> Bin.

ascii_lower(Bin) ->
    case has_ascii_upper(Bin) of
        false ->
            Bin;
        true when byte_size(Bin) =< 64 ->
            case erlang:get({pinchpi_low, Bin}) of
                undefined ->
                    Low = <<<<(ascii_low_byte(B))>> || <<B>> <= Bin>>,
                    erlang:put({pinchpi_low, Bin}, Low),
                    Low;
                Low ->
                    Low
            end;
        true ->
            <<<<(ascii_low_byte(B))>> || <<B>> <= Bin>>
    end.

has_ascii_upper(<<B, _/binary>>) when B >= $A, B =< $Z -> true;
has_ascii_upper(<<_, Rest/binary>>) -> has_ascii_upper(Rest);
has_ascii_upper(<<>>) -> false.

ascii_low_byte(B) when B >= $A, B =< $Z -> B + 32;
ascii_low_byte(B) -> B.

-spec dispatch_chain(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch_chain(Name, Args, Ctx) ->
    case pinchpi_lib_stream:is_stream_builtin(Name) of
        true ->
            pinchpi_lib_stream:dispatch(Name, Args, Ctx);
        false ->
            case pinchpi_lib_pcre:dispatch_ctx(Name, Args, Ctx) of
                {ok, _, _} = Hit ->
                    Hit;
                error ->
                    case dispatch_ctx(Name, Args, Ctx) of
                        {ok, _, _} = Hit -> Hit;
                        error -> dispatch_stateless(Name, Args, Ctx)
                    end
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
                fun pinchpi_lib_crypto:dispatch/2,
                fun pinchpi_lib_date:dispatch/2,
                fun pinchpi_lib_sys:dispatch/2,
                fun pinchpi_lib_misc:dispatch/2
            ],
            Name,
            Args
        )
    of
        {ok, Res} ->
            {ok, Res, Ctx};
        error ->
            case pinchpi_lib_array:dispatch(Name, Args, Ctx) of
                {ok, _, _} = Hit -> Hit;
                error -> pinchpi_extension:dispatch(active_extensions(), Name, Args, Ctx)
            end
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
    {ErrObj, Ctx1} = new_str_instance(Cls, Msg, Ctx),
    _ = set_obj_prop(ErrObj, <<"file">>, pinchpi_eval:current_file(), Ctx1),
    {throw, ErrObj}.

new_str_instance(Cls, Str, Ctx) ->
    Arg = pinchpi_struct:ast(arg, #{
        value => pinchpi_struct:ast(literal, #{value => Str, kind => string})
    }),
    pinchpi_object:new_instance(Cls, [Arg], Ctx).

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
    run_ob_cb(<<"ob_end_flush">>, Cb, Buf, Flags, Ctx).

run_ob_cb(_Caller, undefined, Buf, _Flags, Ctx) ->
    {Buf, Ctx};
run_ob_cb(Caller, Cb, Buf, Flags, Ctx) ->
    PrevOut = pinchpi_context:get_output(Ctx),
    Ctx0 = pinchpi_context:io_op({set_stdout, <<>>}, Ctx),
    PrevIn = erlang:put(pinchpi_in_ob_handler, ob_handler_name(Cb)),
    Res =
        try
            pinchpi_func:with_internal_call(fun() ->
                pinchpi_func:invoke_callable(Cb, [{undefined, Buf}, {undefined, Flags}], Ctx0)
            end)
        after
            case PrevIn of
                undefined -> erlang:erase(pinchpi_in_ob_handler);
                _ -> erlang:put(pinchpi_in_ob_handler, PrevIn)
            end
        end,
    case Res of
        {{throw, _} = Sig, Ctx1} ->
            Ctx2 = pinchpi_context:io_op({set_stdout, PrevOut}, Ctx1),
            {Sig, Ctx2};
        {{fatal, _, _} = Sig, Ctx1} ->
            Ctx2 = pinchpi_context:io_op({set_stdout, PrevOut}, Ctx1),
            {Sig, Ctx2};
        {Val, Ctx1} ->
            HandlerOut = pinchpi_context:get_output(Ctx1),
            Ctx2 = pinchpi_context:io_op({set_stdout, <<>>}, Ctx1),
            Out =
                case Val of
                    false -> Buf;
                    _ -> pinchpi_eval:to_php_string(Val)
                end,
            case HandlerOut =/= <<>> of
                true ->
                    Name = ob_handler_name(Cb),
                    Msg =
                        <<Caller/binary, "(): Producing output from user output handler ",
                            Name/binary, " is deprecated">>,
                    case
                        pinchpi_eval:emit_php_error_or_throw(
                            8192, Msg, pinchpi_eval:current_line(), Ctx2
                        )
                    of
                        {{throw, _} = ThrowSig, CtxErr} ->
                            CtxRest = pinchpi_context:io_op({set_stdout, PrevOut}, CtxErr),
                            {{throw_with_out, ThrowSig, Out}, CtxRest};
                        {ok, CtxOk} ->
                            DepOut = pinchpi_context:get_output(CtxOk),
                            CtxRest = pinchpi_context:io_op({set_stdout, PrevOut}, CtxOk),
                            {<<DepOut/binary, Out/binary>>, CtxRest}
                    end;
                false ->
                    CtxRest = pinchpi_context:io_op({set_stdout, PrevOut}, Ctx2),
                    {Out, CtxRest}
            end
    end.

-spec dispatch_ctx(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch_ctx(<<"var_dump">>, Args, Ctx) ->
    pinchpi_lib_misc:var_dump(Args, Ctx);
dispatch_ctx(<<"serialize">>, [Val], Ctx) ->
    pinchpi_lib_misc:serialize_ctx(Val, Ctx);
dispatch_ctx(<<"unserialize">>, [Bin], Ctx) ->
    pinchpi_lib_misc:unserialize_ctx(Bin, Ctx);
dispatch_ctx(Name, [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = Obj | Rest], Ctx) when
    Name =:= <<"trim">> orelse Name =:= <<"ltrim">> orelse Name =:= <<"rtrim">>
->
    case pinchpi_object:to_string(Obj, Ctx) of
        {ok, {throw, _} = Sig, Ctx1} ->
            {ok, Sig, Ctx1};
        {ok, Str, Ctx1} when is_binary(Str) ->
            {ok, Res} = pinchpi_lib_string:dispatch(Name, [Str | Rest]),
            {ok, Res, Ctx1};
        {ok, Other, Ctx1} ->
            {ok,
                throw_lib_error(
                    <<"TypeError">>,
                    <<Name/binary, "(): Argument #1 ($string) must be of type string, ",
                        (pinchpi_eval:to_php_string(Other))/binary, " given">>,
                    Ctx1
                ),
                Ctx1};
        error ->
            Cls = maps:get(class, Obj, <<"Object">>),
            {ok,
                throw_lib_error(
                    <<"TypeError">>,
                    <<Name/binary, "(): Argument #1 ($string) must be of type string, ", Cls/binary,
                        " given">>,
                    Ctx
                ),
                Ctx}
    end;
dispatch_ctx(Name, [Arr], Ctx) when
    (Name =:= <<"implode">> orelse Name =:= <<"join">>) andalso is_map(Arr)
->
    {ok, implode_ctx(<<>>, Arr, Ctx), Ctx};
dispatch_ctx(Name, [Sep, Arr], Ctx) when
    (Name =:= <<"implode">> orelse Name =:= <<"join">>) andalso is_map(Arr)
->
    {ok, implode_ctx(pinchpi_eval:to_php_string(Sep), Arr, Ctx), Ctx};
dispatch_ctx(<<"str_rot13">>, [S], Ctx) when is_binary(S) ->
    {ok, Res} = pinchpi_lib_string:dispatch(<<"str_rot13">>, [S]),
    {ok, Res, Ctx};
dispatch_ctx(<<"str_rot13">>, Args, Ctx) ->
    Got = integer_to_binary(length(Args)),
    Msg = <<"str_rot13() expects exactly 1 argument, ", Got/binary, " given">>,
    {ok, throw_lib_error(<<"ArgumentCountError">>, Msg, Ctx), Ctx};
dispatch_ctx(<<"ob_start">>, Args, Ctx) ->
    case erlang:get(pinchpi_in_ob_handler) of
        undefined -> ob_start_impl(Args, Ctx);
        _ -> ob_reentrancy_fatal(<<"ob_start">>, Ctx)
    end;
dispatch_ctx(<<"ob_get_clean">>, _, Ctx) ->
    case get_ob_stack() of
        [#{prev := Prev, cb := Cb, flags := UFlags} | Rest] ->
            Cur = pinchpi_context:get_output(Ctx),
            case is_ob_clean_removable(UFlags) of
                true ->
                    erlang:put(pinchpi_ob_stack, Rest),
                    {ok, Cur, pinchpi_context:io_op({set_stdout, Prev}, Ctx)};
                false ->
                    ob_double_notice(
                        <<"ob_get_clean(): Failed to discard buffer of ">>,
                        <<"ob_get_clean(): Failed to delete buffer of ">>,
                        Cb,
                        Cur,
                        Ctx
                    )
            end;
        _ ->
            {ok, false, Ctx}
    end;
dispatch_ctx(<<"ob_get_contents">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [_ | _] -> {ok, pinchpi_context:get_output(Ctx), Ctx};
        _ -> {ok, false, Ctx}
    end;
dispatch_ctx(<<"ob_end_clean">>, _, Ctx) ->
    case get_ob_stack() of
        [#{prev := Prev, cb := Cb, started := IsStart, flags := UFlags} | Rest] ->
            case is_ob_clean_removable(UFlags) of
                true ->
                    Cur = pinchpi_context:get_output(Ctx),
                    Flags = ob_end_flags(IsStart, 10),
                    case run_ob_cb(Cb, Cur, Flags, Ctx) of
                        {{throw, _} = Sig, Ctx1} ->
                            erlang:put(pinchpi_ob_stack, Rest),
                            {ok, Sig, pinchpi_context:io_op({set_stdout, Prev}, Ctx1)};
                        {_, Ctx1} ->
                            erlang:put(pinchpi_ob_stack, Rest),
                            {ok, true, pinchpi_context:io_op({set_stdout, Prev}, Ctx1)}
                    end;
                false ->
                    ob_flag_fail(<<"ob_end_clean(): Failed to discard buffer of ">>, Cb, Ctx)
            end;
        _ ->
            ob_notice(<<"ob_end_clean(): Failed to delete buffer. No buffer to delete">>, Ctx)
    end;
dispatch_ctx(<<"ob_clean">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [#{cb := Cb, started := IsStart, flags := UFlags} = Entry | Rest] ->
            case (UFlags band 16) =/= 0 of
                true ->
                    Cur = pinchpi_context:get_output(Ctx),
                    Flags = ob_end_flags(IsStart, 2),
                    case run_ob_cb(<<"ob_clean">>, Cb, Cur, Flags, Ctx) of
                        {{throw, _} = Sig, Ctx1} ->
                            erlang:put(pinchpi_ob_stack, [Entry#{started => false} | Rest]),
                            {ok, Sig, pinchpi_context:io_op({set_stdout, <<>>}, Ctx1)};
                        {{throw_with_out, Sig, _}, Ctx1} ->
                            erlang:put(pinchpi_ob_stack, [Entry#{started => false} | Rest]),
                            {ok, Sig, pinchpi_context:io_op({set_stdout, <<>>}, Ctx1)};
                        {{fatal, _, _} = Sig, Ctx1} ->
                            {ok, Sig, Ctx1};
                        {_, Ctx1} ->
                            erlang:put(pinchpi_ob_stack, [Entry#{started => false} | Rest]),
                            {ok, true, pinchpi_context:io_op({set_stdout, <<>>}, Ctx1)}
                    end;
                false ->
                    ob_flag_fail(<<"ob_clean(): Failed to delete buffer of ">>, Cb, Ctx)
            end;
        _ ->
            ob_notice(<<"ob_clean(): Failed to delete buffer. No buffer to delete">>, Ctx)
    end;
dispatch_ctx(<<"ob_flush">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [#{prev := Prev, disabled := true} = Entry | Rest] ->
            Cur = pinchpi_context:get_output(Ctx),
            erlang:put(pinchpi_ob_stack, [Entry#{prev => <<Prev/binary, Cur/binary>>} | Rest]),
            {ok, true, pinchpi_context:io_op({set_stdout, <<>>}, Ctx)};
        [#{prev := Prev, cb := Cb, started := IsStart, flags := UFlags} = Entry | Rest] ->
            case (UFlags band 32) =/= 0 of
                true ->
                    Cur = pinchpi_context:get_output(Ctx),
                    Flags = ob_end_flags(IsStart, 4),
                    case run_ob_cb(<<"ob_flush">>, Cb, Cur, Flags, Ctx) of
                        {{throw, _} = Sig, Ctx1} ->
                            NewEntry = Entry#{
                                prev => <<Prev/binary, Cur/binary>>,
                                cb => undefined,
                                started => false,
                                disabled => true
                            },
                            erlang:put(pinchpi_ob_stack, [NewEntry | Rest]),
                            {ok, Sig, pinchpi_context:io_op({set_stdout, <<>>}, Ctx1)};
                        {{throw_with_out, Sig, HandlerOut}, Ctx1} ->
                            NewEntry = Entry#{
                                prev => <<Prev/binary, HandlerOut/binary>>,
                                cb => undefined,
                                started => false,
                                disabled => true
                            },
                            erlang:put(pinchpi_ob_stack, [NewEntry | Rest]),
                            {ok, Sig, pinchpi_context:io_op({set_stdout, <<>>}, Ctx1)};
                        {{fatal, _, _} = Sig, Ctx1} ->
                            {ok, Sig, Ctx1};
                        {Out, Ctx1} ->
                            NewEntry = Entry#{
                                prev => <<Prev/binary, Out/binary>>,
                                started => false
                            },
                            erlang:put(pinchpi_ob_stack, [NewEntry | Rest]),
                            {ok, true, pinchpi_context:io_op({set_stdout, <<>>}, Ctx1)}
                    end;
                false ->
                    ob_flag_fail(<<"ob_flush(): Failed to flush buffer of ">>, Cb, Ctx)
            end;
        _ ->
            ob_notice(<<"ob_flush(): Failed to flush buffer. No buffer to flush">>, Ctx)
    end;
dispatch_ctx(<<"ob_end_flush">>, _, Ctx) ->
    case erlang:get(pinchpi_in_ob_handler) of
        undefined -> ob_do_end_flush(<<"ob_end_flush">>, true, Ctx);
        _ -> ob_reentrancy_fatal(<<"ob_end_flush">>, Ctx)
    end;
dispatch_ctx(<<"ob_get_level">>, _, Ctx) ->
    Lvl =
        case erlang:get(pinchpi_ob_stack) of
            L when is_list(L) -> length(L);
            _ -> 0
        end,
    {ok, Lvl, Ctx};
dispatch_ctx(<<"ob_get_length">>, _, Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [_ | _] -> {ok, byte_size(pinchpi_context:get_output(Ctx)), Ctx};
        _ -> {ok, false, Ctx}
    end;
dispatch_ctx(<<"ob_get_flush">>, _, Ctx) ->
    case erlang:get(pinchpi_in_ob_handler) of
        undefined -> ob_do_end_flush(<<"ob_get_flush">>, false, Ctx);
        _ -> ob_reentrancy_fatal(<<"ob_get_flush">>, Ctx)
    end;
dispatch_ctx(<<"ob_list_handlers">>, _, Ctx) ->
    Handlers =
        case erlang:get(pinchpi_ob_stack) of
            L when is_list(L) -> [ob_handler_name(Cb) || #{cb := Cb} <- lists:reverse(L)];
            _ -> []
        end,
    {ok, list_to_php_array(Handlers), Ctx};
dispatch_ctx(<<"ob_get_status">>, Args, Ctx) ->
    Full =
        case Args of
            [F | _] -> to_bool(F);
            [] -> false
        end,
    Stack = get_ob_stack(),
    Res =
        case {Full, Stack} of
            {false, []} ->
                pinchpi_array:new();
            {false, [Entry | _]} ->
                ob_status_entry(
                    Entry, length(Stack) - 1, byte_size(pinchpi_context:get_output(Ctx))
                );
            {true, _} ->
                Rev = lists:reverse(Stack),
                {Entries, _} = lists:mapfoldl(
                    fun(Entry, Idx) ->
                        {ob_status_entry(Entry, Idx, 0), Idx + 1}
                    end,
                    0,
                    Rev
                ),
                list_to_php_array(Entries)
        end,
    {ok, Res, Ctx};
dispatch_ctx(<<"ob_implicit_flush">>, Args, Ctx) ->
    Val =
        case Args of
            [V | _] -> to_bool(V);
            [] -> true
        end,
    erlang:put(pinchpi_implicit_flush, Val),
    {ok, undefined, Ctx};
dispatch_ctx(<<"flush">>, _, Ctx) ->
    {ok, undefined, Ctx};
dispatch_ctx(<<"phpcredits">>, _Args, Ctx) ->
    {ok, true, pinchpi_context:write_output(Ctx, <<"PHP Credits\n">>)};
dispatch_ctx(<<"output_add_rewrite_var">>, [Name, Val], Ctx) when
    is_binary(Name) andalso is_binary(Val)
->
    {ok, true, Ctx};
dispatch_ctx(<<"output_reset_rewrite_vars">>, [], Ctx) ->
    {ok, true, Ctx};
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
    {ok, is_callable_val(Fn, Ctx), Ctx};
dispatch_ctx(
    <<"printf">>, [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = Obj | Args], Ctx
) ->
    case coerce_obj_fmt(<<"printf">>, Obj, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {ok, Sig, Ctx1};
        {Fmt, Ctx1} -> do_printf(Fmt, Args, Ctx1)
    end;
dispatch_ctx(<<"printf">>, [Fmt | Args], Ctx) when is_binary(Fmt) ->
    do_printf(Fmt, Args, Ctx);
dispatch_ctx(<<"vprintf">>, [Fmt, Args], Ctx) when is_binary(Fmt) ->
    do_printf(Fmt, pinchpi_array:values(Args), Ctx);
dispatch_ctx(<<"fprintf">>, [Fp, Fmt | Args], Ctx) when is_binary(Fmt) ->
    case do_sprintf(Fmt, Args, Ctx) of
        {ok, Bin} -> pinchpi_lib_stream:dispatch(<<"fwrite">>, [Fp, Bin], Ctx);
        {throw, _} = Err -> {ok, Err, Ctx}
    end;
dispatch_ctx(
    <<"sprintf">>, [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = Obj | Args], Ctx
) ->
    case coerce_obj_fmt(<<"sprintf">>, Obj, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {ok, Sig, Ctx1};
        {Fmt, Ctx1} -> do_sprintf_ctx(Fmt, Args, Ctx1)
    end;
dispatch_ctx(<<"sprintf">>, [Fmt | Args], Ctx) when is_binary(Fmt) ->
    do_sprintf_ctx(Fmt, Args, Ctx);
dispatch_ctx(<<"vsprintf">>, [Fmt, Args], Ctx) when is_binary(Fmt) ->
    do_sprintf_ctx(Fmt, pinchpi_array:values(Args), Ctx);
dispatch_ctx(<<"class_exists">>, [Name | Rest], Ctx) when is_binary(Name) ->
    Ctx1 = maybe_autoload(autoload_opt(Rest), Name, Ctx),
    {ok, pinchpi_context:get_class(Ctx1, Name) =/= error, Ctx1};
dispatch_ctx(<<"compact">>, Args, Ctx) ->
    Frame = pinchpi_context:current_frame(Ctx),
    {ok, build_compact(Args, Frame, pinchpi_array:new()), Ctx};
dispatch_ctx(<<"get_object_vars">>, [Obj], Ctx) ->
    case Obj of
        #{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} ->
            {ok, pinchpi_object:get_object_vars(Obj, Ctx), Ctx};
        _ ->
            {ok, pinchpi_array:new(), Ctx}
    end;
dispatch_ctx(<<"property_exists">>, [ObjOrCls, Prop], Ctx) when is_binary(Prop) ->
    {ok, check_prop_exists(ObjOrCls, Prop, Ctx), Ctx};
dispatch_ctx(<<"extension_loaded">>, [Ext], Ctx) when is_binary(Ext) ->
    {ok, lists:member(string:lowercase(Ext), loaded_extensions()), Ctx};
dispatch_ctx(<<"get_loaded_extensions">>, _, Ctx) ->
    Arr = lists:foldl(
        fun(E, A) -> pinchpi_array:append(A, E) end,
        pinchpi_array:new(),
        loaded_extensions()
    ),
    {ok, Arr, Ctx};
dispatch_ctx(<<"is_countable">>, [Val], Ctx) ->
    IsC =
        pinchpi_struct:is_struct(Val, 'Elixir.PinchPi.Runtime.Array') orelse
            (pinchpi_struct:is_struct(Val, 'Elixir.PinchPi.Runtime.Object') andalso
                pinchpi_object:is_subclass_or_impl(maps:get(class, Val), <<"Countable">>, Ctx)),
    {ok, IsC, Ctx};
dispatch_ctx(<<"is_integer">>, [Val], Ctx) ->
    {ok, is_integer(Val), Ctx};
dispatch_ctx(
    <<"spl_object_id">>, [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', id := Id}], Ctx
) ->
    {ok, Id, Ctx};
dispatch_ctx(<<"error_get_last">>, [], Ctx) ->
    {ok, undefined, Ctx};
dispatch_ctx(<<"json_last_error">>, [], Ctx) ->
    {ok, 0, Ctx};
dispatch_ctx(<<"json_last_error_msg">>, [], Ctx) ->
    {ok, <<"No error">>, Ctx};
dispatch_ctx(<<"setcookie">>, _, Ctx) ->
    {ok, true, Ctx};
dispatch_ctx(<<"md5_file">>, [Path | Rest], Ctx) when is_binary(Path) ->
    sandbox_hash_file(<<"md5">>, Path, Rest, Ctx);
dispatch_ctx(<<"sha1_file">>, [Path | Rest], Ctx) when is_binary(Path) ->
    sandbox_hash_file(<<"sha1">>, Path, Rest, Ctx);
dispatch_ctx(<<"hash_file">>, [Algo, Path | Rest], Ctx) when
    is_binary(Algo) andalso is_binary(Path)
->
    sandbox_hash_file(Algo, Path, Rest, Ctx);
dispatch_ctx(<<"spl_autoload_register">>, Args, Ctx) ->
    {Cb, Prepend} =
        case Args of
            [] -> {<<"spl_autoload">>, false};
            [F] -> {F, false};
            [F, _Throw] -> {F, false};
            [F, _Throw, P | _] -> {F, to_bool(P)}
        end,
    Cur = get_autoloaders(),
    NewList =
        case lists:member(Cb, Cur) of
            true -> Cur;
            false when Prepend -> [Cb | Cur];
            false -> Cur ++ [Cb]
        end,
    erlang:put(pinchpi_autoloaders, NewList),
    {ok, true, Ctx};
dispatch_ctx(<<"spl_autoload_unregister">>, [Cb | _], Ctx) ->
    Cur = get_autoloaders(),
    NewList = lists:delete(Cb, Cur),
    erlang:put(pinchpi_autoloaders, NewList),
    {ok, length(NewList) < length(Cur), Ctx};
dispatch_ctx(<<"spl_autoload_functions">>, [], Ctx) ->
    {ok, list_to_php_array(get_autoloaders()), Ctx};
dispatch_ctx(<<"spl_autoload_call">>, [Cls], Ctx) when is_binary(Cls) ->
    {_, Ctx1} = pinchpi_object:try_autoload(Cls, Ctx),
    {ok, undefined, Ctx1};
dispatch_ctx(<<"get_declared_classes">>, [], Ctx) ->
    {ok, list_to_php_array(pinchpi_context:io_op(list_classes, Ctx)), Ctx};
dispatch_ctx(<<"class_alias">>, [Orig, Alias | Rest], Ctx) when
    is_binary(Orig) andalso is_binary(Alias)
->
    CleanOrig = string:trim(Orig, leading, [$\\]),
    CleanAlias = string:trim(Alias, leading, [$\\]),
    Ctx1 = maybe_autoload(autoload_opt(Rest), CleanOrig, Ctx),
    case pinchpi_context:get_class(Ctx1, CleanOrig) of
        {ok, Def} -> {ok, true, pinchpi_context:register_class(Ctx1, CleanAlias, Def)};
        error -> {ok, false, Ctx1}
    end;
dispatch_ctx(<<"function_exists">>, [Name], Ctx) when is_binary(Name) ->
    Exists = pinchpi_context:get_func(Ctx, Name) =/= error orelse has_builtin(Name),
    {ok, Exists, Ctx};
dispatch_ctx(<<"interface_exists">>, [Name | Rest], Ctx) when is_binary(Name) ->
    Ctx1 = maybe_autoload(autoload_opt(Rest), Name, Ctx),
    Exists =
        case pinchpi_context:get_class(Ctx1, Name) of
            {ok, #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef'}} -> true;
            _ -> false
        end,
    {ok, Exists, Ctx1};
dispatch_ctx(<<"trait_exists">>, [Name | Rest], Ctx) when is_binary(Name) ->
    Ctx1 = maybe_autoload(autoload_opt(Rest), Name, Ctx),
    Exists =
        case pinchpi_context:get_class(Ctx1, Name) of
            {ok, #{'__struct__' := 'Elixir.PinchPi.AST.TraitDef'}} -> true;
            _ -> false
        end,
    {ok, Exists, Ctx1};
dispatch_ctx(<<"get_parent_class">>, [Arg], Ctx) ->
    {ok, parent_class_of(Arg, Ctx), Ctx};
dispatch_ctx(<<"method_exists">>, [ObjOrCls, Method], Ctx) when is_binary(Method) ->
    {ok, pinchpi_object:method_exists(ObjOrCls, Method, Ctx), Ctx};
dispatch_ctx(<<"is_a">>, [Obj, Cls | Rest], Ctx) when is_binary(Cls) ->
    AllowStr =
        case Rest of
            [Flag | _] -> pinchpi_eval:to_php_bool(Flag);
            [] -> false
        end,
    Res =
        case {Obj, AllowStr} of
            {C, true} when is_binary(C) ->
                pinchpi_object:instance_of(
                    pinchpi_struct:runtime(object, #{class => C, properties => #{}, id => 0}),
                    Cls,
                    Ctx
                );
            _ ->
                pinchpi_object:instance_of(Obj, Cls, Ctx)
        end,
    {ok, Res, Ctx};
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
    invoke_user_func(<<"call_user_func">>, Fn, Args, Ctx);
dispatch_ctx(<<"call_user_func_array">>, [Fn, Arr], Ctx) ->
    invoke_user_func(<<"call_user_func_array">>, Fn, pinchpi_array:values(Arr), Ctx);
dispatch_ctx(<<"date_diff">>, [A, B], Ctx) ->
    php_date_diff(A, B, Ctx);
dispatch_ctx(<<"date_create">>, Args, Ctx) ->
    php_date_create(<<"DateTime">>, Args, Ctx);
dispatch_ctx(<<"date_create_immutable">>, Args, Ctx) ->
    php_date_create(<<"DateTimeImmutable">>, Args, Ctx);
dispatch_ctx(<<"date_create_from_format">>, [Fmt, Str | Rest], Ctx) ->
    php_date_create_from_format(<<"DateTime">>, Fmt, Str, Rest, Ctx);
dispatch_ctx(<<"date_create_immutable_from_format">>, [Fmt, Str | Rest], Ctx) ->
    php_date_create_from_format(<<"DateTimeImmutable">>, Fmt, Str, Rest, Ctx);
dispatch_ctx(
    <<"date_format">>, [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = Obj, Fmt], Ctx
) when
    is_binary(Fmt)
->
    Arg = pinchpi_struct:ast(arg, #{
        value => pinchpi_struct:ast(literal, #{value => Fmt, kind => string})
    }),
    {Res, Ctx1} = pinchpi_object:call_method(Obj, <<"format">>, [Arg], false, Ctx),
    {ok, Res, Ctx1};
dispatch_ctx(<<"timezone_open">>, [Tz], Ctx) when is_binary(Tz) ->
    Arg = pinchpi_struct:ast(arg, #{
        value => pinchpi_struct:ast(literal, #{value => Tz, kind => string})
    }),
    {Obj, Ctx1} = pinchpi_object:new_instance(<<"DateTimeZone">>, [Arg], Ctx),
    {ok, Obj, Ctx1};
dispatch_ctx(<<"eval">>, [Code], Ctx) when is_binary(Code) ->
    PrevFile = pinchpi_eval:current_file(),
    LineBin = integer_to_binary(pinchpi_eval:current_line()),
    EvalFile = <<PrevFile/binary, "(", LineBin/binary, ") : eval()'d code">>,
    erlang:put(pinchpi_current_file, EvalFile),
    try
        case pinchpi_parser:parse(<<"<?php ", Code/binary>>) of
            {ok, AST} ->
                case pinchpi_validator:validate(AST) of
                    ok ->
                        {Res, Ctx1} = pinchpi_eval:eval_ast(AST, Ctx),
                        case Res of
                            {fatal, Msg, Line} ->
                                erlang:put(pinchpi_fatal_file, EvalFile),
                                {ok, {fatal, Msg, Line}, Ctx1};
                            {return, V} ->
                                {ok, V, Ctx1};
                            _ ->
                                {ok, undefined, Ctx1}
                        end;
                    {error, {_, Line, Msg}} ->
                        erlang:put(pinchpi_fatal_file, EvalFile),
                        {ok, {fatal, Msg, Line}, Ctx}
                end;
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
    User = list_to_php_array(pinchpi_context:io_op(list_funcs, Ctx1)),
    Res = pinchpi_array:from_map(#{
        <<"internal">> => Internal, <<"user">> => User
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
dispatch_ctx(<<"json_encode">>, [Val | _], Ctx) ->
    {ok, pinchpi_lib_json:encode(Val, Ctx), Ctx};
dispatch_ctx(<<"json_decode">>, [Bin], Ctx) ->
    {ok, pinchpi_lib_json:decode(Bin, false, Ctx), Ctx};
dispatch_ctx(<<"json_decode">>, [Bin, Assoc | Rest], Ctx) ->
    Flags =
        case Rest of
            [_Depth, F | _] when is_integer(F) -> F;
            _ -> 0
        end,
    AsAssoc =
        case Assoc of
            true -> true;
            undefined -> (Flags band 1) =/= 0;
            _ -> to_bool(Assoc)
        end,
    {ok, pinchpi_lib_json:decode(Bin, AsAssoc, Ctx), Ctx};
dispatch_ctx(<<"json_validate">>, [Bin], Ctx) ->
    {ok, pinchpi_lib_json:validate(Bin), Ctx};
dispatch_ctx(Name, Args, Ctx) when Name =:= <<"exit">> orelse Name =:= <<"die">> ->
    case Args of
        [Code | _] when is_integer(Code) ->
            erlang:put(pinchpi_pending_signal, {exit, Code}),
            {ok, Code, Ctx};
        [Msg | _] when is_binary(Msg) ->
            Ctx1 = pinchpi_context:write_output(Ctx, Msg),
            erlang:put(pinchpi_pending_signal, {exit, 0}),
            {ok, 0, Ctx1};
        _ ->
            erlang:put(pinchpi_pending_signal, {exit, 0}),
            {ok, 0, Ctx}
    end;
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
dispatch_ctx(<<"get_class_methods">>, [ClsOrObj], Ctx0) ->
    ClsName =
        case ClsOrObj of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := C} -> C;
            B when is_binary(B) -> B;
            _ -> <<>>
        end,
    {_, Ctx} =
        case ClsName =/= <<>> of
            true -> pinchpi_object:try_autoload(ClsName, Ctx0);
            false -> {false, Ctx0}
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
    Lower = ascii_lower(Name),
    pinchpi_lib_stream:is_stream_builtin(Lower) orelse
        lists:member(Lower, builtin_names()) orelse
        pinchpi_extension:has_function(active_extensions(), Lower).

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
        <<"dirname">>,
        <<"header">>,
        <<"header_remove">>,
        <<"headers_sent">>,
        <<"headers_list">>,
        <<"http_response_code">>,
        <<"str_rot13">>,
        <<"chr">>,
        <<"ord">>,
        <<"substr_count">>,
        <<"str_pad">>,
        <<"range">>,
        <<"current">>,
        <<"reset">>,
        <<"next">>,
        <<"prev">>,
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
        <<"ob_get_length">>,
        <<"ob_get_flush">>,
        <<"ob_list_handlers">>,
        <<"ob_get_status">>,
        <<"ob_implicit_flush">>,
        <<"flush">>,
        <<"phpcredits">>,
        <<"output_add_rewrite_var">>,
        <<"output_reset_rewrite_vars">>,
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
        <<"spl_autoload_unregister">>,
        <<"spl_autoload_functions">>,
        <<"spl_autoload_call">>,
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
        <<"base_convert">>,
        <<"fmod">>,
        <<"log10">>,
        <<"is_nan">>,
        <<"is_finite">>,
        <<"is_infinite">>,
        <<"preg_match">>,
        <<"preg_match_all">>,
        <<"preg_replace">>,
        <<"preg_replace_callback">>,
        <<"preg_split">>,
        <<"preg_quote">>,
        <<"urlencode">>,
        <<"parse_url">>,
        <<"urldecode">>,
        <<"constant">>,
        <<"mktime">>,
        <<"gmmktime">>,
        <<"date">>,
        <<"gmdate">>,
        <<"strtotime">>,
        <<"microtime">>,
        <<"date_default_timezone_get">>,
        <<"getdate">>,
        <<"checkdate">>,
        <<"timezone_identifiers_list">>,
        <<"timezone_offset_get">>,
        <<"timezone_transitions_get">>,
        <<"md5">>,
        <<"md5_file">>,
        <<"sha1">>,
        <<"sha1_file">>,
        <<"crc32">>,
        <<"hash">>,
        <<"hash_hmac">>,
        <<"hash_file">>,
        <<"hash_equals">>,
        <<"hash_init">>,
        <<"hash_update">>,
        <<"hash_final">>,
        <<"hash_algos">>,
        <<"hash_hmac_algos">>,
        <<"random_bytes">>,
        <<"random_int">>,
        <<"mt_rand">>,
        <<"rand">>,
        <<"password_hash">>,
        <<"password_verify">>,
        <<"password_needs_rehash">>,
        <<"crypt">>,
        <<"htmlspecialchars">>,
        <<"htmlspecialchars_decode">>,
        <<"strip_tags">>,
        <<"base64_encode">>,
        <<"base64_decode">>,
        <<"quoted_printable_encode">>,
        <<"quoted_printable_decode">>,
        <<"chop">>,
        <<"stristr">>,
        <<"str_ireplace">>,
        <<"strripos">>,
        <<"strspn">>,
        <<"strcspn">>,
        <<"strpbrk">>,
        <<"substr_replace">>,
        <<"substr_compare">>,
        <<"strnatcasecmp">>,
        <<"ucwords">>,
        <<"chunk_split">>,
        <<"wordwrap">>,
        <<"number_format">>,
        <<"addcslashes">>,
        <<"stripcslashes">>,
        <<"escapeshellarg">>,
        <<"escapeshellcmd">>,
        <<"http_build_query">>,
        <<"basename">>,
        <<"pathinfo">>,
        <<"ctype_digit">>,
        <<"ctype_upper">>,
        <<"ctype_alnum">>,
        <<"ctype_print">>,
        <<"mb_internal_encoding">>,
        <<"mb_convert_encoding">>,
        <<"mb_check_encoding">>,
        <<"mb_strtolower">>,
        <<"mb_stripos">>,
        <<"mb_detect_encoding">>,
        <<"mb_list_encodings">>,
        <<"mb_substitute_character">>,
        <<"mb_scrub">>,
        <<"sizeof">>,
        <<"array_unshift">>,
        <<"array_fill_keys">>,
        <<"array_intersect_key">>,
        <<"array_diff_key">>,
        <<"array_intersect_assoc">>,
        <<"array_diff_assoc">>,
        <<"array_replace">>,
        <<"array_replace_recursive">>,
        <<"array_column">>,
        <<"array_change_key_case">>,
        <<"array_rand">>,
        <<"uasort">>,
        <<"uksort">>,
        <<"shuffle">>,
        <<"natsort">>,
        <<"natcasesort">>,
        <<"compact">>,
        <<"get_object_vars">>,
        <<"property_exists">>,
        <<"get_class_methods">>,
        <<"get_class_vars">>,
        <<"extension_loaded">>,
        <<"get_loaded_extensions">>,
        <<"is_countable">>,
        <<"is_integer">>,
        <<"spl_object_id">>,
        <<"error_get_last">>,
        <<"json_last_error">>,
        <<"json_last_error_msg">>,
        <<"setcookie">>,
        <<"headers_sent">>,
        <<"header_remove">>,
        <<"headers_list">>,
        <<"version_compare">>,
        <<"gzencode">>,
        <<"gzdecode">>,
        <<"gzcompress">>,
        <<"gzuncompress">>,
        <<"gzdeflate">>,
        <<"gzinflate">>,
        <<"ip2long">>,
        <<"long2ip">>,
        <<"inet_pton">>,
        <<"inet_ntop">>,
        <<"filter_var">>,
        <<"pack">>,
        <<"unpack">>,
        <<"php_uname">>,
        <<"gethostname">>,
        <<"getmypid">>,
        <<"zend_version">>,
        <<"sleep">>,
        <<"ignore_user_abort">>,
        <<"clearstatcache">>,
        <<"get_html_translation_table">>,
        <<"sscanf">>,
        <<"flock">>,
        <<"fflush">>,
        <<"ftruncate">>,
        <<"readfile">>,
        <<"move_uploaded_file">>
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

-spec invoke_user_func(binary(), term(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()}.
invoke_user_func(Caller, Fn, Args, Ctx) ->
    case check_callback_valid(Caller, Fn, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {ok, Sig, Ctx1};
        {ok, Ctx1} ->
            {Res, Ctx2} = pinchpi_func:invoke_callable(Fn, [{undefined, A} || A <- Args], Ctx1),
            {ok, Res, Ctx2}
    end.

check_callback_valid(Caller, Fn, Ctx) when is_binary(Fn) ->
    case binary:split(Fn, <<"::">>) of
        [Cls, Method] -> check_static_cb(Caller, Cls, Method, Ctx);
        [_] -> {ok, Ctx}
    end;
check_callback_valid(Caller, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr, Ctx) ->
    case pinchpi_array:values(Arr) of
        [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}, Method] when
            is_binary(Method)
        ->
            check_method_cb(Caller, Cls, Method, Ctx);
        [Cls, Method] when is_binary(Cls) andalso is_binary(Method) ->
            check_static_cb(Caller, Cls, Method, Ctx);
        _ ->
            {ok, Ctx}
    end;
check_callback_valid(_, _, Ctx) ->
    {ok, Ctx}.

check_static_cb(Caller, Cls, Method, Ctx) ->
    case binary:split(Method, <<"::">>) of
        [BaseCls, MName] ->
            check_method_cb(Caller, BaseCls, MName, Ctx);
        [_] ->
            {_, Ctx1} = pinchpi_object:try_autoload(Cls, Ctx),
            case pinchpi_context:get_class(Ctx1, Cls) of
                error ->
                    Msg =
                        <<Caller/binary, "(): Argument #1 ($callback) must be a valid callback, ",
                            "class \"", Cls/binary, "\" not found">>,
                    {throw_lib_error(<<"TypeError">>, Msg, Ctx1), Ctx1};
                {ok, _} ->
                    check_method_cb(Caller, Cls, Method, Ctx1)
            end
    end.

check_method_cb(Caller, Cls, Method, Ctx) ->
    Ctx0 =
        case binary:match(Method, <<"::">>) of
            nomatch ->
                Ctx;
            _ ->
                MsgDep =
                    <<"Callables of the form [\"", Cls/binary, "\", \"", Method/binary,
                        "\"] are deprecated">>,
                pinchpi_eval:emit_php_error(8192, MsgDep, pinchpi_eval:current_line(), Ctx)
        end,
    {TargetCls, TargetM} =
        case binary:split(Method, <<"::">>) of
            [C, M] -> {C, M};
            _ -> {Cls, Method}
        end,
    case pinchpi_object:find_method_owner(TargetCls, TargetM, Ctx0) of
        {ok, #{body := undefined}, Owner} ->
            Msg =
                <<Caller/binary, "(): Argument #1 ($callback) must be a valid callback, ",
                    "cannot call abstract method ", Owner/binary, "::", TargetM/binary, "()">>,
            {throw_lib_error(<<"TypeError">>, Msg, Ctx0), Ctx0};
        {ok, #{visibility := Vis}, Owner} when Vis =/= public ->
            CurCls = pinchpi_context:get_current_class(Ctx0),
            case pinchpi_object:check_visibility(Vis, Owner, CurCls, Ctx0) of
                ok ->
                    {ok, Ctx0};
                {error, VisStr} ->
                    Msg =
                        <<Caller/binary, "(): Argument #1 ($callback) must be a valid callback, ",
                            "cannot access ", VisStr/binary, " method ", Owner/binary, "::",
                            TargetM/binary, "()">>,
                    {throw_lib_error(<<"TypeError">>, Msg, Ctx0), Ctx0}
            end;
        _ ->
            {ok, Ctx0}
    end.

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
    DateTimeIface = pinchpi_struct:ast(interface_def, #{name => <<"DateTimeInterface">>}),
    {ok, [#{members := TzMembers}]} = pinchpi_parser:parse(
        <<
            "<?php class DateTimeZone { "
            "public const AFRICA = 1; "
            "public const AMERICA = 2; "
            "public const ANTARCTICA = 4; "
            "public const ARCTIC = 8; "
            "public const ASIA = 16; "
            "public const ATLANTIC = 32; "
            "public const AUSTRALIA = 64; "
            "public const EUROPE = 128; "
            "public const INDIAN = 256; "
            "public const PACIFIC = 512; "
            "public const UTC = 1024; "
            "public const ALL = 2047; "
            "public const ALL_WITH_BC = 4095; "
            "public const PER_COUNTRY = 4096; "
            "public function __construct(string $timezone) { $this->__tz = $timezone; } "
            "public function getName(): string { return $this->__tz; } "
            "public function getOffset(DateTimeInterface $datetime): int { "
            "return timezone_offset_get($this, $datetime); } "
            "public function getTransitions(int $begin = 0, int $end = 0) { "
            "return timezone_transitions_get($this, $begin, $end); } "
            "public function getLocation() { return []; } "
            "public static function listIdentifiers("
            "int $group = 2047, ?string $cc = null): array { "
            "return timezone_identifiers_list($group, $cc); } "
            "}"
        >>
    ),
    DateTimeZoneClass = pinchpi_struct:ast(class_def, #{
        name => <<"DateTimeZone">>, members => TzMembers
    }),
    {ok, [#{members := DtMembers}]} = pinchpi_parser:parse(
        <<
            "<?php class DateTime { "
            "function __construct(string $datetime = 'now', ?DateTimeZone $timezone = null) { "
            "$this->__dt = $datetime; "
            "$this->__ts = ($datetime === 'now' || $datetime === '') ? time() "
            ": (strtotime($datetime) ?: time()); "
            "$this->__tz = $timezone ?? new DateTimeZone(date_default_timezone_get()); } "
            "function format(string $format): string { return date($format, $this->__ts); } "
            "function getTimestamp(): int { return $this->__ts; } "
            "function getOffset(): int { return $this->__tz->getOffset($this); } "
            "function getTimezone() { return $this->__tz; } "
            "function setTimezone(DateTimeZone $timezone) { "
            "$this->__tz = $timezone; return $this; } "
            "function diff(DateTimeInterface $target) { return date_diff($this, $target); } "
            "public static function createFromFormat("
            "string $format, string $datetime, ?DateTimeZone $timezone = null) { "
            "return static::class === 'DateTimeImmutable' "
            "? date_create_immutable_from_format($format, $datetime, $timezone) "
            ": date_create_from_format($format, $datetime, $timezone); } "
            "}"
        >>
    ),
    DateTimeClass = pinchpi_struct:ast(class_def, #{
        name => <<"DateTime">>, implements => [<<"DateTimeInterface">>], members => DtMembers
    }),
    DateTimeImmClass = pinchpi_struct:ast(class_def, #{
        name => <<"DateTimeImmutable">>,
        implements => [<<"DateTimeInterface">>],
        members => DtMembers
    }),
    DateIntervalClass = pinchpi_struct:ast(class_def, #{name => <<"DateInterval">>}),
    {ok, SplClasses} = pinchpi_parser:parse(
        <<
            "<?php "
            "class SplFileInfo { "
            "  public function __construct(string $filename) { $this->__p = $filename; } "
            "  public function getPathname(): string { return $this->__p; } "
            "  public function getFilename(): string { return basename($this->__p); } "
            "  public function isDir(): bool { return is_dir($this->__p); } "
            "  public function isFile(): bool { return is_file($this->__p); } "
            "  public function __toString(): string { return $this->__p; } "
            "} "
            "class RecursiveDirectoryIterator implements Iterator { "
            "  public const SKIP_DOTS = 4096; "
            "  public const CURRENT_AS_PATHNAME = 32; "
            "  public function __construct(string $dir, int $flags = 0) { "
            "    $this->__dir = rtrim($dir, '/'); "
            "    $this->__flags = $flags; "
            "    $this->__idx = 0; "
            "    $this->__entries = []; "
            "    $items = scandir($this->__dir); "
            "    if (is_array($items)) { "
            "      foreach ($items as $it) { "
            "        if ($it === '.' || $it === '..') continue; "
            "        $this->__entries[] = $this->__dir . '/' . $it; "
            "      } "
            "    } "
            "  } "
            "  public function rewind(): void { $this->__idx = 0; } "
            "  public function valid(): bool { "
            "    return isset($this->__entries[$this->__idx]); "
            "  } "
            "  public function current(): mixed { "
            "    $p = $this->__entries[$this->__idx]; "
            "    return ($this->__flags & 32) ? $p : new SplFileInfo($p); "
            "  } "
            "  public function key(): mixed { return $this->__entries[$this->__idx]; } "
            "  public function next(): void { $this->__idx++; } "
            "  public function hasChildren(): bool { "
            "    return is_dir($this->__entries[$this->__idx]); "
            "  } "
            "  public function getChildren(): RecursiveDirectoryIterator { "
            "    $child = $this->__entries[$this->__idx]; "
            "    return new RecursiveDirectoryIterator($child, $this->__flags); "
            "  } "
            "} "
            "class RecursiveIteratorIterator implements Iterator { "
            "  public const LEAVES_ONLY = 0; "
            "  public const SELF_FIRST = 1; "
            "  public const CHILD_FIRST = 2; "
            "  public function __construct($it, int $mode = 0) { "
            "    $this->__items = []; "
            "    $this->__idx = 0; "
            "    $this->collect($it, $mode); "
            "  } "
            "  private function collect($it, int $mode): void { "
            "    for ($it->rewind(); $it->valid(); $it->next()) { "
            "      $k = $it->key(); $v = $it->current(); "
            "      if ($it->hasChildren()) { "
            "        if ($mode === 1) { $this->__items[] = [$k, $v]; } "
            "        $this->collect($it->getChildren(), $mode); "
            "        if ($mode === 2) { $this->__items[] = [$k, $v]; } "
            "      } else { "
            "        $this->__items[] = [$k, $v]; "
            "      } "
            "    } "
            "  } "
            "  public function rewind(): void { $this->__idx = 0; } "
            "  public function valid(): bool { "
            "    return isset($this->__items[$this->__idx]); "
            "  } "
            "  public function current(): mixed { return $this->__items[$this->__idx][1]; } "
            "  public function key(): mixed { return $this->__items[$this->__idx][0]; } "
            "  public function next(): void { $this->__idx++; } "
            "} "
            "class RegexIterator implements Iterator { "
            "  public const GET_MATCH = 1; "
            "  public const ALL_MATCHES = 2; "
            "  public const SPLIT = 3; "
            "  public const REPLACE = 4; "
            "  public function __construct(Iterator $it, string $pattern, int $mode = 0) { "
            "    $this->__items = []; "
            "    $this->__idx = 0; "
            "    for ($it->rewind(); $it->valid(); $it->next()) { "
            "      $k = $it->key(); $v = $it->current(); "
            "      $s = is_object($v) && method_exists($v, '__toString') "
            "        ? $v->__toString() : (string) $v; "
            "      if (preg_match($pattern, $s, $m) === 1) { "
            "        $this->__items[] = [$k, $mode === 1 ? $m : $v]; "
            "      } "
            "    } "
            "  } "
            "  public function rewind(): void { $this->__idx = 0; } "
            "  public function valid(): bool { "
            "    return isset($this->__items[$this->__idx]); "
            "  } "
            "  public function current(): mixed { return $this->__items[$this->__idx][1]; } "
            "  public function key(): mixed { return $this->__items[$this->__idx][0]; } "
            "  public function next(): void { $this->__idx++; } "
            "} "
            "class RecursiveRegexIterator extends RegexIterator {}"
        >>
    ),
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
    Ctx1g0 = pinchpi_context:register_class(Ctx1g, <<"DateTimeInterface">>, DateTimeIface),
    Ctx1g0b = pinchpi_context:register_class(Ctx1g0, <<"DateTimeZone">>, DateTimeZoneClass),
    Ctx1g1 = pinchpi_context:register_class(Ctx1g0b, <<"DateTime">>, DateTimeClass),
    Ctx1g2 = pinchpi_context:register_class(Ctx1g1, <<"DateTimeImmutable">>, DateTimeImmClass),
    Ctx1g3 = pinchpi_context:register_class(Ctx1g2, <<"DateInterval">>, DateIntervalClass),
    Ctx1g4 = lists:foldl(
        fun(#{name := CName} = CDef, AccCtx) ->
            pinchpi_context:register_class(AccCtx, CName, CDef)
        end,
        Ctx1g3,
        SplClasses
    ),
    Ctx2a = pinchpi_context:register_class(Ctx1g4, <<"Throwable">>, Throwable),
    StdIfaces = [
        <<"Traversable">>,
        <<"Iterator">>,
        <<"IteratorAggregate">>,
        <<"ArrayAccess">>,
        <<"Countable">>,
        <<"Serializable">>,
        <<"Stringable">>,
        <<"JsonSerializable">>,
        <<"SeekableIterator">>,
        <<"OuterIterator">>
    ],
    Ctx2 = lists:foldl(
        fun(IName, Acc) ->
            pinchpi_context:register_class(
                Acc, IName, pinchpi_struct:ast(interface_def, #{name => IName})
            )
        end,
        Ctx2a,
        StdIfaces
    ),
    ExcDefs = [
        {<<"Exception">>, undefined, [<<"Throwable">>]},
        {<<"ErrorException">>, <<"Exception">>, []},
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
        {<<"BadMethodCallException">>, <<"LogicException">>, []},
        {<<"ReflectionException">>, <<"Exception">>, []}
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
        {<<"STDIN">>, pinchpi_struct:runtime(resource, #{type => stdin_stream, handle => stdin})},
        {<<"STDOUT">>,
            pinchpi_struct:runtime(resource, #{type => output_stream, handle => stdout})},
        {<<"STDERR">>,
            pinchpi_struct:runtime(resource, #{type => stderr_stream, handle => stderr})},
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
        {<<"PATH_SEPARATOR">>, <<":">>},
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
        {<<"STR_PAD_RIGHT">>, 1},
        {<<"STR_PAD_LEFT">>, 0},
        {<<"STR_PAD_BOTH">>, 2},
        {<<"DATE_ATOM">>, <<"Y-m-d\\TH:i:sP">>},
        {<<"DATE_COOKIE">>, <<"l, d-M-Y H:i:s T">>},
        {<<"DATE_ISO8601">>, <<"Y-m-d\\TH:i:sO">>},
        {<<"DATE_ISO8601_EXPANDED">>, <<"X-m-d\\TH:i:sP">>},
        {<<"DATE_RFC822">>, <<"D, d M y H:i:s O">>},
        {<<"DATE_RFC850">>, <<"l, d-M-y H:i:s T">>},
        {<<"DATE_RFC1036">>, <<"D, d M y H:i:s O">>},
        {<<"DATE_RFC1123">>, <<"D, d M Y H:i:s O">>},
        {<<"DATE_RFC7231">>, <<"D, d M Y H:i:s \\G\\M\\T">>},
        {<<"DATE_RFC2822">>, <<"D, d M Y H:i:s O">>},
        {<<"DATE_RFC3339">>, <<"Y-m-d\\TH:i:sP">>},
        {<<"DATE_RFC3339_EXTENDED">>, <<"Y-m-d\\TH:i:s.vP">>},
        {<<"DATE_RSS">>, <<"D, d M Y H:i:s O">>},
        {<<"DATE_W3C">>, <<"Y-m-d\\TH:i:sP">>},
        {<<"PHP_OUTPUT_HANDLER_START">>, 1},
        {<<"PHP_OUTPUT_HANDLER_WRITE">>, 0},
        {<<"PHP_OUTPUT_HANDLER_CONT">>, 0},
        {<<"PHP_OUTPUT_HANDLER_CLEAN">>, 2},
        {<<"PHP_OUTPUT_HANDLER_FLUSH">>, 4},
        {<<"PHP_OUTPUT_HANDLER_FINAL">>, 8},
        {<<"PHP_OUTPUT_HANDLER_END">>, 8},
        {<<"PHP_OUTPUT_HANDLER_CLEANABLE">>, 16},
        {<<"PHP_OUTPUT_HANDLER_FLUSHABLE">>, 32},
        {<<"PHP_OUTPUT_HANDLER_REMOVABLE">>, 64},
        {<<"PHP_OUTPUT_HANDLER_STDFLAGS">>, 112},
        {<<"PHP_OUTPUT_HANDLER_STARTED">>, 4096},
        {<<"PHP_OUTPUT_HANDLER_DISABLED">>, 8192},
        {<<"PHP_OUTPUT_HANDLER_PROCESSED">>, 16384},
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
        {<<"PHP_URL_SCHEME">>, 0},
        {<<"PHP_URL_HOST">>, 1},
        {<<"PHP_URL_PORT">>, 2},
        {<<"PHP_URL_USER">>, 3},
        {<<"PHP_URL_PASS">>, 4},
        {<<"PHP_URL_PATH">>, 5},
        {<<"PHP_URL_QUERY">>, 6},
        {<<"PHP_URL_FRAGMENT">>, 7},
        {<<"DEBUG_BACKTRACE_PROVIDE_OBJECT">>, 1},
        {<<"DEBUG_BACKTRACE_IGNORE_ARGS">>, 2},
        {<<"PREG_PATTERN_ORDER">>, 1},
        {<<"PREG_SET_ORDER">>, 2},
        {<<"PREG_OFFSET_CAPTURE">>, 256},
        {<<"PREG_UNMATCHED_AS_NULL">>, 512},
        {<<"PREG_SPLIT_NO_EMPTY">>, 1},
        {<<"PREG_SPLIT_DELIM_CAPTURE">>, 2},
        {<<"PREG_SPLIT_OFFSET_CAPTURE">>, 4},
        {<<"PREG_GREP_INVERT">>, 1},
        {<<"PASSWORD_DEFAULT">>, <<"2y">>},
        {<<"PASSWORD_BCRYPT">>, <<"2y">>},
        {<<"PASSWORD_ARGON2I">>, <<"argon2i">>},
        {<<"PASSWORD_ARGON2ID">>, <<"argon2id">>},
        {<<"PASSWORD_BCRYPT_DEFAULT_COST">>, 10},
        {<<"JSON_ERROR_NONE">>, 0},
        {<<"JSON_ERROR_DEPTH">>, 1},
        {<<"JSON_ERROR_STATE_MISMATCH">>, 2},
        {<<"JSON_ERROR_CTRL_CHAR">>, 3},
        {<<"JSON_ERROR_SYNTAX">>, 4},
        {<<"JSON_ERROR_UTF8">>, 5},
        {<<"JSON_ERROR_RECURSION">>, 6},
        {<<"JSON_ERROR_INF_OR_NAN">>, 7},
        {<<"JSON_ERROR_UNSUPPORTED_TYPE">>, 8},
        {<<"JSON_ERROR_INVALID_PROPERTY_NAME">>, 9},
        {<<"JSON_ERROR_UTF16">>, 10},
        {<<"JSON_HEX_TAG">>, 1},
        {<<"JSON_HEX_AMP">>, 2},
        {<<"JSON_HEX_APOS">>, 4},
        {<<"JSON_HEX_QUOT">>, 8},
        {<<"JSON_FORCE_OBJECT">>, 16},
        {<<"JSON_NUMERIC_CHECK">>, 32},
        {<<"JSON_UNESCAPED_SLASHES">>, 64},
        {<<"JSON_PRETTY_PRINT">>, 128},
        {<<"JSON_UNESCAPED_UNICODE">>, 256},
        {<<"JSON_PARTIAL_OUTPUT_ON_ERROR">>, 512},
        {<<"JSON_PRESERVE_ZERO_FRACTION">>, 1024},
        {<<"JSON_UNESCAPED_LINE_TERMINATORS">>, 2048},
        {<<"JSON_THROW_ON_ERROR">>, 4194304},
        {<<"JSON_OBJECT_AS_ARRAY">>, 1},
        {<<"JSON_BIGINT_AS_STRING">>, 2},
        {<<"JSON_INVALID_UTF8_IGNORE">>, 1048576},
        {<<"JSON_INVALID_UTF8_SUBSTITUTE">>, 2097152},
        {<<"ARRAY_FILTER_USE_BOTH">>, 1},
        {<<"ARRAY_FILTER_USE_KEY">>, 2},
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
    trim_leading_bs(Name);
ns_op(qualify, <<"\\", Rest/binary>>, _Ns, _) ->
    Rest;
ns_op(qualify, Name, Ns, _) ->
    <<Ns/binary, "\\", Name/binary>>;
ns_op(lookup, <<"\\", Rest/binary>>, _Ns, Map) ->
    maps:find(ascii_lower(Rest), Map);
ns_op(lookup, Name, <<>>, Map) ->
    maps:find(ascii_lower(Name), Map);
ns_op(lookup, Name, Ns, Map) ->
    Qualified = ascii_lower(<<Ns/binary, "\\", Name/binary>>),
    case maps:find(Qualified, Map) of
        {ok, _} = Hit -> Hit;
        error -> maps:find(ascii_lower(Name), Map)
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
    case coerce_obj_args(Args, Ctx, []) of
        {{throw, _} = Sig, Ctx1} ->
            {ok, Sig, Ctx1};
        {Args1, Ctx1} ->
            case do_sprintf(Fmt, Args1, Ctx1) of
                {ok, Bin} -> {ok, byte_size(Bin), pinchpi_context:write_output(Ctx1, Bin)};
                {throw, _} = Err -> {ok, Err, Ctx1}
            end
    end.

do_sprintf_ctx(Fmt, Args, Ctx) ->
    case coerce_obj_args(Args, Ctx, []) of
        {{throw, _} = Sig, Ctx1} ->
            {ok, Sig, Ctx1};
        {Args1, Ctx1} ->
            case do_sprintf(Fmt, Args1, Ctx1) of
                {ok, Bin} -> {ok, Bin, Ctx1};
                {throw, _} = Err -> {ok, Err, Ctx1}
            end
    end.

coerce_obj_fmt(
    FnName, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} = Obj, Ctx
) ->
    ErrMsg =
        <<FnName/binary, "(): Argument #1 ($format) must be of type string, ", Cls/binary,
            " given">>,
    coerce_obj_str(Obj, <<"TypeError">>, ErrMsg, Ctx).

coerce_obj_args([], Ctx, Acc) ->
    {lists:reverse(Acc), Ctx};
coerce_obj_args(
    [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} = Obj | Rest], Ctx, Acc
) ->
    ErrMsg = <<"Object of class ", Cls/binary, " could not be converted to string">>,
    case coerce_obj_str(Obj, <<"Error">>, ErrMsg, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {Str, Ctx1} -> coerce_obj_args(Rest, Ctx1, [Str | Acc])
    end;
coerce_obj_args([A | Rest], Ctx, Acc) ->
    coerce_obj_args(Rest, Ctx, [A | Acc]).

coerce_obj_str(#{class := Cls} = Obj, ErrCls, NoStrMsg, Ctx) ->
    case pinchpi_object:to_string(Obj, Ctx) of
        {ok, {throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {ok, Str, Ctx1} when is_binary(Str) ->
            {Str, Ctx1};
        {ok, Other, Ctx1} ->
            T = obj_val_type(Other),
            Msg =
                <<Cls/binary, "::__toString(): Return value must be of type string, ", T/binary,
                    " returned">>,
            {throw_lib_error(<<"TypeError">>, Msg, Ctx1), Ctx1};
        error ->
            {throw_lib_error(ErrCls, NoStrMsg, Ctx), Ctx}
    end.

obj_val_type(V) when is_integer(V) -> <<"int">>;
obj_val_type(V) when is_float(V) -> <<"float">>;
obj_val_type(V) when is_boolean(V) -> <<"bool">>;
obj_val_type(undefined) -> <<"null">>;
obj_val_type(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'}) -> <<"array">>;
obj_val_type(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := C}) -> C;
obj_val_type(_) -> <<"mixed">>.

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

implode_ctx(Sep, Arr, Ctx) ->
    Vals = [
        pinchpi_eval:to_php_string(deref_if_ref(Ctx, V))
     || V <- pinchpi_array:values(Arr)
    ],
    iolist_to_binary(lists:join(Sep, Vals)).

deref_if_ref(Ctx, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, Val} -> deref_if_ref(Ctx, Val);
        error -> undefined
    end;
deref_if_ref(_Ctx, V) ->
    V.

ob_handler_name(undefined) ->
    <<"default output handler">>;
ob_handler_name(B) when is_binary(B) ->
    B;
ob_handler_name(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr) ->
    case pinchpi_array:values(Arr) of
        [Target, Method | _] when is_binary(Method) ->
            Cls =
                case Target of
                    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := C} -> C;
                    C when is_binary(C) -> C;
                    _ -> <<"Object">>
                end,
            <<Cls/binary, "::", Method/binary>>;
        _ ->
            <<"Array">>
    end;
ob_handler_name(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}) ->
    <<Cls/binary, "::__invoke">>;
ob_handler_name(#{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'} = C) ->
    Line = maps:get(line, C, 0),
    File = maps:get(file, C, pinchpi_eval:current_file()),
    <<"{closure:", File/binary, ":", (integer_to_binary(Line))/binary, "}">>;
ob_handler_name(_) ->
    <<"default output handler">>.

ob_status_entry(
    #{cb := Cb, chunk := Chunk, flags := UFlags, started := IsStart}, Level, Used
) ->
    Type =
        case Cb of
            undefined -> 0;
            _ -> 1
        end,
    ProcFlags =
        case IsStart of
            false -> 4096 bor 16384;
            true -> 0
        end,
    BufSize =
        case Chunk of
            0 -> 16384;
            _ -> ((Chunk + 4095) div 4096) * 4096
        end,
    pinchpi_array:from_list([
        {<<"name">>, ob_handler_name(Cb)},
        {<<"type">>, Type},
        {<<"flags">>, (UFlags band 112) bor Type bor ProcFlags},
        {<<"level">>, Level},
        {<<"chunk_size">>, Chunk},
        {<<"buffer_size">>, BufSize},
        {<<"buffer_used">>, Used}
    ]).

ob_start_impl(Args, Ctx) ->
    {Cb0, Chunk0, Flags0} =
        case Args of
            [] -> {undefined, 0, 112};
            [C] -> {C, 0, 112};
            [C, Ch] -> {C, Ch, 112};
            [C, Ch, Fl | _] -> {C, Ch, Fl}
        end,
    case validate_ob_cb(Cb0, Ctx) of
        {ok, Cb} ->
            Chunk = max(0, to_int_val(Chunk0)),
            UFlags = to_int_val(Flags0) band 112,
            Stack =
                case erlang:get(pinchpi_ob_stack) of
                    L when is_list(L) -> L;
                    _ -> []
                end,
            Entry = #{
                prev => pinchpi_context:get_output(Ctx),
                cb => Cb,
                started => true,
                chunk => Chunk,
                flags => UFlags
            },
            erlang:put(pinchpi_ob_stack, [Entry | Stack]),
            {ok, true, pinchpi_context:io_op({set_stdout, <<>>}, Ctx)};
        {error, WarnMsg} ->
            Line = pinchpi_eval:current_line(),
            Ctx1 = pinchpi_eval:emit_php_error(2, WarnMsg, Line, Ctx),
            Ctx2 = pinchpi_eval:emit_php_error(
                8, <<"ob_start(): Failed to create buffer">>, Line, Ctx1
            ),
            {ok, false, Ctx2}
    end.

validate_ob_cb(undefined, _Ctx) ->
    {ok, undefined};
validate_ob_cb(B, Ctx) when is_binary(B) ->
    case binary:split(B, <<"::">>) of
        [Cls, Meth] ->
            validate_ob_method(Cls, Meth, Ctx, B);
        _ ->
            case pinchpi_context:get_func(Ctx, B) =/= error orelse has_builtin(B) of
                true ->
                    {ok, B};
                false ->
                    {error,
                        <<"ob_start(): function \"", B/binary,
                            "\" not found or invalid function name">>}
            end
    end;
validate_ob_cb(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = A, Ctx) ->
    case pinchpi_array:values(A) of
        [Target, Meth] when is_binary(Meth) ->
            Cls =
                case Target of
                    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := C} -> C;
                    C when is_binary(C) -> C;
                    _ -> undefined
                end,
            case Cls of
                undefined ->
                    {error,
                        <<"ob_start(): first array member is not a valid class name or object">>};
                _ ->
                    validate_ob_method(Cls, Meth, Ctx, A)
            end;
        _ ->
            {error, <<"ob_start(): array callback must have exactly two members">>}
    end;
validate_ob_cb(#{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'} = C, _Ctx) ->
    {ok, C};
validate_ob_cb(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} = O, Ctx) ->
    validate_ob_method(Cls, <<"__invoke">>, Ctx, O);
validate_ob_cb(_, _Ctx) ->
    {error, <<"ob_start(): no array or string given">>}.

validate_ob_method(Cls, Meth, Ctx, CbVal) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        error ->
            {error, <<"ob_start(): class \"", Cls/binary, "\" not found">>};
        {ok, _Def} ->
            case pinchpi_object:find_method(Cls, Meth, Ctx) of
                {ok, FnDef} ->
                    IsStatic = maps:get(static, FnDef, false),
                    NeedStatic = is_binary(CbVal) orelse is_static_array_cb(CbVal),
                    case NeedStatic andalso (not IsStatic) of
                        true ->
                            {error,
                                <<"ob_start(): non-static method ", Cls/binary, "::", Meth/binary,
                                    "() cannot be called statically">>};
                        false ->
                            {ok, CbVal}
                    end;
                error ->
                    {error,
                        <<"ob_start(): class ", Cls/binary, " does not have a method \"",
                            Meth/binary, "\"">>}
            end
    end.

is_static_array_cb(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr) ->
    case pinchpi_array:values(Arr) of
        [T, _] when is_binary(T) -> true;
        _ -> false
    end;
is_static_array_cb(_) ->
    false.

ob_reentrancy_fatal(Fn, Ctx) ->
    Msg = <<Fn/binary, "(): Cannot use output buffering in output buffering display handlers">>,
    {ok, {fatal, Msg, pinchpi_eval:current_line()}, Ctx}.

-spec maybe_chunk_flush(pinchpi_context:ctx()) -> pinchpi_context:ctx().
maybe_chunk_flush(Ctx) ->
    case {erlang:get(pinchpi_in_ob_handler), get_ob_stack()} of
        {
            undefined,
            [#{prev := Prev, cb := Cb, started := IsStart, chunk := Chunk} = Entry | Rest]
        } when Chunk > 0 ->
            Cur = pinchpi_context:get_output(Ctx),
            case byte_size(Cur) >= Chunk of
                true ->
                    Flags = ob_end_flags(IsStart, 0),
                    case run_ob_cb(<<"echo">>, Cb, Cur, Flags, Ctx) of
                        {{throw_with_out, ThrowSig, HandlerOut}, Ctx1} ->
                            erlang:put(pinchpi_pending_signal, ThrowSig),
                            NewEntry = Entry#{
                                prev => <<Prev/binary, HandlerOut/binary>>,
                                cb => undefined,
                                started => false,
                                disabled => true
                            },
                            erlang:put(pinchpi_ob_stack, [NewEntry | Rest]),
                            pinchpi_context:io_op({set_stdout, <<>>}, Ctx1);
                        {{throw, _} = ThrowSig, Ctx1} ->
                            erlang:put(pinchpi_pending_signal, ThrowSig),
                            NewEntry = Entry#{
                                prev => <<Prev/binary, Cur/binary>>,
                                cb => undefined,
                                started => false,
                                disabled => true
                            },
                            erlang:put(pinchpi_ob_stack, [NewEntry | Rest]),
                            pinchpi_context:io_op({set_stdout, <<>>}, Ctx1);
                        {{fatal, _, _} = FatalSig, Ctx1} ->
                            erlang:put(pinchpi_pending_signal, FatalSig),
                            Ctx1;
                        {Out, Ctx1} ->
                            NewEntry = Entry#{
                                prev => <<Prev/binary, Out/binary>>, started => false
                            },
                            erlang:put(pinchpi_ob_stack, [NewEntry | Rest]),
                            pinchpi_context:io_op({set_stdout, <<>>}, Ctx1)
                    end;
                false ->
                    Ctx
            end;
        _ ->
            Ctx
    end.

ob_end_flags(true, Base) -> Base bor 1;
ob_end_flags(false, Base) -> Base.

ob_notice(Msg, Ctx) ->
    Ctx1 = pinchpi_eval:emit_php_error(8, Msg, pinchpi_eval:current_line(), Ctx),
    {ok, false, Ctx1}.

ob_flag_fail(Prefix, Cb, Ctx) ->
    Name = ob_handler_name(Cb),
    ob_notice(<<Prefix/binary, Name/binary, " (0)">>, Ctx).

ob_do_end_flush(FnName, ReturnBool, Ctx) ->
    case get_ob_stack() of
        [#{prev := Prev, disabled := true} | Rest] ->
            Cur = pinchpi_context:get_output(Ctx),
            erlang:put(pinchpi_ob_stack, Rest),
            {ok, ob_ret(ReturnBool, Cur),
                pinchpi_context:io_op({set_stdout, <<Prev/binary, Cur/binary>>}, Ctx)};
        [#{prev := Prev, cb := Cb, started := IsStart, flags := UFlags} | Rest] ->
            Cur = pinchpi_context:get_output(Ctx),
            case (UFlags band 32) =/= 0 andalso (UFlags band 64) =/= 0 of
                true ->
                    ob_run_end_flush(Prev, Cb, IsStart, Cur, Rest, ReturnBool, Ctx);
                false ->
                    ob_end_flush_fail(FnName, ReturnBool, Cb, Cur, Ctx)
            end;
        _ ->
            ob_notice(
                <<FnName/binary,
                    "(): Failed to delete and flush buffer. No buffer to delete or flush">>,
                Ctx
            )
    end.

ob_run_end_flush(Prev, Cb, IsStart, Cur, Rest, ReturnBool, Ctx) ->
    Flags = ob_end_flags(IsStart, 8),
    {Out, Ctx1} = run_ob_cb(Cb, Cur, Flags, Ctx),
    erlang:put(pinchpi_ob_stack, Rest),
    case Out of
        {throw_with_out, ThrowSig, HandlerOutBin} ->
            Ctx2 = pinchpi_context:io_op({set_stdout, <<Prev/binary, HandlerOutBin/binary>>}, Ctx1),
            {ok, ThrowSig, Ctx2};
        {throw, _} ->
            Ctx2 = pinchpi_context:io_op({set_stdout, <<Prev/binary, Cur/binary>>}, Ctx1),
            {ok, Out, Ctx2};
        {fatal, _, _} ->
            Ctx2 = pinchpi_context:io_op({set_stdout, Prev}, Ctx1),
            {ok, Out, Ctx2};
        _ ->
            Ctx2 = pinchpi_context:io_op({set_stdout, <<Prev/binary, Out/binary>>}, Ctx1),
            {ok, ob_ret(ReturnBool, Cur), Ctx2}
    end.

ob_end_flush_fail(FnName, false, Cb, Cur, Ctx) ->
    ob_double_notice(
        <<FnName/binary, "(): Failed to send buffer of ">>,
        <<FnName/binary, "(): Failed to delete buffer of ">>,
        Cb,
        Cur,
        Ctx
    );
ob_end_flush_fail(FnName, true, Cb, _Cur, Ctx) ->
    ob_flag_fail(<<FnName/binary, "(): Failed to send buffer of ">>, Cb, Ctx).

ob_ret(true, _Cur) -> true;
ob_ret(false, Cur) -> Cur.

get_ob_stack() ->
    case erlang:get(pinchpi_ob_stack) of
        L when is_list(L) -> L;
        _ -> []
    end.

is_ob_clean_removable(UFlags) ->
    (UFlags band 16) =/= 0 andalso (UFlags band 64) =/= 0.

ob_double_notice(P1, P2, Cb, Cur, Ctx) ->
    Name = ob_handler_name(Cb),
    Line = pinchpi_eval:current_line(),
    Ctx1 = pinchpi_eval:emit_php_error(8, <<P1/binary, Name/binary, " (0)">>, Line, Ctx),
    Ctx2 = pinchpi_eval:emit_php_error(8, <<P2/binary, Name/binary, " (0)">>, Line, Ctx1),
    {ok, Cur, Ctx2}.

get_autoloaders() ->
    case erlang:get(pinchpi_autoloaders) of
        L when is_list(L) -> L;
        _ -> []
    end.

autoload_opt([A | _]) -> to_bool(A);
autoload_opt([]) -> true.

to_int_val(I) when is_integer(I) -> I;
to_int_val(F) when is_float(F) -> trunc(F);
to_int_val(true) ->
    1;
to_int_val(false) ->
    0;
to_int_val(undefined) ->
    0;
to_int_val(B) when is_binary(B) ->
    case string:to_integer(B) of
        {N, _} when is_integer(N) -> N;
        _ -> 0
    end;
to_int_val(_) ->
    0.

maybe_autoload(true, Name, Ctx) ->
    {_, Ctx1} = pinchpi_object:try_autoload(Name, Ctx),
    Ctx1;
maybe_autoload(false, _Name, Ctx) ->
    Ctx.

build_compact([], _Frame, Acc) ->
    Acc;
build_compact([Name | Rest], Frame, Acc) when is_binary(Name) ->
    Acc1 =
        case maps:find(Name, Frame) of
            {ok, V} -> pinchpi_array:put(Acc, Name, V);
            error -> Acc
        end,
    build_compact(Rest, Frame, Acc1);
build_compact([#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr | Rest], Frame, Acc) ->
    Acc1 = build_compact(pinchpi_array:values(Arr), Frame, Acc),
    build_compact(Rest, Frame, Acc1);
build_compact([_ | Rest], Frame, Acc) ->
    build_compact(Rest, Frame, Acc).

check_prop_exists(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} = Obj, Prop, Ctx
) ->
    Arr = pinchpi_object:object_to_php_array(Obj, Ctx),
    case pinchpi_array:find(Arr, Prop) of
        {ok, _} -> true;
        error -> class_has_prop_def(Cls, Prop, Ctx)
    end;
check_prop_exists(Cls, Prop, Ctx) when is_binary(Cls) ->
    class_has_prop_def(Cls, Prop, Ctx);
check_prop_exists(_, _, _) ->
    false.

class_has_prop_def(Cls, Prop, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, #{members := Members} = Def} ->
            Found = lists:any(
                fun
                    (#{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N}) -> N =:= Prop;
                    (_) -> false
                end,
                Members
            ),
            case Found of
                true ->
                    true;
                false ->
                    case maps:get(extends, Def, undefined) of
                        P when is_binary(P) -> class_has_prop_def(P, Prop, Ctx);
                        _ -> false
                    end
            end;
        error ->
            false
    end.

loaded_extensions() ->
    ExtNames = pinchpi_extension:names(active_extensions()),
    [
        <<"core">>,
        <<"standard">>,
        <<"pcre">>,
        <<"json">>,
        <<"hash">>,
        <<"date">>,
        <<"ctype">>,
        <<"mbstring">>,
        <<"zlib">>,
        <<"filter">>,
        <<"spl">>,
        <<"reflection">>
        | ExtNames
    ].

active_extensions() ->
    case erlang:get(pinchpi_extensions) of
        Exts when is_list(Exts) -> Exts;
        _ -> application:get_env(pinchpi, extensions, [])
    end.

sandbox_hash_file(Algo, Path, Rest, Ctx) ->
    case pinchpi_lib_stream:dispatch(<<"file_get_contents">>, [Path], Ctx) of
        {ok, Bin, Ctx1} when is_binary(Bin) ->
            {ok, pinchpi_lib_crypto:hash_bytes(Algo, Bin, Rest), Ctx1};
        {ok, _, Ctx1} ->
            {ok, false, Ctx1}
    end.

php_date_diff(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := RefA},
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := RefB},
    Ctx
) ->
    DtA = get_dt_str(RefA, Ctx),
    DtB = get_dt_str(RefB, Ctx),
    {Days, H, I, S} = compute_dt_diff(parse_ymd_hms(DtA), parse_ymd_hms(DtB)),
    Props = #{
        <<"y">> => Days div 365,
        <<"m">> => (Days rem 365) div 30,
        <<"d">> => (Days rem 365) rem 30,
        <<"h">> => H,
        <<"i">> => I,
        <<"s">> => S
    },
    Ref = pinchpi_context:alloc_heap(Ctx, Props),
    Obj = pinchpi_struct:runtime(object, #{
        class => <<"DateInterval">>, properties => Ref, id => maps:get(id, Ref)
    }),
    {ok, Obj, Ctx};
php_date_diff(_, _, Ctx) ->
    {ok, false, Ctx}.

php_date_create(Cls, Args, Ctx) ->
    Dt =
        case Args of
            [D | _] when is_binary(D) -> D;
            _ -> <<"now">>
        end,
    {Obj, Ctx1} = new_str_instance(Cls, Dt, Ctx),
    maybe_set_tz(Obj, Args, Ctx1),
    {ok, Obj, Ctx1}.

php_date_create_from_format(Cls, Fmt, Str, Rest, Ctx) when
    is_binary(Fmt), is_binary(Str)
->
    case parse_datetime_format(Fmt, Str) of
        {ok, IsoDt} ->
            {Obj, Ctx1} = new_str_instance(Cls, IsoDt, Ctx),
            maybe_set_tz(Obj, [Str | Rest], Ctx1),
            {ok, Obj, Ctx1};
        error ->
            {ok, false, Ctx}
    end;
php_date_create_from_format(_Cls, _Fmt, _Str, _Rest, Ctx) ->
    {ok, false, Ctx}.

parse_datetime_format(Fmt, Str) ->
    {Regex, Keys} = build_dt_format_regex(Fmt, <<>>, []),
    case re:run(Str, <<"^", Regex/binary, "$">>, [{capture, all_but_first, binary}]) of
        {match, Captures} when length(Captures) =:= length(Keys) ->
            Fields = maps:from_list(lists:zip(Keys, Captures)),
            format_dt_fields(Fields);
        _ ->
            error
    end.

build_dt_format_regex(<<>>, AccRe, AccKeys) ->
    {AccRe, lists:reverse(AccKeys)};
build_dt_format_regex(<<"\\", C:8, Rest/binary>>, AccRe, AccKeys) ->
    Esc = escape_re_char(C),
    build_dt_format_regex(Rest, <<AccRe/binary, Esc/binary>>, AccKeys);
build_dt_format_regex(<<C:8, Rest/binary>>, AccRe, AccKeys) when
    C =:= $!; C =:= $|; C =:= $+
->
    build_dt_format_regex(Rest, AccRe, AccKeys);
build_dt_format_regex(<<C:8, Rest/binary>>, AccRe, AccKeys) ->
    case dt_token_pattern(C) of
        {Key, Pat} ->
            build_dt_format_regex(Rest, <<AccRe/binary, "(", Pat/binary, ")">>, [Key | AccKeys]);
        literal ->
            Esc = escape_re_char(C),
            build_dt_format_regex(Rest, <<AccRe/binary, Esc/binary>>, AccKeys)
    end.

dt_token_pattern($Y) -> {year, <<"[0-9]{4}">>};
dt_token_pattern($y) -> {year2, <<"[0-9]{2}">>};
dt_token_pattern($m) -> {month, <<"[0-9]{2}">>};
dt_token_pattern($n) -> {month, <<"[0-9]{1,2}">>};
dt_token_pattern($d) -> {day, <<"[0-9]{2}">>};
dt_token_pattern($j) -> {day, <<"[0-9]{1,2}">>};
dt_token_pattern($H) -> {hour, <<"[0-9]{2}">>};
dt_token_pattern($G) -> {hour, <<"[0-9]{1,2}">>};
dt_token_pattern($i) -> {minute, <<"[0-9]{2}">>};
dt_token_pattern($s) -> {second, <<"[0-9]{2}">>};
dt_token_pattern($U) -> {unix, <<"-?[0-9]+">>};
dt_token_pattern($P) -> {tz, <<"[+-][0-9]{2}:[0-9]{2}">>};
dt_token_pattern($O) -> {tz, <<"[+-][0-9]{4}">>};
dt_token_pattern(_) -> literal.

escape_re_char(C) when
    C =:= $.;
    C =:= $^;
    C =:= $$;
    C =:= $*;
    C =:= $+;
    C =:= $?;
    C =:= $(;
    C =:= $);
    C =:= $[;
    C =:= $];
    C =:= ${;
    C =:= $};
    C =:= $|;
    C =:= $\\
->
    <<$\\, C>>;
escape_re_char(C) ->
    <<C>>.

format_dt_fields(#{unix := UBin}) ->
    Ts = binary_to_integer(UBin),
    {{Y, M, D}, {H, Mi, S}} = calendar:gregorian_seconds_to_datetime(Ts + 62167219200),
    {ok, fmt_iso_dt(Y, M, D, H, Mi, S)};
format_dt_fields(Fields) ->
    Y =
        case Fields of
            #{year := YB} ->
                binary_to_integer(YB);
            #{year2 := Y2B} ->
                Y2 = binary_to_integer(Y2B),
                case Y2 >= 70 of
                    true -> 1900 + Y2;
                    false -> 2000 + Y2
                end;
            _ ->
                1970
        end,
    M = binary_to_integer(maps:get(month, Fields, <<"1">>)),
    D = binary_to_integer(maps:get(day, Fields, <<"1">>)),
    H = binary_to_integer(maps:get(hour, Fields, <<"0">>)),
    Mi = binary_to_integer(maps:get(minute, Fields, <<"0">>)),
    S = binary_to_integer(maps:get(second, Fields, <<"0">>)),
    {ok, fmt_iso_dt(Y, M, D, H, Mi, S)}.

fmt_iso_dt(Y, M, D, H, Mi, S) ->
    iolist_to_binary(
        io_lib:format("~4..0B-~2..0B-~2..0B ~2..0B:~2..0B:~2..0B", [Y, M, D, H, Mi, S])
    ).

maybe_set_tz(Obj, [_, TzObj | _], Ctx) when is_map(TzObj) ->
    set_obj_prop(Obj, <<"__tz">>, TzObj, Ctx);
maybe_set_tz(_, _, _) ->
    ok.

set_obj_prop(#{properties := Ref}, Key, Val, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, Props} when is_map(Props) ->
            pinchpi_context:write_heap(Ctx, Ref, Props#{Key => Val});
        _ ->
            ok
    end;
set_obj_prop(_, _, _, _) ->
    ok.

get_dt_str(Ref, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, #{<<"__dt">> := S}} when is_binary(S) -> S;
        _ -> <<"1970-01-01">>
    end.

parse_ymd_hms(Bin) ->
    case
        re:run(
            Bin,
            <<
                "^([0-9]{4})-([0-9]{1,2})-([0-9]{1,2})"
                "(?:[ T]([0-9]{1,2}):([0-9]{1,2}):([0-9]{1,2}))?"
            >>,
            [{capture, all_but_first, binary}]
        )
    of
        {match, [Y, M, D]} ->
            {{binary_to_integer(Y), binary_to_integer(M), binary_to_integer(D)}, {0, 0, 0}};
        {match, [Y, M, D, H, I, S]} ->
            {
                {binary_to_integer(Y), binary_to_integer(M), binary_to_integer(D)},
                {binary_to_integer(H), binary_to_integer(I), binary_to_integer(S)}
            };
        _ ->
            {{1970, 1, 1}, {0, 0, 0}}
    end.

compute_dt_diff(DT1, DT2) ->
    Sec1 = calendar:datetime_to_gregorian_seconds(DT1),
    Sec2 = calendar:datetime_to_gregorian_seconds(DT2),
    Diff = abs(Sec2 - Sec1),
    Days = Diff div 86400,
    Rem = Diff rem 86400,
    {Days, Rem div 3600, (Rem rem 3600) div 60, Rem rem 60}.

is_callable_val(#{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'}, _Ctx) ->
    true;
is_callable_val(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}, Ctx) ->
    pinchpi_object:find_method(Cls, <<"__invoke">>, Ctx) =/= error;
is_callable_val(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr, Ctx) ->
    case pinchpi_array:values(Arr) of
        [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}, Method] when
            is_binary(Method)
        ->
            has_class_callable(Cls, Method, <<"__call">>, Ctx);
        [Cls, Method] when is_binary(Cls) andalso is_binary(Method) ->
            has_class_callable(Cls, Method, <<"__callstatic">>, Ctx);
        _ ->
            false
    end;
is_callable_val(B, Ctx) when is_binary(B) ->
    case binary:split(B, <<"::">>) of
        [Cls, Method] ->
            has_class_callable(Cls, Method, <<"__callstatic">>, Ctx);
        [_] ->
            pinchpi_context:get_func(Ctx, B) =/= error orelse has_builtin(B)
    end;
is_callable_val(_, _Ctx) ->
    false.

has_class_callable(Cls, Method, Fallback, Ctx) ->
    pinchpi_object:find_method(Cls, Method, Ctx) =/= error orelse
        pinchpi_object:find_method(Cls, Fallback, Ctx) =/= error.
