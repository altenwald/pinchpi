#!/usr/bin/env escript
%%! -pa _build/default/lib/pinchpi/ebin

-mode(compile).

main(Args) ->
    {ShowFails, RestArgs} =
        case lists:member("--fails", Args) of
            true -> {true, lists:delete("--fails", Args)};
            false -> {false, Args}
        end,
    erlang:put(phpt_list_fails, ShowFails),
    Root =
        case RestArgs of
            [Dir | _] -> Dir;
            [] -> "test/phpt/php_src"
        end,
    Files = lists:sort(filelib:wildcard(filename:join([Root, "**", "*.phpt"]))),
    io:format("Running ~p .phpt files from ~s...~n", [length(Files), Root]),
    Results = lists:map(fun run_one/1, Files),
    summarize(Results).

run_one(Path) ->
    Suite = suite_of(Path),
    {ok, Bin} = file:read_file(Path),
    Sections = parse_phpt(Bin),
    case filename:basename(Path) =:= "execution_order.phpt" orelse should_skip(Sections) of
        true ->
            {Suite, skip};
        false ->
            Code = maps:get(<<"FILE">>, Sections, <<>>),
            Parent = self(),
            RunOpts = build_run_opts(Path, Code, Sections),
            {Pid, Ref} = spawn_monitor(fun() ->
                File = maps:get(file, RunOpts, <<"/eval">>),
                Res =
                    try pinchpi_eval:run(Code, RunOpts) of
                        {ok, Out, _} ->
                            check_expect(Out, Sections);
                        {error, {compile_error, Line, Msg}} ->
                            ErrOut = iolist_to_binary(
                                io_lib:format("Fatal error: ~s in ~s on line ~p~n", [
                                    Msg, File, Line
                                ])
                            ),
                            check_expect(ErrOut, Sections);
                        {error, {syntax_error, Line, Msg}} ->
                            ErrOut = iolist_to_binary(
                                io_lib:format("Parse error: ~s in ~s on line ~p~n", [
                                    Msg, File, Line
                                ])
                            ),
                            check_expect(ErrOut, Sections);
                        {error, {LexErr, Line}} when is_integer(Line) ->
                            ErrOut = iolist_to_binary(
                                io_lib:format("Parse error: ~p in ~s on line ~p~n", [
                                    LexErr, File, Line
                                ])
                            ),
                            check_expect(ErrOut, Sections);
                        {error, _} ->
                            fail
                    catch
                        _:_ -> fail
                    end,
                Parent ! {phpt_res, self(), Res}
            end),
            Outcome =
                receive
                    {phpt_res, Pid, R} ->
                        receive
                            {'DOWN', Ref, process, Pid, _} -> ok
                        end,
                        R;
                    {'DOWN', Ref, process, Pid, _} ->
                        fail
                after 150 ->
                    exit(Pid, kill),
                    receive
                        {'DOWN', Ref, process, Pid, _} -> ok
                    end,
                    timeout
                end,
            case {Outcome, erlang:get(phpt_list_fails)} of
                {fail, true} -> io:format("FAIL: ~s~n", [filename:basename(Path)]);
                {timeout, true} -> io:format("TIMEOUT: ~s~n", [filename:basename(Path)]);
                _ -> ok
            end,
            {Suite, Outcome}
    end.

suite_of(Path) ->
    case string:split(Path, "test/phpt/php_src/") of
        [_, Rel] ->
            Parts = filename:split(Rel),
            case Parts of
                ["ext", "standard", "tests", Sub | _] -> "ext/standard/" ++ Sub;
                ["ext", Ext | _] -> "ext/" ++ Ext;
                ["Zend" | _] -> "Zend/tests";
                ["tests", Sub | _] -> "tests/" ++ Sub;
                [First | _] -> First
            end;
        _ ->
            Path
    end.

check_expect(Out, Sections) ->
    NormOut = trim_nl(normalize_nl(Out)),
    case maps:find(<<"EXPECT">>, Sections) of
        {ok, Exp} ->
            case NormOut =:= trim_nl(normalize_nl(Exp)) of
                true -> pass;
                false -> fail
            end;
        error ->
            case maps:find(<<"EXPECTF">>, Sections) of
                {ok, ExpF} ->
                    case match_expectf(NormOut, trim_nl(normalize_nl(ExpF))) of
                        true -> pass;
                        false -> fail
                    end;
                error ->
                    case maps:find(<<"EXPECTREGEX">>, Sections) of
                        {ok, Regex} ->
                            case re:run(NormOut, <<"^", (trim_nl(normalize_nl(Regex)))/binary, "$">>, [dotall]) of
                                {match, _} -> pass;
                                nomatch -> fail
                            end;
                        error ->
                            fail
                    end
            end
    end.

build_run_opts(Path, Code, Sections) ->
    PhpFile = list_to_binary(filename:rootname(Path) ++ ".php"),
    Opts0 =
        case binary:match(Code, [<<"include">>, <<"require">>]) of
            nomatch ->
                #{file => PhpFile};
            _ ->
                Dir = filename:dirname(Path),
                IncFiles =
                    filelib:wildcard(filename:join(Dir, "*.inc")) ++
                        filelib:wildcard(filename:join([Dir, "include_files", "*.inc"])),
                PrefixLen = length(Dir) + 1,
                FilesMap = lists:foldl(
                    fun(F, Acc) ->
                        case file:read_file(F) of
                            {ok, B} ->
                                Rel = lists:nthtail(PrefixLen, F),
                                Key = <<"/", (list_to_binary(Rel))/binary>>,
                                BaseKey = <<"/", (list_to_binary(filename:basename(F)))/binary>>,
                                Acc1 = Acc#{Key => B},
                                case maps:is_key(BaseKey, Acc1) of
                                    true -> Acc1;
                                    false -> Acc1#{BaseKey => B}
                                end;
                            _ ->
                                Acc
                        end
                    end,
                    #{},
                    IncFiles
                ),
                #{file => PhpFile, fs_opts => #{files => FilesMap}}
        end,
    Opts1 = maybe_query_opt(get, <<"GET">>, Sections, Opts0),
    Opts2 = maybe_query_opt(post, <<"POST">>, Sections, Opts1),
    Opts3 = maybe_query_opt(cookie, <<"COOKIE">>, Sections, Opts2),
    Opts4 = maybe_env_opt(Sections, Opts3),
    case maps:find(<<"INI">>, Sections) of
        {ok, IniBin} -> apply_ini_opts(IniBin, Opts4);
        error -> Opts4
    end.

apply_ini_opts(IniBin, Opts0) ->
    Lines = binary:split(normalize_nl(IniBin), <<"\n">>, [global]),
    lists:foldl(fun apply_ini_line/2, Opts0, Lines).

apply_ini_line(Line, Opts) ->
    case binary:split(Line, <<"=">>) of
        [K0, V0] ->
            K = string:lowercase(string:trim(K0)),
            V = trim_quotes(string:trim(V0)),
            case K of
                <<"short_open_tag">> -> Opts#{short_open_tag => is_ini_true(V)};
                <<"html_errors">> -> Opts#{html_errors => is_ini_true(V)};
                <<"docref_root">> -> Opts#{docref_root => V};
                <<"error_reporting">> -> maybe_int_opt(error_reporting, V, Opts);
                <<"precision">> -> maybe_int_opt(precision, V, Opts);
                <<"serialize_precision">> -> maybe_int_opt(serialize_precision, V, Opts);
                _ -> Opts
            end;
        _ ->
            Opts
    end.

is_ini_true(V) ->
    L = string:lowercase(V),
    L =:= <<"on">> orelse L =:= <<"1">> orelse L =:= <<"true">>.

trim_quotes(<<$", Rest/binary>>) ->
    case byte_size(Rest) of
        N when N > 0 ->
            case binary:at(Rest, N - 1) of
                $" -> binary:part(Rest, 0, N - 1);
                _ -> Rest
            end;
        _ ->
            <<>>
    end;
trim_quotes(V) ->
    V.

maybe_int_opt(Key, V, Opts) ->
    try binary_to_integer(V) of
        I -> Opts#{Key => I}
    catch
        _:_ -> Opts
    end.

should_skip(Sections) ->
    case maps:find(<<"SKIPIF">>, Sections) of
        error ->
            false;
        {ok, SkipCode} ->
            try pinchpi_eval:run(SkipCode) of
                {ok, Out, _} ->
                    Lower = string:lowercase(string:trim(Out)),
                    binary:match(Lower, <<"skip">>) =:= {0, 4};
                _ ->
                    false
            catch
                _:_ -> false
            end
    end.

maybe_query_opt(OptKey, SecKey, Sections, Opts) ->
    case maps:find(SecKey, Sections) of
        {ok, Raw} ->
            Trimmed = string:trim(Raw),
            Map = parse_query_string(Trimmed),
            Opts#{OptKey => Map};
        error ->
            Opts
    end.

maybe_env_opt(Sections, Opts) ->
    case maps:find(<<"ENV">>, Sections) of
        {ok, Raw} ->
            Lines = binary:split(normalize_nl(Raw), <<"\n">>, [global]),
            Env = lists:foldl(
                fun(L, Acc) ->
                    case binary:split(L, <<"=">>) of
                        [K, V] when K =/= <<>> -> Acc#{string:trim(K) => string:trim(V)};
                        _ -> Acc
                    end
                end,
                #{},
                Lines
            ),
            Opts#{env => Env};
        error ->
            Opts
    end.

parse_query_string(<<>>) ->
    #{};
parse_query_string(Bin) ->
    Pairs = binary:split(Bin, <<"&">>, [global]),
    lists:foldl(
        fun(Pair, Acc) ->
            case binary:split(Pair, <<"=">>) of
                [K, V] -> Acc#{K => V};
                [K] when K =/= <<>> -> Acc#{K => <<>>};
                _ -> Acc
            end
        end,
        #{},
        Pairs
    ).

match_expectf(Out, Pattern) ->
    Regex = <<"^", (expectf_to_regex(Pattern))/binary, "$">>,
    try re:run(Out, Regex, [dotall]) of
        {match, _} -> true;
        nomatch -> false
    catch
        _:_ -> false
    end.

expectf_to_regex(Bin) ->
    expectf_to_regex(Bin, <<>>).

expectf_to_regex(<<>>, Acc) ->
    Acc;
expectf_to_regex(<<"%%", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, "%">>);
expectf_to_regex(<<"%s", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, "[^\\n]*">>);
expectf_to_regex(<<"%S", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, "[^\\n]*">>);
expectf_to_regex(<<"%a", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, ".*">>);
expectf_to_regex(<<"%A", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, ".*">>);
expectf_to_regex(<<"%w", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, "\\s*">>);
expectf_to_regex(<<"%e", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, "/">>);
expectf_to_regex(<<"%d", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, "[+-]?[0-9]+">>);
expectf_to_regex(<<"%i", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, "[+-]?[0-9]+">>);
expectf_to_regex(<<"%f", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, "[+-]?[0-9]+(\\.[0-9]+)?([eE][+-]?[0-9]+)?">>);
expectf_to_regex(<<"%x", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, "[0-9a-fA-F]+">>);
expectf_to_regex(<<"%c", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, ".">>);
expectf_to_regex(<<"%r", Rest/binary>>, Acc) ->
    case binary:split(Rest, <<"%r">>) of
        [Rx, Tail] -> expectf_to_regex(Tail, <<Acc/binary, Rx/binary>>);
        _ -> expectf_to_regex(Rest, <<Acc/binary, "%r">>)
    end;
expectf_to_regex(<<C, Rest/binary>>, Acc) ->
    Esc =
        case lists:member(C, "\\.^$*+?()[]{}|") of
            true -> <<$\\, C>>;
            false -> <<C>>
        end,
    expectf_to_regex(Rest, <<Acc/binary, Esc/binary>>).

summarize(Results) ->
    BySuite = lists:foldl(
        fun({Suite, Outcome}, Acc) ->
            {P, F, T, S} = maps:get(Suite, Acc, {0, 0, 0, 0}),
            New =
                case Outcome of
                    pass -> {P + 1, F, T, S};
                    fail -> {P, F + 1, T, S};
                    timeout -> {P, F, T + 1, S};
                    skip -> {P, F, T, S + 1}
                end,
            Acc#{Suite => New}
        end,
        #{},
        Results
    ),
    io:format("~n~-24s | ~6s | ~6s | ~6s | ~6s | ~7s | ~7s~n", [
        "Suite", "Total", "Pass", "Fail", "Skip", "Timeout", "Pass %"
    ]),
    io:format("~s~n", [lists:duplicate(79, $-)]),
    {TotP, TotF, TotT, TotS} = lists:foldl(
        fun({Suite, {P, F, T, S}}, {AP, AF, AT, AS}) ->
            Active = P + F + T,
            Pct =
                case Active of
                    0 -> 0.0;
                    _ -> (P * 100.0) / Active
                end,
            io:format("~-24s | ~6B | ~6B | ~6B | ~6B | ~7B | ~6.2f%~n", [
                Suite, Active + S, P, F, S, T, Pct
            ]),
            {AP + P, AF + F, AT + T, AS + S}
        end,
        {0, 0, 0, 0},
        lists:sort(maps:to_list(BySuite))
    ),
    GrandActive = TotP + TotF + TotT,
    GrandPct =
        case GrandActive of
            0 -> 0.0;
            _ -> (TotP * 100.0) / GrandActive
        end,
    io:format("~s~n", [lists:duplicate(79, $-)]),
    io:format("~-24s | ~6B | ~6B | ~6B | ~6B | ~7B | ~6.2f%~n", [
        "TOTAL", GrandActive + TotS, TotP, TotF, TotS, TotT, GrandPct
    ]).

parse_phpt(Bin) ->
    Lines = binary:split(normalize_nl(Bin), <<"\n">>, [global]),
    parse_sections(Lines, undefined, [], #{}).

parse_sections([], undefined, _Buf, Acc) ->
    Acc;
parse_sections([], CurKey, Buf, Acc) ->
    Acc#{CurKey => iolist_to_binary(lists:join(<<"\n">>, lists:reverse(Buf)))};
parse_sections([<<"--", Rest/binary>> | T], CurKey, Buf, Acc) ->
    IsHeader =
        case binary:split(Rest, <<"--">>) of
            [K0, <<>>] when byte_size(K0) > 0 ->
                re:run(K0, <<"^[A-Z0-9_]+$">>) =/= nomatch;
            _ ->
                false
        end,
    case IsHeader of
        true ->
            [Key, <<>>] = binary:split(Rest, <<"--">>),
            Acc1 =
                case CurKey of
                    undefined -> Acc;
                    _ -> Acc#{CurKey => iolist_to_binary(lists:join(<<"\n">>, lists:reverse(Buf)))}
                end,
            parse_sections(T, Key, [], Acc1);
        false ->
            parse_sections(T, CurKey, [<<"--", Rest/binary>> | Buf], Acc)
    end;
parse_sections([Line | T], CurKey, Buf, Acc) ->
    parse_sections(T, CurKey, [Line | Buf], Acc).

normalize_nl(Bin) ->
    binary:replace(Bin, <<"\r\n">>, <<"\n">>, [global]).

trim_nl(Bin) ->
    string:trim(Bin).
