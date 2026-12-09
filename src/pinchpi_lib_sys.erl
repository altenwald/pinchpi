-module(pinchpi_lib_sys).

-export([dispatch/2, get_http_headers/0, get_http_status/0]).

-spec dispatch(binary(), [term()]) -> {ok, term()} | error.
dispatch(<<"version_compare">>, [V1, V2 | Rest]) when is_binary(V1), is_binary(V2) ->
    Cmp = cmp_versions(V1, V2),
    case Rest of
        [Op | _] when is_binary(Op) -> {ok, match_ver_op(Op, Cmp)};
        _ -> {ok, Cmp}
    end;
dispatch(<<"gzencode">>, [Data | _]) when is_binary(Data) ->
    {ok, zlib:gzip(Data)};
dispatch(<<"gzdecode">>, [Data | _]) when is_binary(Data) ->
    try
        {ok, zlib:gunzip(Data)}
    catch
        _:_ -> {ok, false}
    end;
dispatch(<<"gzcompress">>, [Data | _]) when is_binary(Data) ->
    {ok, zlib:compress(Data)};
dispatch(<<"gzuncompress">>, [Data | _]) when is_binary(Data) ->
    try
        {ok, zlib:uncompress(Data)}
    catch
        _:_ -> {ok, false}
    end;
dispatch(<<"gzdeflate">>, [Data | _]) when is_binary(Data) ->
    Z = zlib:open(),
    ok = zlib:deflateInit(Z, default, deflated, -15, 8, default),
    Out = iolist_to_binary(zlib:deflate(Z, Data, finish)),
    ok = zlib:close(Z),
    {ok, Out};
dispatch(<<"gzinflate">>, [Data | _]) when is_binary(Data) ->
    Z = zlib:open(),
    try
        ok = zlib:inflateInit(Z, -15),
        Out = iolist_to_binary(zlib:inflate(Z, Data)),
        ok = zlib:close(Z),
        {ok, Out}
    catch
        _:_ ->
            try
                zlib:close(Z)
            catch
                _:_ -> ok
            end,
            {ok, false}
    end;
dispatch(<<"ip2long">>, [Ip]) when is_binary(Ip) ->
    case inet:parse_ipv4_address(binary_to_list(Ip)) of
        {ok, {A, B, C, D}} -> {ok, (A bsl 24) bor (B bsl 16) bor (C bsl 8) bor D};
        {error, _} -> {ok, false}
    end;
dispatch(<<"long2ip">>, [N]) when is_integer(N) ->
    A = (N bsr 24) band 255,
    B = (N bsr 16) band 255,
    C = (N bsr 8) band 255,
    D = N band 255,
    {ok, format_ipv4(A, B, C, D)};
dispatch(<<"inet_pton">>, [Ip]) when is_binary(Ip) ->
    case inet:parse_address(binary_to_list(Ip)) of
        {ok, {A, B, C, D}} -> {ok, <<A, B, C, D>>};
        {ok, {A, B, C, D, E, F, G, H}} -> {ok, <<A:16, B:16, C:16, D:16, E:16, F:16, G:16, H:16>>};
        {error, _} -> {ok, false}
    end;
dispatch(<<"inet_ntop">>, [<<A, B, C, D>>]) ->
    {ok, format_ipv4(A, B, C, D)};
dispatch(<<"inet_ntop">>, [<<A:16, B:16, C:16, D:16, E:16, F:16, G:16, H:16>>]) ->
    {ok, iolist_to_binary(inet:ntoa({A, B, C, D, E, F, G, H}))};
dispatch(<<"inet_ntop">>, _) ->
    {ok, false};
dispatch(<<"filter_var">>, [Val | Rest]) ->
    Filter =
        case Rest of
            [F | _] when is_integer(F) -> F;
            _ -> 516
        end,
    {ok, do_filter_var(Val, Filter)};
dispatch(<<"pack">>, [Fmt | Args]) when is_binary(Fmt) ->
    {ok, do_pack(Fmt, Args, <<>>)};
dispatch(<<"unpack">>, [Fmt, Data | _]) when is_binary(Fmt), is_binary(Data) ->
    {ok, do_unpack(Fmt, Data)};
dispatch(<<"php_uname">>, Rest) ->
    Mode =
        case Rest of
            [M | _] when is_binary(M) -> M;
            _ -> <<"a">>
        end,
    {ok, uname_info(Mode)};
dispatch(<<"gethostname">>, []) ->
    {ok, <<"localhost">>};
dispatch(<<"getmypid">>, []) ->
    {ok, erlang:phash2(self(), 60000) + 1000};
dispatch(<<"zend_version">>, []) ->
    {ok, <<"4.4.0">>};
dispatch(<<"sleep">>, [Sec]) when is_integer(Sec), Sec >= 0 ->
    timer:sleep(min(Sec, 5) * 1000),
    {ok, 0};
dispatch(<<"ignore_user_abort">>, _) ->
    {ok, 0};
dispatch(<<"clearstatcache">>, _) ->
    {ok, undefined};
dispatch(<<"get_html_translation_table">>, _) ->
    T0 = pinchpi_array:put(pinchpi_array:new(), <<"\"">>, <<"&quot;">>),
    T1 = pinchpi_array:put(T0, <<"&">>, <<"&amp;">>),
    T2 = pinchpi_array:put(T1, <<"<">>, <<"&lt;">>),
    {ok, pinchpi_array:put(T2, <<">">>, <<"&gt;">>)};
dispatch(<<"sscanf">>, [Str, Fmt]) when is_binary(Str), is_binary(Fmt) ->
    {ok, do_sscanf(Str, Fmt)};
dispatch(<<"header">>, [Header | Rest]) when is_binary(Header) ->
    Replace =
        case Rest of
            [false | _] -> false;
            _ -> true
        end,
    Code =
        case Rest of
            [_, C | _] when is_integer(C), C > 0 -> C;
            _ -> undefined
        end,
    Headers = get_http_headers(),
    Headers1 =
        case Replace of
            true ->
                Key = header_key(Header),
                [H || H <- Headers, header_key(H) =/= Key] ++ [Header];
            false ->
                Headers ++ [Header]
        end,
    erlang:put(pinchpi_http_headers, Headers1),
    case Code of
        undefined ->
            maybe_update_status_from_header(Header);
        _ ->
            erlang:put(pinchpi_http_status, Code)
    end,
    {ok, undefined};
dispatch(<<"header_remove">>, []) ->
    erlang:put(pinchpi_http_headers, []),
    {ok, undefined};
dispatch(<<"header_remove">>, [Name]) when is_binary(Name) ->
    Key = string:lowercase(Name),
    erlang:put(pinchpi_http_headers, [H || H <- get_http_headers(), header_key(H) =/= Key]),
    {ok, undefined};
dispatch(<<"headers_sent">>, _) ->
    {ok, false};
dispatch(<<"headers_list">>, []) ->
    Arr = lists:foldl(
        fun(H, Acc) -> pinchpi_array:append(Acc, H) end, pinchpi_array:new(), get_http_headers()
    ),
    {ok, Arr};
dispatch(<<"http_response_code">>, []) ->
    {ok, get_http_status()};
dispatch(<<"http_response_code">>, [Code]) when is_integer(Code) ->
    Prev = get_http_status(),
    erlang:put(pinchpi_http_status, Code),
    {ok, Prev};
dispatch(_, _) ->
    error.

get_http_headers() ->
    case erlang:get(pinchpi_http_headers) of
        L when is_list(L) -> L;
        _ -> []
    end.

get_http_status() ->
    case erlang:get(pinchpi_http_status) of
        C when is_integer(C) -> C;
        _ -> 200
    end.

maybe_update_status_from_header(Header) ->
    case header_key(Header) of
        <<"location">> ->
            case get_http_status() of
                200 -> erlang:put(pinchpi_http_status, 302);
                _ -> ok
            end;
        _ ->
            maybe_set_http_status_line(Header)
    end.

maybe_set_http_status_line(<<"HTTP/", _/binary>> = Header) ->
    case binary:split(Header, <<" ">>, [global, trim_all]) of
        [_, CodeBin | _] ->
            try binary_to_integer(CodeBin) of
                C when C >= 100, C =< 599 -> erlang:put(pinchpi_http_status, C);
                _ -> ok
            catch
                _:_ -> ok
            end;
        _ ->
            ok
    end;
maybe_set_http_status_line(_) ->
    ok.

header_key(Header) ->
    case binary:split(Header, <<":">>) of
        [Name | _] -> string:lowercase(string:trim(Name));
        _ -> string:lowercase(Header)
    end.

cmp_versions(V1, V2) ->
    cmp_ver_parts(split_ver(V1), split_ver(V2)).

split_ver(V) ->
    Parts = re:split(V, <<"[._+-]">>, [{return, binary}]),
    [ver_tok(P) || P <- Parts, P =/= <<>>].

ver_tok(B) ->
    case re:run(B, <<"^[0-9]+$">>) of
        {match, _} -> {0, binary_to_integer(B)};
        nomatch -> {-1, string:lowercase(B)}
    end.

cmp_ver_parts([], []) ->
    0;
cmp_ver_parts([], [{0, 0} | R]) ->
    cmp_ver_parts([], R);
cmp_ver_parts([], _) ->
    -1;
cmp_ver_parts([{0, 0} | R], []) ->
    cmp_ver_parts(R, []);
cmp_ver_parts(_, []) ->
    1;
cmp_ver_parts([A | R1], [B | R2]) when A =:= B ->
    cmp_ver_parts(R1, R2);
cmp_ver_parts([A | _], [B | _]) when A < B ->
    -1;
cmp_ver_parts(_, _) ->
    1.

match_ver_op(<<"<">>, C) -> C < 0;
match_ver_op(<<"lt">>, C) -> C < 0;
match_ver_op(<<"<=">>, C) -> C =< 0;
match_ver_op(<<"le">>, C) -> C =< 0;
match_ver_op(<<">">>, C) -> C > 0;
match_ver_op(<<"gt">>, C) -> C > 0;
match_ver_op(<<">=">>, C) -> C >= 0;
match_ver_op(<<"ge">>, C) -> C >= 0;
match_ver_op(<<"==">>, C) -> C =:= 0;
match_ver_op(<<"=">>, C) -> C =:= 0;
match_ver_op(<<"eq">>, C) -> C =:= 0;
match_ver_op(<<"!=">>, C) -> C =/= 0;
match_ver_op(<<"<>">>, C) -> C =/= 0;
match_ver_op(<<"ne">>, C) -> C =/= 0;
match_ver_op(_, C) -> C =:= 0.

do_filter_var(Val, 274) when is_binary(Val) ->
    case re:run(Val, <<"^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$">>) of
        {match, _} -> Val;
        nomatch -> false
    end;
do_filter_var(Val, 273) when is_binary(Val) ->
    case re:run(Val, <<"^[a-zA-Z][a-zA-Z0-9+.-]*://\\S+$">>) of
        {match, _} -> Val;
        nomatch -> false
    end;
do_filter_var(Val, 275) when is_binary(Val) ->
    case inet:parse_address(binary_to_list(Val)) of
        {ok, _} -> Val;
        {error, _} -> false
    end;
do_filter_var(Val, 257) when is_integer(Val) ->
    Val;
do_filter_var(Val, 257) when is_binary(Val) ->
    try binary_to_integer(string:trim(Val)) of
        N -> N
    catch
        _:_ -> false
    end;
do_filter_var(Val, 258) ->
    case Val of
        true -> true;
        1 -> true;
        <<"1">> -> true;
        <<"true">> -> true;
        <<"on">> -> true;
        <<"yes">> -> true;
        _ -> false
    end;
do_filter_var(Val, _) ->
    Val.

do_pack(<<>>, _Args, Acc) ->
    Acc;
do_pack(<<$H, $*, Rest/binary>>, [Hex | Args], Acc) when is_binary(Hex) ->
    do_pack(Rest, Args, <<Acc/binary, (hex_to_bin(Hex))/binary>>);
do_pack(<<$C, Rest/binary>>, [V | Args], Acc) when is_integer(V) ->
    do_pack(Rest, Args, <<Acc/binary, V:8>>);
do_pack(<<$n, Rest/binary>>, [V | Args], Acc) when is_integer(V) ->
    do_pack(Rest, Args, <<Acc/binary, V:16/big>>);
do_pack(<<$v, Rest/binary>>, [V | Args], Acc) when is_integer(V) ->
    do_pack(Rest, Args, <<Acc/binary, V:16/little>>);
do_pack(<<$N, Rest/binary>>, [V | Args], Acc) when is_integer(V) ->
    do_pack(Rest, Args, <<Acc/binary, V:32/big>>);
do_pack(<<$V, Rest/binary>>, [V | Args], Acc) when is_integer(V) ->
    do_pack(Rest, Args, <<Acc/binary, V:32/little>>);
do_pack(<<$J, Rest/binary>>, [V | Args], Acc) when is_integer(V) ->
    do_pack(Rest, Args, <<Acc/binary, V:64/big>>);
do_pack(<<$P, Rest/binary>>, [V | Args], Acc) when is_integer(V) ->
    do_pack(Rest, Args, <<Acc/binary, V:64/little>>);
do_pack(<<$a, $*, Rest/binary>>, [V | Args], Acc) when is_binary(V) ->
    do_pack(Rest, Args, <<Acc/binary, V/binary>>);
do_pack(<<_, Rest/binary>>, Args, Acc) ->
    do_pack(Rest, Args, Acc).

hex_to_bin(Hex) ->
    hex_to_bin_loop(Hex, <<>>).

hex_to_bin_loop(<<A, B, Rest/binary>>, Acc) ->
    Byte = list_to_integer([A, B], 16),
    hex_to_bin_loop(Rest, <<Acc/binary, Byte>>);
hex_to_bin_loop(<<A>>, Acc) ->
    Byte = list_to_integer([A, $0], 16),
    <<Acc/binary, Byte>>;
hex_to_bin_loop(<<>>, Acc) ->
    Acc.

do_unpack(Fmt, Data) ->
    Parts = binary:split(Fmt, <<"/">>, [global]),
    {Arr, _} = lists:foldl(
        fun(Spec, {Acc, Rem}) -> unpack_one(Spec, Rem, Acc) end,
        {pinchpi_array:new(), Data},
        Parts
    ),
    Arr.

unpack_one(<<Code, Rest/binary>>, Data, Acc) ->
    {Count, Key} = parse_unpack_spec(Rest),
    OutKey =
        case Key of
            <<>> -> 1;
            _ -> Key
        end,
    case {Code, Data} of
        {$C, <<V:8, R/binary>>} ->
            {pinchpi_array:put(Acc, OutKey, V), R};
        {$n, <<V:16/big, R/binary>>} ->
            {pinchpi_array:put(Acc, OutKey, V), R};
        {$v, <<V:16/little, R/binary>>} ->
            {pinchpi_array:put(Acc, OutKey, V), R};
        {$N, <<V:32/big, R/binary>>} ->
            {pinchpi_array:put(Acc, OutKey, V), R};
        {$V, <<V:32/little, R/binary>>} ->
            {pinchpi_array:put(Acc, OutKey, V), R};
        {$a, _} when is_integer(Count) andalso byte_size(Data) >= Count ->
            <<V:Count/binary, R/binary>> = Data,
            {pinchpi_array:put(Acc, OutKey, string:trim(V, trailing, [0])), R};
        {$H, _} when Count =:= star ->
            Hex = iolist_to_binary([io_lib:format("~2.16.0b", [B]) || <<B>> <= Data]),
            {pinchpi_array:put(Acc, OutKey, Hex), <<>>};
        _ ->
            {Acc, Data}
    end;
unpack_one(_, Data, Acc) ->
    {Acc, Data}.

parse_unpack_spec(<<"*", Key/binary>>) ->
    {star, Key};
parse_unpack_spec(Spec) ->
    case re:run(Spec, <<"^([0-9]+)(.*)$">>, [{capture, all_but_first, binary}]) of
        {match, [N, Key]} -> {binary_to_integer(N), Key};
        nomatch -> {1, Spec}
    end.

uname_info(<<"s">>) -> <<"Linux">>;
uname_info(<<"n">>) -> <<"localhost">>;
uname_info(_) -> <<"Linux localhost 6.0.0 #1 SMP x86_64">>.

format_ipv4(A, B, C, D) ->
    iolist_to_binary(io_lib:format("~p.~p.~p.~p", [A, B, C, D])).

do_sscanf(Str, Fmt) ->
    case io_lib:fread(binary_to_list(Fmt), binary_to_list(Str)) of
        {ok, Vals, _} ->
            lists:foldl(
                fun(V, A) ->
                    V1 =
                        case is_list(V) of
                            true -> list_to_binary(V);
                            false -> V
                        end,
                    pinchpi_array:append(A, V1)
                end,
                pinchpi_array:new(),
                Vals
            );
        _ ->
            pinchpi_array:new()
    end.
