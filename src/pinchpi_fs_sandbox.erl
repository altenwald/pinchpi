-module(pinchpi_fs_sandbox).

-behaviour(pinchpi_fs).

-export([
    is_regular/2,
    read_file/2,
    is_dir/2,
    list_dir/2,
    normalize_abs_path/1
]).

-spec is_regular(binary(), map()) -> boolean().
is_regular(Path, Opts) ->
    case find_mem_file(Path, Opts) of
        {ok, _} ->
            true;
        error ->
            case allowed_path(Path, Opts) of
                {ok, Norm} -> filelib:is_regular(Norm);
                error -> false
            end
    end.

-spec read_file(binary(), map()) -> {ok, binary()} | {error, term()}.
read_file(Path, Opts) ->
    case find_mem_file(Path, Opts) of
        {ok, Bin} ->
            {ok, Bin};
        error ->
            case allowed_path(Path, Opts) of
                {ok, Norm} -> file:read_file(Norm);
                error -> {error, eacces}
            end
    end.

-spec is_dir(binary(), map()) -> boolean().
is_dir(Path, Opts) ->
    case allowed_path(Path, Opts) of
        {ok, Norm} -> filelib:is_dir(Norm);
        error -> false
    end.

-spec list_dir(binary(), map()) -> {ok, [binary()]} | {error, term()}.
list_dir(Path, Opts) ->
    case allowed_path(Path, Opts) of
        {ok, Norm} ->
            case file:list_dir(binary_to_list(Norm)) of
                {ok, Entries} -> {ok, [list_to_binary(E) || E <- Entries]};
                Err -> Err
            end;
        error ->
            {error, eacces}
    end.

-spec normalize_abs_path(binary()) -> binary().
normalize_abs_path(Path) ->
    Parts = binary:split(Path, <<"/">>, [global]),
    Rev = lists:foldl(
        fun
            (<<>>, Acc) -> Acc;
            (<<".">>, Acc) -> Acc;
            (<<"..">>, [_ | Rest]) -> Rest;
            (<<"..">>, []) -> [];
            (Seg, Acc) -> [Seg | Acc]
        end,
        [],
        Parts
    ),
    case lists:reverse(Rev) of
        [] -> <<"/">>;
        NormParts -> iolist_to_binary([["/", S] || S <- NormParts])
    end.

%% Internal helpers

-spec find_mem_file(binary(), map()) -> {ok, binary()} | error.
find_mem_file(<<"/", _/binary>> = RawPath, #{files := Files}) when is_map(Files) ->
    maps:find(normalize_abs_path(RawPath), Files);
find_mem_file(_, _) ->
    error.

-spec allowed_path(binary(), map()) -> {ok, binary()} | error.
allowed_path(<<"/", _/binary>> = RawPath, Opts) ->
    Norm = normalize_abs_path(RawPath),
    Patterns = sanitize_patterns(maps:get(include_paths, Opts, [])),
    case lists:any(fun(Pat) -> match_wildcard(Norm, Pat) end, Patterns) of
        true -> {ok, Norm};
        false -> error
    end;
allowed_path(_, _) ->
    error.

-spec sanitize_patterns(term()) -> [binary()].
sanitize_patterns(Paths) when is_list(Paths) ->
    lists:filtermap(
        fun(P) ->
            Bin = to_bin_path(P),
            case Bin of
                <<"/", _/binary>> ->
                    Norm = normalize_abs_path(Bin),
                    case is_safe_pattern(Norm) of
                        true -> {true, Norm};
                        false -> false
                    end;
                _ ->
                    false
            end
        end,
        Paths
    );
sanitize_patterns(_) ->
    [].

-spec to_bin_path(term()) -> binary().
to_bin_path(B) when is_binary(B) -> B;
to_bin_path(S) when is_list(S) -> list_to_binary(S);
to_bin_path(_) -> <<>>.

-spec is_safe_pattern(binary()) -> boolean().
is_safe_pattern(<<"/">>) ->
    false;
is_safe_pattern(Norm) ->
    case binary:split(Norm, <<"/">>, [global]) of
        [<<>>, First | _] ->
            binary:match(First, [<<"*">>, <<"?">>]) =:= nomatch;
        _ ->
            false
    end.

-spec match_wildcard(binary(), binary()) -> boolean().
match_wildcard(Path, Pattern) ->
    Len = byte_size(Pattern),
    case Len >= 3 andalso binary:part(Pattern, Len - 3, 3) =:= <<"/**">> of
        true ->
            Prefix = binary:part(Pattern, 0, Len - 2),
            PrefixLen = byte_size(Prefix),
            byte_size(Path) >= PrefixLen andalso binary:part(Path, 0, PrefixLen) =:= Prefix;
        false ->
            MP = cached_wildcard_mp(Pattern),
            case re:run(Path, MP, [{capture, none}]) of
                match -> true;
                nomatch -> false
            end
    end.

cached_wildcard_mp(Pattern) ->
    Key = {pinchpi_wc_mp, Pattern},
    case persistent_term:get(Key, undefined) of
        undefined ->
            Regex = wildcard_to_regex(Pattern, <<"^">>),
            {ok, MP} = re:compile(Regex),
            persistent_term:put(Key, MP),
            MP;
        MP ->
            MP
    end.

-spec wildcard_to_regex(binary(), binary()) -> binary().
wildcard_to_regex(<<>>, Acc) ->
    <<Acc/binary, "$">>;
wildcard_to_regex(<<"**", Rest/binary>>, Acc) ->
    wildcard_to_regex(Rest, <<Acc/binary, ".*">>);
wildcard_to_regex(<<"*", Rest/binary>>, Acc) ->
    wildcard_to_regex(Rest, <<Acc/binary, "[^/]*">>);
wildcard_to_regex(<<"?", Rest/binary>>, Acc) ->
    wildcard_to_regex(Rest, <<Acc/binary, "[^/]">>);
wildcard_to_regex(<<C, Rest/binary>>, Acc) ->
    Esc =
        case lists:member(C, ".+^$()[]{}|\\") of
            true -> <<$\\, C>>;
            false -> <<C>>
        end,
    wildcard_to_regex(Rest, <<Acc/binary, Esc/binary>>).
