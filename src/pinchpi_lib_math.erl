-module(pinchpi_lib_math).

-export([dispatch/2]).

-spec dispatch(binary(), [term()]) -> {ok, term()} | error.
dispatch(<<"abs">>, [N]) when is_number(N) ->
    {ok, abs(N)};
dispatch(<<"min">>, [_ | _] = Args) ->
    {ok, lists:min(Args)};
dispatch(<<"max">>, [_ | _] = Args) ->
    {ok, lists:max(Args)};
dispatch(<<"floor">>, [N]) when is_number(N) ->
    {ok, float(floor(N))};
dispatch(<<"ceil">>, [N]) when is_number(N) ->
    {ok, float(ceil(N))};
dispatch(<<"round">>, [N]) when is_number(N) ->
    {ok, float(round(N))};
dispatch(<<"round">>, [N, Prec]) when is_number(N), is_integer(Prec) ->
    Factor = math:pow(10, Prec),
    {ok, round(N * Factor) / Factor};
dispatch(<<"pow">>, [Base, Exp]) when is_integer(Base), is_integer(Exp), Exp >= 0 ->
    {ok, trunc(math:pow(Base, Exp))};
dispatch(<<"pow">>, [Base, Exp]) when is_number(Base), is_number(Exp) ->
    {ok, math:pow(Base, Exp)};
dispatch(<<"sqrt">>, [N]) when is_number(N) ->
    {ok, math:sqrt(N)};
dispatch(<<"intdiv">>, [A, B]) when is_integer(A), is_integer(B), B =/= 0 ->
    {ok, A div B};
dispatch(_, _) ->
    error.
