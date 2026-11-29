-module(pinchpi_lib_date).

-export([dispatch/2]).

-define(UNIX_EPOCH_GREG_SECS, 62167219200).

-spec dispatch(binary(), [term()]) -> {ok, term()} | error.
dispatch(<<"date">>, [Fmt | Rest]) when is_binary(Fmt) ->
    Ts = opt_ts(Rest),
    {ok, format_ts(Fmt, Ts, local)};
dispatch(<<"gmdate">>, [Fmt | Rest]) when is_binary(Fmt) ->
    Ts = opt_ts(Rest),
    {ok, format_ts(Fmt, Ts, utc)};
dispatch(<<"gmmktime">>, Args) ->
    {H, I, S, M, D, Y} = mktime_args(Args),
    {ok, dt_to_unix({{Y, M, D}, {H, I, S}})};
dispatch(<<"strtotime">>, [Str | Rest]) when is_binary(Str) ->
    BaseTs = opt_ts(Rest),
    {ok, parse_strtotime(string:trim(Str), BaseTs)};
dispatch(<<"microtime">>, Rest) ->
    {Mega, Sec, Micro} = os:timestamp(),
    TotalSec = Mega * 1000000 + Sec,
    Res =
        case Rest of
            [true | _] -> float(TotalSec) + float(Micro) / 1000000.0;
            _ -> iolist_to_binary(io_lib:format("0.~6.10.0b ~p", [Micro, TotalSec]))
        end,
    {ok, Res};
dispatch(<<"date_default_timezone_get">>, []) ->
    Tz =
        case erlang:get(pinchpi_ini_vars) of
            #{<<"date.timezone">> := Z} when is_binary(Z) andalso Z =/= <<>> -> Z;
            _ -> <<"UTC">>
        end,
    {ok, Tz};
dispatch(<<"checkdate">>, [M, D, Y]) when
    is_integer(M) andalso is_integer(D) andalso is_integer(Y)
->
    {ok, Y >= 1 andalso Y =< 32767 andalso calendar:valid_date(Y, M, D)};
dispatch(<<"getdate">>, Rest) ->
    Ts = opt_ts(Rest),
    {{Y, M, D}, {H, I, S}} = ts_to_datetime(Ts, local),
    Dow = calendar:day_of_the_week(Y, M, D) rem 7,
    Doy = calendar:date_to_gregorian_days(Y, M, D) - calendar:date_to_gregorian_days(Y, 1, 1),
    Pairs = [
        {<<"seconds">>, S},
        {<<"minutes">>, I},
        {<<"hours">>, H},
        {<<"mday">>, D},
        {<<"wday">>, Dow},
        {<<"mon">>, M},
        {<<"year">>, Y},
        {<<"yday">>, Doy},
        {<<"weekday">>, day_name(Dow)},
        {<<"month">>, month_name(M)},
        {0, Ts}
    ],
    Arr = lists:foldl(fun({K, V}, A) -> pinchpi_array:put(A, K, V) end, pinchpi_array:new(), Pairs),
    {ok, Arr};
dispatch(<<"timezone_identifiers_list">>, _) ->
    Zones = [
        <<"UTC">>,
        <<"Europe/London">>,
        <<"Europe/Madrid">>,
        <<"America/New_York">>,
        <<"America/Los_Angeles">>,
        <<"Asia/Tokyo">>
    ],
    {ok, lists:foldl(fun(Z, A) -> pinchpi_array:append(A, Z) end, pinchpi_array:new(), Zones)};
dispatch(<<"timezone_offset_get">>, _) ->
    {ok, 0};
dispatch(<<"timezone_transitions_get">>, _) ->
    {ok, pinchpi_array:new()};
dispatch(_, _) ->
    error.

opt_ts([Ts | _]) when is_integer(Ts) -> Ts;
opt_ts(_) -> erlang:system_time(second).

ts_to_datetime(Ts, utc) ->
    calendar:gregorian_seconds_to_datetime(Ts + ?UNIX_EPOCH_GREG_SECS);
ts_to_datetime(Ts, local) ->
    UtcDT = calendar:gregorian_seconds_to_datetime(Ts + ?UNIX_EPOCH_GREG_SECS),
    calendar:universal_time_to_local_time(UtcDT).

dt_to_unix(DT) ->
    calendar:datetime_to_gregorian_seconds(DT) - ?UNIX_EPOCH_GREG_SECS.

mktime_args(Args) ->
    {{CY, CM, CD}, {CH, CI, CS}} = ts_to_datetime(erlang:system_time(second), utc),
    list_to_tuple(pad_args(Args, [CH, CI, CS, CM, CD, CY])).

pad_args([], Defs) -> Defs;
pad_args([V | VR], [_ | DR]) when is_integer(V) -> [V | pad_args(VR, DR)];
pad_args([_ | VR], [D | DR]) -> [D | pad_args(VR, DR)].

format_ts(Fmt, Ts, Mode) ->
    DT = {{Y, M, D}, {H, I, S}} = ts_to_datetime(Ts, Mode),
    format_chars(Fmt, DT, {Y, M, D, H, I, S, Ts}, <<>>).

format_chars(<<>>, _DT, _Info, Acc) ->
    Acc;
format_chars(<<"\\", C, Rest/binary>>, DT, Info, Acc) ->
    format_chars(Rest, DT, Info, <<Acc/binary, C>>);
format_chars(<<C, Rest/binary>>, DT, {Y, M, D, H, I, S, Ts} = Info, Acc) ->
    Part = format_spec(C, Y, M, D, H, I, S, Ts),
    format_chars(Rest, DT, Info, <<Acc/binary, Part/binary>>).

format_spec($Y, Y, _, _, _, _, _, _) ->
    pad4(Y);
format_spec($y, Y, _, _, _, _, _, _) ->
    pad2(Y rem 100);
format_spec($m, _, M, _, _, _, _, _) ->
    pad2(M);
format_spec($n, _, M, _, _, _, _, _) ->
    integer_to_binary(M);
format_spec($d, _, _, D, _, _, _, _) ->
    pad2(D);
format_spec($j, _, _, D, _, _, _, _) ->
    integer_to_binary(D);
format_spec($H, _, _, _, H, _, _, _) ->
    pad2(H);
format_spec($G, _, _, _, H, _, _, _) ->
    integer_to_binary(H);
format_spec($i, _, _, _, _, I, _, _) ->
    pad2(I);
format_spec($s, _, _, _, _, _, S, _) ->
    pad2(S);
format_spec($U, _, _, _, _, _, _, Ts) ->
    integer_to_binary(Ts);
format_spec($w, Y, M, D, _, _, _, _) ->
    integer_to_binary(calendar:day_of_the_week(Y, M, D) rem 7);
format_spec($N, Y, M, D, _, _, _, _) ->
    integer_to_binary(calendar:day_of_the_week(Y, M, D));
format_spec($D, Y, M, D, _, _, _, _) ->
    short_day(Y, M, D);
format_spec($l, Y, M, D, _, _, _, _) ->
    day_name(calendar:day_of_the_week(Y, M, D) rem 7);
format_spec($M, _, M, _, _, _, _, _) ->
    binary:part(month_name(M), 0, 3);
format_spec($F, _, M, _, _, _, _, _) ->
    month_name(M);
format_spec($t, Y, M, _, _, _, _, _) ->
    integer_to_binary(calendar:last_day_of_the_month(Y, M));
format_spec($L, Y, _, _, _, _, _, _) ->
    case calendar:is_leap_year(Y) of
        true -> <<"1">>;
        false -> <<"0">>
    end;
format_spec($Z, _, _, _, _, _, _, _) ->
    <<"0">>;
format_spec($O, _, _, _, _, _, _, _) ->
    <<"+0000">>;
format_spec($P, _, _, _, _, _, _, _) ->
    <<"+00:00">>;
format_spec($c, Y, M, D, H, I, S, _) ->
    <<
        (pad4(Y))/binary,
        "-",
        (pad2(M))/binary,
        "-",
        (pad2(D))/binary,
        "T",
        (pad_hms(H, I, S))/binary,
        "+00:00"
    >>;
format_spec($r, Y, M, D, H, I, S, _) ->
    Dow = short_day(Y, M, D),
    Mon = binary:part(month_name(M), 0, 3),
    <<Dow/binary, ", ", (pad2(D))/binary, " ", Mon/binary, " ", (pad4(Y))/binary, " ",
        (pad_hms(H, I, S))/binary, " +0000">>;
format_spec(C, _, _, _, _, _, _, _) ->
    <<C>>.

short_day(Y, M, D) ->
    binary:part(day_name(calendar:day_of_the_week(Y, M, D) rem 7), 0, 3).

pad_hms(H, I, S) ->
    <<(pad2(H))/binary, ":", (pad2(I))/binary, ":", (pad2(S))/binary>>.

pad2(N) -> iolist_to_binary(io_lib:format("~2.10.0b", [N])).
pad4(N) -> iolist_to_binary(io_lib:format("~4.10.0b", [N])).

day_name(0) -> <<"Sunday">>;
day_name(1) -> <<"Monday">>;
day_name(2) -> <<"Tuesday">>;
day_name(3) -> <<"Wednesday">>;
day_name(4) -> <<"Thursday">>;
day_name(5) -> <<"Friday">>;
day_name(6) -> <<"Saturday">>.

month_name(1) -> <<"January">>;
month_name(2) -> <<"February">>;
month_name(3) -> <<"March">>;
month_name(4) -> <<"April">>;
month_name(5) -> <<"May">>;
month_name(6) -> <<"June">>;
month_name(7) -> <<"July">>;
month_name(8) -> <<"August">>;
month_name(9) -> <<"September">>;
month_name(10) -> <<"October">>;
month_name(11) -> <<"November">>;
month_name(12) -> <<"December">>.

parse_strtotime(<<"now">>, BaseTs) ->
    BaseTs;
parse_strtotime(<<"today">>, BaseTs) ->
    {{Y, M, D}, _} = ts_to_datetime(BaseTs, utc),
    dt_to_unix({{Y, M, D}, {0, 0, 0}});
parse_strtotime(Str, BaseTs) ->
    case
        re:run(
            Str,
            <<
                "^([0-9]{4})-([0-9]{1,2})-([0-9]{1,2})"
                "(?:[ T]([0-9]{1,2}):([0-9]{1,2}):([0-9]{1,2}))?"
            >>,
            [{capture, all_but_first, binary}]
        )
    of
        {match, [Y, M, D]} ->
            dt_to_unix(
                {{binary_to_integer(Y), binary_to_integer(M), binary_to_integer(D)}, {0, 0, 0}}
            );
        {match, [Y, M, D, H, I, S]} ->
            dt_to_unix(
                {
                    {binary_to_integer(Y), binary_to_integer(M), binary_to_integer(D)},
                    {binary_to_integer(H), binary_to_integer(I), binary_to_integer(S)}
                }
            );
        nomatch ->
            parse_relative_time(string:lowercase(Str), BaseTs)
    end.

parse_relative_time(Str, BaseTs) ->
    case
        re:run(
            Str,
            <<
                "^([+-]?[0-9]+)\\s+"
                "(second|seconds|minute|minutes|hour|hours|day|days|week|weeks)$"
            >>,
            [{capture, all_but_first, binary}]
        )
    of
        {match, [NumBin, Unit]} ->
            BaseTs + binary_to_integer(NumBin) * unit_secs(Unit);
        nomatch ->
            false
    end.

unit_secs(<<"second">>) -> 1;
unit_secs(<<"seconds">>) -> 1;
unit_secs(<<"minute">>) -> 60;
unit_secs(<<"minutes">>) -> 60;
unit_secs(<<"hour">>) -> 3600;
unit_secs(<<"hours">>) -> 3600;
unit_secs(<<"day">>) -> 86400;
unit_secs(<<"days">>) -> 86400;
unit_secs(<<"week">>) -> 604800;
unit_secs(<<"weeks">>) -> 604800.
