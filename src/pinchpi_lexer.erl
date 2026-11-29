-module(pinchpi_lexer).

-export([tokenize/1]).

-export_type([token/0, lex_error/0]).

-type token() :: {atom(), pos_integer()} | {atom(), pos_integer(), term()}.
-type lex_error() ::
    {unterminated_comment, pos_integer()}
    | {unterminated_string, pos_integer()}
    | {unterminated_heredoc, binary(), pos_integer()}
    | {unexpected_char, byte(), pos_integer()}
    | {syntax_error, pos_integer(), binary()}.

-type mode() ::
    initial
    | scripting
    | double_quote
    | {heredoc, binary(), pos_integer()}
    | {interpolation, non_neg_integer()}.

-record(lex, {
    line = 1 :: pos_integer(),
    stack = [initial] :: [mode()],
    tokens = [] :: [token()]
}).

-type lex() :: #lex{}.

-spec tokenize(binary()) -> {ok, [token()]} | {error, lex_error()}.
tokenize(<<"#!", Rest/binary>>) ->
    erlang:put(pinchpi_doc_comments, #{}),
    case binary:split(Rest, <<"\n">>) of
        [_, After] -> scan(After, #lex{line = 2});
        [_] -> {ok, []}
    end;
tokenize(Bin) when is_binary(Bin) ->
    erlang:put(pinchpi_doc_comments, #{}),
    scan(Bin, #lex{}).

%% Main state loop

-spec scan(binary(), lex()) -> {ok, [token()]} | {error, lex_error()}.
scan(<<>>, #lex{stack = [{interpolation, _} | Rest], line = Line} = Lex) ->
    scan(<<>>, Lex#lex{stack = Rest, line = Line});
scan(<<>>, #lex{stack = [{heredoc, Label, StartLine} | _]}) ->
    {error, {unterminated_heredoc, Label, StartLine}};
scan(<<>>, #lex{stack = [double_quote | _], line = Line}) ->
    {error, {unterminated_string, Line}};
scan(<<>>, #lex{tokens = Tokens}) ->
    {ok, lists:reverse(Tokens)};
scan(Bin, #lex{stack = [initial | _]} = Lex) ->
    scan_initial(Bin, Lex);
scan(Bin, #lex{stack = [scripting | _]} = Lex) ->
    scan_scripting(Bin, Lex);
scan(Bin, #lex{stack = [{interpolation, _Depth} | _]} = Lex) ->
    scan_scripting(Bin, Lex);
scan(Bin, #lex{stack = [double_quote | _]} = Lex) ->
    scan_double_quote(Bin, Lex);
scan(Bin, #lex{stack = [{heredoc, Label, _} | _]} = Lex) ->
    scan_heredoc(Bin, Label, Lex).

%% Initial (HTML) mode

-spec scan_initial(binary(), lex()) -> {ok, [token()]} | {error, lex_error()}.
scan_initial(Bin, #lex{line = Line} = Lex) ->
    case find_php_open(Bin, 0) of
        {none, Html} ->
            NL = pinchpi_lexer_tokens:count_newlines(Html),
            Lex1 = emit_html(Html, Line, Lex),
            scan(<<>>, Lex1#lex{line = Line + NL});
        {open_echo, Html, Rest} ->
            NL = pinchpi_lexer_tokens:count_newlines(Html),
            TagLine = Line + NL,
            Lex1 = emit_html(Html, Line, Lex),
            Lex2 = emit({t_open_tag_with_echo, TagLine}, Lex1),
            scan(Rest, push_mode(scripting, Lex2#lex{line = TagLine}));
        {open_php, Html, Rest} ->
            NL = pinchpi_lexer_tokens:count_newlines(Html),
            TagLine = Line + NL,
            Lex1 = emit_html(Html, Line, Lex),
            Lex2 = emit({t_open_tag, TagLine}, Lex1),
            scan(Rest, push_mode(scripting, Lex2#lex{line = TagLine}))
    end.

-spec find_php_open(binary(), non_neg_integer()) ->
    {none, binary()} | {open_echo | open_php, binary(), binary()}.
find_php_open(Bin, Pos) ->
    case Bin of
        <<_:Pos/binary>> ->
            {none, Bin};
        <<Html:Pos/binary, "<?=", Rest/binary>> ->
            {open_echo, Html, Rest};
        <<Html:Pos/binary, "<?", P, H, P2, C, Rest/binary>> when
            (P =:= $p orelse P =:= $P) andalso
                (H =:= $h orelse H =:= $H) andalso
                (P2 =:= $p orelse P2 =:= $P) andalso
                (C =:= $\s orelse C =:= $\t orelse C =:= $\r orelse C =:= $\n)
        ->
            {open_php, Html, preserve_nl(C, Rest)};
        <<Html:Pos/binary, "<?", P, H, P2>> when
            (P =:= $p orelse P =:= $P) andalso
                (H =:= $h orelse H =:= $H) andalso
                (P2 =:= $p orelse P2 =:= $P)
        ->
            {open_php, Html, <<>>};
        <<Html:Pos/binary, "<?", C, Rest/binary>> when
            C =:= $\s orelse C =:= $\t orelse C =:= $\r orelse C =:= $\n
        ->
            case erlang:get(pinchpi_short_open_tag) of
                true ->
                    {open_php, Html, preserve_nl(C, Rest)};
                _ ->
                    find_php_open(Bin, Pos + 1)
            end;
        _ ->
            find_php_open(Bin, Pos + 1)
    end.

preserve_nl($\n, Rest) -> <<$\n, Rest/binary>>;
preserve_nl(_, Rest) -> Rest.

-spec emit_html(binary(), pos_integer(), lex()) -> lex().
emit_html(<<>>, _Line, Lex) ->
    Lex;
emit_html(Html, Line, Lex) ->
    emit({t_inline_html, Line, Html}, Lex).

%% Scripting mode

-spec scan_scripting(binary(), lex()) -> {ok, [token()]} | {error, lex_error()}.
scan_scripting(<<$\n, Rest/binary>>, #lex{line = Line} = Lex) ->
    scan(Rest, Lex#lex{line = Line + 1});
scan_scripting(<<$\r, $\n, Rest/binary>>, #lex{line = Line} = Lex) ->
    scan(Rest, Lex#lex{line = Line + 1});
scan_scripting(<<C, Rest/binary>>, Lex) when C =:= $\s orelse C =:= $\t orelse C =:= $\r ->
    scan(Rest, Lex);
scan_scripting(<<"//", Rest/binary>>, Lex) ->
    skip_line_comment(Rest, Lex);
scan_scripting(<<"#", C, _/binary>> = Bin, Lex) when C =/= $[ ->
    <<"#", Rest/binary>> = Bin,
    skip_line_comment(Rest, Lex);
scan_scripting(<<"/**", Rest/binary>>, #lex{line = Line} = Lex) ->
    case Rest of
        <<"/", _/binary>> -> skip_block_comment(<<"*", Rest/binary>>, Line, Lex);
        _ -> collect_doc_comment(Rest, <<>>, Line, Lex)
    end;
scan_scripting(<<"/*", Rest/binary>>, #lex{line = Line} = Lex) ->
    skip_block_comment(Rest, Line, Lex);
scan_scripting(<<"?>", Rest/binary>>, #lex{stack = [scripting | _], line = Line} = Lex) ->
    {Rest1, NewLine} = strip_close_newline(Rest, Line),
    Lex1 = emit({t_close_tag, Line}, Lex),
    scan(Rest1, pop_mode(Lex1#lex{line = NewLine}));
scan_scripting(<<"<<<", Rest/binary>>, Lex) ->
    start_heredoc(Rest, Lex);
scan_scripting(<<"'", Rest/binary>>, #lex{line = Line} = Lex) ->
    scan_single_string(Rest, <<>>, Line, Line, Lex);
scan_scripting(<<"\"", Rest/binary>>, #lex{line = Line} = Lex) ->
    scan_double_start(Rest, Line, Lex);
scan_scripting(<<"$", C, Rest/binary>>, #lex{line = Line} = Lex) ->
    case try_scan_var(C, Rest, Line, Lex) of
        {ok, Rem, Lex1} -> scan(Rem, Lex1);
        error when C =:= $$ orelse C =:= ${ -> scan(<<C, Rest/binary>>, emit({'$', Line}, Lex));
        error -> {error, {unexpected_char, $$, Line}}
    end;
scan_scripting(<<"{", Rest/binary>>, #lex{stack = [{interpolation, D} | S], line = Line} = Lex) ->
    Lex1 = emit({'{', Line}, Lex#lex{stack = [{interpolation, D + 1} | S]}),
    scan(Rest, Lex1);
scan_scripting(<<"}", Rest/binary>>, #lex{stack = [{interpolation, 0} | S], line = Line} = Lex) ->
    Lex1 = emit({'}', Line}, Lex#lex{stack = S}),
    scan(Rest, Lex1);
scan_scripting(<<"}", Rest/binary>>, #lex{stack = [{interpolation, D} | S], line = Line} = Lex) ->
    Lex1 = emit({'}', Line}, Lex#lex{stack = [{interpolation, D - 1} | S]}),
    scan(Rest, Lex1);
scan_scripting(<<"(", Rest/binary>>, #lex{line = Line} = Lex) ->
    case try_cast(skip_horiz_ws(Rest)) of
        {ok, Type, Rem} -> scan(Rem, emit({t_cast, Line, Type}, Lex));
        error -> scan(Rest, emit({'(', Line}, Lex))
    end;
scan_scripting(<<C>>, #lex{line = Line} = Lex) when C >= $0 andalso C =< $9 ->
    scan(<<>>, emit({t_lnumber, Line, C - $0}, Lex));
scan_scripting(<<C, D, _/binary>> = Bin, #lex{line = Line} = Lex) when
    (C >= $0 andalso C =< $9) orelse (C =:= $. andalso D >= $0 andalso D =< $9)
->
    case pinchpi_lexer_tokens:parse_number(Bin) of
        {{lex_error, Msg}, _Rem} -> {error, {syntax_error, Line, Msg}};
        {{Tag, Val}, Rem} -> scan(Rem, emit({Tag, Line, Val}, Lex))
    end;
scan_scripting(<<C, _/binary>> = Bin, #lex{line = Line} = Lex) ->
    case pinchpi_lexer_tokens:is_ident_start(C) of
        true ->
            {Ident, Rem} = take_ident(Bin),
            Tok =
                case pinchpi_lexer_tokens:keyword_or_string(Ident) of
                    {Tag, Val} -> {Tag, Line, Val};
                    Kw -> {Kw, Line}
                end,
            scan(Rem, emit(Tok, Lex));
        false ->
            scan_operator(Bin, Lex)
    end.

-spec scan_operator(binary(), lex()) -> {ok, [token()]} | {error, lex_error()}.
scan_operator(<<C, _/binary>> = Bin, #lex{line = Line} = Lex) ->
    case pinchpi_lexer_tokens:match_operator(Bin) of
        {Op, Rem} -> scan(Rem, emit({Op, Line}, Lex));
        none -> {error, {unexpected_char, C, Line}}
    end.

%% Comments & closing tag

-spec skip_line_comment(binary(), lex()) -> {ok, [token()]} | {error, lex_error()}.
skip_line_comment(<<$\n, Rest/binary>>, #lex{line = Line} = Lex) ->
    scan(Rest, Lex#lex{line = Line + 1});
skip_line_comment(<<"?>", _/binary>> = Bin, Lex) ->
    scan(Bin, Lex);
skip_line_comment(<<_, Rest/binary>>, Lex) ->
    skip_line_comment(Rest, Lex);
skip_line_comment(<<>>, Lex) ->
    scan(<<>>, Lex).

-spec skip_block_comment(binary(), pos_integer(), lex()) -> {ok, [token()]} | {error, lex_error()}.
skip_block_comment(<<"*/", Rest/binary>>, _StartLine, Lex) ->
    scan(Rest, Lex);
skip_block_comment(<<$\n, Rest/binary>>, StartLine, #lex{line = Line} = Lex) ->
    skip_block_comment(Rest, StartLine, Lex#lex{line = Line + 1});
skip_block_comment(<<_, Rest/binary>>, StartLine, Lex) ->
    skip_block_comment(Rest, StartLine, Lex);
skip_block_comment(<<>>, StartLine, _Lex) ->
    {error, {unterminated_comment, StartLine}}.

collect_doc_comment(<<"*/", Rest/binary>>, Acc, _StartLine, #lex{line = Line} = Lex) ->
    Docs =
        case erlang:get(pinchpi_doc_comments) of
            M when is_map(M) -> M;
            _ -> #{}
        end,
    erlang:put(pinchpi_doc_comments, Docs#{Line => <<"/**", Acc/binary, "*/">>}),
    scan(Rest, Lex);
collect_doc_comment(<<$\n, Rest/binary>>, Acc, StartLine, #lex{line = Line} = Lex) ->
    collect_doc_comment(Rest, <<Acc/binary, $\n>>, StartLine, Lex#lex{line = Line + 1});
collect_doc_comment(<<C, Rest/binary>>, Acc, StartLine, Lex) ->
    collect_doc_comment(Rest, <<Acc/binary, C>>, StartLine, Lex);
collect_doc_comment(<<>>, _Acc, StartLine, _Lex) ->
    {error, {unterminated_comment, StartLine}}.

-spec strip_close_newline(binary(), pos_integer()) -> {binary(), pos_integer()}.
strip_close_newline(<<$\r, $\n, Rest/binary>>, Line) -> {Rest, Line + 1};
strip_close_newline(<<$\n, Rest/binary>>, Line) -> {Rest, Line + 1};
strip_close_newline(Rest, Line) -> {Rest, Line}.

%% Single-quoted string

-spec scan_single_string(binary(), binary(), pos_integer(), pos_integer(), lex()) ->
    {ok, [token()]} | {error, lex_error()}.
scan_single_string(<<"'", Rest/binary>>, Acc, StartLine, CurLine, Lex) ->
    Lex1 = emit({t_constant_encapsed_string, StartLine, Acc}, Lex),
    scan(Rest, Lex1#lex{line = CurLine});
scan_single_string(<<"\\\\", Rest/binary>>, Acc, StartLine, CurLine, Lex) ->
    scan_single_string(Rest, <<Acc/binary, $\\>>, StartLine, CurLine, Lex);
scan_single_string(<<"\\'", Rest/binary>>, Acc, StartLine, CurLine, Lex) ->
    scan_single_string(Rest, <<Acc/binary, $'>>, StartLine, CurLine, Lex);
scan_single_string(<<$\n, Rest/binary>>, Acc, StartLine, CurLine, Lex) ->
    scan_single_string(Rest, <<Acc/binary, $\n>>, StartLine, CurLine + 1, Lex);
scan_single_string(<<C, Rest/binary>>, Acc, StartLine, CurLine, Lex) ->
    scan_single_string(Rest, <<Acc/binary, C>>, StartLine, CurLine, Lex);
scan_single_string(<<>>, _Acc, StartLine, _CurLine, _Lex) ->
    {error, {unterminated_string, StartLine}}.

%% Double-quoted string (fast-path plain vs interpolation)

-spec scan_double_start(binary(), pos_integer(), lex()) -> {ok, [token()]} | {error, lex_error()}.
scan_double_start(Bin, StartLine, Lex) ->
    case try_plain_double(Bin, <<>>, StartLine) of
        {plain, Val, EndLine, Rest} ->
            Lex1 = emit({t_constant_encapsed_string, StartLine, Val}, Lex),
            scan(Rest, Lex1#lex{line = EndLine});
        interpolated ->
            Lex1 = emit({'"', StartLine}, Lex),
            scan(Bin, push_mode(double_quote, Lex1));
        unterminated ->
            {error, {unterminated_string, StartLine}};
        {lex_err, Err} ->
            {error, Err}
    end.

-spec try_plain_double(binary(), binary(), pos_integer()) ->
    {plain, binary(), pos_integer(), binary()}
    | interpolated
    | unterminated
    | {lex_err, term()}.
try_plain_double(<<"\"", Rest/binary>>, Acc, Line) ->
    case pinchpi_lexer_tokens:unescape_double_checked(Acc) of
        {ok, Unescaped} -> {plain, Unescaped, Line, Rest};
        {error, Msg} -> {lex_err, {syntax_error, Line, Msg}}
    end;
try_plain_double(<<"\\", C, Rest/binary>>, Acc, Line) ->
    try_plain_double(Rest, <<Acc/binary, $\\, C>>, bump_nl(C, Line));
try_plain_double(<<"{$", _/binary>>, _Acc, _Line) ->
    interpolated;
try_plain_double(<<"$", C, Rest/binary>>, Acc, Line) ->
    case pinchpi_lexer_tokens:is_ident_start(C) orelse C =:= ${ of
        true -> interpolated;
        false -> try_plain_double(<<C, Rest/binary>>, <<Acc/binary, $$>>, Line)
    end;
try_plain_double(<<$\n, Rest/binary>>, Acc, Line) ->
    try_plain_double(Rest, <<Acc/binary, $\n>>, Line + 1);
try_plain_double(<<C, Rest/binary>>, Acc, Line) ->
    try_plain_double(Rest, <<Acc/binary, C>>, Line);
try_plain_double(<<>>, _Acc, _Line) ->
    unterminated.

-spec scan_double_quote(binary(), lex()) -> {ok, [token()]} | {error, lex_error()}.
scan_double_quote(<<"\"", Rest/binary>>, #lex{line = Line} = Lex) ->
    Lex1 = emit({'"', Line}, Lex),
    scan(Rest, pop_mode(Lex1));
scan_double_quote(Bin, #lex{line = Line} = Lex) ->
    scan_interp_body(double_quote, Bin, Line, Lex).

%% Heredoc & Nowdoc

-spec start_heredoc(binary(), lex()) -> {ok, [token()]} | {error, lex_error()}.
start_heredoc(Bin, #lex{line = Line} = Lex) ->
    Bin1 = skip_horiz_ws(Bin),
    {Kind, Label, Rest1} = parse_heredoc_header(Bin1),
    Rest2 = skip_to_newline(Rest1),
    Lex1 = emit({t_start_heredoc, Line}, Lex#lex{line = Line + 1}),
    case Kind of
        nowdoc -> scan_nowdoc(Rest2, Label, Line, Lex1);
        heredoc -> scan(Rest2, push_mode({heredoc, Label, Line}, Lex1))
    end.

-spec parse_heredoc_header(binary()) -> {heredoc | nowdoc, binary(), binary()}.
parse_heredoc_header(<<"'", Rest/binary>>) ->
    case take_ident(Rest) of
        {Label, <<"'", Rem/binary>>} -> {nowdoc, Label, Rem};
        {Label, Rem} -> {nowdoc, Label, Rem}
    end;
parse_heredoc_header(<<"\"", Rest/binary>>) ->
    case take_ident(Rest) of
        {Label, <<"\"", Rem/binary>>} -> {heredoc, Label, Rem};
        {Label, Rem} -> {heredoc, Label, Rem}
    end;
parse_heredoc_header(Bin) ->
    {Label, Rem} = take_ident(Bin),
    {heredoc, Label, Rem}.

-spec scan_nowdoc(binary(), binary(), pos_integer(), lex()) ->
    {ok, [token()]} | {error, lex_error()}.
scan_nowdoc(Bin, Label, StartLine, #lex{line = Line} = Lex) ->
    case find_heredoc_end(Bin, Label, Line, <<>>) of
        {ok, Body, EndLine, Rest} ->
            Lex1 =
                case Body of
                    <<>> -> Lex;
                    _ -> emit({t_encapsed_and_whitespace, Line, Body}, Lex)
                end,
            Lex2 = emit({t_end_heredoc, EndLine}, Lex1#lex{line = EndLine}),
            scan(Rest, Lex2);
        error ->
            {error, {unterminated_heredoc, Label, StartLine}}
    end.

-spec find_heredoc_end(binary(), binary(), pos_integer(), binary()) ->
    {ok, binary(), pos_integer(), binary()} | error.
find_heredoc_end(<<>>, _Label, _Line, _Acc) ->
    error;
find_heredoc_end(Bin, Label, Line, Acc) ->
    case check_heredoc_closing_line(Bin, Label) of
        {true, Rest} ->
            {ok, Acc, Line, Rest};
        false ->
            {LineText, NextBin, HadNL} = take_line(Bin),
            NextLine =
                case HadNL of
                    true -> Line + 1;
                    false -> Line
                end,
            find_heredoc_end(NextBin, Label, NextLine, <<Acc/binary, LineText/binary>>)
    end.

-spec scan_heredoc(binary(), binary(), lex()) -> {ok, [token()]} | {error, lex_error()}.
scan_heredoc(Bin, Label, #lex{line = Line} = Lex) ->
    case check_heredoc_closing_line(Bin, Label) of
        {true, Rest} ->
            Lex1 = emit({t_end_heredoc, Line}, Lex),
            scan(Rest, pop_mode(Lex1));
        false ->
            scan_interp_body(heredoc, Bin, Line, Lex)
    end.

%% Shared interpolated string / heredoc body scanner

-spec scan_interp_body(double_quote | heredoc, binary(), pos_integer(), lex()) ->
    {ok, [token()]} | {error, lex_error()}.
scan_interp_body(_Kind, <<"{$", Rest/binary>>, Line, Lex) ->
    Lex1 = emit({t_curly_open, Line}, Lex),
    scan(<<"$", Rest/binary>>, push_mode({interpolation, 0}, Lex1));
scan_interp_body(Kind, <<"$", C, Rest/binary>>, Line, Lex) ->
    case try_scan_var(C, Rest, Line, Lex) of
        {ok, Rem, Lex1} ->
            case maybe_scan_interp_prop(Rem, Line, Lex1) of
                {error, _} = Err -> Err;
                {Rem1, Lex2} -> scan(Rem1, Lex2)
            end;
        error ->
            scan_interp_seg(Kind, <<C, Rest/binary>>, <<$$>>, Line, Lex)
    end;
scan_interp_body(Kind, Bin, Line, Lex) ->
    scan_interp_seg(Kind, Bin, <<>>, Line, Lex).

maybe_scan_interp_prop(<<"[", Q, _/binary>>, Line, _Lex) when Q =:= $'; Q =:= $" ->
    Msg =
        <<"syntax error, unexpected string content, ",
            "expecting \"-\" or identifier or variable or number">>,
    {error, {syntax_error, Line, Msg}};
maybe_scan_interp_prop(<<"->", NextC, Rest/binary>>, Line, Lex) ->
    case pinchpi_lexer_tokens:is_ident_start(NextC) of
        true ->
            {Prop, Rem} = take_ident(<<NextC, Rest/binary>>),
            Lex1 = emit({t_object_operator, Line}, Lex),
            {Rem, emit({t_string, Line, Prop}, Lex1)};
        false ->
            {<<"->", NextC, Rest/binary>>, Lex}
    end;
maybe_scan_interp_prop(Rem, _Line, Lex) ->
    {Rem, Lex}.

-spec scan_interp_seg(double_quote | heredoc, binary(), binary(), pos_integer(), lex()) ->
    {ok, [token()]} | {error, lex_error()}.
scan_interp_seg(double_quote, <<>>, _Acc, StartLine, _Lex) ->
    {error, {unterminated_string, StartLine}};
scan_interp_seg(heredoc, <<>>, _Acc, _StartLine, #lex{stack = [{heredoc, Label, OrigLine} | _]}) ->
    {error, {unterminated_heredoc, Label, OrigLine}};
scan_interp_seg(double_quote, <<"\"", _/binary>> = Bin, Acc, StartLine, Lex) ->
    scan(Bin, emit_encapsed(Acc, StartLine, Lex));
scan_interp_seg(heredoc, <<$\n, Rest/binary>>, Acc, StartLine, #lex{line = Line} = Lex) ->
    Lex1 = emit_encapsed(<<Acc/binary, $\n>>, StartLine, Lex),
    scan(Rest, Lex1#lex{line = Line + 1});
scan_interp_seg(_Kind, <<"{$", _/binary>> = Bin, Acc, StartLine, Lex) ->
    scan(Bin, emit_encapsed(Acc, StartLine, Lex));
scan_interp_seg(Kind, <<"$", C, _/binary>> = Bin, Acc, StartLine, Lex) ->
    case pinchpi_lexer_tokens:is_ident_start(C) of
        true ->
            scan(Bin, emit_encapsed(Acc, StartLine, Lex));
        false ->
            <<"$", Rest/binary>> = Bin,
            scan_interp_seg(Kind, Rest, <<Acc/binary, $$>>, StartLine, Lex)
    end;
scan_interp_seg(Kind, <<"\\", C, Rest/binary>>, Acc, StartLine, #lex{line = Line} = Lex) ->
    scan_interp_seg(
        Kind,
        Rest,
        <<Acc/binary, $\\, C>>,
        StartLine,
        Lex#lex{line = bump_nl(C, Line)}
    );
scan_interp_seg(Kind, <<$\n, Rest/binary>>, Acc, StartLine, #lex{line = Line} = Lex) ->
    scan_interp_seg(Kind, Rest, <<Acc/binary, $\n>>, StartLine, Lex#lex{line = Line + 1});
scan_interp_seg(Kind, <<C, Rest/binary>>, Acc, StartLine, Lex) ->
    scan_interp_seg(Kind, Rest, <<Acc/binary, C>>, StartLine, Lex).

-spec check_heredoc_closing_line(binary(), binary()) -> {true, binary()} | false.
check_heredoc_closing_line(Bin, Label) ->
    Trimmed = skip_horiz_ws(Bin),
    LabelSize = byte_size(Label),
    case Trimmed of
        <<Label:LabelSize/binary>> ->
            {true, <<>>};
        <<Label:LabelSize/binary, C, _/binary>> = After ->
            case pinchpi_lexer_tokens:is_ident_char(C) of
                true -> false;
                false -> {true, binary:part(After, LabelSize, byte_size(After) - LabelSize)}
            end;
        _ ->
            false
    end.

%% Low-level helpers

-spec try_scan_var(byte(), binary(), pos_integer(), lex()) -> {ok, binary(), lex()} | error.
try_scan_var(C, Rest, Line, Lex) ->
    case pinchpi_lexer_tokens:is_ident_start(C) of
        true ->
            {Ident, Rem} = take_ident(<<C, Rest/binary>>),
            {ok, Rem, emit({t_variable, Line, Ident}, Lex)};
        false ->
            error
    end.

-spec bump_nl(byte(), pos_integer()) -> pos_integer().
bump_nl($\n, Line) -> Line + 1;
bump_nl(_, Line) -> Line.

-spec emit_encapsed(binary(), pos_integer(), lex()) -> lex().
emit_encapsed(<<>>, _Line, Lex) ->
    Lex;
emit_encapsed(Raw, Line, Lex) ->
    Val = pinchpi_lexer_tokens:unescape_double(Raw),
    emit({t_encapsed_and_whitespace, Line, Val}, Lex).

-spec take_ident(binary()) -> {binary(), binary()}.
take_ident(Bin) ->
    take_ident(Bin, 0).

-spec take_ident(binary(), non_neg_integer()) -> {binary(), binary()}.
take_ident(Bin, Pos) ->
    case Bin of
        <<_:Pos/binary, C, _/binary>> ->
            case pinchpi_lexer_tokens:is_ident_char(C) of
                true -> take_ident(Bin, Pos + 1);
                false -> {binary:part(Bin, 0, Pos), binary:part(Bin, Pos, byte_size(Bin) - Pos)}
            end;
        _ ->
            {Bin, <<>>}
    end.

-spec take_line(binary()) -> {binary(), binary(), boolean()}.
take_line(Bin) ->
    take_line(Bin, 0).

-spec take_line(binary(), non_neg_integer()) -> {binary(), binary(), boolean()}.
take_line(Bin, Pos) ->
    case Bin of
        <<_:Pos/binary, $\n, _/binary>> ->
            Line = binary:part(Bin, 0, Pos + 1),
            Rest = binary:part(Bin, Pos + 1, byte_size(Bin) - Pos - 1),
            {Line, Rest, true};
        <<_:Pos/binary, _, _/binary>> ->
            take_line(Bin, Pos + 1);
        _ ->
            {Bin, <<>>, false}
    end.

-spec skip_horiz_ws(binary()) -> binary().
skip_horiz_ws(<<C, Rest/binary>>) when C =:= $\s; C =:= $\t ->
    skip_horiz_ws(Rest);
skip_horiz_ws(Bin) ->
    Bin.

-spec skip_to_newline(binary()) -> binary().
skip_to_newline(<<$\n, Rest/binary>>) -> Rest;
skip_to_newline(<<$\r, $\n, Rest/binary>>) -> Rest;
skip_to_newline(<<_, Rest/binary>>) -> skip_to_newline(Rest);
skip_to_newline(<<>>) -> <<>>.

-spec try_cast(binary()) -> {ok, atom(), binary()} | error.
try_cast(Bin) ->
    case take_ident(Bin) of
        {<<>>, _} ->
            error;
        {Ident, Rem} ->
            case skip_horiz_ws(Rem) of
                <<")", After/binary>> -> cast_type(string:lowercase(Ident), After);
                _ -> error
            end
    end.

-spec cast_type(binary(), binary()) -> {ok, atom(), binary()} | error.
cast_type(<<"int">>, After) -> {ok, int, After};
cast_type(<<"integer">>, After) -> {ok, int, After};
cast_type(<<"bool">>, After) -> {ok, bool, After};
cast_type(<<"boolean">>, After) -> {ok, bool, After};
cast_type(<<"float">>, After) -> {ok, float, After};
cast_type(<<"double">>, After) -> {ok, float, After};
cast_type(<<"string">>, After) -> {ok, string, After};
cast_type(<<"array">>, After) -> {ok, array, After};
cast_type(<<"object">>, After) -> {ok, object, After};
cast_type(_, _) -> error.

-spec emit(token(), lex()) -> lex().
emit(Token, #lex{tokens = Tokens} = Lex) ->
    Lex#lex{tokens = [Token | Tokens]}.

-spec push_mode(mode(), lex()) -> lex().
push_mode(Mode, #lex{stack = Stack} = Lex) ->
    Lex#lex{stack = [Mode | Stack]}.

-spec pop_mode(lex()) -> lex().
pop_mode(#lex{stack = [_ | Rest]} = Lex) ->
    Lex#lex{stack = Rest}.
