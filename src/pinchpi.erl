-module(pinchpi).

-export([version/0]).

-spec version() -> binary().
version() ->
    {ok, Vsn} = application:get_key(pinchpi, vsn),
    list_to_binary(Vsn).
