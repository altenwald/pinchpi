-module(pinchpi_lib_string).

-export([
    dispatch/2,
    str_replace_with_count/3,
    parse_str/1,
    explode/2,
    implode/2,
    sprintf/2,
    highlight_php/1
]).

-spec dispatch(binary(), [term()]) -> {ok, term()} | error.
dispatch(<<"urldecode">>, [S]) ->
    {ok, php_urldecode(pinchpi_eval:to_php_string(S), true)};
dispatch(<<"urlencode">>, [S]) ->
    {ok, php_urlencode(pinchpi_eval:to_php_string(S), urlencode)};
dispatch(<<"parse_url">>, [Url]) ->
    {ok, php_parse_url(pinchpi_eval:to_php_string(Url), undefined)};
dispatch(<<"parse_url">>, [Url, Comp]) ->
    {ok, php_parse_url(pinchpi_eval:to_php_string(Url), to_int(Comp))};
dispatch(<<"rawurldecode">>, [S]) ->
    {ok, php_urldecode(pinchpi_eval:to_php_string(S), false)};
dispatch(<<"rawurlencode">>, [S]) ->
    {ok, php_urlencode(pinchpi_eval:to_php_string(S), raw)};
dispatch(<<"strlen">>, [S]) when is_binary(S) ->
    {ok, byte_size(S)};
dispatch(<<"strlen">>, [V]) when is_number(V) orelse is_boolean(V) orelse V =:= undefined ->
    {ok, byte_size(to_bin(V))};
dispatch(<<"strtolower">>, [S]) when is_binary(S) ->
    {ok, pinchpi_lib:ascii_lower(S)};
dispatch(<<"strtoupper">>, [S]) when is_binary(S) ->
    {ok, string:uppercase(S)};
dispatch(<<"trim">>, [S]) ->
    {ok, fast_trim(pinchpi_eval:to_php_string(S), both)};
dispatch(<<"trim">>, [S, Chars]) ->
    {ok, fast_trim_chars(pinchpi_eval:to_php_string(S), both, pinchpi_eval:to_php_string(Chars))};
dispatch(<<"ltrim">>, [S]) ->
    {ok, fast_trim(pinchpi_eval:to_php_string(S), leading)};
dispatch(<<"ltrim">>, [S, Chars]) ->
    {ok,
        fast_trim_chars(
            pinchpi_eval:to_php_string(S), leading, pinchpi_eval:to_php_string(Chars)
        )};
dispatch(<<"rtrim">>, [S]) ->
    {ok, fast_trim(pinchpi_eval:to_php_string(S), trailing)};
dispatch(<<"rtrim">>, [S, Chars]) ->
    {ok,
        fast_trim_chars(
            pinchpi_eval:to_php_string(S), trailing, pinchpi_eval:to_php_string(Chars)
        )};
dispatch(<<"ucfirst">>, [<<C, Rest/binary>>]) ->
    {ok, <<(string:uppercase(<<C>>))/binary, Rest/binary>>};
dispatch(<<"ucfirst">>, [<<>>]) ->
    {ok, <<>>};
dispatch(<<"lcfirst">>, [<<C, Rest/binary>>]) ->
    {ok, <<(string:lowercase(<<C>>))/binary, Rest/binary>>};
dispatch(<<"lcfirst">>, [<<>>]) ->
    {ok, <<>>};
dispatch(<<"strpos">>, [Hay, Needle]) ->
    {ok, php_strpos(pinchpi_eval:to_php_string(Hay), pinchpi_eval:to_php_string(Needle), 0)};
dispatch(<<"strpos">>, [Hay, Needle, Offset]) ->
    {ok,
        php_strpos(
            pinchpi_eval:to_php_string(Hay), pinchpi_eval:to_php_string(Needle), to_int(Offset)
        )};
dispatch(<<"stripos">>, [Hay, Needle]) ->
    {ok,
        php_strpos(
            string:lowercase(pinchpi_eval:to_php_string(Hay)),
            string:lowercase(pinchpi_eval:to_php_string(Needle)),
            0
        )};
dispatch(<<"strrpos">>, [Hay, Needle]) ->
    {ok, php_strrpos(pinchpi_eval:to_php_string(Hay), pinchpi_eval:to_php_string(Needle))};
dispatch(<<"strstr">>, [Hay, Needle]) ->
    {ok, php_strstr(pinchpi_eval:to_php_string(Hay), pinchpi_eval:to_php_string(Needle), false)};
dispatch(<<"strstr">>, [Hay, Needle, Before]) ->
    {ok, php_strstr(pinchpi_eval:to_php_string(Hay), pinchpi_eval:to_php_string(Needle), Before)};
dispatch(<<"substr">>, [S, Offset]) ->
    {ok, php_substr(pinchpi_eval:to_php_string(S), to_int(Offset), undefined)};
dispatch(<<"substr">>, [S, Offset, Len]) ->
    LenVal =
        case Len of
            undefined -> undefined;
            _ -> to_int(Len)
        end,
    {ok, php_substr(pinchpi_eval:to_php_string(S), to_int(Offset), LenVal)};
dispatch(<<"str_contains">>, [Hay0, Needle0]) ->
    Hay = to_bin(Hay0),
    Needle = to_bin(Needle0),
    {ok, Needle =:= <<>> orelse binary:match(Hay, Needle) =/= nomatch};
dispatch(<<"str_starts_with">>, [Hay0, Prefix0]) ->
    Hay = to_bin(Hay0),
    Prefix = to_bin(Prefix0),
    Sz = byte_size(Prefix),
    {ok, byte_size(Hay) >= Sz andalso binary:part(Hay, 0, Sz) =:= Prefix};
dispatch(<<"str_ends_with">>, [Hay0, Suffix0]) ->
    Hay = to_bin(Hay0),
    Suffix = to_bin(Suffix0),
    HaySz = byte_size(Hay),
    SufSz = byte_size(Suffix),
    {ok, HaySz >= SufSz andalso binary:part(Hay, HaySz - SufSz, SufSz) =:= Suffix};
dispatch(<<"str_replace">>, [Search, Replace, Subject | _]) ->
    {Res, _Count} = str_replace_with_count(Search, Replace, Subject),
    {ok, Res};
dispatch(<<"explode">>, [Sep, S]) ->
    {ok, explode(pinchpi_eval:to_php_string(Sep), pinchpi_eval:to_php_string(S))};
dispatch(<<"explode">>, [Sep, S, Limit]) ->
    {ok, explode(pinchpi_eval:to_php_string(Sep), pinchpi_eval:to_php_string(S), to_int(Limit))};
dispatch(<<"join">>, Args) ->
    dispatch(<<"implode">>, Args);
dispatch(<<"implode">>, [Arr]) when is_map(Arr) ->
    {ok, implode(<<>>, Arr)};
dispatch(<<"implode">>, [Sep, Arr]) when is_binary(Sep) ->
    {ok, implode(Sep, Arr)};
dispatch(<<"str_repeat">>, [S, Times]) when
    is_binary(S) andalso is_integer(Times) andalso Times >= 0
->
    {ok, binary:copy(S, Times)};
dispatch(<<"str_split">>, [S]) when is_binary(S) ->
    {ok, str_split(S, 1)};
dispatch(<<"str_split">>, [S, Len]) when is_binary(S) andalso is_integer(Len) andalso Len > 0 ->
    {ok, str_split(S, Len)};
dispatch(<<"strrev">>, [S]) when is_binary(S) ->
    {ok, list_to_binary(lists:reverse(binary_to_list(S)))};
dispatch(<<"strcmp">>, [A, B]) when is_binary(A) andalso is_binary(B) ->
    {ok, cmp_bin(A, B)};
dispatch(<<"strcasecmp">>, [A, B]) when is_binary(A) andalso is_binary(B) ->
    {ok, cmp_bin(string:lowercase(A), string:lowercase(B))};
dispatch(<<"strncmp">>, [A, B, N]) when is_binary(A) andalso is_binary(B) andalso is_integer(N) ->
    {ok, cmp_prefix(A, B, N, false)};
dispatch(<<"strncasecmp">>, [A, B, N]) when
    is_binary(A) andalso is_binary(B) andalso is_integer(N)
->
    {ok, cmp_prefix(A, B, N, true)};
dispatch(<<"strtok">>, [Str, Tok]) when is_binary(Str) andalso is_binary(Tok) ->
    {ok, php_strtok(Str, Tok)};
dispatch(<<"strtok">>, [Tok]) when is_binary(Tok) ->
    case erlang:get(pinchpi_strtok_state) of
        Bin when is_binary(Bin) -> {ok, php_strtok(Bin, Tok)};
        _ -> {ok, false}
    end;
dispatch(<<"strrchr">>, [Hay, Needle]) when is_binary(Hay) andalso is_binary(Needle) ->
    case Needle of
        <<C, _/binary>> -> {ok, php_strrchr(Hay, C)};
        <<>> -> {ok, false}
    end;
dispatch(<<"strrchr">>, [Hay, Needle]) when is_binary(Hay) andalso is_integer(Needle) ->
    {ok, php_strrchr(Hay, Needle band 255)};
dispatch(<<"quotemeta">>, [S]) when is_binary(S) ->
    {ok, php_quotemeta(S)};
dispatch(<<"strtr">>, [S, From, To]) when
    is_binary(S) andalso is_binary(From) andalso is_binary(To)
->
    {ok, php_strtr3(S, From, To)};
dispatch(<<"strtr">>, [S, Pairs]) when is_binary(S) ->
    {ok, php_strtr2(S, Pairs)};
dispatch(<<"addslashes">>, [S]) when is_binary(S) ->
    {ok, php_addslashes(S)};
dispatch(<<"stripslashes">>, [S]) when is_binary(S) ->
    {ok, php_stripslashes(S)};
dispatch(<<"uniqid">>, []) ->
    {ok, php_uniqid(<<>>, false)};
dispatch(<<"uniqid">>, [Prefix]) when is_binary(Prefix) ->
    {ok, php_uniqid(Prefix, false)};
dispatch(<<"uniqid">>, [Prefix, MoreEntropy]) when is_binary(Prefix) ->
    {ok, php_uniqid(Prefix, MoreEntropy)};
dispatch(<<"usleep">>, [Micros]) when is_integer(Micros) andalso Micros >= 0 ->
    timer:sleep(Micros div 1000),
    {ok, undefined};
dispatch(<<"dirname">>, [Path]) ->
    {ok, php_dirname(to_bin(Path), 1)};
dispatch(<<"dirname">>, [Path, Levels]) when is_integer(Levels) ->
    {ok, php_dirname(to_bin(Path), Levels)};
dispatch(<<"str_rot13">>, [S]) when is_binary(S) ->
    {ok, <<<<(rot13_byte(B))>> || <<B>> <= S>>};
dispatch(<<"sprintf">>, [Fmt | Args]) when is_binary(Fmt) ->
    {ok, sprintf(Fmt, Args)};
dispatch(<<"chr">>, [Code]) when is_integer(Code) ->
    {ok, <<(Code band 255)>>};
dispatch(<<"ord">>, [<<C, _/binary>>]) ->
    {ok, C};
dispatch(<<"ord">>, [<<>>]) ->
    {ok, 0};
dispatch(<<"substr_count">>, [Hay, Needle]) when
    is_binary(Hay) andalso is_binary(Needle) andalso Needle =/= <<>>
->
    {ok, length(binary:matches(Hay, Needle))};
dispatch(<<"str_pad">>, [S, Len]) when is_integer(Len) ->
    {ok, php_str_pad(to_bin(S), Len, <<" ">>, 1)};
dispatch(<<"str_pad">>, [S, Len, Pad]) when is_integer(Len) ->
    P = to_bin(Pad),
    case P =/= <<>> of
        true -> {ok, php_str_pad(to_bin(S), Len, P, 1)};
        false -> error
    end;
dispatch(<<"str_pad">>, [S, Len, Pad, Type]) when is_integer(Len) andalso is_integer(Type) ->
    P = to_bin(Pad),
    case P =/= <<>> of
        true -> {ok, php_str_pad(to_bin(S), Len, P, Type)};
        false -> error
    end;
dispatch(<<"bin2hex">>, [Bin]) when is_binary(Bin) ->
    {ok, iolist_to_binary([io_lib:format("~2.16.0b", [B]) || <<B>> <= Bin])};
dispatch(<<"htmlentities">>, [Str]) when is_binary(Str) ->
    {ok, do_htmlentities(Str, 3, default_charset())};
dispatch(<<"htmlentities">>, [Str, Flags]) when is_binary(Str) andalso is_integer(Flags) ->
    {ok, do_htmlentities(Str, Flags, default_charset())};
dispatch(<<"htmlentities">>, [Str, Flags, Enc]) when
    is_binary(Str) andalso is_integer(Flags) andalso is_binary(Enc)
->
    {ok, do_htmlentities(Str, Flags, Enc)};
dispatch(<<"html_entity_decode">>, [Str]) when is_binary(Str) ->
    {ok, do_html_decode(Str, 3, default_charset())};
dispatch(<<"html_entity_decode">>, [Str, Flags]) when is_binary(Str) andalso is_integer(Flags) ->
    {ok, do_html_decode(Str, Flags, default_charset())};
dispatch(<<"html_entity_decode">>, [Str, Flags, Enc]) when
    is_binary(Str) andalso is_integer(Flags) andalso is_binary(Enc)
->
    {ok, do_html_decode(Str, Flags, Enc)};
dispatch(<<"htmlspecialchars">>, [Str | Rest]) when is_binary(Str) ->
    Flags = opt_int_arg(Rest, 11),
    DoubleEncode =
        case Rest of
            [_, _, false | _] -> false;
            _ -> true
        end,
    {ok, do_htmlspecialchars(Str, Flags, DoubleEncode)};
dispatch(<<"htmlspecialchars_decode">>, [Str | Rest]) when is_binary(Str) ->
    {ok, do_htmlspecialchars_decode(Str, opt_int_arg(Rest, 11))};
dispatch(<<"strip_tags">>, [Str | Rest]) when is_binary(Str) ->
    Allowed =
        case Rest of
            [A | _] when is_binary(A) -> A;
            _ -> undefined
        end,
    {ok, do_strip_tags(Str, Allowed)};
dispatch(<<"base64_encode">>, [Str]) when is_binary(Str) ->
    {ok, base64:encode(Str)};
dispatch(<<"base64_decode">>, [Str | _]) when is_binary(Str) ->
    try
        {ok, base64:decode(Str)}
    catch
        _:_ -> {ok, false}
    end;
dispatch(<<"quoted_printable_encode">>, [Str]) when is_binary(Str) ->
    {ok, do_qp_encode(Str)};
dispatch(<<"quoted_printable_decode">>, [Str]) when is_binary(Str) ->
    {ok, do_qp_decode(Str, <<>>)};
dispatch(<<"chop">>, [Str | Rest]) ->
    dispatch(<<"rtrim">>, [Str | Rest]);
dispatch(<<"stristr">>, [Hay, Needle | Rest]) when is_binary(Hay) andalso is_binary(Needle) ->
    Before =
        case Rest of
            [true | _] -> true;
            _ -> false
        end,
    {ok, php_stristr(Hay, Needle, Before)};
dispatch(<<"str_ireplace">>, [Search, Replace, Subject | _]) ->
    {ok, php_str_ireplace(Search, Replace, Subject)};
dispatch(<<"strripos">>, [Hay, Needle | Rest]) when is_binary(Hay) andalso is_binary(Needle) ->
    {ok, php_strripos(Hay, Needle, opt_int_arg(Rest, 0))};
dispatch(<<"strspn">>, [Str, Mask | Rest]) when is_binary(Str) andalso is_binary(Mask) ->
    {Off, Len} = opt_off_len(Rest, byte_size(Str)),
    {ok, do_strspn(Str, Mask, Off, Len, true)};
dispatch(<<"strcspn">>, [Str, Mask | Rest]) when is_binary(Str) andalso is_binary(Mask) ->
    {Off, Len} = opt_off_len(Rest, byte_size(Str)),
    {ok, do_strspn(Str, Mask, Off, Len, false)};
dispatch(<<"strpbrk">>, [Hay, CharList]) when is_binary(Hay) andalso is_binary(CharList) ->
    {ok, do_strpbrk(Hay, CharList)};
dispatch(<<"substr_replace">>, [Str, Rep, Offset | Rest]) when
    is_binary(Str) andalso is_binary(Rep) andalso is_integer(Offset)
->
    Len =
        case Rest of
            [L | _] when is_integer(L) -> L;
            _ -> undefined
        end,
    {ok, do_substr_replace(Str, Rep, Offset, Len)};
dispatch(<<"substr_compare">>, [Main, Str, Offset | Rest]) when
    is_binary(Main) andalso is_binary(Str) andalso is_integer(Offset)
->
    {Len, CaseInsens} =
        case Rest of
            [L, true | _] when is_integer(L) -> {L, true};
            [L, _ | _] when is_integer(L) -> {L, false};
            [L | _] when is_integer(L) -> {L, false};
            _ -> {undefined, false}
        end,
    {ok, do_substr_compare(Main, Str, Offset, Len, CaseInsens)};
dispatch(<<"strnatcasecmp">>, [A, B]) when is_binary(A) andalso is_binary(B) ->
    {ok, nat_cmp(string:lowercase(A), string:lowercase(B))};
dispatch(<<"ucwords">>, [Str | Rest]) when is_binary(Str) ->
    Seps =
        case Rest of
            [S | _] when is_binary(S) -> binary_to_list(S);
            _ -> " \t\r\n\f\v"
        end,
    {ok, do_ucwords(Str, Seps, true, <<>>)};
dispatch(<<"chunk_split">>, [Str | Rest]) when is_binary(Str) ->
    {ChunkLen, End} =
        case Rest of
            [CL, E | _] when is_integer(CL) andalso is_binary(E) -> {CL, E};
            [CL | _] when is_integer(CL) -> {CL, <<"\r\n">>};
            _ -> {76, <<"\r\n">>}
        end,
    {ok, do_chunk_split(Str, max(1, ChunkLen), End, <<>>)};
dispatch(<<"wordwrap">>, [Str | Rest]) when is_binary(Str) ->
    {Width, Break, Cut} =
        case Rest of
            [W, B, true | _] when is_integer(W) andalso is_binary(B) -> {W, B, true};
            [W, B, _ | _] when is_integer(W) andalso is_binary(B) -> {W, B, false};
            [W, B | _] when is_integer(W) andalso is_binary(B) -> {W, B, false};
            [W | _] when is_integer(W) -> {W, <<"\n">>, false};
            _ -> {75, <<"\n">>, false}
        end,
    {ok, do_wordwrap(Str, max(1, Width), Break, Cut)};
dispatch(<<"number_format">>, [Num | Rest]) when is_number(Num) ->
    {Dec, DecPt, ThouSep} =
        case Rest of
            [D, DP, Thou | _] when is_integer(D) andalso is_binary(DP) andalso is_binary(Thou) ->
                {D, DP, Thou};
            [D | _] when is_integer(D) -> {D, <<".">>, <<",">>};
            _ ->
                {0, <<".">>, <<",">>}
        end,
    {ok, do_number_format(float(Num), max(0, Dec), DecPt, ThouSep)};
dispatch(<<"addcslashes">>, [Str, Chars]) when is_binary(Str) andalso is_binary(Chars) ->
    {ok, esc_char_set(Str, expand_cslashes_range(binary_to_list(Chars)))};
dispatch(<<"stripcslashes">>, [Str]) when is_binary(Str) ->
    {ok, do_stripcslashes(Str, <<>>)};
dispatch(<<"escapeshellarg">>, [Str]) when is_binary(Str) ->
    Esc = binary:replace(Str, <<"'">>, <<"'\\''">>, [global]),
    {ok, <<"'", Esc/binary, "'">>};
dispatch(<<"escapeshellcmd">>, [Str]) when is_binary(Str) ->
    {ok, esc_char_set(Str, "#&;`|*?~<>^()[]{}$\\,\x0A\xFF")};
dispatch(<<"http_build_query">>, [Data | Rest]) ->
    Prefix =
        case Rest of
            [P | _] when is_binary(P) -> P;
            _ -> <<>>
        end,
    Sep =
        case Rest of
            [_, S | _] when is_binary(S) -> S;
            _ -> <<"&">>
        end,
    {ok, do_http_build_query(Data, Prefix, Sep)};
dispatch(<<"basename">>, [Path | Rest]) when is_binary(Path) ->
    Suffix =
        case Rest of
            [S | _] when is_binary(S) -> S;
            _ -> <<>>
        end,
    {ok, do_basename(Path, Suffix)};
dispatch(<<"pathinfo">>, [Path | Rest]) when is_binary(Path) ->
    {ok, do_pathinfo(Path, opt_int_arg(Rest, 15))};
dispatch(<<"ctype_digit">>, [V]) ->
    {ok, check_ctype(V, fun(C) -> C >= $0 andalso C =< $9 end)};
dispatch(<<"ctype_upper">>, [V]) ->
    {ok, check_ctype(V, fun(C) -> C >= $A andalso C =< $Z end)};
dispatch(<<"ctype_alnum">>, [V]) ->
    {ok, check_ctype(V, fun is_alnum/1)};
dispatch(<<"ctype_print">>, [V]) ->
    {ok, check_ctype(V, fun(C) -> C >= 32 andalso C =< 126 end)};
dispatch(<<"mb_internal_encoding">>, []) ->
    Enc =
        case erlang:get(pinchpi_mb_encoding) of
            E when is_binary(E) -> E;
            _ -> <<"UTF-8">>
        end,
    {ok, Enc};
dispatch(<<"mb_internal_encoding">>, [Enc]) when is_binary(Enc) ->
    erlang:put(pinchpi_mb_encoding, Enc),
    {ok, true};
dispatch(<<"mb_convert_encoding">>, [Str, _To | _]) when is_binary(Str) ->
    {ok, Str};
dispatch(<<"mb_check_encoding">>, [Str | _]) when is_binary(Str) ->
    {ok, unicode:characters_to_binary(Str, utf8) =:= Str};
dispatch(<<"mb_check_encoding">>, _) ->
    {ok, true};
dispatch(<<"mb_strtolower">>, [Str | _]) when is_binary(Str) ->
    {ok, string:lowercase(Str)};
dispatch(<<"mb_stripos">>, [Hay, Needle | Rest]) when is_binary(Hay) andalso is_binary(Needle) ->
    {ok, php_strpos(string:lowercase(Hay), string:lowercase(Needle), opt_int_arg(Rest, 0))};
dispatch(<<"mb_detect_encoding">>, [Str | _]) when is_binary(Str) ->
    {ok, <<"UTF-8">>};
dispatch(<<"mb_list_encodings">>, []) ->
    {ok, pinchpi_array:append(pinchpi_array:new(), <<"UTF-8">>)};
dispatch(<<"mb_substitute_character">>, []) ->
    {ok, 63};
dispatch(<<"mb_substitute_character">>, [_]) ->
    {ok, true};
dispatch(<<"mb_scrub">>, [Str | _]) when is_binary(Str) ->
    {ok, Str};
dispatch(_, _) ->
    error.

default_charset() ->
    case erlang:get(pinchpi_ini_vars) of
        #{<<"default_charset">> := CS} -> CS;
        _ -> <<"UTF-8">>
    end.

is_single_byte_enc(Enc) ->
    L = string:lowercase(Enc),
    L =:= <<"cp1252">> orelse L =:= <<"windows-1252">> orelse
        L =:= <<"iso-8859-1">> orelse L =:= <<"iso8859-1">>.

do_htmlentities(Bin, Flags, Enc) ->
    SingleByte = is_single_byte_enc(Enc),
    do_html_enc(Bin, Flags, SingleByte, <<>>).

do_html_enc(<<>>, _Flags, _SB, Acc) ->
    Acc;
do_html_enc(<<"<", Rest/binary>>, Flags, SB, Acc) ->
    do_html_enc(Rest, Flags, SB, <<Acc/binary, "&lt;">>);
do_html_enc(<<">", Rest/binary>>, Flags, SB, Acc) ->
    do_html_enc(Rest, Flags, SB, <<Acc/binary, "&gt;">>);
do_html_enc(<<"&", Rest/binary>>, Flags, SB, Acc) ->
    do_html_enc(Rest, Flags, SB, <<Acc/binary, "&amp;">>);
do_html_enc(<<"\"", Rest/binary>>, Flags, SB, Acc) when (Flags band 2) =/= 0 ->
    do_html_enc(Rest, Flags, SB, <<Acc/binary, "&quot;">>);
do_html_enc(<<"'", Rest/binary>>, Flags, SB, Acc) when (Flags band 1) =/= 0 ->
    do_html_enc(Rest, Flags, SB, <<Acc/binary, "&#039;">>);
do_html_enc(<<C, Rest/binary>>, Flags, true, Acc) when C >= 16#A0 ->
    Rep = entity_for_cp(C),
    do_html_enc(Rest, Flags, true, <<Acc/binary, Rep/binary>>);
do_html_enc(<<C/utf8, Rest/binary>>, Flags, false, Acc) when C >= 16#A0 ->
    Rep = entity_for_cp(C),
    do_html_enc(Rest, Flags, false, <<Acc/binary, Rep/binary>>);
do_html_enc(<<C, Rest/binary>>, Flags, SB, Acc) ->
    do_html_enc(Rest, Flags, SB, <<Acc/binary, C>>).

entity_for_cp(16#A0) -> <<"&nbsp;">>;
entity_for_cp(16#A3) -> <<"&pound;">>;
entity_for_cp(16#A9) -> <<"&copy;">>;
entity_for_cp(16#AE) -> <<"&reg;">>;
entity_for_cp(16#B0) -> <<"&deg;">>;
entity_for_cp(CP) -> <<"&#", (integer_to_binary(CP))/binary, ";">>.

do_html_decode(Bin, Flags, Enc) ->
    SingleByte = is_single_byte_enc(Enc),
    do_html_dec(Bin, Flags, SingleByte, <<>>).

do_html_dec(<<>>, _Flags, _SB, Acc) ->
    Acc;
do_html_dec(<<"&lt;", Rest/binary>>, Flags, SB, Acc) ->
    do_html_dec(Rest, Flags, SB, <<Acc/binary, $<>>);
do_html_dec(<<"&gt;", Rest/binary>>, Flags, SB, Acc) ->
    do_html_dec(Rest, Flags, SB, <<Acc/binary, $>>>);
do_html_dec(<<"&amp;", Rest/binary>>, Flags, SB, Acc) ->
    do_html_dec(Rest, Flags, SB, <<Acc/binary, $&>>);
do_html_dec(<<"&quot;", Rest/binary>>, Flags, SB, Acc) when (Flags band 2) =/= 0 ->
    do_html_dec(Rest, Flags, SB, <<Acc/binary, $">>);
do_html_dec(<<"&#039;", Rest/binary>>, Flags, SB, Acc) when (Flags band 1) =/= 0 ->
    do_html_dec(Rest, Flags, SB, <<Acc/binary, $'>>);
do_html_dec(<<"&apos;", Rest/binary>>, Flags, SB, Acc) when (Flags band 1) =/= 0 ->
    do_html_dec(Rest, Flags, SB, <<Acc/binary, $'>>);
do_html_dec(<<"&pound;", Rest/binary>>, Flags, true, Acc) ->
    do_html_dec(Rest, Flags, true, <<Acc/binary, 16#A3>>);
do_html_dec(<<"&pound;", Rest/binary>>, Flags, false, Acc) ->
    do_html_dec(Rest, Flags, false, <<Acc/binary, 16#A3/utf8>>);
do_html_dec(<<"&nbsp;", Rest/binary>>, Flags, true, Acc) ->
    do_html_dec(Rest, Flags, true, <<Acc/binary, 16#A0>>);
do_html_dec(<<"&nbsp;", Rest/binary>>, Flags, false, Acc) ->
    do_html_dec(Rest, Flags, false, <<Acc/binary, 16#A0/utf8>>);
do_html_dec(<<C, Rest/binary>>, Flags, SB, Acc) ->
    do_html_dec(Rest, Flags, SB, <<Acc/binary, C>>).

-spec highlight_php(binary()) -> binary().
highlight_php(Code) ->
    Tokens = hl_html(Code, []),
    Merged = hl_merge(Tokens, []),
    Body = iolist_to_binary([hl_render(Kind, Txt) || {Kind, Txt} <- Merged]),
    <<"<pre><code style=\"color: #000000\">", Body/binary, "</code></pre>">>.

hl_html(<<>>, Acc) ->
    lists:reverse(Acc);
hl_html(<<"<?php", Rest/binary>>, Acc) ->
    {Ws, Rest1} = hl_take_ws(Rest, <<>>),
    hl_php(Rest1, [{default, <<"<?php", Ws/binary>>} | Acc]);
hl_html(Bin, Acc) ->
    case binary:split(Bin, <<"<?php">>) of
        [Html, Rest] ->
            {Ws, Rest1} = hl_take_ws(Rest, <<>>),
            hl_php(Rest1, [{default, <<"<?php", Ws/binary>>}, {html, Html} | Acc]);
        [Html] ->
            lists:reverse([{html, Html} | Acc])
    end.

hl_php(<<>>, Acc) ->
    lists:reverse(Acc);
hl_php(<<"?>", Rest/binary>>, Acc) ->
    hl_html(Rest, [{default, <<"?>">>} | Acc]);
hl_php(<<"//", Rest/binary>>, Acc) ->
    {Com, Rem} = hl_take_until_nl(Rest, <<"//">>),
    hl_php(Rem, [{comment, Com} | Acc]);
hl_php(<<"#", Rest/binary>>, Acc) ->
    {Com, Rem} = hl_take_until_nl(Rest, <<"#">>),
    hl_php(Rem, [{comment, Com} | Acc]);
hl_php(<<"/*", Rest/binary>>, Acc) ->
    case binary:split(Rest, <<"*/">>) of
        [Body, Rem] -> hl_php(Rem, [{comment, <<"/*", Body/binary, "*/">>} | Acc]);
        [Body] -> lists:reverse([{comment, <<"/*", Body/binary>>} | Acc])
    end;
hl_php(<<"'", Rest/binary>>, Acc) ->
    {Str, Rem} = hl_take_sq(Rest, <<"'">>),
    hl_php(Rem, [{string, Str} | Acc]);
hl_php(<<"\"", Rest/binary>>, Acc) ->
    {Tokens, Rem} = hl_take_dq(Rest, <<"\"">>, []),
    hl_php(Rem, Tokens ++ Acc);
hl_php(<<"$", C, Rest/binary>>, Acc) when
    (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse C =:= $_
->
    {Ident, Rem} = hl_take_ident(Rest, <<$$, C>>),
    {Ws, Rem1} = hl_take_ws(Rem, <<>>),
    hl_php(Rem1, [{default, <<Ident/binary, Ws/binary>>} | Acc]);
hl_php(<<C, Rest/binary>>, Acc) when
    (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse C =:= $_
->
    {Ident, Rem} = hl_take_ident(Rest, <<C>>),
    {Ws, Rem1} = hl_take_ws(Rem, <<>>),
    Kind =
        case hl_is_keyword(string:lowercase(Ident)) of
            true -> keyword;
            false -> default
        end,
    hl_php(Rem1, [{Kind, <<Ident/binary, Ws/binary>>} | Acc]);
hl_php(<<C, Rest/binary>>, Acc) when C =:= $\s orelse C =:= $\t orelse C =:= $\r orelse C =:= $\n ->
    {Ws, Rem} = hl_take_ws(Rest, <<C>>),
    hl_php(Rem, [{default, Ws} | Acc]);
hl_php(<<C, Rest/binary>>, Acc) ->
    {Ws, Rem} = hl_take_ws(Rest, <<>>),
    hl_php(Rem, [{keyword, <<C, Ws/binary>>} | Acc]).

hl_take_ws(<<C, Rest/binary>>, Acc) when
    C =:= $\s orelse C =:= $\t orelse C =:= $\r orelse C =:= $\n
->
    hl_take_ws(Rest, <<Acc/binary, C>>);
hl_take_ws(Rest, Acc) ->
    {Acc, Rest}.

hl_take_until_nl(<<$\n, _/binary>> = Rest, Acc) -> {Acc, Rest};
hl_take_until_nl(<<C, Rest/binary>>, Acc) -> hl_take_until_nl(Rest, <<Acc/binary, C>>);
hl_take_until_nl(<<>>, Acc) -> {Acc, <<>>}.

hl_take_sq(<<"\\'", Rest/binary>>, Acc) -> hl_take_sq(Rest, <<Acc/binary, "\\'">>);
hl_take_sq(<<"\\\\", Rest/binary>>, Acc) -> hl_take_sq(Rest, <<Acc/binary, "\\\\">>);
hl_take_sq(<<"'", Rest/binary>>, Acc) -> {<<Acc/binary, "'">>, Rest};
hl_take_sq(<<C, Rest/binary>>, Acc) -> hl_take_sq(Rest, <<Acc/binary, C>>);
hl_take_sq(<<>>, Acc) -> {Acc, <<>>}.

hl_take_dq(<<"\\\"", Rest/binary>>, Buf, Acc) ->
    hl_take_dq(Rest, <<Buf/binary, "\\\"">>, Acc);
hl_take_dq(<<"\\\\", Rest/binary>>, Buf, Acc) ->
    hl_take_dq(Rest, <<Buf/binary, "\\\\">>, Acc);
hl_take_dq(<<"\"", Rest/binary>>, Buf, Acc) ->
    {[{string, <<Buf/binary, "\"">>} | Acc], Rest};
hl_take_dq(<<"$", C, Rest/binary>>, Buf, Acc) when
    (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse C =:= $_
->
    {Ident, Rem} = hl_take_ident(Rest, <<$$, C>>),
    Acc1 =
        case Buf of
            <<>> -> [{default, Ident} | Acc];
            _ -> [{default, Ident}, {string, Buf} | Acc]
        end,
    hl_take_dq(Rem, <<>>, Acc1);
hl_take_dq(<<C, Rest/binary>>, Buf, Acc) ->
    hl_take_dq(Rest, <<Buf/binary, C>>, Acc);
hl_take_dq(<<>>, Buf, Acc) ->
    {[{string, Buf} | Acc], <<>>}.

hl_take_ident(<<C, Rest/binary>>, Acc) when
    (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z) orelse
        (C >= $0 andalso C =< $9) orelse C =:= $_
->
    hl_take_ident(Rest, <<Acc/binary, C>>);
hl_take_ident(Rest, Acc) ->
    {Acc, Rest}.

hl_is_keyword(K) ->
    lists:member(K, [
        <<"echo">>,
        <<"print">>,
        <<"if">>,
        <<"else">>,
        <<"elseif">>,
        <<"while">>,
        <<"for">>,
        <<"foreach">>,
        <<"function">>,
        <<"return">>,
        <<"class">>,
        <<"new">>,
        <<"const">>,
        <<"var">>,
        <<"public">>,
        <<"private">>,
        <<"protected">>,
        <<"static">>,
        <<"true">>,
        <<"false">>,
        <<"null">>
    ]).

hl_merge([], Acc) ->
    lists:reverse(Acc);
hl_merge([{K, T1}, {K, T2} | Rest], Acc) ->
    hl_merge([{K, <<T1/binary, T2/binary>>} | Rest], Acc);
hl_merge([H | Rest], Acc) ->
    hl_merge(Rest, [H | Acc]).

hl_render(html, Txt) ->
    do_htmlentities(Txt, 0, <<"UTF-8">>);
hl_render(Kind, Txt) ->
    Color = hl_color(Kind),
    Esc = do_htmlentities(Txt, 0, <<"UTF-8">>),
    <<"<span style=\"color: ", Color/binary, "\">", Esc/binary, "</span>">>.

hl_color(default) -> <<"#0000BB">>;
hl_color(keyword) -> <<"#007700">>;
hl_color(string) -> <<"#DD0000">>;
hl_color(comment) -> <<"#FF9900">>.

-spec explode(binary(), binary()) -> pinchpi_array:php_array().
explode(Sep, S) ->
    Parts = binary:split(S, Sep, [global]),
    lists:foldl(fun(P, Acc) -> pinchpi_array:append(Acc, P) end, pinchpi_array:new(), Parts).

explode(Sep, S, Limit) when Limit > 0 ->
    Parts = explode_limit(S, Sep, Limit - 1, []),
    lists:foldl(fun(P, Acc) -> pinchpi_array:append(Acc, P) end, pinchpi_array:new(), Parts);
explode(Sep, S, 0) ->
    explode(Sep, S, 1);
explode(Sep, S, Limit) when Limit < 0 ->
    Parts = binary:split(S, Sep, [global]),
    Keep = max(0, length(Parts) + Limit),
    lists:foldl(
        fun(P, Acc) -> pinchpi_array:append(Acc, P) end,
        pinchpi_array:new(),
        lists:sublist(Parts, Keep)
    ).

explode_limit(S, _Sep, 0, Acc) ->
    lists:reverse([S | Acc]);
explode_limit(S, Sep, Rem, Acc) ->
    case binary:split(S, Sep) of
        [Head, Rest] -> explode_limit(Rest, Sep, Rem - 1, [Head | Acc]);
        [Only] -> lists:reverse([Only | Acc])
    end.

-spec implode(binary(), pinchpi_array:php_array()) -> binary().
implode(Sep, Arr) ->
    Vals = [to_bin(V) || V <- pinchpi_array:values(Arr)],
    iolist_to_binary(lists:join(Sep, Vals)).

-spec sprintf(binary(), [term()]) -> binary().
sprintf(Fmt, Args) ->
    sprintf_loop(Fmt, Args, 1, <<>>).

-spec sprintf_loop(binary(), [term()], pos_integer(), binary()) -> binary().
sprintf_loop(<<>>, _AllArgs, _NextIdx, Acc) ->
    Acc;
sprintf_loop(<<$%, $%, Rest/binary>>, AllArgs, NextIdx, Acc) ->
    sprintf_loop(Rest, AllArgs, NextIdx, <<Acc/binary, $%>>);
sprintf_loop(<<$%, Rest/binary>>, AllArgs, NextIdx, Acc) ->
    {PosOpt, Rest1} = parse_spec_pos(Rest),
    {ArgIdx, NextIdx1} =
        case PosOpt of
            0 ->
                Msg =
                    <<"Argument number specifier must be greater than zero ",
                        "and less than 2147483647">>,
                erlang:error({value_error, Msg});
            P when is_integer(P) -> {P, NextIdx};
            none ->
                {NextIdx, NextIdx + 1}
        end,
    Arg =
        case ArgIdx =< length(AllArgs) of
            true -> lists:nth(ArgIdx, AllArgs);
            false -> undefined
        end,
    {Flags, Rest2} = parse_spec_flags(Rest1, #{}),
    {Width, Rest3} = parse_spec_int(Rest2),
    {Prec, Rest4} = parse_spec_prec(Rest3),
    {Formatted, Rest5} = format_spec_full(Rest4, Arg, Flags, Width, Prec),
    sprintf_loop(Rest5, AllArgs, NextIdx1, <<Acc/binary, Formatted/binary>>);
sprintf_loop(<<C, Rest/binary>>, AllArgs, NextIdx, Acc) ->
    sprintf_loop(Rest, AllArgs, NextIdx, <<Acc/binary, C>>).

parse_spec_pos(Bin) ->
    case parse_spec_int(Bin) of
        {N, <<$$, Rest/binary>>} when is_integer(N) -> {N, Rest};
        _ -> {none, Bin}
    end.

parse_spec_flags(<<$-, Rest/binary>>, F) -> parse_spec_flags(Rest, F#{left => true});
parse_spec_flags(<<$0, Rest/binary>>, F) -> parse_spec_flags(Rest, F#{zero => true});
parse_spec_flags(<<$+, Rest/binary>>, F) -> parse_spec_flags(Rest, F#{plus => true});
parse_spec_flags(<<$\s, Rest/binary>>, F) -> parse_spec_flags(Rest, F#{space => true});
parse_spec_flags(Bin, F) -> {F, Bin}.

parse_spec_int(Bin) ->
    take_spec_digits(Bin, <<>>).

take_spec_digits(<<C, Rest/binary>>, Acc) when C >= $0 andalso C =< $9 ->
    take_spec_digits(Rest, <<Acc/binary, C>>);
take_spec_digits(Rest, <<>>) ->
    {none, Rest};
take_spec_digits(Rest, Acc) ->
    {binary_to_integer(Acc), Rest}.

parse_spec_prec(<<$., Rest/binary>>) ->
    case parse_spec_int(Rest) of
        {none, Rem} -> {0, Rem};
        {N, Rem} -> {N, Rem}
    end;
parse_spec_prec(Bin) ->
    {none, Bin}.

format_spec_full(<<$s, Rest/binary>>, Arg, Flags, Width, Prec) ->
    S0 = to_bin(Arg),
    S1 =
        case Prec of
            N when is_integer(N) andalso N >= 0 andalso byte_size(S0) > N ->
                binary:part(S0, 0, N);
            _ ->
                S0
        end,
    {pad_spec(S1, Flags, Width, $\s), Rest};
format_spec_full(<<Spec, Rest/binary>>, Arg, Flags, Width, _Prec) when
    Spec =:= $d orelse Spec =:= $i
->
    I = to_int(Arg),
    {pad_signed_num(integer_to_binary(abs(I)), I < 0, Flags, Width), Rest};
format_spec_full(<<$f, Rest/binary>>, Arg, Flags, Width, Prec) ->
    F = to_float_val(Arg),
    P =
        case Prec of
            N when is_integer(N) -> N;
            none -> 6
        end,
    Fmt = "~." ++ integer_to_list(P) ++ "f",
    Raw = iolist_to_binary(io_lib:format(Fmt, [abs(F)])),
    {pad_signed_num(Raw, F < 0, Flags, Width), Rest};
format_spec_full(<<Spec, Rest/binary>>, Arg, Flags, Width, _Prec) when
    Spec =:= $g orelse Spec =:= $G
->
    F = to_float_val(Arg),
    Raw =
        case F of
            _ when F >= 1.7976931348623157e308 -> <<"INF">>;
            _ when F =< -1.7976931348623157e308 -> <<"-INF">>;
            _ -> pinchpi_lib_misc:format_php_float(F)
        end,
    {pad_spec(Raw, Flags, Width, $\s), Rest};
format_spec_full(<<$x, Rest/binary>>, Arg, Flags, Width, _Prec) ->
    S = string:lowercase(integer_to_binary(to_int(Arg), 16)),
    {pad_spec(S, Flags, Width, pad_char(Flags)), Rest};
format_spec_full(<<$X, Rest/binary>>, Arg, Flags, Width, _Prec) ->
    S = integer_to_binary(to_int(Arg), 16),
    {pad_spec(S, Flags, Width, pad_char(Flags)), Rest};
format_spec_full(<<$o, Rest/binary>>, Arg, Flags, Width, _Prec) ->
    S = integer_to_binary(to_int(Arg), 8),
    {pad_spec(S, Flags, Width, pad_char(Flags)), Rest};
format_spec_full(<<$b, Rest/binary>>, Arg, Flags, Width, _Prec) ->
    S = integer_to_binary(to_int(Arg), 2),
    {pad_spec(S, Flags, Width, pad_char(Flags)), Rest};
format_spec_full(<<$c, Rest/binary>>, Arg, _Flags, _Width, _Prec) ->
    {<<(to_int(Arg) band 255)>>, Rest};
format_spec_full(<<C, Rest/binary>>, Arg, _Flags, _Width, _Prec) ->
    {<<(to_bin(Arg))/binary, C>>, Rest};
format_spec_full(<<>>, _Arg, _Flags, _Width, _Prec) ->
    {<<>>, <<>>}.

pad_char(#{left := true}) -> $\s;
pad_char(#{zero := true}) -> $0;
pad_char(_) -> $\s.

pad_signed_num(AbsBin, IsNeg, Flags, Width) ->
    Sign =
        case IsNeg of
            true -> <<"-">>;
            false -> <<>>
        end,
    case {maps:get(left, Flags, false), maps:get(zero, Flags, false), Width} of
        {false, true, W} when is_integer(W), W > byte_size(AbsBin) + byte_size(Sign) ->
            Pad = binary:copy(<<"0">>, W - byte_size(AbsBin) - byte_size(Sign)),
            <<Sign/binary, Pad/binary, AbsBin/binary>>;
        {true, true, _W} ->
            pad_spec(<<Sign/binary, AbsBin/binary>>, Flags, Width, $0);
        _ ->
            pad_spec(<<Sign/binary, AbsBin/binary>>, Flags, Width, $\s)
    end.

pad_spec(Bin, Flags, Width, PadCh) when is_integer(Width), Width > byte_size(Bin) ->
    Pad = binary:copy(<<PadCh>>, Width - byte_size(Bin)),
    case maps:get(left, Flags, false) of
        true -> <<Bin/binary, Pad/binary>>;
        false -> <<Pad/binary, Bin/binary>>
    end;
pad_spec(Bin, _Flags, _Width, _PadCh) ->
    Bin.

-spec to_int(term()) -> integer().
to_int(I) when is_integer(I) -> I;
to_int(F) when is_float(F) -> trunc(F);
to_int(true) ->
    1;
to_int(false) ->
    0;
to_int(undefined) ->
    0;
to_int(B) when is_binary(B) ->
    case string:to_integer(B) of
        {I, _} when is_integer(I) -> I;
        _ -> 0
    end.

-spec to_float_val(term()) -> float().
to_float_val(F) when is_float(F) -> F;
to_float_val(I) when is_integer(I) -> float(I);
to_float_val(_) -> 0.0.

-spec str_replace_with_count(term(), term(), term()) -> {term(), non_neg_integer()}.
str_replace_with_count(Search, Replace, Subject) ->
    case pinchpi_struct:is_struct(Subject, 'Elixir.PinchPi.Runtime.Array') of
        true ->
            {Pairs, Total} = lists:mapfoldl(
                fun({K, V}, Acc) ->
                    {V1, C} = str_replace_with_count(Search, Replace, V),
                    {{K, V1}, Acc + C}
                end,
                0,
                pinchpi_array:to_list(Subject)
            ),
            {pinchpi_array:from_list(Pairs), Total};
        false ->
            SubjBin = to_bin(Subject),
            case pinchpi_struct:is_struct(Search, 'Elixir.PinchPi.Runtime.Array') of
                true ->
                    Searches = [to_bin(V) || V <- pinchpi_array:values(Search)],
                    Replaces =
                        case pinchpi_struct:is_struct(Replace, 'Elixir.PinchPi.Runtime.Array') of
                            true -> [to_bin(V) || V <- pinchpi_array:values(Replace)];
                            false -> lists:duplicate(length(Searches), to_bin(Replace))
                        end,
                    apply_str_replace_count(Searches, Replaces, SubjBin, 0);
                false ->
                    replace_bin_count(to_bin(Search), to_bin(Replace), SubjBin)
            end
    end.

replace_bin_count(<<>>, _Replace, Subj) ->
    {Subj, 0};
replace_bin_count(Search, Replace, Subj) ->
    case binary:matches(Subj, Search) of
        [] -> {Subj, 0};
        Matches -> {binary:replace(Subj, Search, Replace, [global]), length(Matches)}
    end.

apply_str_replace_count([], _Replaces, Subj, Acc) ->
    {Subj, Acc};
apply_str_replace_count([S | Ss], [R | Rs], Subj, Acc) ->
    {Subj1, C} = replace_bin_count(S, R, Subj),
    apply_str_replace_count(Ss, Rs, Subj1, Acc + C);
apply_str_replace_count([S | Ss], [], Subj, Acc) ->
    {Subj1, C} = replace_bin_count(S, <<>>, Subj),
    apply_str_replace_count(Ss, [], Subj1, Acc + C).

-spec php_str_pad(binary(), integer(), binary(), integer()) -> binary().
php_str_pad(S, Len, Pad, Type) ->
    Need = Len - byte_size(S),
    case Need =< 0 of
        true ->
            S;
        false ->
            case Type of
                0 ->
                    Left = pad_repeat(Pad, Need),
                    <<Left/binary, S/binary>>;
                2 ->
                    LNeed = Need div 2,
                    RNeed = Need - LNeed,
                    Left = pad_repeat(Pad, LNeed),
                    Right = pad_repeat(Pad, RNeed),
                    <<Left/binary, S/binary, Right/binary>>;
                _ ->
                    Right = pad_repeat(Pad, Need),
                    <<S/binary, Right/binary>>
            end
    end.

pad_repeat(_Pad, 0) ->
    <<>>;
pad_repeat(Pad, Need) ->
    Reps = (Need div byte_size(Pad)) + 1,
    binary:part(binary:copy(Pad, Reps), 0, Need).

-spec php_strpos(binary(), binary(), integer()) -> integer() | false.
php_strpos(_Hay, <<>>, Offset) when Offset >= 0 ->
    Offset;
php_strpos(Hay, Needle, Offset) when Offset >= 0 andalso Offset =< byte_size(Hay) ->
    case binary:match(Hay, Needle, [{scope, {Offset, byte_size(Hay) - Offset}}]) of
        {Pos, _} -> Pos;
        nomatch -> false
    end;
php_strpos(_, _, _) ->
    false.

-spec php_strrpos(binary(), binary()) -> integer() | false.
php_strrpos(_Hay, <<>>) ->
    false;
php_strrpos(Hay, Needle) ->
    case binary:matches(Hay, Needle) of
        [] -> false;
        Matches -> element(1, lists:last(Matches))
    end.

-spec php_strstr(binary(), binary(), term()) -> binary() | false.
php_strstr(Hay, Needle, true) ->
    case binary:match(Hay, Needle) of
        {Pos, _} -> binary:part(Hay, 0, Pos);
        nomatch -> false
    end;
php_strstr(Hay, Needle, _) ->
    case binary:match(Hay, Needle) of
        {Pos, _} -> binary:part(Hay, Pos, byte_size(Hay) - Pos);
        nomatch -> false
    end.

-spec str_split(binary(), pos_integer()) -> pinchpi_array:php_array().
str_split(S, Len) ->
    str_split_loop(S, Len, pinchpi_array:new()).

-spec str_split_loop(binary(), pos_integer(), pinchpi_array:php_array()) ->
    pinchpi_array:php_array().
str_split_loop(<<>>, _Len, Acc) ->
    Acc;
str_split_loop(S, Len, Acc) when byte_size(S) =< Len ->
    pinchpi_array:append(Acc, S);
str_split_loop(S, Len, Acc) ->
    <<Chunk:Len/binary, Rest/binary>> = S,
    str_split_loop(Rest, Len, pinchpi_array:append(Acc, Chunk)).

-spec cmp_bin(binary(), binary()) -> -1 | 0 | 1.
cmp_bin(A, B) when A < B -> -1;
cmp_bin(A, B) when A > B -> 1;
cmp_bin(_, _) -> 0.

%% Internal helpers

-spec php_substr(binary(), integer(), integer() | undefined) -> binary().
php_substr(S, Offset, Len) ->
    Total = byte_size(S),
    Start =
        case Offset < 0 of
            true -> max(0, Total + Offset);
            false -> Offset
        end,
    case Start >= Total of
        true ->
            <<>>;
        false ->
            Avail = Total - Start,
            Take = compute_len(Avail, Len),
            binary:part(S, Start, Take)
    end.

-spec compute_len(non_neg_integer(), integer() | undefined) -> non_neg_integer().
compute_len(Avail, undefined) ->
    Avail;
compute_len(Avail, Len) when Len >= 0 ->
    min(Avail, Len);
compute_len(Avail, Len) ->
    max(0, Avail + Len).

php_urlencode(Bin, Mode) ->
    iolist_to_binary([urlencode_byte(Mode, B) || <<B>> <= Bin]).

urlencode_byte(urlencode, $\s) ->
    $+;
urlencode_byte(raw, $~) ->
    $~;
urlencode_byte(_Mode, B) when
    (B >= $0 andalso B =< $9) orelse
        (B >= $a andalso B =< $z) orelse
        (B >= $A andalso B =< $Z) orelse
        B =:= $- orelse
        B =:= $_ orelse
        B =:= $.
->
    B;
urlencode_byte(_Mode, B) ->
    io_lib:format("%~2.16.0B", [B]).

php_urldecode(<<>>, _PlusAsSpace) ->
    <<>>;
php_urldecode(<<$+, Rest/binary>>, true) ->
    <<" ", (php_urldecode(Rest, true))/binary>>;
php_urldecode(<<$%, H1, H2, Rest/binary>>, PlusAsSpace) ->
    try list_to_integer([H1, H2], 16) of
        Byte -> <<Byte, (php_urldecode(Rest, PlusAsSpace))/binary>>
    catch
        error:badarg -> <<$%, (php_urldecode(<<H1, H2, Rest/binary>>, PlusAsSpace))/binary>>
    end;
php_urldecode(<<C, Rest/binary>>, PlusAsSpace) ->
    <<C, (php_urldecode(Rest, PlusAsSpace))/binary>>.

-spec parse_str(binary()) -> pinchpi_array:php_array().
parse_str(<<>>) ->
    pinchpi_array:new();
parse_str(Query) ->
    Pairs = binary:split(Query, <<"&">>, [global, trim_all]),
    lists:foldl(fun parse_str_pair/2, pinchpi_array:new(), Pairs).

parse_str_pair(Pair, Acc) ->
    {RawKey, RawVal} =
        case binary:split(Pair, <<"=">>) of
            [K, V] -> {K, V};
            [K] -> {K, <<>>}
        end,
    Key = php_urldecode(RawKey, true),
    Val = php_urldecode(RawVal, true),
    case binary:split(Key, <<"[">>) of
        [Base, Rest] ->
            put_bracket_param(Acc, Base, Rest, Val);
        _ ->
            pinchpi_array:put(Acc, Key, Val)
    end.

put_bracket_param(Acc, Base, <<"]">>, Val) ->
    pinchpi_array:put(Acc, Base, pinchpi_array:append(ensure_array_at(Acc, Base), Val));
put_bracket_param(Acc, Base, Rest, Val) ->
    case binary:split(Rest, <<"]">>) of
        [Sub, <<>>] ->
            pinchpi_array:put(Acc, Base, pinchpi_array:put(ensure_array_at(Acc, Base), Sub, Val));
        _ ->
            pinchpi_array:put(Acc, <<Base/binary, "[", Rest/binary>>, Val)
    end.

ensure_array_at(Acc, Base) ->
    case pinchpi_array:find(Acc, Base) of
        {ok, A} when is_map(A) -> A;
        _ -> pinchpi_array:new()
    end.

php_strtok(Bin, Tok) ->
    Set = maps:from_keys(binary_to_list(Tok), true),
    Bin1 = skip_delims(Bin, Set),
    case Bin1 of
        <<>> ->
            erlang:put(pinchpi_strtok_state, <<>>),
            false;
        _ ->
            {Token, Rest} = take_until_delim(Bin1, Set, <<>>),
            erlang:put(pinchpi_strtok_state, Rest),
            Token
    end.

skip_delims(<<C, Rest/binary>>, Set) when is_map_key(C, Set) ->
    skip_delims(Rest, Set);
skip_delims(Bin, _Set) ->
    Bin.

take_until_delim(<<C, Rest/binary>>, Set, Acc) when not is_map_key(C, Set) ->
    take_until_delim(Rest, Set, <<Acc/binary, C>>);
take_until_delim(<<_Delim, Rest/binary>>, _Set, Acc) ->
    {Acc, Rest};
take_until_delim(<<>>, _Set, Acc) ->
    {Acc, <<>>}.

php_strrchr(Hay, Byte) ->
    php_strrchr(Hay, Byte, 0, undefined).

php_strrchr(<<>>, _Byte, _Idx, undefined) ->
    false;
php_strrchr(<<>>, _Byte, _Idx, LastBin) ->
    LastBin;
php_strrchr(<<Byte, Rest/binary>> = Bin, Byte, Idx, _Last) ->
    php_strrchr(Rest, Byte, Idx + 1, Bin);
php_strrchr(<<_, Rest/binary>>, Byte, Idx, Last) ->
    php_strrchr(Rest, Byte, Idx + 1, Last).

php_quotemeta(Bin) ->
    iolist_to_binary([quotemeta_byte(B) || <<B>> <= Bin]).

quotemeta_byte(B) when
    B =:= $. orelse B =:= $\\ orelse B =:= $+ orelse B =:= $* orelse B =:= $? orelse
        B =:= $[ orelse B =:= $^ orelse B =:= $] orelse B =:= $( orelse B =:= $$ orelse
        B =:= $)
->
    [$\\, B];
quotemeta_byte(B) ->
    B.

php_strtr3(Str, From, To) ->
    N = min(byte_size(From), byte_size(To)),
    Map = build_char_map(binary:part(From, 0, N), binary:part(To, 0, N), #{}),
    iolist_to_binary([maps:get(B, Map, B) || <<B>> <= Str]).

build_char_map(<<>>, <<>>, Acc) ->
    Acc;
build_char_map(<<F, Fs/binary>>, <<T, Ts/binary>>, Acc) ->
    build_char_map(Fs, Ts, Acc#{F => T}).

php_strtr2(Str, Pairs) ->
    KVs = [{to_bin(K), to_bin(V)} || {K, V} <- pinchpi_array:to_list(Pairs), to_bin(K) =/= <<>>],
    Sorted = lists:sort(fun({A, _}, {B, _}) -> byte_size(A) >= byte_size(B) end, KVs),
    strtr2_loop(Str, Sorted, <<>>).

strtr2_loop(<<>>, _Pairs, Acc) ->
    Acc;
strtr2_loop(Bin, Pairs, Acc) ->
    case find_prefix_pair(Bin, Pairs) of
        {ok, Val, Rest} ->
            strtr2_loop(Rest, Pairs, <<Acc/binary, Val/binary>>);
        nomatch ->
            <<C, Rest/binary>> = Bin,
            strtr2_loop(Rest, Pairs, <<Acc/binary, C>>)
    end.

find_prefix_pair(_Bin, []) ->
    nomatch;
find_prefix_pair(Bin, [{K, V} | Rest]) ->
    KLen = byte_size(K),
    case Bin of
        <<K:KLen/binary, Rem/binary>> -> {ok, V, Rem};
        _ -> find_prefix_pair(Bin, Rest)
    end.

php_addslashes(Bin) ->
    iolist_to_binary([addslash_byte(B) || <<B>> <= Bin]).

addslash_byte($') -> "\\'";
addslash_byte($") -> "\\\"";
addslash_byte($\\) -> "\\\\";
addslash_byte(0) -> "\\0";
addslash_byte(B) -> B.

php_stripslashes(<<>>) ->
    <<>>;
php_stripslashes(<<$\\, $0, Rest/binary>>) ->
    <<0, (php_stripslashes(Rest))/binary>>;
php_stripslashes(<<$\\, C, Rest/binary>>) ->
    <<C, (php_stripslashes(Rest))/binary>>;
php_stripslashes(<<C, Rest/binary>>) ->
    <<C, (php_stripslashes(Rest))/binary>>.

php_uniqid(Prefix, MoreEntropy) ->
    Seq = erlang:unique_integer([positive, monotonic]),
    T = os:system_time(microsecond) + Seq,
    Hex = string:lowercase(iolist_to_binary(io_lib:format("~13.16.0b", [T band 16#fffffffffffff]))),
    case MoreEntropy of
        true ->
            Lead = Seq rem 10,
            Ent = (Seq * 1103515245 + 12345) rem 100000000,
            Extra = iolist_to_binary(io_lib:format("~B.~8.10.0B", [Lead, Ent])),
            <<Prefix/binary, Hex/binary, Extra/binary>>;
        _ ->
            <<Prefix/binary, Hex/binary>>
    end.

cmp_prefix(A, B, N, CaseInsensitive) ->
    LenA = min(max(0, N), byte_size(A)),
    LenB = min(max(0, N), byte_size(B)),
    PA0 = binary:part(A, 0, LenA),
    PB0 = binary:part(B, 0, LenB),
    case CaseInsensitive of
        true -> cmp_bin(string:lowercase(PA0), string:lowercase(PB0));
        false -> cmp_bin(PA0, PB0)
    end.

php_dirname(Path, Levels) when Levels =< 0 ->
    Path;
php_dirname(<<>>, _Levels) ->
    <<>>;
php_dirname(Path, Levels) ->
    One = php_dirname_one(Path),
    case Levels of
        1 -> One;
        _ -> php_dirname(One, Levels - 1)
    end.

php_dirname_one(Path) ->
    Trimmed = strip_trailing_slashes(Path),
    case Trimmed of
        <<>> ->
            <<"/">>;
        _ ->
            case last_slash_pos(Trimmed, byte_size(Trimmed) - 1) of
                none ->
                    <<".">>;
                0 ->
                    <<"/">>;
                Pos ->
                    Dir = strip_trailing_slashes(binary:part(Trimmed, 0, Pos)),
                    case Dir of
                        <<>> -> <<"/">>;
                        _ -> Dir
                    end
            end
    end.

strip_trailing_slashes(<<>>) ->
    <<>>;
strip_trailing_slashes(Bin) ->
    Last = byte_size(Bin) - 1,
    case binary:at(Bin, Last) of
        $/ -> strip_trailing_slashes(binary:part(Bin, 0, Last));
        _ -> Bin
    end.

last_slash_pos(_Bin, Pos) when Pos < 0 ->
    none;
last_slash_pos(Bin, Pos) ->
    case binary:at(Bin, Pos) of
        $/ -> Pos;
        _ -> last_slash_pos(Bin, Pos - 1)
    end.

rot13_byte(B) when B >= $a andalso B =< $z -> $a + ((B - $a + 13) rem 26);
rot13_byte(B) when B >= $A andalso B =< $Z -> $A + ((B - $A + 13) rem 26);
rot13_byte(B) -> B.

-spec to_bin(term()) -> binary().
to_bin(B) when is_binary(B) -> B;
to_bin(I) when is_integer(I) -> integer_to_binary(I);
to_bin(F) when is_float(F) -> pinchpi_lib_misc:format_php_float(F);
to_bin(true) -> <<"1">>;
to_bin(false) -> <<>>;
to_bin(undefined) -> <<>>;
to_bin(Other) -> pinchpi_eval:to_php_string(Other).

opt_int_arg([N | _], _Def) when is_integer(N) -> N;
opt_int_arg(_, Def) -> Def.

do_htmlspecialchars(Str, Flags, DoubleEncode) ->
    S1 =
        case DoubleEncode of
            true ->
                binary:replace(Str, <<"&">>, <<"&amp;">>, [global]);
            false ->
                iolist_to_binary(
                    re:replace(
                        Str,
                        <<"&(?!(?:[a-zA-Z][a-zA-Z0-9]*|#[0-9]+|#x[0-9a-fA-F]+);)">>,
                        <<"&amp;">>,
                        [global, {return, binary}]
                    )
                )
        end,
    S2 = binary:replace(S1, <<"<">>, <<"&lt;">>, [global]),
    S3 = binary:replace(S2, <<">">>, <<"&gt;">>, [global]),
    S4 =
        case (Flags band 3) =/= 0 of
            true -> binary:replace(S3, <<"\"">>, <<"&quot;">>, [global]);
            false -> S3
        end,
    case (Flags band 1) =/= 0 of
        true -> binary:replace(S4, <<"'">>, <<"&#039;">>, [global]);
        false -> S4
    end.

do_htmlspecialchars_decode(Str, Flags) ->
    S1 =
        case (Flags band 1) =/= 0 of
            true ->
                Tmp = binary:replace(Str, <<"&#039;">>, <<"'">>, [global]),
                binary:replace(Tmp, <<"&#39;">>, <<"'">>, [global]);
            false ->
                Str
        end,
    S2 =
        case (Flags band 3) =/= 0 of
            true -> binary:replace(S1, <<"&quot;">>, <<"\"">>, [global]);
            false -> S1
        end,
    S3 = binary:replace(S2, <<"&lt;">>, <<"<">>, [global]),
    S4 = binary:replace(S3, <<"&gt;">>, <<">">>, [global]),
    binary:replace(S4, <<"&amp;">>, <<"&">>, [global]).

do_strip_tags(Str, undefined) ->
    iolist_to_binary(re:replace(Str, <<"<[^>]*>">>, <<>>, [global, {return, binary}]));
do_strip_tags(Str, Allowed) ->
    AllowedSet =
        case re:run(Allowed, <<"<([a-zA-Z0-9]+)>">>, [global, {capture, all_but_first, binary}]) of
            {match, Tags} -> [string:lowercase(T) || [T] <- Tags];
            nomatch -> []
        end,
    strip_tags_loop(Str, AllowedSet, <<>>).

strip_tags_loop(<<>>, _Allowed, Acc) ->
    Acc;
strip_tags_loop(<<"<", Rest/binary>>, Allowed, Acc) ->
    case binary:split(Rest, <<">">>) of
        [TagBody, After] ->
            TagName = extract_tag_name(TagBody),
            case lists:member(TagName, Allowed) of
                true -> strip_tags_loop(After, Allowed, <<Acc/binary, "<", TagBody/binary, ">">>);
                false -> strip_tags_loop(After, Allowed, Acc)
            end;
        [_] ->
            Acc
    end;
strip_tags_loop(<<C, Rest/binary>>, Allowed, Acc) ->
    strip_tags_loop(Rest, Allowed, <<Acc/binary, C>>).

extract_tag_name(TagBody) ->
    Trimmed = string:trim(TagBody, leading, "/ \t\r\n"),
    case re:run(Trimmed, <<"^([a-zA-Z0-9]+)">>, [{capture, all_but_first, binary}]) of
        {match, [T]} -> string:lowercase(T);
        nomatch -> <<>>
    end.

do_qp_encode(Str) ->
    iolist_to_binary([qp_byte(B) || <<B>> <= Str]).

qp_byte(B) when (B >= 33 andalso B =< 60) orelse (B >= 62 andalso B =< 126) -> B;
qp_byte($\s) -> $\s;
qp_byte($\t) -> $\t;
qp_byte($\r) -> $\r;
qp_byte($\n) -> $\n;
qp_byte(B) -> io_lib:format("=~2.16.0B", [B]).

do_qp_decode(<<>>, Acc) ->
    Acc;
do_qp_decode(<<"=\r\n", Rest/binary>>, Acc) ->
    do_qp_decode(Rest, Acc);
do_qp_decode(<<"=\n", Rest/binary>>, Acc) ->
    do_qp_decode(Rest, Acc);
do_qp_decode(<<"=", A, B, Rest/binary>>, Acc) ->
    try list_to_integer([A, B], 16) of
        Byte -> do_qp_decode(Rest, <<Acc/binary, Byte>>)
    catch
        _:_ -> do_qp_decode(Rest, <<Acc/binary, $=, A, B>>)
    end;
do_qp_decode(<<C, Rest/binary>>, Acc) ->
    do_qp_decode(Rest, <<Acc/binary, C>>).

php_stristr(Hay, Needle, Before) ->
    case binary:match(string:lowercase(Hay), string:lowercase(Needle)) of
        {Pos, _} when Before -> binary:part(Hay, 0, Pos);
        {Pos, _} -> binary:part(Hay, Pos, byte_size(Hay) - Pos);
        nomatch -> false
    end.

php_str_ireplace(Search, Replace, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr) ->
    Pairs = pinchpi_array:to_list(Arr),
    lists:foldl(
        fun({K, V}, Acc) -> pinchpi_array:put(Acc, K, php_str_ireplace(Search, Replace, V)) end,
        pinchpi_array:new(),
        Pairs
    );
php_str_ireplace(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = SArr, Replace, Subj) ->
    Ss = pinchpi_array:values(SArr),
    Rs =
        case Replace of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} -> pinchpi_array:values(Replace);
            _ -> lists:duplicate(length(Ss), Replace)
        end,
    ireplace_list(Ss, Rs, Subj);
php_str_ireplace(Search, Replace, Subj) when
    is_binary(Search) andalso is_binary(Replace) andalso is_binary(Subj)
->
    case Search of
        <<>> -> Subj;
        _ -> ireplace_one(Subj, Search, string:lowercase(Search), Replace, <<>>)
    end;
php_str_ireplace(_, _, Subj) ->
    Subj.

ireplace_list([], _Rs, Subj) ->
    Subj;
ireplace_list([S | SRest], Rs, Subj) ->
    {R, RRest} =
        case Rs of
            [H | T] -> {H, T};
            [] -> {<<>>, []}
        end,
    ireplace_list(SRest, RRest, php_str_ireplace(S, R, Subj)).

ireplace_one(Subj, Search, LowSearch, Replace, Acc) ->
    LowSubj = string:lowercase(Subj),
    SLen = byte_size(Search),
    case binary:match(LowSubj, LowSearch) of
        {Pos, _} ->
            Pre = binary:part(Subj, 0, Pos),
            Rest = binary:part(Subj, Pos + SLen, byte_size(Subj) - Pos - SLen),
            ireplace_one(
                Rest, Search, LowSearch, Replace, <<Acc/binary, Pre/binary, Replace/binary>>
            );
        nomatch ->
            <<Acc/binary, Subj/binary>>
    end.

php_strripos(_Hay, <<>>, _Offset) ->
    false;
php_strripos(Hay, Needle, Offset) ->
    LowHay = string:lowercase(Hay),
    LowNeedle = string:lowercase(Needle),
    Len = byte_size(LowHay),
    Start =
        case Offset >= 0 of
            true -> min(Offset, Len);
            false -> max(0, Len + Offset)
        end,
    Sub = binary:part(LowHay, Start, Len - Start),
    case binary:matches(Sub, LowNeedle) of
        [] ->
            false;
        Matches ->
            {Pos, _} = lists:last(Matches),
            Start + Pos
    end.

opt_off_len([Off, Len | _], Total) when is_integer(Off) andalso is_integer(Len) ->
    S = norm_off(Off, Total),
    L =
        case Len >= 0 of
            true -> min(Len, max(0, Total - S));
            false -> max(0, Total - S + Len)
        end,
    {S, L};
opt_off_len([Off | _], Total) when is_integer(Off) ->
    S = norm_off(Off, Total),
    {S, max(0, Total - S)};
opt_off_len(_, Total) ->
    {0, Total}.

norm_off(Off, Total) when Off >= 0 -> min(Off, Total);
norm_off(Off, Total) -> max(0, Total + Off).

do_strspn(_Str, _Mask, _Off, Len, _WantIn) when Len =< 0 ->
    0;
do_strspn(Str, Mask, Off, Len, WantIn) ->
    Sub = binary:part(Str, Off, Len),
    count_span(Sub, binary_to_list(Mask), WantIn, 0).

count_span(<<>>, _Mask, _WantIn, Acc) ->
    Acc;
count_span(<<C, Rest/binary>>, Mask, WantIn, Acc) ->
    case lists:member(C, Mask) =:= WantIn of
        true -> count_span(Rest, Mask, WantIn, Acc + 1);
        false -> Acc
    end.

do_strpbrk(<<>>, _CharList) ->
    false;
do_strpbrk(<<C, Rest/binary>> = Bin, CharList) ->
    case binary:match(CharList, <<C>>) of
        nomatch -> do_strpbrk(Rest, CharList);
        _ -> Bin
    end.

do_substr_replace(Str, Rep, Offset, Len) ->
    Total = byte_size(Str),
    Start = norm_off(Offset, Total),
    ReplLen =
        case Len of
            undefined -> Total - Start;
            L when L >= 0 -> min(L, Total - Start);
            L -> max(0, Total - Start + L)
        end,
    Pre = binary:part(Str, 0, Start),
    Post = binary:part(Str, Start + ReplLen, Total - Start - ReplLen),
    <<Pre/binary, Rep/binary, Post/binary>>.

do_substr_compare(Main, Str, Offset, Len, CaseInsens) ->
    Total = byte_size(Main),
    Start = norm_off(Offset, Total),
    Sub0 = binary:part(Main, Start, Total - Start),
    Sub =
        case Len of
            L when is_integer(L) andalso L >= 0 andalso L < byte_size(Sub0) ->
                binary:part(Sub0, 0, L);
            _ ->
                Sub0
        end,
    {A, B} =
        case CaseInsens of
            true -> {string:lowercase(Sub), string:lowercase(Str)};
            false -> {Sub, Str}
        end,
    cmp_lt_gt(A, B).

cmp_lt_gt(A, B) when A < B -> -1;
cmp_lt_gt(A, B) when A > B -> 1;
cmp_lt_gt(_, _) -> 0.

nat_cmp(A, B) ->
    cmp_nat_parts(nat_parts(A), nat_parts(B)).

nat_parts(Bin) ->
    case re:run(Bin, <<"([0-9]+|[^0-9]+)">>, [global, {capture, all_but_first, binary}]) of
        {match, Ms} -> [to_nat_tok(M) || [M] <- Ms];
        nomatch -> []
    end.

to_nat_tok(<<C, _/binary>> = B) when C >= $0 andalso C =< $9 ->
    {num, binary_to_integer(B), B};
to_nat_tok(B) ->
    {str, B}.

cmp_nat_parts([], []) -> 0;
cmp_nat_parts([], _) -> -1;
cmp_nat_parts(_, []) -> 1;
cmp_nat_parts([{num, N1, _} | _], [{num, N2, _} | _]) when N1 =/= N2 -> cmp_lt_gt(N1, N2);
cmp_nat_parts([{_, S1} | _], [{_, S2} | _]) when S1 =/= S2 -> cmp_lt_gt(S1, S2);
cmp_nat_parts([{num, _, B1} | _], [{num, _, B2} | _]) when B1 =/= B2 -> cmp_lt_gt(B1, B2);
cmp_nat_parts([_ | R1], [_ | R2]) -> cmp_nat_parts(R1, R2).

do_ucwords(<<>>, _Seps, _PrevSep, Acc) ->
    Acc;
do_ucwords(<<C, Rest/binary>>, Seps, PrevSep, Acc) ->
    IsSep = lists:member(C, Seps),
    Out =
        case PrevSep andalso (not IsSep) of
            true -> string:uppercase(<<C>>);
            false -> <<C>>
        end,
    do_ucwords(Rest, Seps, IsSep, <<Acc/binary, Out/binary>>).

do_chunk_split(<<>>, _Len, _End, Acc) ->
    Acc;
do_chunk_split(Bin, Len, End, Acc) when byte_size(Bin) =< Len ->
    <<Acc/binary, Bin/binary, End/binary>>;
do_chunk_split(Bin, Len, End, Acc) ->
    Chunk = binary:part(Bin, 0, Len),
    Rest = binary:part(Bin, Len, byte_size(Bin) - Len),
    do_chunk_split(Rest, Len, End, <<Acc/binary, Chunk/binary, End/binary>>).

do_wordwrap(Str, Width, Break, Cut) ->
    Lines = binary:split(Str, <<"\n">>, [global]),
    Wrapped = [wrap_line(L, Width, Break, Cut) || L <- Lines],
    iolist_to_binary(lists:join(Break, Wrapped)).

wrap_line(Line, Width, _Break, _Cut) when byte_size(Line) =< Width ->
    Line;
wrap_line(Line, Width, Break, Cut) ->
    Words = binary:split(Line, <<" ">>, [global]),
    wrap_words(Words, Width, Break, Cut, <<>>, []).

wrap_words([], _Width, _Break, _Cut, Cur, Acc) ->
    iolist_to_binary(lists:reverse([Cur | Acc]));
wrap_words([W | Rest], Width, Break, true, Cur, Acc) when byte_size(W) > Width ->
    W1 = binary:part(W, 0, Width),
    W2 = binary:part(W, Width, byte_size(W) - Width),
    Acc1 =
        case Cur of
            <<>> -> [W1 | Acc];
            _ -> [W1, Break, Cur | Acc]
        end,
    wrap_words([W2 | Rest], Width, Break, true, <<>>, Acc1);
wrap_words([W | Rest], Width, Break, Cut, <<>>, Acc) ->
    wrap_words(Rest, Width, Break, Cut, W, Acc);
wrap_words([W | Rest], Width, Break, Cut, Cur, Acc) when
    byte_size(Cur) + 1 + byte_size(W) =< Width
->
    wrap_words(Rest, Width, Break, Cut, <<Cur/binary, " ", W/binary>>, Acc);
wrap_words([W | Rest], Width, Break, Cut, Cur, Acc) ->
    wrap_words(Rest, Width, Break, Cut, W, [Break, Cur | Acc]).

do_number_format(Num, Dec, DecPt, ThouSep) ->
    Sign =
        case Num < 0 of
            true -> <<"-">>;
            false -> <<>>
        end,
    Formatted =
        case Dec of
            0 -> integer_to_binary(round(abs(Num)));
            _ -> iolist_to_binary(io_lib:format("~.*f", [Dec, abs(Num)]))
        end,
    {IntPart, DecPart} =
        case binary:split(Formatted, <<".">>) of
            [I, D] -> {I, <<DecPt/binary, D/binary>>};
            [I] -> {I, <<>>}
        end,
    Grouped = group_thousands(IntPart, ThouSep),
    <<Sign/binary, Grouped/binary, DecPart/binary>>.

group_thousands(IntBin, ThouSep) ->
    Rev = lists:reverse(binary_to_list(IntBin)),
    Grouped = group_rev_threes(Rev, []),
    iolist_to_binary(lists:join(ThouSep, Grouped)).

group_rev_threes([], Acc) ->
    Acc;
group_rev_threes(L, Acc) when length(L) =< 3 ->
    [list_to_binary(lists:reverse(L)) | Acc];
group_rev_threes([A, B, C | Rest], Acc) ->
    group_rev_threes(Rest, [list_to_binary([C, B, A]) | Acc]).

expand_cslashes_range([]) ->
    [];
expand_cslashes_range([Start, $., $., End | Rest]) when Start =< End ->
    lists:seq(Start, End) ++ expand_cslashes_range(Rest);
expand_cslashes_range([C | Rest]) ->
    [C | expand_cslashes_range(Rest)].

esc_char_set(Str, Set) ->
    iolist_to_binary([
        case lists:member(C, Set) of
            true -> [$\\, C];
            false -> C
        end
     || <<C>> <= Str
    ]).

do_stripcslashes(<<>>, Acc) ->
    Acc;
do_stripcslashes(<<"\\n", R/binary>>, Acc) ->
    do_stripcslashes(R, <<Acc/binary, $\n>>);
do_stripcslashes(<<"\\r", R/binary>>, Acc) ->
    do_stripcslashes(R, <<Acc/binary, $\r>>);
do_stripcslashes(<<"\\t", R/binary>>, Acc) ->
    do_stripcslashes(R, <<Acc/binary, $\t>>);
do_stripcslashes(<<"\\", C, R/binary>>, Acc) ->
    do_stripcslashes(R, <<Acc/binary, C>>);
do_stripcslashes(<<C, R/binary>>, Acc) ->
    do_stripcslashes(R, <<Acc/binary, C>>).

do_http_build_query(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr, Prefix, Sep) ->
    Parts = build_query_parts(pinchpi_array:to_list(Arr), Prefix, <<>>),
    iolist_to_binary(lists:join(Sep, Parts));
do_http_build_query(_, _Prefix, _Sep) ->
    <<>>.

build_query_parts([], _Prefix, _ParentKey) ->
    [];
build_query_parts([{K, V} | Rest], Prefix, ParentKey) ->
    KeyBin =
        case ParentKey of
            <<>> when is_integer(K) -> <<Prefix/binary, (integer_to_binary(K))/binary>>;
            <<>> -> to_bin(K);
            _ -> <<ParentKey/binary, "[", (to_bin(K))/binary, "]">>
        end,
    Cur =
        case V of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} ->
                build_query_parts(pinchpi_array:to_list(V), Prefix, KeyBin);
            undefined ->
                [];
            _ ->
                [
                    <<
                        (php_urlencode(KeyBin, urlencode))/binary,
                        "=",
                        (php_urlencode(to_bin(V), urlencode))/binary
                    >>
                ]
        end,
    Cur ++ build_query_parts(Rest, Prefix, ParentKey).

do_basename(Path, Suffix) ->
    Trimmed = strip_trailing_slashes(Path),
    Base = split_after_last_slash(Trimmed),
    {ok, HasSuf} = dispatch(<<"str_ends_with">>, [Base, Suffix]),
    case Suffix =/= <<>> andalso HasSuf of
        true -> binary:part(Base, 0, byte_size(Base) - byte_size(Suffix));
        false -> Base
    end.

split_after_last_slash(Bin) ->
    after_pos(Bin, last_slash_pos(Bin, byte_size(Bin) - 1)).

after_pos(Bin, none) -> Bin;
after_pos(Bin, Pos) -> binary:part(Bin, Pos + 1, byte_size(Bin) - Pos - 1).

do_pathinfo(Path, Flags) ->
    Dir = path_dirname(Path),
    Base = do_basename(Path, <<>>),
    {Ext, FileName} = split_ext(Base),
    case Flags of
        1 ->
            Dir;
        2 ->
            Base;
        4 ->
            Ext;
        8 ->
            FileName;
        _ ->
            A0 = pinchpi_array:put(pinchpi_array:new(), <<"dirname">>, Dir),
            A1 = pinchpi_array:put(A0, <<"basename">>, Base),
            A2 =
                case Ext of
                    <<>> -> A1;
                    _ -> pinchpi_array:put(A1, <<"extension">>, Ext)
                end,
            pinchpi_array:put(A2, <<"filename">>, FileName)
    end.

path_dirname(Path) ->
    case last_slash_pos(Path, byte_size(Path) - 1) of
        none -> <<".">>;
        0 -> <<"/">>;
        Pos -> binary:part(Path, 0, Pos)
    end.

split_ext(Base) ->
    case find_last_dot(Base, byte_size(Base) - 1) of
        none ->
            {<<>>, Base};
        Pos ->
            {after_pos(Base, Pos), binary:part(Base, 0, Pos)}
    end.

find_last_dot(_Bin, Pos) when Pos < 0 ->
    none;
find_last_dot(Bin, Pos) ->
    case binary:at(Bin, Pos) of
        $. -> Pos;
        _ -> find_last_dot(Bin, Pos - 1)
    end.

check_ctype(<<>>, _Pred) ->
    false;
check_ctype(Bin, Pred) when is_binary(Bin) ->
    lists:all(Pred, binary_to_list(Bin));
check_ctype(_, _Pred) ->
    false.

php_parse_url(Url, Comp) ->
    case uri_string:parse(Url) of
        {error, _, _} ->
            false;
        Parsed when is_map(Parsed) ->
            {User, Pass} = split_userinfo(maps:get(userinfo, Parsed, undefined)),
            Parts = [
                {0, <<"scheme">>, maps:get(scheme, Parsed, undefined)},
                {1, <<"host">>, maps:get(host, Parsed, undefined)},
                {2, <<"port">>, maps:get(port, Parsed, undefined)},
                {3, <<"user">>, User},
                {4, <<"pass">>, Pass},
                {5, <<"path">>, non_empty_path(maps:get(path, Parsed, <<>>))},
                {6, <<"query">>, maps:get(query, Parsed, undefined)},
                {7, <<"fragment">>, maps:get(fragment, Parsed, undefined)}
            ],
            case Comp of
                undefined ->
                    lists:foldl(
                        fun
                            ({_Id, _K, undefined}, Acc) -> Acc;
                            ({_Id, K, V}, Acc) -> pinchpi_array:put(Acc, K, V)
                        end,
                        pinchpi_array:new(),
                        Parts
                    );
                C ->
                    case lists:keyfind(C, 1, Parts) of
                        {_, _, undefined} -> undefined;
                        {_, _, V} -> V;
                        false -> false
                    end
            end
    end.

split_userinfo(undefined) ->
    {undefined, undefined};
split_userinfo(UI) ->
    case binary:split(UI, <<":">>) of
        [U, P] -> {U, P};
        [U] -> {U, undefined}
    end.

non_empty_path(<<>>) -> undefined;
non_empty_path(P) -> P.

fast_trim(Bin, leading) ->
    trim_lead_ws(Bin);
fast_trim(Bin, trailing) ->
    trim_trail_ws(Bin, byte_size(Bin));
fast_trim(Bin, both) ->
    B1 = trim_lead_ws(Bin),
    trim_trail_ws(B1, byte_size(B1)).

trim_lead_ws(<<C, Rest/binary>>) when
    C =:= $\s; C =:= $\t; C =:= $\n; C =:= $\r; C =:= 0; C =:= $\v
->
    trim_lead_ws(Rest);
trim_lead_ws(Bin) ->
    Bin.

trim_trail_ws(_Bin, 0) ->
    <<>>;
trim_trail_ws(Bin, Len) ->
    case binary:at(Bin, Len - 1) of
        C when C =:= $\s; C =:= $\t; C =:= $\n; C =:= $\r; C =:= 0; C =:= $\v ->
            trim_trail_ws(Bin, Len - 1);
        _ ->
            binary:part(Bin, 0, Len)
    end.

fast_trim_chars(Bin, Dir, <<>>) ->
    fast_trim(Bin, Dir);
fast_trim_chars(Bin, Dir, <<C>>) ->
    case Dir of
        leading -> trim_lead_byte(Bin, C);
        trailing -> trim_trail_byte(Bin, byte_size(Bin), C);
        both -> trim_trail_byte(trim_lead_byte(Bin, C), byte_size(trim_lead_byte(Bin, C)), C)
    end;
fast_trim_chars(Bin, Dir, Chars) ->
    CharSet = binary_to_list(Chars),
    case Dir of
        leading ->
            trim_lead_set(Bin, CharSet);
        trailing ->
            trim_trail_set(Bin, byte_size(Bin), CharSet);
        both ->
            B1 = trim_lead_set(Bin, CharSet),
            trim_trail_set(B1, byte_size(B1), CharSet)
    end.

trim_lead_byte(<<C, Rest/binary>>, C) -> trim_lead_byte(Rest, C);
trim_lead_byte(Bin, _C) -> Bin.

trim_trail_byte(_Bin, 0, _C) ->
    <<>>;
trim_trail_byte(Bin, Len, C) ->
    case binary:at(Bin, Len - 1) of
        C -> trim_trail_byte(Bin, Len - 1, C);
        _ -> binary:part(Bin, 0, Len)
    end.

trim_lead_set(<<C, Rest/binary>> = Bin, Set) ->
    case lists:member(C, Set) of
        true -> trim_lead_set(Rest, Set);
        false -> Bin
    end;
trim_lead_set(<<>>, _Set) ->
    <<>>.

trim_trail_set(_Bin, 0, _Set) ->
    <<>>;
trim_trail_set(Bin, Len, Set) ->
    case lists:member(binary:at(Bin, Len - 1), Set) of
        true -> trim_trail_set(Bin, Len - 1, Set);
        false -> binary:part(Bin, 0, Len)
    end.

is_alnum(C) ->
    (C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $z) orelse (C >= $A andalso C =< $Z).
