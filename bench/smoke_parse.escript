#!/usr/bin/env escript
%%! -pa _build/default/lib/pinchpi/ebin

main([Dir]) ->
    Files = lists:sort(filelib:wildcard(Dir ++ "/**/*.php") ++ filelib:wildcard(Dir ++ "/*.php")),
    Unique = lists:usort(Files),
    Total = length(Unique),
    {Ok, Fails} = lists:foldl(
        fun(F, {OkAcc, FailAcc}) ->
            {ok, Bin} = file:read_file(F),
            case pinchpi_parser:parse(Bin) of
                {ok, _AST} ->
                    {OkAcc + 1, FailAcc};
                {error, Err} ->
                    {OkAcc, [{F, Err} | FailAcc]}
            end
        end,
        {0, []},
        Unique
    ),
    Pct = case Total of 0 -> 0.0; _ -> Ok * 100.0 / Total end,
    io:format("Corpus: ~s~nTotal .php: ~p | Parsed OK: ~p (~.2f%) | Errors: ~p~n", [
        Dir, Total, Ok, Pct, length(Fails)
    ]),
    lists:foreach(
        fun({F, Err}) -> io:format("  FAIL ~s -> ~p~n", [F, Err]) end,
        lists:sublist(lists:reverse(Fails), 20)
    );
main(_) ->
    io:format("Usage: escript bench/smoke_parse.escript <corpus-dir>~n"),
    halt(1).
