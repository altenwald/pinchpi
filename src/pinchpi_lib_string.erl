-module(pinchpi_lib_string).

-export([
    dispatch/2,
    explode/2,
    implode/2,
    sprintf/2,
    highlight_php/1
]).

-spec dispatch(binary(), [term()]) -> {ok, term()} | error.
dispatch(<<"urldecode">>, [S]) when is_binary(S) ->
    {ok, php_urldecode(S, true)};
dispatch(<<"urlencode">>, [S]) when is_binary(S) ->
    {ok, php_urlencode(S, urlencode)};
dispatch(<<"rawurldecode">>, [S]) when is_binary(S) ->
    {ok, php_urldecode(S, false)};
dispatch(<<"rawurlencode">>, [S]) when is_binary(S) ->
    {ok, php_urlencode(S, raw)};
dispatch(<<"strlen">>, [S]) when is_binary(S) ->
    {ok, byte_size(S)};
dispatch(<<"strlen">>, [V]) when is_number(V) orelse is_boolean(V) orelse V =:= undefined ->
    {ok, byte_size(to_bin(V))};
dispatch(<<"strtolower">>, [S]) when is_binary(S) ->
    {ok, string:lowercase(S)};
dispatch(<<"strtoupper">>, [S]) when is_binary(S) ->
    {ok, string:uppercase(S)};
dispatch(<<"trim">>, [S]) when is_binary(S) ->
    {ok, string:trim(S)};
dispatch(<<"trim">>, [S, Chars]) when is_binary(S) andalso is_binary(Chars) ->
    {ok, string:trim(S, both, binary_to_list(Chars))};
dispatch(<<"ltrim">>, [S]) when is_binary(S) ->
    {ok, string:trim(S, leading)};
dispatch(<<"ltrim">>, [S, Chars]) when is_binary(S) andalso is_binary(Chars) ->
    {ok, string:trim(S, leading, binary_to_list(Chars))};
dispatch(<<"rtrim">>, [S]) when is_binary(S) ->
    {ok, string:trim(S, trailing)};
dispatch(<<"rtrim">>, [S, Chars]) when is_binary(S) andalso is_binary(Chars) ->
    {ok, string:trim(S, trailing, binary_to_list(Chars))};
dispatch(<<"ucfirst">>, [<<C, Rest/binary>>]) ->
    {ok, <<(string:uppercase(<<C>>))/binary, Rest/binary>>};
dispatch(<<"ucfirst">>, [<<>>]) ->
    {ok, <<>>};
dispatch(<<"lcfirst">>, [<<C, Rest/binary>>]) ->
    {ok, <<(string:lowercase(<<C>>))/binary, Rest/binary>>};
dispatch(<<"lcfirst">>, [<<>>]) ->
    {ok, <<>>};
dispatch(<<"strpos">>, [Hay, Needle]) when is_binary(Hay) andalso is_binary(Needle) ->
    {ok, php_strpos(Hay, Needle, 0)};
dispatch(<<"strpos">>, [Hay, Needle, Offset]) when
    is_binary(Hay) andalso is_binary(Needle) andalso is_integer(Offset)
->
    {ok, php_strpos(Hay, Needle, Offset)};
dispatch(<<"stripos">>, [Hay, Needle]) when is_binary(Hay) andalso is_binary(Needle) ->
    {ok, php_strpos(string:lowercase(Hay), string:lowercase(Needle), 0)};
dispatch(<<"strrpos">>, [Hay, Needle]) when is_binary(Hay) andalso is_binary(Needle) ->
    {ok, php_strrpos(Hay, Needle)};
dispatch(<<"strstr">>, [Hay, Needle]) when is_binary(Hay) andalso is_binary(Needle) ->
    {ok, php_strstr(Hay, Needle, false)};
dispatch(<<"strstr">>, [Hay, Needle, Before]) when is_binary(Hay) andalso is_binary(Needle) ->
    {ok, php_strstr(Hay, Needle, Before)};
dispatch(<<"substr">>, [S, Offset]) when is_binary(S) andalso is_integer(Offset) ->
    {ok, php_substr(S, Offset, undefined)};
dispatch(<<"substr">>, [S, Offset, Len]) when
    is_binary(S) andalso is_integer(Offset) andalso is_integer(Len)
->
    {ok, php_substr(S, Offset, Len)};
dispatch(<<"str_contains">>, [Hay, Needle]) when is_binary(Hay) andalso is_binary(Needle) ->
    {ok, Needle =:= <<>> orelse binary:match(Hay, Needle) =/= nomatch};
dispatch(<<"str_starts_with">>, [Hay, Prefix]) when is_binary(Hay) andalso is_binary(Prefix) ->
    Sz = byte_size(Prefix),
    {ok, byte_size(Hay) >= Sz andalso binary:part(Hay, 0, Sz) =:= Prefix};
dispatch(<<"str_ends_with">>, [Hay, Suffix]) when is_binary(Hay) andalso is_binary(Suffix) ->
    HaySz = byte_size(Hay),
    SufSz = byte_size(Suffix),
    {ok, HaySz >= SufSz andalso binary:part(Hay, HaySz - SufSz, SufSz) =:= Suffix};
dispatch(<<"str_replace">>, [Search, Replace, Subject]) when
    is_binary(Search) andalso is_binary(Replace) andalso is_binary(Subject)
->
    {ok, binary:replace(Subject, Search, Replace, [global])};
dispatch(<<"str_replace">>, [Search, Replace, Subject]) when is_binary(Subject) ->
    Searches = [to_bin(V) || V <- pinchpi_array:values(Search)],
    Replaces =
        case pinchpi_struct:is_struct(Replace, 'Elixir.PinchPi.Runtime.Array') of
            true -> [to_bin(V) || V <- pinchpi_array:values(Replace)];
            false -> lists:duplicate(length(Searches), to_bin(Replace))
        end,
    {ok, apply_str_replace(Searches, Replaces, Subject)};
dispatch(<<"explode">>, [Sep, S]) when is_binary(Sep) andalso is_binary(S) ->
    {ok, explode(Sep, S)};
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
dispatch(<<"dirname">>, [Path]) when is_binary(Path) ->
    {ok, php_dirname(Path, 1)};
dispatch(<<"dirname">>, [Path, Levels]) when is_binary(Path) andalso is_integer(Levels) ->
    {ok, php_dirname(Path, Levels)};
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

-spec apply_str_replace([binary()], [binary()], binary()) -> binary().
apply_str_replace([], _Replaces, Subj) ->
    Subj;
apply_str_replace([S | Ss], [R | Rs], Subj) ->
    Subj1 =
        case S of
            <<>> -> Subj;
            _ -> binary:replace(Subj, S, R, [global])
        end,
    apply_str_replace(Ss, Rs, Subj1);
apply_str_replace([S | Ss], [], Subj) ->
    Subj1 =
        case S of
            <<>> -> Subj;
            _ -> binary:replace(Subj, S, <<>>, [global])
        end,
    apply_str_replace(Ss, [], Subj1).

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
to_bin(undefined) -> <<>>.
