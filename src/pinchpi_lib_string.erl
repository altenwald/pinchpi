-module(pinchpi_lib_string).

-export([
    dispatch/2,
    explode/2,
    implode/2,
    sprintf/2
]).

-spec dispatch(binary(), [term()]) -> {ok, term()} | error.
dispatch(<<"urldecode">>, [S]) when is_binary(S) ->
    {ok, php_urldecode(S)};
dispatch(<<"urlencode">>, [S]) when is_binary(S) ->
    {ok, php_urlencode(S)};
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
    {ok, cmp_bin(binary:part(A, 0, min(N, byte_size(A))), binary:part(B, 0, min(N, byte_size(B))))};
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
dispatch(<<"str_pad">>, [S, Len]) when is_binary(S) andalso is_integer(Len) ->
    {ok, php_str_pad(S, Len, <<" ">>)};
dispatch(<<"str_pad">>, [S, Len, Pad]) when
    is_binary(S) andalso is_integer(Len) andalso is_binary(Pad) andalso Pad =/= <<>>
->
    {ok, php_str_pad(S, Len, Pad)};
dispatch(<<"bin2hex">>, [Bin]) when is_binary(Bin) ->
    {ok, iolist_to_binary([io_lib:format("~2.16.0b", [B]) || <<B>> <= Bin])};
dispatch(_, _) ->
    error.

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
    sprintf_loop(Fmt, Args, <<>>).

-spec sprintf_loop(binary(), [term()], binary()) -> binary().
sprintf_loop(<<>>, _Args, Acc) ->
    Acc;
sprintf_loop(<<$%, $%, Rest/binary>>, Args, Acc) ->
    sprintf_loop(Rest, Args, <<Acc/binary, $%>>);
sprintf_loop(<<$%, Rest/binary>>, [Arg | Args], Acc) ->
    {Formatted, Rest1} = format_spec(Rest, Arg),
    sprintf_loop(Rest1, Args, <<Acc/binary, Formatted/binary>>);
sprintf_loop(<<C, Rest/binary>>, Args, Acc) ->
    sprintf_loop(Rest, Args, <<Acc/binary, C>>).

-spec format_spec(binary(), term()) -> {binary(), binary()}.
format_spec(<<$s, Rest/binary>>, Arg) ->
    {to_bin(Arg), Rest};
format_spec(<<$d, Rest/binary>>, Arg) ->
    {integer_to_binary(to_int(Arg)), Rest};
format_spec(<<$i, Rest/binary>>, Arg) ->
    {integer_to_binary(to_int(Arg)), Rest};
format_spec(<<$f, Rest/binary>>, Arg) ->
    {iolist_to_binary(io_lib:format("~.6f", [to_float_val(Arg)])), Rest};
format_spec(<<$., D, $f, Rest/binary>>, Arg) when D >= $0 andalso D =< $9 ->
    Prec = D - $0,
    {float_to_binary(to_float_val(Arg), [{decimals, Prec}]), Rest};
format_spec(<<$x, Rest/binary>>, Arg) ->
    {string:lowercase(integer_to_binary(to_int(Arg), 16)), Rest};
format_spec(<<$X, Rest/binary>>, Arg) ->
    {integer_to_binary(to_int(Arg), 16), Rest};
format_spec(<<$o, Rest/binary>>, Arg) ->
    {integer_to_binary(to_int(Arg), 8), Rest};
format_spec(<<$b, Rest/binary>>, Arg) ->
    {integer_to_binary(to_int(Arg), 2), Rest};
format_spec(<<$c, Rest/binary>>, Arg) ->
    {<<(to_int(Arg) band 255)>>, Rest};
format_spec(<<C, Rest/binary>>, Arg) ->
    {<<(to_bin(Arg))/binary, C>>, Rest};
format_spec(<<>>, _Arg) ->
    {<<>>, <<>>}.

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

-spec php_str_pad(binary(), integer(), binary()) -> binary().
php_str_pad(S, Len, Pad) ->
    Need = Len - byte_size(S),
    case Need =< 0 of
        true ->
            S;
        false ->
            Reps = (Need div byte_size(Pad)) + 1,
            Extra = binary:part(binary:copy(Pad, Reps), 0, Need),
            <<S/binary, Extra/binary>>
    end.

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

php_urlencode(Bin) ->
    iolist_to_binary([urlencode_byte(B) || <<B>> <= Bin]).

urlencode_byte($\s) ->
    $+;
urlencode_byte(B) when
    (B >= $0 andalso B =< $9) orelse
        (B >= $a andalso B =< $z) orelse
        (B >= $A andalso B =< $Z) orelse
        B =:= $- orelse
        B =:= $_ orelse
        B =:= $.
->
    B;
urlencode_byte(B) ->
    io_lib:format("%~2.16.0B", [B]).

php_urldecode(<<>>) ->
    <<>>;
php_urldecode(<<$+, Rest/binary>>) ->
    <<" ", (php_urldecode(Rest))/binary>>;
php_urldecode(<<$%, H1, H2, Rest/binary>>) ->
    try list_to_integer([H1, H2], 16) of
        Byte -> <<Byte, (php_urldecode(Rest))/binary>>
    catch
        error:badarg -> <<$%, (php_urldecode(<<H1, H2, Rest/binary>>))/binary>>
    end;
php_urldecode(<<C, Rest/binary>>) ->
    <<C, (php_urldecode(Rest))/binary>>.

-spec to_bin(term()) -> binary().
to_bin(B) when is_binary(B) -> B;
to_bin(I) when is_integer(I) -> integer_to_binary(I);
to_bin(F) when is_float(F) -> pinchpi_lib_misc:format_php_float(F);
to_bin(true) -> <<"1">>;
to_bin(false) -> <<>>;
to_bin(undefined) -> <<>>.
