-module(pinchpi_io).

-elvis([{elvis_style, no_debug_call, disable}]).

-export([
    init/2,
    read_stdin/3,
    write_stdout/3,
    write_stderr/3,
    write_console_stderr/1,
    get_stdout/2,
    set_stdout/3,
    get_stderr/2
]).

-callback init(map()) -> term().
-callback read_stdin(non_neg_integer() | line | all, term()) -> {ok, binary() | eof, term()}.
-callback write_stdout(binary(), term()) -> term().
-callback write_stderr(binary(), term()) -> term().
-callback get_stdout(term()) -> binary().
-callback set_stdout(binary(), term()) -> term().
-callback get_stderr(term()) -> binary().

-spec init(module(), map()) -> term().
init(Mod, Opts) ->
    Mod:init(Opts).

-spec read_stdin(module(), non_neg_integer() | line | all, term()) ->
    {ok, binary() | eof, term()}.
read_stdin(Mod, Req, State) ->
    Mod:read_stdin(Req, State).

-spec write_stdout(module(), binary(), term()) -> term().
write_stdout(Mod, Data, State) ->
    Mod:write_stdout(Data, State).

-spec write_stderr(module(), binary(), term()) -> term().
write_stderr(Mod, Data, State) ->
    Mod:write_stderr(Data, State).

-spec get_stdout(module(), term()) -> binary().
get_stdout(Mod, State) ->
    Mod:get_stdout(State).

-spec set_stdout(module(), binary(), term()) -> term().
set_stdout(Mod, Bin, State) ->
    Mod:set_stdout(Bin, State).

-spec get_stderr(module(), term()) -> binary().
get_stderr(Mod, State) ->
    Mod:get_stderr(State).

-spec write_console_stderr(binary()) -> ok.
write_console_stderr(Data) ->
    io:put_chars(standard_error, Data).
