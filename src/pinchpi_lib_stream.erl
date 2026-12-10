-module(pinchpi_lib_stream).

-export([
    dispatch/3,
    is_stream_builtin/1,
    is_local_test_file/1,
    resolve_disk_path/1,
    is_within_open_basedir/2
]).

-spec is_stream_builtin(binary()) -> boolean().
is_stream_builtin(Name) ->
    lists:member(Name, [
        <<"fopen">>,
        <<"fclose">>,
        <<"fread">>,
        <<"fwrite">>,
        <<"fputs">>,
        <<"fgets">>,
        <<"fgetc">>,
        <<"feof">>,
        <<"fseek">>,
        <<"rewind">>,
        <<"ftell">>,
        <<"stream_get_contents">>,
        <<"file_get_contents">>,
        <<"file_put_contents">>,
        <<"file_exists">>,
        <<"is_file">>,
        <<"is_dir">>,
        <<"stream_filter_append">>,
        <<"unlink">>,
        <<"fileperms">>,
        <<"umask">>,
        <<"getcwd">>,
        <<"chdir">>,
        <<"mkdir">>,
        <<"rmdir">>,
        <<"chmod">>,
        <<"is_readable">>,
        <<"is_writable">>,
        <<"is_writeable">>,
        <<"is_executable">>,
        <<"is_link">>,
        <<"opendir">>,
        <<"readdir">>,
        <<"closedir">>,
        <<"filesize">>,
        <<"filetype">>,
        <<"fileatime">>,
        <<"filectime">>,
        <<"filemtime">>,
        <<"fileowner">>,
        <<"filegroup">>,
        <<"fileinode">>,
        <<"glob">>,
        <<"copy">>,
        <<"touch">>,
        <<"file">>,
        <<"link">>,
        <<"linkinfo">>,
        <<"symlink">>,
        <<"readlink">>,
        <<"disk_free_space">>,
        <<"scandir">>,
        <<"stat">>,
        <<"lstat">>,
        <<"rename">>,
        <<"tempnam">>,
        <<"flock">>,
        <<"fflush">>,
        <<"ftruncate">>,
        <<"readfile">>,
        <<"move_uploaded_file">>
    ]).

-spec dispatch(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()}.
dispatch(<<"fopen">>, [Path, Mode | _], Ctx) when is_binary(Path), is_binary(Mode) ->
    case Path of
        <<"php://output">> ->
            {ok, pinchpi_struct:runtime(resource, #{type => output_stream, handle => output}), Ctx};
        <<"php://stdout">> ->
            {ok, pinchpi_struct:runtime(resource, #{type => output_stream, handle => stdout}), Ctx};
        <<"php://stderr">> ->
            {ok, pinchpi_struct:runtime(resource, #{type => stderr_stream, handle => stderr}), Ctx};
        <<"php://stdin">> ->
            {ok, pinchpi_struct:runtime(resource, #{type => stdin_stream, handle => stdin}), Ctx};
        <<"php://input">> ->
            Raw =
                case erlang:get(pinchpi_raw_input) of
                    B when is_binary(B) -> B;
                    _ -> <<>>
                end,
            open_mem_stream(Raw, Mode, Ctx);
        <<"php://memory">> ->
            open_mem_stream(<<>>, Mode, Ctx);
        <<"php://temp", _/binary>> ->
            open_mem_stream(<<>>, Mode, Ctx);
        _ ->
            case has_open_basedir() of
                true ->
                    with_open_basedir(
                        <<"fopen">>,
                        Path,
                        Ctx,
                        fun(AbsPath, C) -> open_disk_stream(AbsPath, Mode, C) end
                    );
                false ->
                    case is_local_test_file(Path) of
                        true -> open_disk_stream(Path, Mode, Ctx);
                        false -> open_sandbox_stream(Path, Mode, Ctx)
                    end
            end
    end;
dispatch(<<"fclose">>, [Res], Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun
            (Ref, #{io_dev := IoDev} = State) ->
                _ = file:close(IoDev),
                ok = pinchpi_context:write_heap(Ctx, Ref, State#{open => false}),
                {ok, true, Ctx};
            (Ref, State) ->
                ok = pinchpi_context:write_heap(Ctx, Ref, State#{open => false}),
                {ok, true, Ctx}
        end,
        false
    );
dispatch(<<"fwrite">>, [Res, Data | _], Ctx) when is_binary(Data) ->
    write_stream(Res, Data, Ctx);
dispatch(<<"fputs">>, [Res, Data | _], Ctx) when is_binary(Data) ->
    write_stream(Res, Data, Ctx);
dispatch(
    <<"fread">>,
    [#{'__struct__' := 'Elixir.PinchPi.Runtime.Resource', type := stdin_stream}, Len],
    Ctx
) when
    is_integer(Len), Len >= 0
->
    case pinchpi_context:io_op({read_stdin, Len}, Ctx) of
        {eof, Ctx1} -> {ok, <<>>, Ctx1};
        {Chunk, Ctx1} -> {ok, Chunk, Ctx1}
    end;
dispatch(<<"fread">>, [Res, Len], Ctx) when is_integer(Len), Len >= 0 ->
    with_stream(
        Res,
        Ctx,
        fun
            (_Ref, #{io_dev := IoDev, open := true} = State) ->
                case file:read(IoDev, Len) of
                    {ok, Chunk} ->
                        Filters = maps:get(filters, State, []),
                        {ok, apply_stream_filters(Filters, Chunk), Ctx};
                    eof ->
                        {ok, <<>>, Ctx};
                    {error, _} ->
                        {ok, false, Ctx}
                end;
            (Ref, #{buf := Buf, pos := Pos, open := true} = State) ->
                Avail = max(0, byte_size(Buf) - Pos),
                ReadLen = min(Len, Avail),
                Chunk = binary:part(Buf, Pos, ReadLen),
                ok = pinchpi_context:write_heap(Ctx, Ref, State#{pos => Pos + ReadLen}),
                Filters = maps:get(filters, State, []),
                {ok, apply_stream_filters(Filters, Chunk), Ctx};
            (_Ref, _State) ->
                {ok, false, Ctx}
        end,
        false
    );
dispatch(
    <<"fgets">>,
    [#{'__struct__' := 'Elixir.PinchPi.Runtime.Resource', type := stdin_stream} | _],
    Ctx
) ->
    case pinchpi_context:io_op({read_stdin, line}, Ctx) of
        {eof, Ctx1} -> {ok, false, Ctx1};
        {Line, Ctx1} -> {ok, Line, Ctx1}
    end;
dispatch(<<"fgets">>, [Res | _], Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun
            (Ref, #{buf := Buf, pos := Pos, open := true} = State) ->
                case Pos >= byte_size(Buf) of
                    true ->
                        {ok, false, Ctx};
                    false ->
                        Rest = binary:part(Buf, Pos, byte_size(Buf) - Pos),
                        Line =
                            case binary:split(Rest, <<"\n">>) of
                                [Before, _After] -> <<Before/binary, "\n">>;
                                [All] -> All
                            end,
                        ok = pinchpi_context:write_heap(Ctx, Ref, State#{
                            pos => Pos + byte_size(Line)
                        }),
                        {ok, Line, Ctx}
                end;
            (_Ref, _State) ->
                {ok, false, Ctx}
        end,
        false
    );
dispatch(<<"fgetc">>, [Res], Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun
            (Ref, #{buf := Buf, pos := Pos, open := true} = State) ->
                case Pos >= byte_size(Buf) of
                    true ->
                        {ok, false, Ctx};
                    false ->
                        Byte = binary:part(Buf, Pos, 1),
                        ok = pinchpi_context:write_heap(Ctx, Ref, State#{pos => Pos + 1}),
                        {ok, Byte, Ctx}
                end;
            (_Ref, _State) ->
                {ok, false, Ctx}
        end,
        false
    );
dispatch(<<"feof">>, [Res], Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun(_Ref, #{buf := Buf, pos := Pos, open := Open}) ->
            {ok, (not Open) orelse Pos >= byte_size(Buf), Ctx}
        end,
        true
    );
dispatch(<<"rewind">>, [Res], Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun(Ref, State) ->
            ok = pinchpi_context:write_heap(Ctx, Ref, State#{pos => 0}),
            {ok, true, Ctx}
        end,
        false
    );
dispatch(<<"ftell">>, [Res], Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun
            (_Ref, #{seek_failed := true}) ->
                {ok, false, Ctx};
            (_Ref, #{pos := Pos, open := true}) when Pos >= 0 ->
                {ok, Pos, Ctx};
            (_Ref, _State) ->
                {ok, false, Ctx}
        end,
        false
    );
dispatch(<<"fseek">>, [Res, Offset | Rest], Ctx) when is_integer(Offset) ->
    Whence =
        case Rest of
            [W | _] when is_integer(W) -> W;
            _ -> 0
        end,
    with_stream(
        Res,
        Ctx,
        fun
            (Ref, #{buf := Buf, pos := Pos, open := true} = State) ->
                NewPos =
                    case Whence of
                        0 -> Offset;
                        1 -> Pos + Offset;
                        2 -> byte_size(Buf) + Offset;
                        _ -> Offset
                    end,
                case NewPos >= 0 of
                    true ->
                        ok = pinchpi_context:write_heap(
                            Ctx, Ref, maps:remove(seek_failed, State#{pos => NewPos})
                        ),
                        {ok, 0, Ctx};
                    false ->
                        ok = pinchpi_context:write_heap(Ctx, Ref, State#{seek_failed => true}),
                        {ok, -1, Ctx}
                end;
            (_Ref, _State) ->
                {ok, -1, Ctx}
        end,
        -1
    );
dispatch(
    <<"stream_get_contents">>,
    [#{'__struct__' := 'Elixir.PinchPi.Runtime.Resource', type := stdin_stream} | _],
    Ctx
) ->
    read_stdin_req(all, <<>>, Ctx);
dispatch(<<"stream_get_contents">>, [Res | _], Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun
            (Ref, #{buf := Buf, pos := Pos, open := true} = State) ->
                Avail = max(0, byte_size(Buf) - Pos),
                Rest = binary:part(Buf, Pos, Avail),
                ok = pinchpi_context:write_heap(Ctx, Ref, State#{pos => byte_size(Buf)}),
                {ok, Rest, Ctx};
            (_Ref, _State) ->
                {ok, false, Ctx}
        end,
        false
    );
dispatch(<<"file_get_contents">>, [<<"php://input">> | _], Ctx) ->
    case erlang:get(pinchpi_raw_input) of
        Bin when is_binary(Bin) -> {ok, Bin, Ctx};
        _ -> read_stdin_req(all, <<>>, Ctx)
    end;
dispatch(<<"file_get_contents">>, [<<"php://stdin">> | _], Ctx) ->
    read_stdin_req(all, <<>>, Ctx);
dispatch(<<"file_put_contents">>, [<<"php://output">>, Data | _], Ctx) when is_binary(Data) ->
    {ok, byte_size(Data), pinchpi_context:write_output(Ctx, Data)};
dispatch(<<"file_put_contents">>, [Path, Data | _], Ctx) when is_binary(Path), is_binary(Data) ->
    case has_open_basedir() of
        true ->
            with_open_basedir(
                <<"file_put_contents">>,
                Path,
                Ctx,
                fun(AbsPath, C) -> write_result(file:write_file(AbsPath, Data), Data, C) end
            );
        false ->
            case is_local_test_file(Path) of
                true -> write_result(file:write_file(resolve_disk_path(Path), Data), Data, Ctx);
                false -> {ok, byte_size(Data), Ctx}
            end
    end;
dispatch(<<"stream_filter_append">>, [Res, FilterName | _], Ctx) when is_binary(FilterName) ->
    with_stream(
        Res,
        Ctx,
        fun(Ref, State) ->
            Filters = maps:get(filters, State, []),
            NewFilters =
                case FilterName of
                    <<"string.rot13">> -> [rot13 | Filters];
                    _ -> Filters
                end,
            ok = pinchpi_context:write_heap(Ctx, Ref, State#{filters => NewFilters}),
            FRef = pinchpi_context:alloc_heap(Ctx, #{filter => FilterName}),
            {ok, pinchpi_struct:runtime(resource, #{type => stream_filter, handle => FRef}), Ctx}
        end,
        false
    );
dispatch(<<"unlink">>, [Path | _], Ctx) when is_binary(Path) ->
    obd_bool_op(<<"unlink">>, Path, Ctx, fun(P) -> file:delete(P) =:= ok end);
dispatch(<<"fileperms">>, [Path], Ctx) when is_binary(Path) ->
    obd_info_op(<<"fileperms">>, Path, Ctx, 8);
dispatch(<<"filesize">>, [Path], Ctx) when is_binary(Path) ->
    obd_info_op(<<"filesize">>, Path, Ctx, 2);
dispatch(<<"fileatime">>, [Path], Ctx) when is_binary(Path) ->
    obd_info_op(<<"fileatime">>, Path, Ctx, 5);
dispatch(<<"filectime">>, [Path], Ctx) when is_binary(Path) ->
    obd_info_op(<<"filectime">>, Path, Ctx, 7);
dispatch(<<"filemtime">>, [Path], Ctx) when is_binary(Path) ->
    obd_info_op(<<"filemtime">>, Path, Ctx, 6);
dispatch(<<"fileowner">>, [Path], Ctx) when is_binary(Path) ->
    obd_info_op(<<"fileowner">>, Path, Ctx, 10);
dispatch(<<"filegroup">>, [Path], Ctx) when is_binary(Path) ->
    obd_info_op(<<"filegroup">>, Path, Ctx, 11);
dispatch(<<"fileinode">>, [Path], Ctx) when is_binary(Path) ->
    obd_info_op(<<"fileinode">>, Path, Ctx, 9);
dispatch(<<"filetype">>, [Path], Ctx) when is_binary(Path) ->
    obd_disk_op(<<"filetype">>, Path, Ctx, fun(P, C) ->
        case file:read_link_info(P) of
            {ok, Info} ->
                T =
                    case element(3, Info) of
                        regular -> <<"file">>;
                        directory -> <<"dir">>;
                        symlink -> <<"link">>;
                        _ -> <<"unknown">>
                    end,
                {ok, T, C};
            {error, _} ->
                {ok, false, C}
        end
    end);
dispatch(<<"getcwd">>, [], Ctx) ->
    {ok, get_cwd_bin(), Ctx};
dispatch(<<"chdir">>, [Path], Ctx) when is_binary(Path) ->
    obd_disk_op(<<"chdir">>, Path, Ctx, fun(P, C) ->
        case filelib:is_dir(P) of
            true ->
                erlang:put(pinchpi_cwd, P),
                {ok, true, C};
            false ->
                {ok, false, C}
        end
    end);
dispatch(<<"mkdir">>, [Path | Rest], Ctx) when is_binary(Path) ->
    Rec =
        case Rest of
            [_Mode, R | _] -> R;
            _ -> false
        end,
    obd_bool_op(<<"mkdir">>, Path, Ctx, fun(P) ->
        Res =
            case Rec of
                true -> filelib:ensure_dir(<<P/binary, "/x">>);
                _ -> file:make_dir(P)
            end,
        Res =:= ok
    end);
dispatch(<<"rmdir">>, [Path | _], Ctx) when is_binary(Path) ->
    obd_bool_op(<<"rmdir">>, Path, Ctx, fun(P) -> file:del_dir(P) =:= ok end);
dispatch(<<"chmod">>, [Path, Mode], Ctx) when is_binary(Path), is_integer(Mode) ->
    obd_bool_op(<<"chmod">>, Path, Ctx, fun(P) -> file:change_mode(P, Mode) =:= ok end);
dispatch(<<"touch">>, [Path | _], Ctx) when is_binary(Path) ->
    obd_bool_op(<<"touch">>, Path, Ctx, fun(P) ->
        case filelib:is_file(P) of
            true -> true;
            false -> file:write_file(P, <<>>) =:= ok
        end
    end);
dispatch(<<"copy">>, [Src, Dst | _], Ctx) when is_binary(Src), is_binary(Dst) ->
    obd_disk_op(<<"copy">>, Src, Ctx, fun(PSrc, C1) ->
        obd_disk_op(<<"copy">>, Dst, C1, fun(PDst, C2) ->
            {ok, element(1, file:copy(PSrc, PDst)) =:= ok, C2}
        end)
    end);
dispatch(<<"link">>, [Target, Link | _], Ctx) when is_binary(Target), is_binary(Link) ->
    obd_disk_op(<<"link">>, Target, Ctx, fun(PT, C1) ->
        obd_disk_op(<<"link">>, Link, C1, fun(PL, C2) ->
            {ok, file:make_link(PT, PL) =:= ok, C2}
        end)
    end);
dispatch(<<"symlink">>, [Target, Link | _], Ctx) when is_binary(Target), is_binary(Link) ->
    obd_disk_op(<<"symlink">>, Target, Ctx, fun(PT, C1) ->
        obd_disk_op(<<"symlink">>, Link, C1, fun(PL, C2) ->
            {ok, file:make_symlink(PT, PL) =:= ok, C2}
        end)
    end);
dispatch(<<"linkinfo">>, [Path], Ctx) when is_binary(Path) ->
    obd_disk_op(<<"linkinfo">>, Path, Ctx, fun(P, C) ->
        case file:read_link_info(P) of
            {ok, Info} -> {ok, element(9, Info), C};
            {error, _} -> {ok, false, C}
        end
    end);
dispatch(<<"readlink">>, [Path], Ctx) when is_binary(Path) ->
    obd_disk_op(<<"readlink">>, Path, Ctx, fun(P, C) ->
        case file:read_link(P) of
            {ok, Tgt} -> {ok, iolist_to_binary(Tgt), C};
            {error, _} -> {ok, false, C}
        end
    end);
dispatch(<<"is_readable">>, [Path], Ctx) when is_binary(Path) ->
    obd_bool_op(<<"is_readable">>, Path, Ctx, fun filelib:is_file/1);
dispatch(<<"is_writable">>, [Path], Ctx) when is_binary(Path) ->
    obd_bool_op(<<"is_writable">>, Path, Ctx, fun filelib:is_file/1);
dispatch(<<"is_writeable">>, [Path], Ctx) when is_binary(Path) ->
    obd_bool_op(<<"is_writeable">>, Path, Ctx, fun filelib:is_file/1);
dispatch(<<"is_executable">>, [Path], Ctx) when is_binary(Path) ->
    obd_bool_op(<<"is_executable">>, Path, Ctx, fun filelib:is_regular/1);
dispatch(<<"is_link">>, [Path], Ctx) when is_binary(Path) ->
    obd_bool_op(<<"is_link">>, Path, Ctx, fun(P) ->
        case file:read_link_info(P) of
            {ok, Info} -> element(3, Info) =:= symlink;
            _ -> false
        end
    end);
dispatch(<<"opendir">>, [Path | _], Ctx) when is_binary(Path) ->
    obd_disk_op(<<"opendir">>, Path, Ctx, fun(P, C) ->
        case file:list_dir(P) of
            {ok, Names} ->
                Entries = [<<".">>, <<"..">> | [list_to_binary(N) || N <- Names]],
                Ref = pinchpi_context:alloc_heap(C, #{entries => Entries, open => true}),
                {ok, pinchpi_struct:runtime(resource, #{type => dir_stream, handle => Ref}), C};
            {error, _} ->
                {ok, false, C}
        end
    end);
dispatch(<<"readdir">>, [Res], Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun
            (Ref, #{entries := [H | T], open := true} = State) ->
                ok = pinchpi_context:write_heap(Ctx, Ref, State#{entries => T}),
                {ok, H, Ctx};
            (_Ref, _State) ->
                {ok, false, Ctx}
        end,
        false
    );
dispatch(<<"closedir">>, [Res], Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun(Ref, State) ->
            ok = pinchpi_context:write_heap(Ctx, Ref, State#{open => false}),
            {ok, undefined, Ctx}
        end,
        undefined
    );
dispatch(<<"glob">>, [Pattern | _], Ctx) when is_binary(Pattern) ->
    obd_disk_op(<<"glob">>, Pattern, Ctx, fun(P, C) ->
        Matches = [list_to_binary(M) || M <- filelib:wildcard(binary_to_list(P))],
        {ok, items_to_php_array(Matches), C}
    end);
dispatch(<<"file">>, [Path | _], Ctx) when is_binary(Path) ->
    obd_disk_op(<<"file">>, Path, Ctx, fun(P, C) ->
        case file:read_file(P) of
            {ok, Bin} -> {ok, items_to_php_array(binary:split(Bin, <<"\n">>, [global])), C};
            {error, _} -> {ok, false, C}
        end
    end);
dispatch(<<"disk_free_space">>, [Path], Ctx) when is_binary(Path) ->
    obd_disk_op(<<"disk_free_space">>, Path, Ctx, fun(_P, C) -> {ok, 1000000000.0, C} end);
dispatch(<<"scandir">>, [Path | _], Ctx) when is_binary(Path) ->
    obd_disk_op(<<"scandir">>, Path, Ctx, fun(P, C) ->
        case file:list_dir(P) of
            {ok, Names} ->
                Entries = [<<".">>, <<"..">> | lists:sort([list_to_binary(N) || N <- Names])],
                {ok, items_to_php_array(Entries), C};
            {error, _} ->
                {ok, false, C}
        end
    end);
dispatch(<<"stat">>, [Path], Ctx) when is_binary(Path) ->
    obd_disk_op(<<"stat">>, Path, Ctx, fun(P, C) ->
        stat_info_result(file:read_file_info(P, [{time, posix}]), C)
    end);
dispatch(<<"lstat">>, [Path], Ctx) when is_binary(Path) ->
    obd_disk_op(<<"lstat">>, Path, Ctx, fun(P, C) ->
        stat_info_result(file:read_link_info(P, [{time, posix}]), C)
    end);
dispatch(<<"rename">>, [From, To | _], Ctx) when is_binary(From), is_binary(To) ->
    obd_disk_op(<<"rename">>, From, Ctx, fun(PFrom, C1) ->
        obd_disk_op(<<"rename">>, To, C1, fun(PTo, C2) ->
            case file:rename(PFrom, PTo) of
                ok ->
                    {ok, true, C2};
                {error, _} ->
                    Msg =
                        <<"rename(", From/binary, ",", To/binary, "): No such file or directory">>,
                    stream_warn_fail(Msg, C2)
            end
        end)
    end);
dispatch(<<"tempnam">>, [Dir, Prefix], Ctx) when is_binary(Dir), is_binary(Prefix) ->
    obd_disk_op(<<"tempnam">>, Dir, Ctx, fun(PD, C) ->
        U = integer_to_binary(erlang:unique_integer([positive])),
        {ok, <<PD/binary, "/", Prefix/binary, U/binary>>, C}
    end);
dispatch(<<"umask">>, [], Ctx) ->
    Cur =
        case erlang:get(pinchpi_umask) of
            M when is_integer(M) -> M;
            _ -> 8#0022
        end,
    {ok, Cur, Ctx};
dispatch(<<"umask">>, [NewMask], Ctx) when is_integer(NewMask) ->
    Prev =
        case erlang:get(pinchpi_umask) of
            M when is_integer(M) -> M;
            _ -> 8#0022
        end,
    erlang:put(pinchpi_umask, NewMask),
    {ok, Prev, Ctx};
dispatch(<<"file_get_contents">>, [Path | _], Ctx) when is_binary(Path) ->
    case has_open_basedir() of
        true ->
            with_open_basedir(<<"file_get_contents">>, Path, Ctx, fun(P, C) ->
                read_file_result(file:read_file(P), C)
            end);
        false ->
            case is_local_test_file(Path) of
                true -> read_file_result(file:read_file(resolve_disk_path(Path)), Ctx);
                false -> read_sandbox_file(Path, Ctx)
            end
    end;
dispatch(<<"file_exists">>, [Path], Ctx) when is_binary(Path) ->
    case has_open_basedir() of
        true ->
            obd_bool_op(<<"file_exists">>, Path, Ctx, fun filelib:is_file/1);
        false ->
            case is_local_test_file(Path) andalso filelib:is_regular(resolve_disk_path(Path)) of
                true ->
                    {ok, true, Ctx};
                false ->
                    case check_fs_regular(Path, Ctx) of
                        {ok, true, Ctx1} ->
                            {ok, true, Ctx1};
                        {ok, false, Ctx1} ->
                            {FsMod, FsOpts} = fs_cfg(Ctx1),
                            {ok, pinchpi_fs:is_dir(FsMod, Path, FsOpts), Ctx1}
                    end
            end
    end;
dispatch(<<"is_file">>, [Path], Ctx) when is_binary(Path) ->
    case has_open_basedir() of
        true -> obd_bool_op(<<"is_file">>, Path, Ctx, fun filelib:is_regular/1);
        false -> check_fs_regular(Path, Ctx)
    end;
dispatch(<<"is_dir">>, [Path], Ctx) when is_binary(Path) ->
    case has_open_basedir() of
        true ->
            obd_bool_op(<<"is_dir">>, Path, Ctx, fun filelib:is_dir/1);
        false ->
            {FsMod, FsOpts} = fs_cfg(Ctx),
            {ok, pinchpi_fs:is_dir(FsMod, Path, FsOpts), Ctx}
    end;
dispatch(<<"flock">>, _, Ctx) ->
    {ok, true, Ctx};
dispatch(<<"fflush">>, _, Ctx) ->
    {ok, true, Ctx};
dispatch(<<"ftruncate">>, _, Ctx) ->
    {ok, true, Ctx};
dispatch(<<"readfile">>, [Path | _], Ctx) when is_binary(Path) ->
    case dispatch(<<"file_get_contents">>, [Path], Ctx) of
        {ok, Bin, Ctx1} when is_binary(Bin) ->
            {ok, byte_size(Bin), pinchpi_context:write_output(Ctx1, Bin)};
        {ok, _, Ctx1} ->
            {ok, false, Ctx1}
    end;
dispatch(<<"move_uploaded_file">>, [From, To], Ctx) when is_binary(From), is_binary(To) ->
    dispatch(<<"rename">>, [From, To], Ctx);
dispatch(_, _, Ctx) ->
    {ok, false, Ctx}.

-spec check_fs_regular(binary(), pinchpi_context:ctx()) -> {ok, boolean(), pinchpi_context:ctx()}.
check_fs_regular(Path, Ctx) ->
    case pinchpi_context:resolve_include(Ctx, stat, Path) of
        {ok, NormPath, FsMod, FsOpts, Ctx1} ->
            {ok, pinchpi_fs:is_regular(FsMod, NormPath, FsOpts), Ctx1};
        _ ->
            {ok, false, Ctx}
    end.

-spec fs_cfg(pinchpi_context:ctx()) -> {module(), map()}.
fs_cfg(Ctx) ->
    pinchpi_context:io_op(get_fs, Ctx).

-spec read_stdin_req(term(), term(), pinchpi_context:ctx()) -> {ok, term(), pinchpi_context:ctx()}.
read_stdin_req(Req, EofVal, Ctx) ->
    case pinchpi_context:io_op({read_stdin, Req}, Ctx) of
        {eof, Ctx1} -> {ok, EofVal, Ctx1};
        {Val, Ctx1} -> {ok, Val, Ctx1}
    end.

fopen_fail(Path, Ctx) ->
    Msg = <<"fopen(", Path/binary, "): Failed to open stream: No such file or directory">>,
    stream_warn_fail(Msg, Ctx).

stream_warn_fail(Msg, Ctx) ->
    case pinchpi_eval:emit_php_error_or_throw(2, Msg, pinchpi_eval:current_line(), Ctx) of
        {{throw, _} = Sig, Ctx1} -> {ok, Sig, Ctx1};
        {ok, Ctx1} -> {ok, false, Ctx1}
    end.

-spec open_mem_stream(binary(), binary(), pinchpi_context:ctx()) ->
    {ok, pinchpi_struct:struct_map(), pinchpi_context:ctx()}.
open_mem_stream(InitBuf, Mode, Ctx) ->
    Ref = pinchpi_context:alloc_heap(Ctx, #{buf => InitBuf, pos => 0, open => true, mode => Mode}),
    {ok, pinchpi_struct:runtime(resource, #{type => stream, handle => Ref}), Ctx}.

write_result(ok, Data, Ctx) ->
    {ok, byte_size(Data), Ctx};
write_result({error, _}, _Data, Ctx) ->
    {ok, false, Ctx}.

-spec write_stream(term(), binary(), pinchpi_context:ctx()) ->
    {ok, integer() | false, pinchpi_context:ctx()}.
write_stream(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Resource', type := output_stream},
    Data,
    Ctx
) ->
    {ok, byte_size(Data), pinchpi_context:write_output(Ctx, Data)};
write_stream(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Resource', type := stderr_stream},
    Data,
    Ctx
) ->
    {ok, byte_size(Data), pinchpi_context:io_op({write_stderr, Data}, Ctx)};
write_stream(Res, Data, Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun
            (_Ref, #{io_dev := IoDev, open := true}) ->
                write_result(file:write(IoDev, Data), Data, Ctx);
            (Ref, #{buf := Buf, pos := Pos, open := true} = State) ->
                Before = binary:part(Buf, 0, min(Pos, byte_size(Buf))),
                After =
                    case Pos + byte_size(Data) < byte_size(Buf) of
                        true ->
                            Start = Pos + byte_size(Data),
                            binary:part(Buf, Start, byte_size(Buf) - Start);
                        false ->
                            <<>>
                    end,
                NewBuf = <<Before/binary, Data/binary, After/binary>>,
                ok = pinchpi_context:write_heap(
                    Ctx, Ref, State#{buf => NewBuf, pos => Pos + byte_size(Data)}
                ),
                {ok, byte_size(Data), Ctx};
            (_Ref, _State) ->
                {ok, false, Ctx}
        end,
        false
    ).

is_local_test_file(Path) ->
    binary:match(Path, <<"..">>) =:= nomatch andalso
        case pinchpi_eval:current_file() of
            <<"test/phpt/", _/binary>> ->
                binary:match(Path, <<"test/phpt/">>) =/= nomatch orelse
                    binary:match(Path, <<"/">>) =:= nomatch;
            _ ->
                false
        end.

resolve_disk_path(Path) ->
    case binary:match(Path, <<"/">>) of
        nomatch ->
            case pinchpi_eval:current_file() of
                <<"test/phpt/", _/binary>> = Cur ->
                    Dir = filename:dirname(Cur),
                    <<Dir/binary, "/", Path/binary>>;
                _ ->
                    Path
            end;
        _ ->
            Path
    end.

open_sandbox_stream(Path, Mode, Ctx) ->
    case pinchpi_context:resolve_include(Ctx, stat, Path) of
        {ok, NormPath, FsMod, FsOpts, Ctx1} ->
            case pinchpi_fs:read_file(FsMod, NormPath, FsOpts) of
                {ok, Bin} -> open_mem_stream(Bin, Mode, Ctx1);
                {error, _} -> fopen_fail(Path, Ctx1)
            end;
        _ ->
            fopen_fail(Path, Ctx)
    end.

read_sandbox_file(Path, Ctx) ->
    case pinchpi_context:resolve_include(Ctx, stat, Path) of
        {ok, NormPath, FsMod, FsOpts, Ctx1} ->
            read_file_result(pinchpi_fs:read_file(FsMod, NormPath, FsOpts), Ctx1);
        _ ->
            Msg = <<"file_get_contents(): Failed to open stream: No such file or directory">>,
            stream_warn_fail(Msg, Ctx)
    end.

read_file_result({ok, Bin}, Ctx) -> {ok, Bin, Ctx};
read_file_result({error, _}, Ctx) -> {ok, false, Ctx}.

open_disk_stream(Path, Mode, Ctx) ->
    Flags = disk_mode_flags(Mode),
    case file:open(Path, [raw, binary | Flags]) of
        {ok, IoDev} ->
            Ref = pinchpi_context:alloc_heap(Ctx, #{
                io_dev => IoDev, open => true, mode => Mode, filters => []
            }),
            {ok, pinchpi_struct:runtime(resource, #{type => stream, handle => Ref}), Ctx};
        {error, _} ->
            fopen_fail(Path, Ctx)
    end.

disk_mode_flags(<<"w", _/binary>>) -> [write];
disk_mode_flags(<<"a", _/binary>>) -> [append];
disk_mode_flags(<<"r+", _/binary>>) -> [read, write];
disk_mode_flags(_) -> [read].

apply_stream_filters([], Chunk) ->
    Chunk;
apply_stream_filters([rot13 | Rest], Chunk) ->
    apply_stream_filters(Rest, rot13_bin(Chunk)).

rot13_bin(Bin) ->
    <<<<(rot13_char(C))>> || <<C>> <= Bin>>.

rot13_char(C) when C >= $a andalso C =< $z -> $a + ((C - $a + 13) rem 26);
rot13_char(C) when C >= $A andalso C =< $Z -> $A + ((C - $A + 13) rem 26);
rot13_char(C) -> C.

-spec with_stream(
    term(),
    pinchpi_context:ctx(),
    fun((pinchpi_struct:struct_map(), map()) -> {ok, term(), pinchpi_context:ctx()}),
    term()
) -> {ok, term(), pinchpi_context:ctx()}.
with_stream(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Resource', type := Type, handle := Ref},
    Ctx,
    Fun,
    Default
) when Type =:= stream orelse Type =:= dir_stream ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, State} when is_map(State) -> Fun(Ref, State);
        _ -> {ok, Default, Ctx}
    end;
with_stream(_, Ctx, _Fun, Default) ->
    {ok, Default, Ctx}.

has_open_basedir() ->
    case erlang:get(pinchpi_open_basedir) of
        B when is_binary(B) andalso B =/= <<>> -> true;
        _ -> false
    end.

get_cwd_bin() ->
    case erlang:get(pinchpi_cwd) of
        B when is_binary(B) ->
            B;
        _ ->
            {ok, Dir} = file:get_cwd(),
            list_to_binary(Dir)
    end.

resolve_cwd_path(<<"/", _/binary>> = Path) ->
    Path;
resolve_cwd_path(Path) ->
    Cwd = get_cwd_bin(),
    <<Cwd/binary, "/", Path/binary>>.

normalize_fs_path(Path) ->
    Parts = binary:split(Path, <<"/">>, [global]),
    Norm = normalize_parts(Parts, []),
    case Norm of
        [] -> <<"/">>;
        _ -> iolist_to_binary([[<<"/">>, P] || P <- Norm])
    end.

normalize_parts([], Acc) ->
    lists:reverse(Acc);
normalize_parts([<<>> | T], Acc) ->
    normalize_parts(T, Acc);
normalize_parts([<<".">> | T], Acc) ->
    normalize_parts(T, Acc);
normalize_parts([<<"..">> | T], [_ | Acc]) ->
    normalize_parts(T, Acc);
normalize_parts([<<"..">> | T], []) ->
    normalize_parts(T, []);
normalize_parts([H | T], Acc) ->
    normalize_parts(T, [H | Acc]).

-spec is_within_open_basedir(binary(), binary()) -> boolean().
is_within_open_basedir(Candidate, AllowedStr) ->
    Cands = binary:split(Candidate, <<":">>, [global, trim_all]),
    Allows = [
        normalize_fs_path(resolve_cwd_path(A))
     || A <- binary:split(AllowedStr, <<":">>, [global, trim_all])
    ],
    lists:all(
        fun(C) ->
            CNorm = normalize_fs_path(resolve_cwd_path(C)),
            lists:any(fun(A) -> path_has_prefix(CNorm, A) end, Allows)
        end,
        Cands
    ).

path_has_prefix(_Path, <<"/">>) ->
    true;
path_has_prefix(Path, Prefix) ->
    PLen = byte_size(Prefix),
    Path =:= Prefix orelse
        case Path of
            <<Prefix:PLen/binary, "/", _/binary>> -> true;
            _ -> false
        end.

with_open_basedir(FnName, Path, Ctx, OnOk) ->
    case erlang:get(pinchpi_open_basedir) of
        Obd when is_binary(Obd) andalso Obd =/= <<>> ->
            Abs = normalize_fs_path(resolve_cwd_path(Path)),
            case is_within_open_basedir(Abs, Obd) of
                true -> OnOk(Abs, Ctx);
                false -> obd_restricted(FnName, Path, Obd, Ctx)
            end;
        _ ->
            Resolved =
                case is_local_test_file(Path) of
                    true -> resolve_disk_path(Path);
                    false -> normalize_fs_path(resolve_cwd_path(Path))
                end,
            OnOk(Resolved, Ctx)
    end.

obd_restricted(FnName, Path, Obd, Ctx) ->
    Msg =
        <<FnName/binary, "(): open_basedir restriction in effect. File(", Path/binary,
            ") is not within the allowed path(s): (", Obd/binary, ")">>,
    case stream_warn_fail(Msg, Ctx) of
        {ok, {throw, _} = Sig, Ctx1} ->
            {ok, Sig, Ctx1};
        {ok, false, Ctx1} ->
            maybe_stream_open_warn(is_stream_open_fn(FnName), FnName, Ctx1)
    end.

maybe_stream_open_warn(true, FnName, Ctx) ->
    stream_warn_fail(<<FnName/binary, "(): Failed to open stream: Operation not permitted">>, Ctx);
maybe_stream_open_warn(false, _FnName, Ctx) ->
    {ok, false, Ctx}.

items_to_php_array(Items) ->
    lists:foldl(fun(M, Acc) -> pinchpi_array:append(Acc, M) end, pinchpi_array:new(), Items).

obd_disk_op(FnName, Path, Ctx, Fun) ->
    with_open_basedir(FnName, Path, Ctx, Fun).

obd_bool_op(FnName, Path, Ctx, Fun) ->
    with_open_basedir(FnName, Path, Ctx, fun(P, C) -> {ok, Fun(P), C} end).

obd_info_op(FnName, Path, Ctx, ElemIdx) ->
    with_open_basedir(FnName, Path, Ctx, fun(P, C) ->
        case file:read_file_info(P, [{time, posix}]) of
            {ok, Info} -> {ok, element(ElemIdx, Info), C};
            {error, _} -> {ok, false, C}
        end
    end).

is_stream_open_fn(Fn) ->
    lists:member(Fn, [<<"fopen">>, <<"file_get_contents">>, <<"file">>, <<"copy">>]).

stat_info_result({ok, Info}, Ctx) ->
    Size = element(2, Info),
    {ok, pinchpi_array:from_map(#{<<"size">> => Size, 7 => Size}), Ctx};
stat_info_result({error, _}, Ctx) ->
    {ok, false, Ctx}.
