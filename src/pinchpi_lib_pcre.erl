-module(pinchpi_lib_pcre).

-export([
    dispatch_ctx/3,
    preg_match_with_matches/2,
    preg_match_with_matches/4,
    preg_match_all_with_matches/2,
    preg_match_all_with_matches/4,
    preg_replace_with_count/3
]).

-spec dispatch_ctx(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
dispatch_ctx(<<"preg_match">>, [Pattern, Subject | _], Ctx) when
    is_binary(Pattern) andalso is_binary(Subject)
->
    {Ret, _Matches} = preg_match_with_matches(Pattern, Subject),
    {ok, Ret, Ctx};
dispatch_ctx(<<"preg_match">>, _, Ctx) ->
    {ok, false, Ctx};
dispatch_ctx(<<"preg_match_all">>, [Pattern, Subject | _], Ctx) when
    is_binary(Pattern) andalso is_binary(Subject)
->
    {Ret, _Matches} = preg_match_all_with_matches(Pattern, Subject),
    {ok, Ret, Ctx};
dispatch_ctx(<<"preg_match_all">>, _, Ctx) ->
    {ok, false, Ctx};
dispatch_ctx(<<"preg_replace">>, [Pattern, Replacement, Subject | Rest], Ctx) ->
    Limit = opt_limit(Rest),
    {Res, _Count} = preg_replace_with_count(Pattern, Replacement, Subject, Limit),
    {ok, Res, Ctx};
dispatch_ctx(<<"preg_replace_callback">>, [Pattern, Callback, Subject | Rest], Ctx) ->
    Limit = opt_limit(Rest),
    preg_replace_cb(Pattern, Callback, Subject, Limit, Ctx);
dispatch_ctx(<<"preg_split">>, [Pattern, Subject | Rest], Ctx) when
    is_binary(Pattern) andalso is_binary(Subject)
->
    {Limit, Flags} =
        case Rest of
            [L, F | _] when is_integer(L) andalso is_integer(F) -> {L, F};
            [L | _] when is_integer(L) -> {L, 0};
            _ -> {-1, 0}
        end,
    {ok, do_preg_split(Pattern, Subject, Limit, Flags), Ctx};
dispatch_ctx(<<"preg_quote">>, [Str], Ctx) when is_binary(Str) ->
    {ok, do_preg_quote(Str, undefined), Ctx};
dispatch_ctx(<<"preg_quote">>, [Str, Delim], Ctx) when is_binary(Str) andalso is_binary(Delim) ->
    {ok, do_preg_quote(Str, Delim), Ctx};
dispatch_ctx(_, _, _Ctx) ->
    error.

-spec preg_match_with_matches(binary(), binary()) -> {0 | 1 | false, pinchpi_array:php_array()}.
preg_match_with_matches(Pattern, Subject) ->
    preg_match_with_matches(Pattern, Subject, 0, 0).

-spec preg_match_with_matches(binary(), binary(), integer(), integer()) ->
    {0 | 1 | false, pinchpi_array:php_array()}.
preg_match_with_matches(Pattern, Subject, Flags, Offset) ->
    case eff_offset(Subject, Offset) of
        out_of_bounds ->
            {0, pinchpi_array:new()};
        EffOffset ->
            case compile_preg(Pattern) of
                {ok, MP} ->
                    RunOpts = [{offset, EffOffset}, {capture, all, capture_type(Flags)}],
                    case re:run(Subject, MP, RunOpts) of
                        {match, Captured} ->
                            {1, build_single_match(Captured, Subject, MP, Flags, EffOffset)};
                        nomatch ->
                            {0, pinchpi_array:new()}
                    end;
                error ->
                    {false, pinchpi_array:new()}
            end
    end.

-spec preg_match_all_with_matches(binary(), binary()) ->
    {non_neg_integer() | false, pinchpi_array:php_array()}.
preg_match_all_with_matches(Pattern, Subject) ->
    preg_match_all_with_matches(Pattern, Subject, 0, 0).

-spec preg_match_all_with_matches(binary(), binary(), integer(), integer()) ->
    {non_neg_integer() | false, pinchpi_array:php_array()}.
preg_match_all_with_matches(Pattern, Subject, Flags, Offset) ->
    case eff_offset(Subject, Offset) of
        out_of_bounds ->
            {0, pinchpi_array:new()};
        EffOffset ->
            case compile_preg(Pattern) of
                {ok, MP} ->
                    RunOpts = [global, {offset, EffOffset}, {capture, all, capture_type(Flags)}],
                    case re:run(Subject, MP, RunOpts) of
                        {match, MatchList} ->
                            {
                                length(MatchList),
                                build_global_matches(MatchList, Subject, MP, Flags, EffOffset)
                            };
                        nomatch ->
                            {0, pinchpi_array:new()}
                    end;
                error ->
                    {false, pinchpi_array:new()}
            end
    end.

eff_offset(Subject, Offset) ->
    Len = byte_size(Subject),
    EffOffset =
        case Offset < 0 of
            true -> max(0, Len + Offset);
            false -> Offset
        end,
    case EffOffset > Len of
        true -> out_of_bounds;
        false -> EffOffset
    end.

compile_preg(Pattern) ->
    {Regex, Opts} = parse_pcre(Pattern),
    try re:compile(Regex, Opts) of
        {ok, MP} -> {ok, MP};
        {error, _} -> error
    catch
        _:_ -> error
    end.

capture_type(Flags) when (Flags band 256) =/= 0 -> index;
capture_type(Flags) when (Flags band 512) =/= 0 -> index;
capture_type(_Flags) -> binary.

build_single_match(Captured, Subject, MP, Flags, EffOffset) ->
    Formatted = format_capture_row(Captured, Subject, Flags),
    Arr0 = list_to_php_array(Formatted),
    {namelist, Names} = re:inspect(MP, namelist),
    add_named_captures(Names, Subject, MP, Flags, EffOffset, Arr0).

build_global_matches(MatchList, Subject, MP, Flags, EffOffset) ->
    FormattedRows = [format_capture_row(Row, Subject, Flags) || Row <- MatchList],
    Arr0 = cols_to_php_array(transpose_matches(FormattedRows)),
    {namelist, Names} = re:inspect(MP, namelist),
    add_named_captures_all(Names, Subject, MP, Flags, EffOffset, Arr0).

format_capture_row(Row, Subject, Flags) ->
    [format_capture_item(Item, Subject, Flags) || Item <- Row].

format_capture_item(Bin, _Subject, _Flags) when is_binary(Bin) ->
    Bin;
format_capture_item({Start, Len}, Subject, Flags) ->
    HasOffset = (Flags band 256) =/= 0,
    NullUnmatched = (Flags band 512) =/= 0,
    Val =
        case Start < 0 of
            true when NullUnmatched -> undefined;
            true -> <<>>;
            false -> binary:part(Subject, Start, Len)
        end,
    case HasOffset of
        true -> list_to_php_array([Val, Start]);
        false -> Val
    end.

add_named_captures([], _Subject, _MP, _Flags, _EffOffset, Arr) ->
    Arr;
add_named_captures(Names, Subject, MP, Flags, EffOffset, Arr) ->
    CapType = capture_type(Flags),
    case re:run(Subject, MP, [{offset, EffOffset}, {capture, Names, CapType}]) of
        {match, NamedVals} ->
            Formatted = format_capture_row(NamedVals, Subject, Flags),
            lists:foldl(
                fun({Name, Val}, Acc) -> pinchpi_array:put(Acc, Name, Val) end,
                Arr,
                lists:zip(Names, Formatted)
            );
        _ ->
            Arr
    end.

add_named_captures_all([], _Subject, _MP, _Flags, _EffOffset, Arr) ->
    Arr;
add_named_captures_all(Names, Subject, MP, Flags, EffOffset, Arr) ->
    CapType = capture_type(Flags),
    case re:run(Subject, MP, [global, {offset, EffOffset}, {capture, Names, CapType}]) of
        {match, NamedRows} ->
            FormattedRows = [format_capture_row(Row, Subject, Flags) || Row <- NamedRows],
            Cols = transpose_matches(FormattedRows),
            lists:foldl(
                fun({Name, Col}, Acc) ->
                    pinchpi_array:put(Acc, Name, list_to_php_array(Col))
                end,
                Arr,
                lists:zip(Names, Cols)
            );
        _ ->
            Arr
    end.

list_to_php_array(List) ->
    lists:foldl(fun(V, Acc) -> pinchpi_array:append(Acc, V) end, pinchpi_array:new(), List).

cols_to_php_array(Cols) ->
    lists:foldl(
        fun(Col, Acc) -> pinchpi_array:append(Acc, list_to_php_array(Col)) end,
        pinchpi_array:new(),
        Cols
    ).

transpose_matches([]) ->
    [];
transpose_matches([First | _] = Rows) ->
    NumCols = length(First),
    [
        [lists:nth(I, Row) || Row <- Rows, length(Row) >= I]
     || I <- lists:seq(1, NumCols)
    ].

-spec preg_replace_with_count(term(), term(), term()) -> {term(), non_neg_integer()}.
preg_replace_with_count(Pattern, Replacement, Subject) ->
    preg_replace_with_count(Pattern, Replacement, Subject, -1).

preg_replace_with_count(
    Pattern,
    Replacement,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = SubjArr,
    Limit
) ->
    Pairs = pinchpi_array:to_list(SubjArr),
    lists:foldl(
        fun({K, V}, {Acc, Cnt}) ->
            {V1, C1} = preg_replace_with_count(Pattern, Replacement, V, Limit),
            {pinchpi_array:put(Acc, K, V1), Cnt + C1}
        end,
        {pinchpi_array:new(), 0},
        Pairs
    );
preg_replace_with_count(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = PatArr, Replacement, Subject, Limit
) when is_binary(Subject) ->
    Pats = pinchpi_array:values(PatArr),
    Reps =
        case Replacement of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} ->
                pinchpi_array:values(Replacement);
            _ ->
                lists:duplicate(length(Pats), Replacement)
        end,
    apply_pat_list(Pats, Reps, Subject, Limit, 0);
preg_replace_with_count(Pattern, Replacement, Subject, Limit) when
    is_binary(Pattern) andalso is_binary(Replacement) andalso is_binary(Subject)
->
    {Regex, Opts} = parse_pcre(Pattern),
    ErlRep = convert_backrefs(Replacement),
    replace_single(Subject, Regex, Opts, ErlRep, Limit);
preg_replace_with_count(_Pattern, _Replacement, Subject, _Limit) ->
    {Subject, 0}.

apply_pat_list([], _Reps, Subject, _Limit, Cnt) ->
    {Subject, Cnt};
apply_pat_list([P | PRest], Reps, Subject, Limit, Cnt) ->
    {R, RRest} =
        case Reps of
            [H | T] -> {H, T};
            [] -> {<<>>, []}
        end,
    {S1, C1} = preg_replace_with_count(P, R, Subject, Limit),
    apply_pat_list(PRest, RRest, S1, Limit, Cnt + C1).

replace_single(Subject, Regex, Opts, ErlRep, Limit) ->
    try re:run(Subject, Regex, [global | Opts]) of
        {match, Matches} ->
            N =
                case Limit of
                    L when is_integer(L) andalso L >= 0 -> min(L, length(Matches));
                    _ -> length(Matches)
                end,
            case N of
                0 ->
                    {Subject, 0};
                _ when N =:= length(Matches) ->
                    Out = iolist_to_binary(
                        re:replace(Subject, Regex, ErlRep, [global, {return, binary} | Opts])
                    ),
                    {Out, N};
                _ ->
                    Out = replace_n_times(Subject, Regex, Opts, ErlRep, N),
                    {Out, N}
            end;
        nomatch ->
            {Subject, 0}
    catch
        _:_ -> {Subject, 0}
    end.

replace_n_times(Subject, _Regex, _Opts, _ErlRep, 0) ->
    Subject;
replace_n_times(Subject, Regex, Opts, ErlRep, N) ->
    S1 = iolist_to_binary(re:replace(Subject, Regex, ErlRep, [{return, binary} | Opts])),
    replace_n_times(S1, Regex, Opts, ErlRep, N - 1).

convert_backrefs(Rep) ->
    R1 = binary:replace(Rep, <<"\\">>, <<"\\\\">>, [global]),
    R1b = binary:replace(R1, <<"&">>, <<"\\&">>, [global]),
    R2 = re:replace(R1b, <<"\\$\\{([0-9]+)\\}">>, <<"\\\\\\1">>, [global, {return, binary}]),
    re:replace(R2, <<"\\$([0-9]+)">>, <<"\\\\\\1">>, [global, {return, binary}]).

preg_replace_cb(
    Pattern, Callback, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = SubjArr, Limit, Ctx
) ->
    Pairs = pinchpi_array:to_list(SubjArr),
    {OutArr, Ctx1} = lists:foldl(
        fun
            (_, {{throw, _}, _} = Err) ->
                Err;
            ({K, V}, {Acc, C0}) when is_map(Acc) ->
                case preg_replace_cb(Pattern, Callback, V, Limit, C0) of
                    {ok, {throw, _} = Sig, C1} -> {Sig, C1};
                    {ok, V1, C1} -> {pinchpi_array:put(Acc, K, V1), C1}
                end
        end,
        {pinchpi_array:new(), Ctx},
        Pairs
    ),
    {ok, OutArr, Ctx1};
preg_replace_cb(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = PatArr, Callback, Subject, Limit, Ctx
) when is_binary(Subject) ->
    lists:foldl(
        fun
            (_, {ok, {throw, _}, _} = Err) -> Err;
            (Pat, {ok, AccSubj, C0}) -> preg_replace_cb(Pat, Callback, AccSubj, Limit, C0)
        end,
        {ok, Subject, Ctx},
        pinchpi_array:values(PatArr)
    );
preg_replace_cb(Pattern, Callback, Subject, Limit, Ctx) when
    is_binary(Pattern) andalso is_binary(Subject)
->
    {Regex, Opts} = parse_pcre(Pattern),
    try re:run(Subject, Regex, [global, {capture, all, index} | Opts]) of
        {match, AllMatches} ->
            Selected =
                case Limit of
                    L when is_integer(L) andalso L >= 0 -> lists:sublist(AllMatches, L);
                    _ -> AllMatches
                end,
            apply_cb_matches(Subject, Selected, Callback, 0, [], Ctx);
        nomatch ->
            {ok, Subject, Ctx}
    catch
        _:_ -> {ok, Subject, Ctx}
    end;
preg_replace_cb(_Pattern, _Callback, Subject, _Limit, Ctx) ->
    {ok, Subject, Ctx}.

apply_cb_matches(Subject, [], _Callback, Pos, Acc, Ctx) ->
    Tail = binary:part(Subject, Pos, byte_size(Subject) - Pos),
    {ok, iolist_to_binary(lists:reverse([Tail | Acc])), Ctx};
apply_cb_matches(Subject, [[{Start, Len} | _] = Groups | Rest], Callback, Pos, Acc, Ctx) ->
    Pre = binary:part(Subject, Pos, Start - Pos),
    MatchArr = lists:foldl(
        fun
            ({-1, 0}, A) -> pinchpi_array:append(A, <<>>);
            ({S, L}, A) -> pinchpi_array:append(A, binary:part(Subject, S, L))
        end,
        pinchpi_array:new(),
        Groups
    ),
    case pinchpi_func:invoke_callable(Callback, [{undefined, MatchArr}], Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {ok, Sig, Ctx1};
        {RepVal, Ctx1} ->
            RepBin = pinchpi_eval:to_php_string(RepVal),
            apply_cb_matches(Subject, Rest, Callback, Start + Len, [RepBin, Pre | Acc], Ctx1)
    end.

do_preg_split(Pattern, Subject, Limit, Flags) ->
    {Regex, Opts} = parse_pcre(Pattern),
    NoEmpty = (Flags band 1) =/= 0,
    DelimCap = (Flags band 2) =/= 0,
    Parts =
        try
            SplitOpts =
                case DelimCap of
                    true -> [{return, binary} | Opts];
                    false -> [{return, binary}, trim | Opts]
                end,
            re:split(Subject, Regex, SplitOpts)
        catch
            _:_ -> [Subject]
        end,
    Filtered =
        case NoEmpty of
            true -> [P || P <- Parts, P =/= <<>>];
            false -> Parts
        end,
    Limited = apply_split_limit(Filtered, Limit),
    lists:foldl(fun(V, Acc) -> pinchpi_array:append(Acc, V) end, pinchpi_array:new(), Limited).

apply_split_limit(Parts, Limit) when Limit =< 0 ->
    Parts;
apply_split_limit(Parts, 1) ->
    case Parts of
        [] -> [];
        _ -> [iolist_to_binary(Parts)]
    end;
apply_split_limit(Parts, Limit) when length(Parts) =< Limit ->
    Parts;
apply_split_limit(Parts, Limit) ->
    {Head, Tail} = lists:split(Limit - 1, Parts),
    Head ++ [iolist_to_binary(Tail)].

do_preg_quote(Str, Delim) ->
    DelimBytes =
        case Delim of
            <<D, _/binary>> -> [D];
            _ -> []
        end,
    Special = "\\.+*?[^]$(){}=!<>|:-#" ++ DelimBytes,
    iolist_to_binary([
        case lists:member(C, Special) of
            true -> [$\\, C];
            false -> C
        end
     || <<C>> <= Str
    ]).

opt_limit([L | _]) when is_integer(L) -> L;
opt_limit(_) -> -1.

-spec parse_pcre(binary()) -> {binary(), [term()]}.
parse_pcre(<<Delim, Rest/binary>>) ->
    CloseDelim = matching_delim(Delim),
    case find_closing_delim(Rest, CloseDelim, 0) of
        {ok, Pos} ->
            Regex = binary:part(Rest, 0, Pos),
            Mods = binary:part(Rest, Pos + 1, byte_size(Rest) - Pos - 1),
            {Regex, pcre_opts(Mods)};
        error ->
            {<<Delim, Rest/binary>>, []}
    end;
parse_pcre(Pattern) ->
    {Pattern, []}.

matching_delim($() -> $);
matching_delim($[) -> $];
matching_delim(${) -> $};
matching_delim($<) -> $>;
matching_delim(D) -> D.

find_closing_delim(Bin, Delim, Pos) when Pos >= byte_size(Bin) ->
    _ = Delim,
    error;
find_closing_delim(Bin, Delim, Pos) ->
    case binary:at(Bin, Pos) of
        $\\ -> find_closing_delim(Bin, Delim, Pos + 2);
        Delim -> {ok, Pos};
        _ -> find_closing_delim(Bin, Delim, Pos + 1)
    end.

pcre_opts(Mods) ->
    lists:filtermap(
        fun
            ($i) -> {true, caseless};
            ($m) -> {true, multiline};
            ($s) -> {true, dotall};
            ($x) -> {true, extended};
            ($u) -> {true, unicode};
            ($U) -> {true, ungreedy};
            ($D) -> {true, dollar_endonly};
            ($A) -> {true, anchored};
            (_) -> false
        end,
        binary_to_list(Mods)
    ).
