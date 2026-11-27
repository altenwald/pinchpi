-module(pinchpi_lib_stream).

-export([dispatch/3, is_stream_builtin/1]).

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
        <<"is_dir">>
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
            case pinchpi_context:resolve_include(Ctx, include, Path) of
                {ok, NormPath, FsMod, FsOpts, Ctx1} ->
                    case pinchpi_fs:read_file(FsMod, NormPath, FsOpts) of
                        {ok, Bin} ->
                            open_mem_stream(Bin, Mode, Ctx1);
                        {error, _} ->
                            fopen_fail(Path, Ctx1)
                    end;
                _ ->
                    fopen_fail(Path, Ctx)
            end
    end;
dispatch(<<"fclose">>, [Res], Ctx) ->
    with_stream(
        Res,
        Ctx,
        fun(Ref, State) ->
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
            (Ref, #{buf := Buf, pos := Pos, open := true} = State) ->
                Avail = max(0, byte_size(Buf) - Pos),
                ReadLen = min(Len, Avail),
                Chunk = binary:part(Buf, Pos, ReadLen),
                ok = pinchpi_context:write_heap(Ctx, Ref, State#{pos => Pos + ReadLen}),
                {ok, Chunk, Ctx};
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
dispatch(<<"file_put_contents">>, [<<"php://output">>, Data | _], Ctx) when is_binary(Data) ->
    {ok, byte_size(Data), pinchpi_context:write_output(Ctx, Data)};
dispatch(<<"file_put_contents">>, [_Path, Data | _], Ctx) when is_binary(Data) ->
    {ok, byte_size(Data), Ctx};
dispatch(<<"file_get_contents">>, [Path | _], Ctx) when is_binary(Path) ->
    case pinchpi_context:resolve_include(Ctx, include, Path) of
        {ok, NormPath, FsMod, FsOpts, Ctx1} ->
            case pinchpi_fs:read_file(FsMod, NormPath, FsOpts) of
                {ok, Bin} -> {ok, Bin, Ctx1};
                {error, _} -> {ok, false, Ctx1}
            end;
        _ ->
            {ok, false, Ctx}
    end;
dispatch(<<"file_exists">>, [Path], Ctx) when is_binary(Path) ->
    check_fs_regular(Path, Ctx);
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
    case pinchpi_eval:emit_php_error_or_throw(2, Msg, 1, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {ok, Sig, Ctx1};
        {ok, Ctx1} -> {ok, false, Ctx1}
    end.

-spec open_mem_stream(binary(), binary(), pinchpi_context:ctx()) ->
    {ok, pinchpi_struct:struct_map(), pinchpi_context:ctx()}.
open_mem_stream(InitBuf, Mode, Ctx) ->
    Ref = pinchpi_context:alloc_heap(Ctx, #{buf => InitBuf, pos => 0, open => true, mode => Mode}),
    {ok, pinchpi_struct:runtime(resource, #{type => stream, handle => Ref}), Ctx}.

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
            (Ref, #{buf := Buf, pos := Pos, open := true} = State) ->
                Prefix =
                    case Pos =< byte_size(Buf) of
                        true -> binary:part(Buf, 0, Pos);
                        false -> <<Buf/binary, (binary:copy(<<0>>, Pos - byte_size(Buf)))/binary>>
                    end,
                TailPos = Pos + byte_size(Data),
                Suffix =
                    case TailPos < byte_size(Buf) of
                        true -> binary:part(Buf, TailPos, byte_size(Buf) - TailPos);
                        false -> <<>>
                    end,
                NewBuf = <<Prefix/binary, Data/binary, Suffix/binary>>,
                ok = pinchpi_context:write_heap(Ctx, Ref, State#{buf => NewBuf, pos => TailPos}),
                {ok, byte_size(Data), Ctx};
            (_Ref, _State) ->
                {ok, false, Ctx}
        end,
        false
    ).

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
