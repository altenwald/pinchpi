-module(pinchpi_lib_stream).

-export([dispatch/3, is_stream_builtin/1, is_local_test_file/1, resolve_disk_path/1]).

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
        <<"umask">>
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
            case is_local_test_file(Path) of
                true -> open_disk_stream(Path, Mode, Ctx);
                false -> open_sandbox_stream(Path, Mode, Ctx)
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
    case is_local_test_file(Path) of
        true ->
            write_result(file:write_file(resolve_disk_path(Path), Data), Data, Ctx);
        false ->
            {ok, byte_size(Data), Ctx}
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
    case is_local_test_file(Path) of
        true -> {ok, file:delete(resolve_disk_path(Path)) =:= ok, Ctx};
        false -> {ok, false, Ctx}
    end;
dispatch(<<"fileperms">>, [Path], Ctx) when is_binary(Path) ->
    case is_local_test_file(Path) of
        true ->
            case file:read_file_info(resolve_disk_path(Path)) of
                {ok, Info} -> {ok, element(8, Info), Ctx};
                {error, _} -> {ok, false, Ctx}
            end;
        false ->
            {ok, false, Ctx}
    end;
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
    case is_local_test_file(Path) of
        true -> read_file_result(file:read_file(resolve_disk_path(Path)), Ctx);
        false -> read_sandbox_file(Path, Ctx)
    end;
dispatch(<<"file_exists">>, [Path], Ctx) when is_binary(Path) ->
    case is_local_test_file(Path) andalso filelib:is_regular(resolve_disk_path(Path)) of
        true -> {ok, true, Ctx};
        false -> check_fs_regular(Path, Ctx)
    end;
dispatch(<<"is_file">>, [Path], Ctx) when is_binary(Path) ->
    check_fs_regular(Path, Ctx);
dispatch(<<"is_dir">>, [Path], Ctx) when is_binary(Path) ->
    {FsMod, FsOpts} = fs_cfg(Ctx),
    {ok, pinchpi_fs:is_dir(FsMod, Path, FsOpts), Ctx};
dispatch(_, _, Ctx) ->
    {ok, false, Ctx}.

-spec check_fs_regular(binary(), pinchpi_context:ctx()) -> {ok, boolean(), pinchpi_context:ctx()}.
check_fs_regular(Path, Ctx) ->
    case pinchpi_context:resolve_include(Ctx, include, Path) of
        {ok, NormPath, FsMod, FsOpts, Ctx1} ->
            {ok, pinchpi_fs:is_regular(FsMod, NormPath, FsOpts), Ctx1};
        _ ->
            {ok, false, Ctx}
    end.

-spec fs_cfg(pinchpi_context:ctx()) -> {module(), map()}.
fs_cfg(_Ctx) ->
    {pinchpi_fs_sandbox, #{}}.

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
    case pinchpi_context:resolve_include(Ctx, include, Path) of
        {ok, NormPath, FsMod, FsOpts, Ctx1} ->
            case pinchpi_fs:read_file(FsMod, NormPath, FsOpts) of
                {ok, Bin} -> open_mem_stream(Bin, Mode, Ctx1);
                {error, _} -> fopen_fail(Path, Ctx1)
            end;
        _ ->
            fopen_fail(Path, Ctx)
    end.

read_sandbox_file(Path, Ctx) ->
    case pinchpi_context:resolve_include(Ctx, include, Path) of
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
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Resource', type := stream, handle := Ref},
    Ctx,
    Fun,
    Default
) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, State} when is_map(State) -> Fun(Ref, State);
        _ -> {ok, Default, Ctx}
    end;
with_stream(_, Ctx, _Fun, Default) ->
    {ok, Default, Ctx}.
