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
dispatch(<<"fdiv">>, [A, B]) when is_number(A), is_number(B), B /= 0 ->
    {ok, float(A) / float(B)};
dispatch(<<"fdiv">>, [A, B]) when is_number(A), is_number(B), A > 0 ->
    {ok, 1.7976931348623157e308};
dispatch(<<"fdiv">>, [A, B]) when is_number(A), is_number(B), A < 0 ->
    {ok, -1.7976931348623157e308};
dispatch(<<"fdiv">>, [A, B]) when is_number(A), is_number(B) ->
    {ok, 0.0};
dispatch(<<"sin">>, [N]) when is_number(N) ->
    {ok, math:sin(N)};
dispatch(<<"cos">>, [N]) when is_number(N) ->
    {ok, math:cos(N)};
dispatch(<<"tan">>, [N]) when is_number(N) ->
    {ok, math:tan(N)};
dispatch(<<"log">>, [N]) when is_number(N), N > 0 ->
    {ok, math:log(N)};
dispatch(<<"log">>, [N, Base]) when is_number(N), N > 0, is_number(Base), Base > 0, Base =/= 1 ->
    {ok, math:log(N) / math:log(Base)};
dispatch(<<"exp">>, [N]) when is_number(N) ->
    {ok, math:exp(N)};
dispatch(<<"rand">>, []) ->
    {ok, rand:uniform(2147483647) - 1};
dispatch(<<"rand">>, [Min, Max]) when is_integer(Min), is_integer(Max), Max >= Min ->
    {ok, Min + rand:uniform(Max - Min + 1) - 1};
dispatch(<<"mt_rand">>, Args) ->
    dispatch(<<"rand">>, Args);
dispatch(<<"base_convert">>, [Num, From, To]) when
    is_integer(From), is_integer(To), From >= 2, From =< 36, To >= 2, To =< 36
->
    Bin =
        case Num of
            I when is_integer(I) -> integer_to_binary(I);
            B when is_binary(B) -> B;
            _ -> <<"0">>
        end,
    try binary_to_integer(Bin, From) of
        Val -> {ok, string:lowercase(integer_to_binary(Val, To))}
    catch
        error:badarg -> {ok, <<"0">>}
    end;
dispatch(<<"dechex">>, [N]) when is_integer(N) ->
    {ok, string:lowercase(integer_to_binary(N, 16))};
dispatch(<<"decbin">>, [N]) when is_integer(N) ->
    {ok, integer_to_binary(N, 2)};
dispatch(<<"decoct">>, [N]) when is_integer(N) ->
    {ok, integer_to_binary(N, 8)};
dispatch(<<"hexdec">>, [S]) when is_binary(S) ->
    parse_base_int(S, 16);
dispatch(<<"bindec">>, [S]) when is_binary(S) ->
    parse_base_int(S, 2);
dispatch(<<"octdec">>, [S]) when is_binary(S) ->
    parse_base_int(S, 8);
dispatch(<<"fmod">>, [X, Y]) when is_number(X), is_number(Y), Y =/= 0 ->
    {ok, float(X) - float(trunc(float(X) / float(Y))) * float(Y)};
dispatch(<<"log10">>, [X]) when is_number(X), X > 0 ->
    {ok, math:log10(float(X))};
dispatch(<<"is_nan">>, [V]) ->
    {ok, V =:= nan};
dispatch(<<"is_finite">>, [V]) when is_number(V) ->
    {ok, true};
dispatch(<<"is_finite">>, _) ->
    {ok, false};
dispatch(<<"is_infinite">>, [V]) ->
    {ok, V =:= infinity orelse V =:= neg_infinity};
dispatch(_, _) ->
    error.

parse_base_int(S, Base) ->
    try binary_to_integer(S, Base) of
        Val -> {ok, Val}
    catch
        error:badarg -> {ok, 0}
    end.
