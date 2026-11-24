-module(pinchpi_parser).

-export([parse/1, parse_tokens/1]).

-export_type([parse_error/0]).

-type parse_error() ::
    pinchpi_lexer:lex_error()
    | {syntax_error, pos_integer(), term()}.

-spec parse(binary()) -> {ok, [pinchpi_struct:struct_map()]} | {error, parse_error()}.
parse(Bin) when is_binary(Bin) ->
    case pinchpi_lexer:tokenize(Bin) of
        {ok, Tokens} -> parse_tokens(Tokens);
        {error, _} = Err -> Err
    end.

-spec parse_tokens([pinchpi_lexer:token()]) ->
    {ok, [pinchpi_struct:struct_map()]} | {error, parse_error()}.
parse_tokens([]) ->
    {ok, []};
parse_tokens(Tokens) when is_list(Tokens) ->
    case pinchpi_parser_yecc:parse(Tokens) of
        {ok, AST} ->
            {ok, AST};
        {error, {Line, _Mod, Msg}} ->
            {error, {syntax_error, Line, lists:flatten(Msg)}}
    end.
