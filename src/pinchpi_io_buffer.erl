-module(pinchpi_io_buffer).

-behaviour(pinchpi_io).

-export([
    init/1,
    read_stdin/2,
    write_stdout/2,
    write_stderr/2,
    get_stdout/1,
    set_stdout/2,
    get_stderr/1
]).

-spec init(map()) -> map().
init(Opts) ->
    Stdin =
        case maps:get(stdin, Opts, <<>>) of
            B when is_binary(B) -> B;
            _ -> <<>>
        end,
    #{
        stdin => Stdin,
        stdin_pos => 0,
        stdout => [],
        stderr => []
    }.

-spec read_stdin(non_neg_integer() | line | all, map()) -> {ok, binary() | eof, map()}.
read_stdin(_Req, #{stdin := Stdin, stdin_pos := Pos} = State) when Pos >= byte_size(Stdin) ->
    {ok, eof, State};
read_stdin(all, #{stdin := Stdin, stdin_pos := Pos} = State) ->
    Chunk = binary:part(Stdin, Pos, byte_size(Stdin) - Pos),
    {ok, Chunk, State#{stdin_pos => byte_size(Stdin)}};
read_stdin(line, #{stdin := Stdin, stdin_pos := Pos} = State) ->
    Rest = binary:part(Stdin, Pos, byte_size(Stdin) - Pos),
    Line =
        case binary:split(Rest, <<"\n">>) of
            [Before, _After] -> <<Before/binary, "\n">>;
            [All] -> All
        end,
    {ok, Line, State#{stdin_pos => Pos + byte_size(Line)}};
read_stdin(Len, #{stdin := Stdin, stdin_pos := Pos} = State) when is_integer(Len), Len >= 0 ->
    Avail = byte_size(Stdin) - Pos,
    Take = min(Len, Avail),
    Chunk = binary:part(Stdin, Pos, Take),
    {ok, Chunk, State#{stdin_pos => Pos + Take}}.

-spec write_stdout(binary(), map()) -> map().
write_stdout(Data, #{stdout := Out} = State) when is_binary(Data) ->
    State#{stdout => [Data | Out]}.

-spec write_stderr(binary(), map()) -> map().
write_stderr(Data, #{stderr := Err} = State) when is_binary(Data) ->
    State#{stderr => [Data | Err]}.

-spec get_stdout(map()) -> binary().
get_stdout(#{stdout := Out}) ->
    iolist_to_binary(lists:reverse(Out)).

-spec set_stdout(binary(), map()) -> map().
set_stdout(Bin, State) when is_binary(Bin) ->
    State#{stdout => [Bin]}.

-spec get_stderr(map()) -> binary().
get_stderr(#{stderr := Err}) ->
    iolist_to_binary(lists:reverse(Err)).
