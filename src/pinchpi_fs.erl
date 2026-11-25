-module(pinchpi_fs).

-export([is_regular/3, read_file/3, is_dir/3]).

-callback is_regular(binary(), map()) -> boolean().
-callback read_file(binary(), map()) -> {ok, binary()} | {error, term()}.
-callback is_dir(binary(), map()) -> boolean().
-callback list_dir(binary(), map()) -> {ok, [binary()]} | {error, term()}.

-spec is_regular(module(), binary(), map()) -> boolean().
is_regular(Mod, Path, Opts) ->
    Mod:is_regular(Path, Opts).

-spec read_file(module(), binary(), map()) -> {ok, binary()} | {error, term()}.
read_file(Mod, Path, Opts) ->
    Mod:read_file(Path, Opts).

-spec is_dir(module(), binary(), map()) -> boolean().
is_dir(Mod, Path, Opts) ->
    Mod:is_dir(Path, Opts).
