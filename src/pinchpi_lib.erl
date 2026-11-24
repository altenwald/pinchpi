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
dispatch_ctx(<<"print_r">>, [Val], Ctx) ->
    Out = pinchpi_lib_misc:format_print_r(Val, 0),
    {ok, true, pinchpi_context:write_output(Ctx, Out)};
dispatch_ctx(<<"print_r">>, [Val, Ret], Ctx) ->
    Out = pinchpi_lib_misc:format_print_r(Val, 0),
    case to_bool(Ret) of
        true -> {ok, Out, Ctx};
        false -> {ok, true, pinchpi_context:write_output(Ctx, Out)}
    end;
dispatch_ctx(<<"printf">>, [Fmt | Args], Ctx) when is_binary(Fmt) ->
    Bin = pinchpi_lib_string:sprintf(Fmt, Args),
    {ok, byte_size(Bin), pinchpi_context:write_output(Ctx, Bin)};
dispatch_ctx(<<"class_exists">>, [Name | _], Ctx) when is_binary(Name) ->
    {ok, pinchpi_context:get_class(Ctx, Name) =/= error, Ctx};
dispatch_ctx(<<"function_exists">>, [Name], Ctx) when is_binary(Name) ->
    Exists = pinchpi_context:get_func(Ctx, Name) =/= error orelse has_builtin(Name),
    {ok, Exists, Ctx};
dispatch_ctx(<<"define">>, [Name, Val], Ctx) when is_binary(Name) ->
    {ok, true, pinchpi_context:define_const(Ctx, Name, Val)};
dispatch_ctx(<<"defined">>, [Name], Ctx) when is_binary(Name) ->
    {ok, pinchpi_context:get_const(Ctx, Name) =/= error, Ctx};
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
        <<"print_r">>,
        <<"printf">>,
        <<"sprintf">>,
        <<"class_exists">>,
        <<"function_exists">>,
        <<"define">>,
        <<"defined">>,
        <<"json_encode">>,
        <<"json_decode">>,
        <<"json_validate">>,
        <<"strlen">>,
        <<"strtolower">>,
        <<"strtoupper">>,
        <<"trim">>,
        <<"substr">>,
        <<"str_contains">>,
        <<"str_starts_with">>,
        <<"str_ends_with">>,
        <<"str_replace">>,
        <<"explode">>,
        <<"implode">>,
        <<"str_repeat">>,
        <<"is_null">>,
        <<"is_bool">>,
        <<"is_int">>,
        <<"is_float">>,
        <<"is_string">>,
        <<"is_array">>,
        <<"is_object">>,
        <<"get_class">>,
        <<"gettype">>,
        <<"preg_match">>,
        <<"error_reporting">>,
        <<"ini_set">>,
        <<"ini_get">>,
        <<"set_error_handler">>,
        <<"restore_error_handler">>,
        <<"assert">>,
        <<"count">>,
        <<"in_array">>,
        <<"array_key_exists">>,
        <<"array_keys">>,
        <<"array_values">>,
        <<"array_merge">>,
        <<"array_push">>,
        <<"array_pop">>,
        <<"array_shift">>,
        <<"array_reverse">>,
        <<"array_map">>,
        <<"array_filter">>,
        <<"sort">>,
        <<"abs">>,
        <<"min">>,
        <<"max">>,
        <<"round">>,
        <<"floor">>,
        <<"ceil">>,
        <<"pow">>,
        <<"sqrt">>,
        <<"intdiv">>
    ]).

-spec to_bool(term()) -> boolean().
to_bool(false) -> false;
to_bool(0) -> false;
to_bool(<<>>) -> false;
to_bool(<<"0">>) -> false;
to_bool(undefined) -> false;
to_bool(_) -> true.
