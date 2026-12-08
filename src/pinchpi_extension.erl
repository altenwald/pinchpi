-module(pinchpi_extension).

-export([
    register_all/2,
    names/1,
    has_function/2,
    is_overridden/2,
    dispatch/4
]).

-callback name() -> binary().
-callback functions() -> [binary()].
-callback dispatch(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
-callback register(pinchpi_context:ctx()) -> pinchpi_context:ctx().
-callback overridden() -> [binary()].

-optional_callbacks([register/1, overridden/0]).

-spec register_all([module()], pinchpi_context:ctx()) -> pinchpi_context:ctx().
register_all(Exts, Ctx) ->
    lists:foldl(
        fun(Mod, AccCtx) ->
            _ = code:ensure_loaded(Mod),
            case erlang:function_exported(Mod, register, 1) of
                true -> Mod:register(AccCtx);
                false -> AccCtx
            end
        end,
        Ctx,
        Exts
    ).

-spec names([module()]) -> [binary()].
names(Exts) ->
    [string:lowercase(Mod:name()) || Mod <- Exts].

-spec has_function([module()], binary()) -> boolean().
has_function([], _Lower) ->
    false;
has_function([Mod | Rest], Lower) ->
    case lists:member(Lower, Mod:functions()) of
        true -> true;
        false -> has_function(Rest, Lower)
    end.

-spec is_overridden([module()], binary()) -> boolean().
is_overridden([], _Lower) ->
    false;
is_overridden([Mod | Rest], Lower) ->
    _ = code:ensure_loaded(Mod),
    Hit =
        case erlang:function_exported(Mod, overridden, 0) of
            true -> lists:member(Lower, Mod:overridden());
            false -> false
        end,
    case Hit of
        true -> true;
        false -> is_overridden(Rest, Lower)
    end.

-spec dispatch([module()], binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch([], _Name, _Args, _Ctx) ->
    error;
dispatch([Mod | Rest], Name, Args, Ctx) ->
    case Mod:dispatch(Name, Args, Ctx) of
        {ok, _, _} = Hit -> Hit;
        error -> dispatch(Rest, Name, Args, Ctx)
    end.
