-module(pinchpi_lib).

-export([call/3]).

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

-spec to_bool(term()) -> boolean().
to_bool(false) -> false;
to_bool(0) -> false;
to_bool(<<>>) -> false;
to_bool(<<"0">>) -> false;
to_bool(undefined) -> false;
to_bool(_) -> true.
