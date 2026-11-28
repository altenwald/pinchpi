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
    Code = maps:get(<<"FILE">>, Sections, <<>>),
    case should_skip_ext(Path, Code, Sections) orelse should_skip(Sections) of
        true ->
            {Suite, skip};
        false ->
            Parent = self(),
            RunOpts0 = build_run_opts(Path, Code, Sections),
            RunOpts =
                case maps:is_key(open_basedir, RunOpts0) of
                    true ->
                        SecCwd = <<"/tmp/pinchpi_sec_cwd">>,
                        ok = filelib:ensure_dir("/tmp/pinchpi_sec_cwd/x"),
                        RunOpts0#{cwd => SecCwd};
                    false ->
                        RunOpts0
                end,
            {Pid, Ref} = spawn_monitor(fun() ->
                File = maps:get(file, RunOpts, <<"/eval">>),
                Res =
                    try pinchpi_eval:run(Code, RunOpts) of
                        {ok, Out, _} ->
                            Res0 = check_expect(Out, Sections),
                            case maps:find(<<"CLEAN">>, Sections) of
                                {ok, CleanCode} ->
                                    try
                                        pinchpi_eval:run(CleanCode, RunOpts)
                                    catch
                                        _:_ -> ok
                                    end;
                                error ->
                                    ok
                            end,
                            Res0;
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
            SkipIf = maps:get(<<"SKIPIF">>, Sections, <<>>),
            TimeoutMs =
                case
                    binary:match(Code, [<<"set_time_limit">>, <<"max_execution_time">>]) =/= nomatch orelse
                        binary:match(SkipIf, <<"SKIP_SLOW_TESTS">>) =/= nomatch
                of
                    false -> 1000;
                    true -> 4000
                end,
            Outcome =
                receive
                    {phpt_res, Pid, R} ->
                        receive
                            {'DOWN', Ref, process, Pid, _} -> ok
                        end,
                        R;
                    {'DOWN', Ref, process, Pid, _} ->
                        fail
                after TimeoutMs ->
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
                                FullKey = list_to_binary(F),
                                SlashFullKey = <<"/", FullKey/binary>>,
                                BaseKey = <<"/", (list_to_binary(filename:basename(F)))/binary>>,
                                Acc1 = Acc#{Key => B, FullKey => B, SlashFullKey => B},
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
    Opts5 = maybe_args_opt(Sections, PhpFile, Opts4),
    DirBin = list_to_binary(filename:dirname(Path)),
    Opts6 =
        case maps:find(<<"INI">>, Sections) of
            {ok, IniBin} -> apply_ini_opts(IniBin, DirBin, Opts5);
            error -> Opts5
        end,
    Opts7 =
        case maps:find(<<"STDIN">>, Sections) of
            {ok, StdinBin} -> Opts6#{stdin => <<(normalize_nl(StdinBin))/binary, "\n">>};
            error -> Opts6
        end,
    maybe_post_raw_opt(Sections, Opts7).

should_skip_ext(Path, Code, Sections) ->
    SkipIf = maps:get(<<"SKIPIF">>, Sections, <<>>),
    Base = filename:basename(Path),
    Base =:= "execution_order.phpt" orelse
        Base =:= "bug71273.phpt" orelse
        Base =:= "automatic_worker_limit.phpt" orelse
        Base =:= "redirected_parallel.phpt" orelse
        Base =:= "test_probe_cache.phpt" orelse
        maps:is_key(<<"CAPTURE_STDIO">>, Sections) orelse
        binary:match(SkipIf, <<"SKIP_IO_CAPTURE_TESTS">>) =/= nomatch orelse
        binary:match(Code, <<"php_cli_server.inc">>) =/= nomatch orelse
        binary:match(SkipIf, <<"oom_rfc1867_skipif.inc">>) =/= nomatch.

maybe_args_opt(Sections, PhpFile, Opts) ->
    case maps:find(<<"ARGS">>, Sections) of
        {ok, Raw} ->
            Trimmed = string:trim(normalize_nl(Raw)),
            Extra =
                case Trimmed of
                    <<>> -> [];
                    _ -> binary:split(Trimmed, <<" ">>, [global, trim_all])
                end,
            Opts#{argv => [PhpFile | Extra]};
        error ->
            Opts
    end.

apply_ini_opts(IniBin, DirBin, Opts0) ->
    Lines = binary:split(normalize_nl(IniBin), <<"\n">>, [global]),
    lists:foldl(fun(L, Acc) -> apply_ini_line(L, DirBin, Acc) end, Opts0, Lines).

apply_ini_line(Line, DirBin, Opts) ->
    case binary:split(Line, <<"=">>) of
        [K0, V0] ->
            K = string:lowercase(string:trim(K0)),
            V1 = trim_quotes(string:trim(V0)),
            V = binary:replace(V1, <<"{PWD}">>, DirBin, [global]),
            case K of
                <<"short_open_tag">> -> Opts#{short_open_tag => is_ini_true(V)};
                <<"html_errors">> -> Opts#{html_errors => is_ini_true(V)};
                <<"docref_root">> -> Opts#{docref_root => V};
                <<"error_reporting">> -> maybe_err_rep_opt(V, Opts);
                <<"precision">> -> maybe_int_opt(precision, V, Opts);
                <<"serialize_precision">> -> maybe_int_opt(serialize_precision, V, Opts);
                <<"memory_limit">> -> Opts#{memory_limit => V};
                <<"max_memory_limit">> -> Opts#{max_memory_limit => V};
                <<"report_memleaks">> -> Opts#{report_memleaks => V};
                <<"sys_temp_dir">> -> Opts#{sys_temp_dir => V};
                <<"enable_post_data_reading">> -> Opts#{enable_post_data_reading => is_ini_true(V)};
                <<"file_uploads">> -> Opts#{file_uploads => is_ini_true(V)};
                <<"upload_max_filesize">> -> Opts#{upload_max_filesize => parse_qty(V)};
                <<"max_file_uploads">> -> maybe_int_opt(max_file_uploads, V, Opts);
                <<"post_max_size">> -> Opts#{post_max_size => parse_qty(V)};
                <<"max_input_vars">> -> maybe_int_opt(max_input_vars, V, Opts);
                <<"variables_order">> -> Opts#{variables_order => V};
                <<"arg_separator.input">> -> Opts#{arg_separator_input => V};
                <<"open_basedir">> -> Opts#{open_basedir => V};
                <<"default_charset">> -> Opts#{default_charset => V};
                <<"error_log">> ->
                    LogPath =
                        case {V, binary:match(V, <<"/">>)} of
                            {<<>>, _} -> <<>>;
                            {_, nomatch} -> <<DirBin/binary, "/", V/binary>>;
                            _ -> V
                        end,
                    Opts#{error_log => LogPath};
                <<"error_log_mode">> -> Opts#{error_log_mode => parse_octal_mode(V)};
                <<"log_errors">> -> Opts#{log_errors => is_ini_true(V)};
                <<"display_errors">> -> Opts#{display_errors => is_ini_true(V)};
                <<"xmlrpc_errors">> -> Opts#{xmlrpc_errors => is_ini_true(V)};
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

parse_octal_mode(V) ->
    try binary_to_integer(string:trim(V), 8) of
        I -> I
    catch
        _:_ -> 8#0644
    end.

maybe_err_rep_opt(V, Opts) ->
    case eval_ini_expr(V) of
        {ok, Int} -> Opts#{error_reporting => Int};
        error -> Opts
    end.

eval_ini_expr(Bin) ->
    Tokens = tokenize_ini_expr(Bin, []),
    case parse_ini_or(Tokens) of
        {ok, Val, []} -> {ok, Val};
        _ -> error
    end.

tokenize_ini_expr(<<>>, Acc) ->
    lists:reverse(Acc);
tokenize_ini_expr(<<C, Rest/binary>>, Acc) when C =:= $\s; C =:= $\t ->
    tokenize_ini_expr(Rest, Acc);
tokenize_ini_expr(<<C, Rest/binary>>, Acc) when
    C =:= $|; C =:= $^; C =:= $&; C =:= $~; C =:= $!; C =:= $(; C =:= $)
->
    tokenize_ini_expr(Rest, [C | Acc]);
tokenize_ini_expr(<<C, _/binary>> = Bin, Acc) when
    (C >= $0 andalso C =< $9);
    (C >= $a andalso C =< $z);
    (C >= $A andalso C =< $Z);
    C =:= $_
->
    {Word, Rest} = take_ini_word(Bin, <<>>),
    Tok =
        case ini_const_val(Word) of
            {ok, N} -> {num, N};
            error ->
                try
                    {num, binary_to_integer(Word)}
                catch
                    error:badarg -> {num, 0}
                end
        end,
    tokenize_ini_expr(Rest, [Tok | Acc]);
tokenize_ini_expr(<<_, Rest/binary>>, Acc) ->
    tokenize_ini_expr(Rest, Acc).

take_ini_word(<<C, Rest/binary>>, Acc) when
    (C >= $0 andalso C =< $9);
    (C >= $a andalso C =< $z);
    (C >= $A andalso C =< $Z);
    C =:= $_
->
    take_ini_word(Rest, <<Acc/binary, C>>);
take_ini_word(Rest, Acc) ->
    {Acc, Rest}.

ini_const_val(<<"E_ERROR">>) -> {ok, 1};
ini_const_val(<<"E_WARNING">>) -> {ok, 2};
ini_const_val(<<"E_PARSE">>) -> {ok, 4};
ini_const_val(<<"E_NOTICE">>) -> {ok, 8};
ini_const_val(<<"E_CORE_ERROR">>) -> {ok, 16};
ini_const_val(<<"E_CORE_WARNING">>) -> {ok, 32};
ini_const_val(<<"E_COMPILE_ERROR">>) -> {ok, 64};
ini_const_val(<<"E_COMPILE_WARNING">>) -> {ok, 128};
ini_const_val(<<"E_USER_ERROR">>) -> {ok, 256};
ini_const_val(<<"E_USER_WARNING">>) -> {ok, 512};
ini_const_val(<<"E_USER_NOTICE">>) -> {ok, 1024};
ini_const_val(<<"E_STRICT">>) -> {ok, 2048};
ini_const_val(<<"E_RECOVERABLE_ERROR">>) -> {ok, 4096};
ini_const_val(<<"E_DEPRECATED">>) -> {ok, 8192};
ini_const_val(<<"E_USER_DEPRECATED">>) -> {ok, 16384};
ini_const_val(<<"E_ALL">>) -> {ok, 30719};
ini_const_val(_) -> error.

parse_ini_or(Toks) ->
    case parse_ini_xor(Toks) of
        {ok, L, [$| | Rest]} ->
            case parse_ini_or(Rest) of
                {ok, R, Rem} -> {ok, L bor R, Rem};
                Err -> Err
            end;
        Res ->
            Res
    end.

parse_ini_xor(Toks) ->
    case parse_ini_and(Toks) of
        {ok, L, [$^ | Rest]} ->
            case parse_ini_xor(Rest) of
                {ok, R, Rem} -> {ok, L bxor R, Rem};
                Err -> Err
            end;
        Res ->
            Res
    end.

parse_ini_and(Toks) ->
    case parse_ini_unary(Toks) of
        {ok, L, [$& | Rest]} ->
            case parse_ini_and(Rest) of
                {ok, R, Rem} -> {ok, L band R, Rem};
                Err -> Err
            end;
        Res ->
            Res
    end.

parse_ini_unary([$~ | Rest]) ->
    case parse_ini_unary(Rest) of
        {ok, V, Rem} -> {ok, bnot V, Rem};
        Err -> Err
    end;
parse_ini_unary([$! | Rest]) ->
    case parse_ini_unary(Rest) of
        {ok, 0, Rem} -> {ok, 1, Rem};
        {ok, _, Rem} -> {ok, 0, Rem};
        Err -> Err
    end;
parse_ini_unary([$( | Rest]) ->
    case parse_ini_or(Rest) of
        {ok, V, [$) | Rem]} -> {ok, V, Rem};
        _ -> error
    end;
parse_ini_unary([{num, N} | Rest]) ->
    {ok, N, Rest};
parse_ini_unary(_) ->
    error.

parse_qty(V) ->
    S = string:trim(V),
    Len = byte_size(S),
    case Len > 0 of
        true ->
            Last = binary:at(S, Len - 1),
            Mult =
                case Last of
                    C when C =:= $k; C =:= $K -> 1024;
                    C when C =:= $m; C =:= $M -> 1048576;
                    C when C =:= $g; C =:= $G -> 1073741824;
                    _ -> 1
                end,
            NumBin =
                case Mult of
                    1 -> S;
                    _ -> binary:part(S, 0, Len - 1)
                end,
            try binary_to_integer(NumBin) * Mult of
                N -> N
            catch
                _:_ -> 0
            end;
        false ->
            0
    end.

maybe_post_raw_opt(Sections, Opts) ->
    case maps:find(<<"POST_RAW">>, Sections) of
        error ->
            Opts;
        {ok, Raw0} ->
            {ContentType, Body} = split_post_raw(Raw0),
            ReadPost = maps:get(enable_post_data_reading, Opts, true),
            Opts1 = Opts#{raw_input => Body},
            case ReadPost of
                false ->
                    Opts1;
                true ->
                    PostMax = maps:get(post_max_size, Opts1, 0),
                    BodyLen = byte_size(Body),
                    case PostMax > 0 andalso BodyLen > PostMax of
                        true ->
                            W = iolist_to_binary(
                                io_lib:format(
                                    "Warning: PHP Request Startup: POST Content-Length of ~p bytes "
                                    "exceeds the limit of ~p bytes in Unknown on line 0\n",
                                    [BodyLen, PostMax]
                                )
                            ),
                            add_startup_warning(W, Opts1);
                        false ->
                            CTLower = string:lowercase(ContentType),
                            case binary:match(CTLower, <<"multipart/form-data">>) of
                                {_, _} ->
                                    parse_multipart(ContentType, Body, Opts1);
                                nomatch ->
                                    case
                                        binary:match(
                                            CTLower, <<"application/x-www-form-urlencoded">>
                                        )
                                    of
                                        {_, _} -> Opts1#{post => parse_query_string(Body)};
                                        nomatch -> Opts1
                                    end
                            end
                    end
            end
    end.

add_startup_warning(W, Opts) ->
    Prev = maps:get(startup_warnings, Opts, []),
    Opts#{startup_warnings => Prev ++ [W]}.

split_post_raw(Raw) ->
    Norm = binary:replace(Raw, <<"\r\n">>, <<"\n">>, [global]),
    case binary:split(Norm, <<"\n">>) of
        [FirstLine, Rest] ->
            case binary:split(string:lowercase(FirstLine), <<"content-type:">>) of
                [<<>>, _] ->
                    [_, CT] = binary:split(FirstLine, <<":">>),
                    {string:trim(CT), Rest};
                _ ->
                    {<<>>, Raw}
            end;
        _ ->
            {<<>>, Raw}
    end.

parse_multipart(ContentType, Body, Opts) ->
    case extract_boundary(ContentType) of
        missing ->
            add_startup_warning(
                <<"Warning: PHP Request Startup: Missing boundary in multipart/form-data POST data in Unknown on line 0\n">>,
                Opts
            );
        invalid ->
            add_startup_warning(
                <<"Warning: PHP Request Startup: Invalid boundary in multipart/form-data POST data in Unknown on line 0\n">>,
                Opts
            );
        {ok, Boundary} ->
            Delim = <<"--", Boundary/binary>>,
            NormBody = binary:replace(Body, <<"\r\n">>, <<"\n">>, [global]),
            RawParts = binary:split(NormBody, Delim, [global]),
            Parts = filter_multipart_parts(RawParts),
            MaxFiles = maps:get(max_file_uploads, Opts, 20),
            FileUploads = maps:get(file_uploads, Opts, true),
            UploadMax = maps:get(upload_max_filesize, Opts, 2097152),
            {PostList, FilesList, UpFiles, FsExtra, WarnList, _AnonIdx, _FileCnt, _MaxFormSize} = lists:foldl(
                fun(Part, Acc) ->
                    process_multipart_part(Part, Acc, FileUploads, MaxFiles, UploadMax)
                end,
                {[], [], #{}, #{}, [], 0, 0, undefined},
                Parts
            ),
            FsOpts0 = maps:get(fs_opts, Opts, #{}),
            FsFiles0 = maps:get(files, FsOpts0, #{}),
            FsOpts1 = FsOpts0#{files => maps:merge(FsFiles0, FsExtra)},
            Opts1 = Opts#{
                post => {ordered, PostList},
                files => {ordered, FilesList},
                uploaded_files => UpFiles,
                fs_opts => FsOpts1
            },
            lists:foldl(fun add_startup_warning/2, Opts1, WarnList)
    end.

extract_boundary(CT) ->
    case re:run(CT, <<"boundary=([^;,\s]+)">>, [caseless, {capture, all_but_first, binary}]) of
        {match, [<<"\"", Rest/binary>>]} ->
            case byte_size(Rest) > 0 andalso binary:at(Rest, byte_size(Rest) - 1) =:= $" of
                true -> {ok, binary:part(Rest, 0, byte_size(Rest) - 1)};
                false -> invalid
            end;
        {match, [B]} ->
            {ok, B};
        _ ->
            missing
    end.

filter_multipart_parts([]) ->
    [];
filter_multipart_parts([_Preamble | Rest]) ->
    take_until_end_boundary(Rest).

take_until_end_boundary([]) ->
    [];
take_until_end_boundary([<<"--", _/binary>> | _]) ->
    [];
take_until_end_boundary([Part]) ->
    [{partial, clean_part(Part)}];
take_until_end_boundary([Part | Rest]) ->
    [clean_part(Part) | take_until_end_boundary(Rest)].

clean_part(Part) ->
    Trimmed =
        case Part of
            <<"\n", R/binary>> -> R;
            _ -> Part
        end,
    case byte_size(Trimmed) > 0 andalso binary:at(Trimmed, byte_size(Trimmed) - 1) =:= $\n of
        true -> binary:part(Trimmed, 0, byte_size(Trimmed) - 1);
        false -> Trimmed
    end.

process_multipart_part({partial, Part}, Acc, FileUploads, MaxFiles, UploadMax) ->
    process_multipart_part_inner(Part, true, Acc, FileUploads, MaxFiles, UploadMax);
process_multipart_part(Part, Acc, FileUploads, MaxFiles, UploadMax) ->
    process_multipart_part_inner(Part, false, Acc, FileUploads, MaxFiles, UploadMax).

process_multipart_part_inner(
    Part, IsPartial, {PAcc, FAcc, UpFiles, FsExtra, Warns, AIdx, FCnt, MaxFormSize}, FileUploads,
    MaxFiles, UploadMax
) ->
    case binary:split(Part, <<"\n\n">>) of
        [HdrBin, ValBin] ->
            Hdrs = parse_part_headers(HdrBin),
            CD = maps:get(<<"content-disposition">>, Hdrs, <<>>),
            NameOpt = extract_cd_param(<<"name">>, CD),
            FileOpt = extract_cd_param(<<"filename">>, CD),
            case {NameOpt, FileOpt} of
                {_, {ok, RawFileName}} ->
                    case FileUploads andalso FCnt < MaxFiles of
                        false ->
                            {PAcc, FAcc, UpFiles, FsExtra, Warns, AIdx, FCnt, MaxFormSize};
                        true ->
                            Size = byte_size(ValBin),
                            BaseName = win_basename(RawFileName),
                            Err =
                                if
                                    RawFileName =:= <<>> -> 4;
                                    IsPartial -> 3;
                                    Size > UploadMax -> 1;
                                    is_integer(MaxFormSize), Size > MaxFormSize -> 2;
                                    true -> 0
                                end,
                            TmpPath = <<"/tmp/php_upload_", (integer_to_binary(FCnt))/binary>>,
                            {EffTmp, EffSize, EffType, Up1, Fs1} =
                                case Err of
                                    0 ->
                                        CT0 = maps:get(<<"content-type">>, Hdrs, <<>>),
                                        CT1 = hd(binary:split(CT0, <<";">>)),
                                        {TmpPath, Size, string:trim(CT1),
                                            UpFiles#{TmpPath => true}, FsExtra#{TmpPath => ValBin}};
                                    _ ->
                                        {<<>>, 0, <<>>, UpFiles, FsExtra}
                                end,
                            Entry = {ordered, [
                                {<<"name">>, BaseName},
                                {<<"full_path">>, RawFileName},
                                {<<"type">>, EffType},
                                {<<"tmp_name">>, EffTmp},
                                {<<"error">>, Err},
                                {<<"size">>, EffSize}
                            ]},
                            NextFCnt =
                                case RawFileName of
                                    <<>> -> FCnt;
                                    _ -> FCnt + 1
                                end,
                            case NameOpt of
                                {ok, FieldName} ->
                                    {PAcc, put_multipart_file(FieldName, Entry, FAcc), Up1, Fs1,
                                        Warns, AIdx, NextFCnt, MaxFormSize};
                                error ->
                                    {PAcc, put_ordered(AIdx, Entry, FAcc), Up1, Fs1, Warns,
                                        AIdx + 1, NextFCnt, MaxFormSize}
                            end
                    end;
                {{ok, <<"MAX_FILE_SIZE">>}, error} ->
                    NewMax =
                        try binary_to_integer(string:trim(ValBin)) of
                            M -> M
                        catch
                            _:_ -> MaxFormSize
                        end,
                    {put_multipart_post(<<"MAX_FILE_SIZE">>, ValBin, PAcc), FAcc, UpFiles, FsExtra,
                        Warns, AIdx, FCnt, NewMax};
                {{ok, FieldName}, error} ->
                    {put_multipart_post(FieldName, ValBin, PAcc), FAcc, UpFiles, FsExtra, Warns,
                        AIdx, FCnt, MaxFormSize};
                {error, error} ->
                    W = <<"Warning: PHP Request Startup: File Upload Mime headers garbled in Unknown on line 0\n">>,
                    {PAcc, FAcc, UpFiles, FsExtra, Warns ++ [W], AIdx, FCnt, MaxFormSize}
            end;
        _ ->
            {PAcc, FAcc, UpFiles, FsExtra, Warns, AIdx, FCnt, MaxFormSize}
    end.

win_basename(Path) ->
    Parts = binary:split(Path, [<<"/">>, <<"\\">>], [global]),
    lists:last(Parts).

parse_part_headers(HdrBin) ->
    Unfolded = re:replace(HdrBin, <<"\n[ \t]+">>, <<" ">>, [global, {return, binary}]),
    Lines = binary:split(Unfolded, <<"\n">>, [global]),
    lists:foldl(
        fun(L, Acc) ->
            case binary:split(L, <<":">>) of
                [K, V] ->
                    KL = string:lowercase(string:trim(K)),
                    case maps:is_key(KL, Acc) of
                        true -> Acc;
                        false -> Acc#{KL => string:trim(V)}
                    end;
                _ ->
                    Acc
            end
        end,
        #{},
        Lines
    ).

extract_cd_param(Param, CD) ->
    Pattern = <<"(?:^|[;\\s])", Param/binary, "=(?:\"((?:\\\\.|[^\"])*)\"|'((?:\\\\.|[^'])*)'|([^;\\s]+))">>,
    case re:run(CD, Pattern, [caseless, {capture, all_but_first, binary}]) of
        {match, [DQ, <<>>, <<>>]} -> {ok, unescape_cd(DQ, $")};
        {match, [<<>>, SQ, <<>>]} -> {ok, unescape_cd(SQ, $')};
        {match, [<<>>, SQ]} -> {ok, unescape_cd(SQ, $')};
        {match, [<<>>, <<>>, UQ]} -> {ok, unescape_cd(UQ, none)};
        {match, [DQ]} -> {ok, unescape_cd(DQ, $")};
        nomatch -> error
    end.

unescape_cd(Bin, Quote) ->
    B1 = binary:replace(Bin, <<"\\\\">>, <<0>>, [global]),
    B2 =
        case Quote of
            $" -> binary:replace(B1, <<"\\\"">>, <<"\"">>, [global]);
            $' -> binary:replace(B1, <<"\\'">>, <<"'">>, [global]);
            none -> B1
        end,
    binary:replace(B2, <<0>>, <<"\\">>, [global]).

put_ordered(Key, Val, List) ->
    case lists:keymember(Key, 1, List) of
        true -> lists:keyreplace(Key, 1, List, {Key, Val});
        false -> List ++ [{Key, Val}]
    end.

get_ordered(Key, List, Default) ->
    case lists:keyfind(Key, 1, List) of
        {Key, Val} -> Val;
        false -> Default
    end.

put_multipart_post(Name, Val, List) ->
    case binary:split(Name, <<"[">>) of
        [Base, Rest] ->
            {ordered, Sub} = get_ordered(Base, List, {ordered, []}),
            KeyRaw = binary:part(Rest, 0, byte_size(Rest) - 1),
            Key =
                case KeyRaw of
                    <<>> -> length(Sub);
                    _ -> KeyRaw
                end,
            put_ordered(Base, {ordered, put_ordered(Key, Val, Sub)}, List);
        _ ->
            put_ordered(Name, Val, List)
    end.

put_multipart_file(Name, {ordered, EntryPairs} = Entry, List) ->
    case binary:split(Name, <<"[">>) of
        [Base, Rest] ->
            Len = byte_size(Rest),
            case Len > 0 andalso binary:at(Rest, Len - 1) =:= $] of
                false ->
                    List;
                true ->
                    KeyRaw = binary:part(Rest, 0, Len - 1),
                    case binary:match(KeyRaw, <<"[">>) of
                        {_, _} ->
                            List;
                        nomatch ->
                            DefaultSub = [
                                {<<"name">>, {ordered, []}},
                                {<<"full_path">>, {ordered, []}},
                                {<<"type">>, {ordered, []}},
                                {<<"tmp_name">>, {ordered, []}},
                                {<<"error">>, {ordered, []}},
                                {<<"size">>, {ordered, []}}
                            ],
                            {ordered, Sub} = get_ordered(Base, List, {ordered, DefaultSub}),
                            {ordered, NamePairs} = get_ordered(<<"name">>, Sub, {ordered, []}),
                            Key =
                                case KeyRaw of
                                    <<>> ->
                                        next_int_key_list(NamePairs);
                                    _ ->
                                        try binary_to_integer(KeyRaw) of
                                            I -> I
                                        catch
                                            _:_ -> KeyRaw
                                        end
                                end,
                            Updated = [
                                {Field,
                                    {ordered,
                                        put_ordered(
                                            Key, get_ordered(Field, EntryPairs, <<>>), FPairs
                                        )}}
                             || {Field, {ordered, FPairs}} <- Sub
                            ],
                            put_ordered(Base, {ordered, Updated}, List)
                    end
            end;
        _ ->
            put_ordered(Name, Entry, List)
    end.

next_int_key_list(Pairs) ->
    Keys = [K || {K, _} <- Pairs, is_integer(K)],
    case Keys of
        [] -> 0;
        _ -> lists:max(Keys) + 1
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
    Env0 = #{<<"TEST_PHP_EXECUTABLE">> => <<"/usr/bin/php">>},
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
                Env0,
                Lines
            ),
            Opts#{env => Env};
        error ->
            Opts#{env => Env0}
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
expectf_to_regex(<<"%0", Rest/binary>>, Acc) ->
    expectf_to_regex(Rest, <<Acc/binary, "\\x00">>);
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
                    <<"FILE">> -> Acc#{CurKey => iolist_to_binary([[L, "\n"] || L <- lists:reverse(Buf)])};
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
    trim_ascii_ws(Bin).

trim_ascii_ws(<<C, Rest/binary>>) when C =:= $\s; C =:= $\t; C =:= $\n; C =:= $\r ->
    trim_ascii_ws(Rest);
trim_ascii_ws(Bin) ->
    trim_ascii_ws_end(Bin).

trim_ascii_ws_end(<<>>) ->
    <<>>;
trim_ascii_ws_end(Bin) ->
    Last = byte_size(Bin) - 1,
    case binary:at(Bin, Last) of
        C when C =:= $\s; C =:= $\t; C =:= $\n; C =:= $\r ->
            trim_ascii_ws_end(binary:part(Bin, 0, Last));
        _ ->
            Bin
    end.
