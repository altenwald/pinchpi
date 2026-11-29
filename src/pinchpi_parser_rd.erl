-module(pinchpi_parser_rd).

-export([
    parse/1,
    parse_block/1,
    parse_stmt/1,
    parse_class_members/1,
    parse_param_list/1,
    parse_attr_list/1,
    parse_type_opt/1,
    parse_return_type_opt/1,
    parse_extends_opt/1,
    parse_implements_opt/1,
    parse_name/1,
    syntax_error/1,
    syntax_error/2,
    compile_error/2,
    tok_line/1,
    tok_val/1
]).

-spec ast(atom(), map()) -> pinchpi_struct:struct_map().
ast(Kind, Fields) ->
    pinchpi_struct:ast(Kind, Fields).

-spec parse([pinchpi_lexer:token()]) ->
    {ok, [pinchpi_struct:struct_map()]}
    | {error, {syntax_error | compile_error, pos_integer(), term()}}.
parse(Tokens) ->
    try
        {AST, _Rest} = parse_top_items(Tokens, []),
        {ok, lists:flatten(AST)}
    catch
        error:{pinchpi_syntax, Line, Msg} ->
            case check_bracket_balance(Tokens) of
                {ok, BracketMsg} -> {error, {syntax_error, Line, BracketMsg}};
                none -> {error, {syntax_error, Line, Msg}}
            end;
        error:{pinchpi_compile, Line, Msg} ->
            {error, {compile_error, Line, Msg}}
    end.

check_bracket_balance(Tokens) ->
    check_bracket_balance(Tokens, [], 1).

check_bracket_balance([], [], _LastLine) ->
    none;
check_bracket_balance([], [{Open, OpenLine} | _], LastLine) ->
    OpenS = bracket_str(Open),
    case LastLine > OpenLine of
        true ->
            LB = integer_to_binary(OpenLine),
            {ok, <<"Unclosed '", OpenS/binary, "' on line ", LB/binary>>};
        false ->
            {ok, <<"Unclosed '", OpenS/binary, "'">>}
    end;
check_bracket_balance([Tok | Rest], Stack, _LastLine) ->
    L = tok_line(Tok),
    case bracket_kind(Tok) of
        {open, Open} ->
            check_bracket_balance(Rest, [{Open, L} | Stack], L);
        {close, Close} ->
            handle_close_bracket(Close, L, Rest, Stack);
        none ->
            check_bracket_balance(Rest, Stack, L)
    end.

handle_close_bracket(Close, _L, _Rest, []) ->
    CloseS = bracket_str(Close),
    {ok, <<"Unmatched '", CloseS/binary, "'">>};
handle_close_bracket(Close, L, Rest, [{Open, OpenLine} | StackRest]) ->
    case matches_bracket(Open, Close) of
        true ->
            check_bracket_balance(Rest, StackRest, L);
        false ->
            OpenS = bracket_str(Open),
            CloseS = bracket_str(Close),
            case L =:= OpenLine of
                true ->
                    {ok, <<"Unclosed '", OpenS/binary, "' does not match '", CloseS/binary, "'">>};
                false ->
                    LB = integer_to_binary(OpenLine),
                    {ok,
                        <<"Unclosed '", OpenS/binary, "' on line ", LB/binary, " does not match '",
                            CloseS/binary, "'">>}
            end
    end.

bracket_kind({'(', _}) -> {open, '('};
bracket_kind({'[', _}) -> {open, '['};
bracket_kind({t_attribute, _}) -> {open, '['};
bracket_kind({'{', _}) -> {open, '{'};
bracket_kind({t_curly_open, _}) -> {open, '{'};
bracket_kind({')', _}) -> {close, ')'};
bracket_kind({']', _}) -> {close, ']'};
bracket_kind({'}', _}) -> {close, '}'};
bracket_kind(_) -> none.

matches_bracket('(', ')') -> true;
matches_bracket('[', ']') -> true;
matches_bracket('{', '}') -> true;
matches_bracket(_, _) -> false.

bracket_str('(') -> <<"(">>;
bracket_str('[') -> <<"[">>;
bracket_str('{') -> <<"{">>;
bracket_str(')') -> <<")">>;
bracket_str(']') -> <<"]">>;
bracket_str('}') -> <<"}">>.

%% Delegations used by pinchpi_parser_expr
parse_class_members(T) -> pinchpi_parser_decl:parse_class_members(T).
parse_param_list(T) -> pinchpi_parser_decl:parse_param_list(T).
parse_attr_list(T) -> pinchpi_parser_decl:parse_attr_list(T).
parse_type_opt(T) -> pinchpi_parser_decl:parse_type_opt(T).
parse_return_type_opt(T) -> pinchpi_parser_decl:parse_return_type_opt(T).
parse_extends_opt(T) -> pinchpi_parser_decl:parse_extends_opt(T).
parse_implements_opt(T) -> pinchpi_parser_decl:parse_implements_opt(T).
parse_name(T) -> pinchpi_parser_decl:parse_name(T).

-spec tok_line(pinchpi_lexer:token()) -> pos_integer().
tok_line({_, L}) -> L;
tok_line({_, L, _}) -> L.

-spec tok_val(pinchpi_lexer:token()) -> term().
tok_val({_, _, V}) -> V.

-spec syntax_error([pinchpi_lexer:token()]) -> no_return().
syntax_error([]) ->
    erlang:error({pinchpi_syntax, 1, <<"syntax error, unexpected end of file">>});
syntax_error([Tok | _]) ->
    Line = tok_line(Tok),
    Desc = format_unexpected_tok(Tok),
    Msg = <<"syntax error, unexpected ", Desc/binary>>,
    erlang:error({pinchpi_syntax, Line, Msg}).

-spec syntax_error([pinchpi_lexer:token()], binary()) -> no_return().
syntax_error([], Expected) ->
    erlang:error(
        {pinchpi_syntax, 1,
            <<"syntax error, unexpected end of file, expecting \"", Expected/binary, "\"">>}
    );
syntax_error([Tok | _], Expected) ->
    Line = tok_line(Tok),
    Desc = format_unexpected_tok(Tok),
    Msg = <<"syntax error, unexpected ", Desc/binary, ", expecting \"", Expected/binary, "\"">>,
    erlang:error({pinchpi_syntax, Line, Msg}).

format_unexpected_tok({t_variable, _, V}) ->
    <<"variable \"$", V/binary, "\"">>;
format_unexpected_tok({t_string, _, V}) ->
    <<"identifier \"", V/binary, "\"">>;
format_unexpected_tok({t_lnumber, _, V}) ->
    <<"integer \"", (integer_to_binary(V))/binary, "\"">>;
format_unexpected_tok({t_constant_encapsed_string, _, V}) ->
    <<"single-quoted string \"", V/binary, "\"">>;
format_unexpected_tok({Tag, _}) ->
    <<"token \"", (tok_label(Tag))/binary, "\"">>;
format_unexpected_tok({Tag, _, _}) ->
    <<"token \"", (tok_label(Tag))/binary, "\"">>.

tok_label(t_namespace) -> <<"namespace">>;
tok_label(t_function) -> <<"function">>;
tok_label(t_class) -> <<"class">>;
tok_label(t_return) -> <<"return">>;
tok_label(t_echo) -> <<"echo">>;
tok_label(t_double_arrow) -> <<"=>">>;
tok_label(t_paamayim_nekudotayim) -> <<"::">>;
tok_label(t_object_operator) -> <<"->">>;
tok_label(t_nullsafe_object_operator) -> <<"?->">>;
tok_label(t_ellipsis) -> <<"...">>;
tok_label(Tag) -> atom_to_binary(Tag, utf8).

-spec compile_error(pos_integer(), binary()) -> no_return().
compile_error(Line, Msg) ->
    erlang:error({pinchpi_compile, Line, Msg}).

%%--------------------------------------------------------------------
%% Top-level items
%%--------------------------------------------------------------------

parse_top_items([], Acc) ->
    {lists:reverse(Acc), []};
parse_top_items([{t_inline_html, Line, Text} | Rest], Acc) ->
    Node = ast(inline_html, #{text => Text, line => Line}),
    parse_top_items(Rest, [Node | Acc]);
parse_top_items([{t_open_tag, _} | Rest], Acc) ->
    {Stmts, Rest1} = parse_stmt_list(Rest, []),
    Rest2 =
        case Rest1 of
            [{t_close_tag, _} | R] -> R;
            _ -> Rest1
        end,
    parse_top_items(Rest2, [Stmts | Acc]);
parse_top_items([{t_open_tag_with_echo, Line} | Rest], Acc) ->
    {Exprs, Rest1} = pinchpi_parser_expr:parse_expr_list(Rest),
    Rest2 =
        case Rest1 of
            [{';', _}, {t_close_tag, _} | R] -> R;
            [{t_close_tag, _} | R] -> R;
            [{';', _} | R] -> R;
            [] -> [];
            _ -> syntax_error(Rest1)
        end,
    Node = ast(echo_stmt, #{exprs => Exprs, line => Line}),
    parse_top_items(Rest2, [Node | Acc]);
parse_top_items(Tokens, _Acc) ->
    syntax_error(Tokens).

%%--------------------------------------------------------------------
%% Blocks & Statements
%%--------------------------------------------------------------------

-spec parse_block([pinchpi_lexer:token()]) ->
    {pinchpi_struct:struct_map(), [pinchpi_lexer:token()]}.
parse_block([{'{', Line} | Rest]) ->
    {Stmts, Rest1} = parse_block_stmts(Rest, []),
    case Rest1 of
        [{'}', _} | Rest2] ->
            {ast(block, #{stmts => lists:flatten(Stmts), line => Line}), Rest2};
        _ ->
            syntax_error(Rest1)
    end;
parse_block(Tokens) ->
    syntax_error(Tokens).

parse_block_stmts([{t_close_tag, _} | Rest], Acc) ->
    parse_block_html(Rest, Acc);
parse_block_stmts([{'}', _} | _] = Tokens, Acc) ->
    {lists:reverse(Acc), Tokens};
parse_block_stmts([], Acc) ->
    {lists:reverse(Acc), []};
parse_block_stmts(Tokens, Acc) ->
    {Stmt, Rest} = parse_stmt(Tokens),
    parse_block_stmts(Rest, [Stmt | Acc]).

parse_block_html([{t_inline_html, Line, Text} | Rest], Acc) ->
    Node = ast(inline_html, #{text => Text, line => Line}),
    parse_block_html(Rest, [Node | Acc]);
parse_block_html([{t_open_tag, _} | Rest], Acc) ->
    parse_block_stmts(Rest, Acc);
parse_block_html([{t_open_tag_with_echo, Line} | Rest], Acc) ->
    {Exprs, Rest1} = pinchpi_parser_expr:parse_expr_list(Rest),
    Rest2 = skip_close_echo(Rest1),
    Node = ast(echo_stmt, #{exprs => Exprs, line => Line}),
    parse_block_html(Rest2, [Node | Acc]);
parse_block_html(Tokens, Acc) ->
    {lists:reverse(Acc), Tokens}.

skip_close_echo([{';', _}, {t_close_tag, _} | R]) -> R;
skip_close_echo([{t_close_tag, _} | R]) -> R;
skip_close_echo([{';', _} | R]) -> R;
skip_close_echo(R) -> R.

parse_stmt_list([], Acc) ->
    {lists:reverse(Acc), []};
parse_stmt_list([{'}', _} | _] = Tokens, Acc) ->
    {lists:reverse(Acc), Tokens};
parse_stmt_list([{t_close_tag, _} | _] = Tokens, Acc) ->
    {lists:reverse(Acc), Tokens};
parse_stmt_list(Tokens, Acc) ->
    {Stmt, Rest} = parse_stmt(Tokens),
    parse_stmt_list(Rest, [Stmt | Acc]).

-spec parse_stmt([pinchpi_lexer:token()]) ->
    {pinchpi_struct:struct_map() | [pinchpi_struct:struct_map()], [pinchpi_lexer:token()]}.
parse_stmt([{';', Line} | Rest]) ->
    {ast(block, #{stmts => [], line => Line}), Rest};
parse_stmt([{'{', _} | _] = Tokens) ->
    parse_block(Tokens);
parse_stmt([{t_echo, Line} | Rest]) ->
    {Exprs, Rest1} = pinchpi_parser_expr:parse_expr_list(Rest),
    {ast(echo_stmt, #{exprs => Exprs, line => Line}), expect_stmt_end(Rest1)};
parse_stmt([{t_declare, Line}, {'(', _} | Rest]) ->
    {Node, Rest1} =
        case Rest of
            [{t_string, _, Key}, {'=', _}, {t_lnumber, _, Val}, {')', _} | R0] when
                Key =:= <<"strict_types">>
            ->
                StrictNode = ast(const_def, #{
                    name => <<"__pinchpi_strict_types__">>,
                    value => ast(literal, #{value => Val =:= 1, kind => bool, line => Line}),
                    line => Line
                }),
                {StrictNode, R0};
            _ ->
                {[], skip_parens(Rest, 1)}
        end,
    case Rest1 of
        [{';', _} | R] -> {Node, R};
        [{t_close_tag, _} | _] -> {Node, Rest1};
        [{'{', _} | _] -> parse_block(Rest1);
        _ -> syntax_error(Rest1)
    end;
parse_stmt([{t_global, Line} | Rest]) ->
    {Vars, Rest1} = parse_var_list(Rest, []),
    {ast(global_stmt, #{vars => Vars, line => Line}), expect_stmt_end(Rest1)};
parse_stmt([{t_static, Line}, {t_variable, _, _} | _] = Tokens) ->
    [_ | Rest] = Tokens,
    {Vars, Rest1} = parse_static_var_list(Rest, []),
    {ast(global_stmt, #{vars => Vars, line => Line}), expect_stmt_end(Rest1)};
parse_stmt([{t_unset, Line}, {'(', _} | Rest]) ->
    {Vars, Rest1} = pinchpi_parser_expr:parse_expr_list(Rest),
    Rest2 = expect_rparen(Rest1),
    {ast(unset_stmt, #{vars => Vars, line => Line}), expect_stmt_end(Rest2)};
parse_stmt([{t_const, _} | Rest]) ->
    {Decls, Rest1} = pinchpi_parser_decl:parse_const_decls(Rest),
    {Decls, expect_stmt_end(Rest1)};
parse_stmt([{t_return, Line} | Rest]) ->
    case is_stmt_end(Rest) of
        true ->
            {ast(return_stmt, #{expr => undefined, line => Line}), expect_stmt_end(Rest)};
        false ->
            {Expr, Rest1} = pinchpi_parser_expr:parse_expr(Rest),
            {ast(return_stmt, #{expr => Expr, line => Line}), expect_stmt_end(Rest1)}
    end;
parse_stmt([{t_goto, Line}, {t_string, _, Label} | Rest]) ->
    {ast(goto_stmt, #{label => Label, line => Line}), expect_stmt_end(Rest)};
parse_stmt([{t_string, Line, Name}, {':', _} | Rest]) ->
    {ast(label_stmt, #{name => Name, line => Line}), Rest};
parse_stmt([{t_if, Line} | Rest]) ->
    parse_if(Rest, Line);
parse_stmt([{t_while, Line}, {'(', _} | Rest]) ->
    {Cond, Rest1} = pinchpi_parser_expr:parse_expr(Rest),
    Rest2 = expect_rparen(Rest1),
    {Body, Rest3} = parse_loop_body(Rest2, t_endwhile, Line),
    {ast(while_stmt, #{'cond' => Cond, body => Body, line => Line}), Rest3};
parse_stmt([{t_do, Line} | Rest]) ->
    {Body, Rest1} = parse_stmt(Rest),
    case Rest1 of
        [{t_while, _}, {'(', _} | Rest2] ->
            {Cond, Rest3} = pinchpi_parser_expr:parse_expr(Rest2),
            Rest4 = expect_rparen(Rest3),
            {
                ast(do_while_stmt, #{'cond' => Cond, body => Body, line => Line}),
                expect_stmt_end(Rest4)
            };
        _ ->
            syntax_error(Rest1)
    end;
parse_stmt([{t_switch, Line}, {'(', _} | Rest]) ->
    parse_switch(Rest, Line);
parse_stmt([{t_break, Line} | Rest]) ->
    parse_break_continue(break_stmt, Line, Rest);
parse_stmt([{t_continue, Line} | Rest]) ->
    parse_break_continue(continue_stmt, Line, Rest);
parse_stmt([{t_namespace, _}, {t_ns_separator, _} | _] = Tokens) ->
    parse_expr_stmt(Tokens);
parse_stmt([{t_namespace, Line} | Rest]) ->
    parse_namespace(Rest, Line);
parse_stmt([{t_use, _} | Rest]) ->
    parse_use_stmt(Rest);
parse_stmt([{t_for, Line} | Rest]) ->
    parse_for(Rest, Line);
parse_stmt([{t_foreach, Line} | Rest]) ->
    parse_foreach(Rest, Line);
parse_stmt([{t_try, Line} | Rest]) ->
    parse_try(Rest, Line);
parse_stmt([{t_attribute, _} | _] = Tokens) ->
    {Attrs, Rest} = pinchpi_parser_decl:parse_attr_list(Tokens),
    parse_attributed_stmt(Rest, Attrs);
parse_stmt([{t_function, Line} | Rest]) ->
    pinchpi_parser_decl:parse_function_def(Rest, Line, #{});
parse_stmt([{Mod, _} | _] = Tokens) when
    Mod =:= t_abstract orelse Mod =:= t_final orelse Mod =:= t_readonly
->
    parse_attributed_stmt(Tokens, []);
parse_stmt([{Kind, _} | _] = Tokens) when
    Kind =:= t_class orelse Kind =:= t_interface orelse Kind =:= t_trait orelse Kind =:= t_enum
->
    pinchpi_parser_decl:parse_class_like(Tokens, [], #{});
parse_stmt(Tokens) ->
    parse_expr_stmt(Tokens).

parse_expr_stmt(Tokens) ->
    {Expr, Rest} = pinchpi_parser_expr:parse_expr(Tokens),
    {Expr, expect_stmt_end(Rest)}.

parse_attributed_stmt([{t_function, Line} | Rest], _Attrs) ->
    pinchpi_parser_decl:parse_function_def(Rest, Line, #{});
parse_attributed_stmt([{t_const, _} | Rest], _Attrs) ->
    {Decls, Rest1} = pinchpi_parser_decl:parse_const_decls(Rest),
    {Decls, expect_stmt_end(Rest1)};
parse_attributed_stmt(Tokens, Attrs) ->
    {Mods, Rest} = collect_class_mods(Tokens, #{}),
    pinchpi_parser_decl:parse_class_like(Rest, Attrs, Mods).

collect_class_mods([{t_abstract, _} | Rest], Acc) ->
    collect_class_mods(Rest, Acc#{abstract => true});
collect_class_mods([{t_final, _} | Rest], Acc) ->
    collect_class_mods(Rest, Acc#{final => true});
collect_class_mods([{t_readonly, _} | Rest], Acc) ->
    collect_class_mods(Rest, Acc#{readonly => true});
collect_class_mods(Tokens, Acc) ->
    {Acc, Tokens}.

%%--------------------------------------------------------------------
%% Control Flow
%%--------------------------------------------------------------------

parse_if([{'(', _} | Rest], Line) ->
    {Cond, Rest1} = pinchpi_parser_expr:parse_expr(Rest),
    Rest2 = expect_rparen(Rest1),
    case Rest2 of
        [{':', _} | AltRest] ->
            {Then, R1} = parse_alt_if_branch(AltRest, Line),
            {ElseIfs, R2} = parse_alt_elseifs(R1, []),
            {Else, R3} =
                case R2 of
                    [{t_else, ELine}, {':', _} | R2a] ->
                        parse_alt_block([t_endif], R2a, ELine);
                    _ ->
                        {undefined, R2}
                end,
            R4 =
                case R3 of
                    [{t_endif, _} | R3a] -> expect_stmt_end(R3a);
                    _ -> syntax_error(R3)
                end,
            FinalElse = fold_elseifs(ElseIfs, Else),
            Node = ast(if_stmt, #{
                'cond' => Cond, then_branch => Then, else_branch => FinalElse, line => Line
            }),
            {Node, R4};
        _ ->
            {Then, Rest3} = parse_stmt(Rest2),
            {ElseIfs, Rest4} = parse_elseifs(Rest3, []),
            {Else, Rest5} =
                case Rest4 of
                    [{t_else, _} | R] -> parse_stmt(R);
                    _ -> {undefined, Rest4}
                end,
            FinalElse = fold_elseifs(ElseIfs, Else),
            Node = ast(if_stmt, #{
                'cond' => Cond, then_branch => Then, else_branch => FinalElse, line => Line
            }),
            {Node, Rest5}
    end;
parse_if(Tokens, _Line) ->
    syntax_error(Tokens).

fold_elseifs(ElseIfs, Else) ->
    lists:foldr(
        fun({EILine, EICond, EIThen}, Acc) ->
            ast(if_stmt, #{
                'cond' => EICond, then_branch => EIThen, else_branch => Acc, line => EILine
            })
        end,
        Else,
        ElseIfs
    ).

parse_alt_elseifs([{t_elseif, Line}, {'(', _} | Rest], Acc) ->
    {Cond, Rest1} = pinchpi_parser_expr:parse_expr(Rest),
    Rest2 = expect_rparen(Rest1),
    case Rest2 of
        [{':', _} | Rest3] ->
            {Then, Rest4} = parse_alt_if_branch(Rest3, Line),
            parse_alt_elseifs(Rest4, [{Line, Cond, Then} | Acc]);
        _ ->
            syntax_error(Rest2)
    end;
parse_alt_elseifs(Tokens, Acc) ->
    {lists:reverse(Acc), Tokens}.

parse_alt_if_branch(Tokens, Line) ->
    parse_alt_block([t_elseif, t_else, t_endif], Tokens, Line).

parse_loop_body([{':', _} | Rest], EndTag, Line) ->
    {Block, Rest1} = parse_alt_block([EndTag], Rest, Line),
    case Rest1 of
        [{EndTag, _} | Rest2] -> {Block, expect_stmt_end(Rest2)};
        _ -> syntax_error(Rest1)
    end;
parse_loop_body(Tokens, _EndTag, _Line) ->
    parse_stmt(Tokens).

parse_alt_block(EndTags, Tokens, Line) ->
    parse_alt_block_loop(EndTags, Tokens, [], Line).

parse_alt_block_loop(_EndTags, [], Acc, Line) ->
    {ast(block, #{stmts => lists:flatten(lists:reverse(Acc)), line => Line}), []};
parse_alt_block_loop(EndTags, [{t_close_tag, _} | Rest], Acc, Line) ->
    parse_alt_html(EndTags, Rest, Acc, Line);
parse_alt_block_loop(EndTags, [Tok | _] = Tokens, Acc, Line) ->
    case lists:member(element(1, Tok), EndTags) of
        true ->
            {ast(block, #{stmts => lists:flatten(lists:reverse(Acc)), line => Line}), Tokens};
        false ->
            {Stmt, Rest} = parse_stmt(Tokens),
            parse_alt_block_loop(EndTags, Rest, [Stmt | Acc], Line)
    end.

parse_alt_html(EndTags, [{t_inline_html, HLine, Text} | Rest], Acc, Line) ->
    Node = ast(inline_html, #{text => Text, line => HLine}),
    parse_alt_html(EndTags, Rest, [Node | Acc], Line);
parse_alt_html(EndTags, [{t_open_tag, _} | Rest], Acc, Line) ->
    parse_alt_block_loop(EndTags, Rest, Acc, Line);
parse_alt_html(EndTags, [{t_open_tag_with_echo, ELine} | Rest], Acc, Line) ->
    {Exprs, Rest1} = pinchpi_parser_expr:parse_expr_list(Rest),
    Rest2 = skip_close_echo(Rest1),
    Node = ast(echo_stmt, #{exprs => Exprs, line => ELine}),
    parse_alt_html(EndTags, Rest2, [Node | Acc], Line);
parse_alt_html(_EndTags, Tokens, Acc, Line) ->
    {ast(block, #{stmts => lists:flatten(lists:reverse(Acc)), line => Line}), Tokens}.

parse_elseifs([{t_elseif, Line}, {'(', _} | Rest], Acc) ->
    {Cond, Rest1} = pinchpi_parser_expr:parse_expr(Rest),
    Rest2 = expect_rparen(Rest1),
    {Then, Rest3} = parse_stmt(Rest2),
    parse_elseifs(Rest3, [{Line, Cond, Then} | Acc]);
parse_elseifs(Tokens, Acc) ->
    {lists:reverse(Acc), Tokens}.

parse_switch(Rest, Line) ->
    {Expr, Rest1} = pinchpi_parser_expr:parse_expr(Rest),
    Rest2 = expect_rparen(Rest1),
    case Rest2 of
        [{'{', _} | Rest3] ->
            Rest4 = skip_opt_semi(Rest3),
            {Cases, Rest5} = parse_switch_cases('}', Rest4, []),
            {ast(switch_stmt, #{expr => Expr, cases => Cases, line => Line}), Rest5};
        [{':', _} | Rest3] ->
            Rest4 = skip_opt_semi(Rest3),
            {Cases, Rest5} = parse_switch_cases(t_endswitch, Rest4, []),
            Rest6 = expect_stmt_end(Rest5),
            {ast(switch_stmt, #{expr => Expr, cases => Cases, line => Line}), Rest6};
        _ ->
            syntax_error(Rest2)
    end.

skip_opt_semi([{';', _} | R]) -> R;
skip_opt_semi(R) -> R.

parse_switch_cases(EndTok, [{EndTok, _} | Rest], Acc) ->
    {lists:reverse(Acc), Rest};
parse_switch_cases(EndTok, [{t_case, Line} | Rest], Acc) ->
    {Cond, Rest1} = pinchpi_parser_expr:parse_expr(Rest),
    Rest2 = expect_case_sep(Rest1),
    {Stmts, Rest3} = parse_case_stmts(EndTok, Rest2, []),
    Case = ast(switch_case, #{'cond' => Cond, stmts => lists:flatten(Stmts), line => Line}),
    parse_switch_cases(EndTok, Rest3, [Case | Acc]);
parse_switch_cases(EndTok, [{t_default, Line} | Rest], Acc) ->
    Rest1 = expect_case_sep(Rest),
    {Stmts, Rest2} = parse_case_stmts(EndTok, Rest1, []),
    Case = ast(switch_case, #{'cond' => undefined, stmts => lists:flatten(Stmts), line => Line}),
    parse_switch_cases(EndTok, Rest2, [Case | Acc]);
parse_switch_cases(_EndTok, Tokens, _Acc) ->
    syntax_error(Tokens).

expect_case_sep([{':', _} | Rest]) ->
    Rest;
expect_case_sep([{';', Line} | Rest]) ->
    Msg =
        <<"Case statements followed by a semicolon (;) are deprecated, use a colon (:) instead">>,
    Prev =
        case erlang:get(pinchpi_parser_warnings) of
            L when is_list(L) -> L;
            _ -> []
        end,
    erlang:put(pinchpi_parser_warnings, [{8192, Msg, Line} | Prev]),
    Rest;
expect_case_sep(Tokens) ->
    syntax_error(Tokens).

parse_case_stmts(EndTok, [{EndTok, _} | _] = Tokens, Acc) ->
    {lists:reverse(Acc), Tokens};
parse_case_stmts(EndTok, [{t_close_tag, _} | Rest], Acc) ->
    parse_case_html(EndTok, Rest, Acc);
parse_case_stmts(_EndTok, [{t_case, _} | _] = Tokens, Acc) ->
    {lists:reverse(Acc), Tokens};
parse_case_stmts(_EndTok, [{t_default, _} | _] = Tokens, Acc) ->
    {lists:reverse(Acc), Tokens};
parse_case_stmts(EndTok, Tokens, Acc) ->
    {Stmt, Rest} = parse_stmt(Tokens),
    parse_case_stmts(EndTok, Rest, [Stmt | Acc]).

parse_case_html(EndTok, [{t_inline_html, Line, Text} | Rest], Acc) ->
    Node = ast(inline_html, #{text => Text, line => Line}),
    parse_case_html(EndTok, Rest, [Node | Acc]);
parse_case_html(EndTok, [{t_open_tag, _} | Rest], Acc) ->
    parse_case_stmts(EndTok, Rest, Acc);
parse_case_html(EndTok, [{t_open_tag_with_echo, Line} | Rest], Acc) ->
    {Exprs, Rest1} = pinchpi_parser_expr:parse_expr_list(Rest),
    Rest2 = skip_close_echo(Rest1),
    Node = ast(echo_stmt, #{exprs => Exprs, line => Line}),
    parse_case_html(EndTok, Rest2, [Node | Acc]);
parse_case_html(_EndTok, Tokens, Acc) ->
    {lists:reverse(Acc), Tokens}.

parse_for([{'(', _} | Rest], Line) ->
    {Init, Rest1} = parse_opt_expr_list(Rest, ';'),
    {Cond, Rest2} = parse_opt_expr_list(Rest1, ';'),
    {Step, Rest3} = parse_opt_expr_list(Rest2, ')'),
    {Body, Rest4} = parse_loop_body(Rest3, t_endfor, Line),
    {
        ast(for_stmt, #{init => Init, 'cond' => Cond, step => Step, body => Body, line => Line}),
        Rest4
    };
parse_for(Tokens, _Line) ->
    syntax_error(Tokens).

parse_opt_expr_list([{Sep, _} | Rest], Sep) ->
    {[], Rest};
parse_opt_expr_list(Tokens, Sep) ->
    {Exprs, Rest} = pinchpi_parser_expr:parse_expr_list(Tokens),
    case Rest of
        [{Sep, _} | Rest1] -> {Exprs, Rest1};
        _ -> syntax_error(Rest)
    end.

parse_foreach([{'(', _} | Rest], Line) ->
    {Expr, Rest1} = pinchpi_parser_expr:parse_expr(Rest),
    case Rest1 of
        [{t_as, _} | Rest2] ->
            {Key, Val, ByRef, Rest3} = parse_foreach_target(Rest2),
            Rest4 = expect_rparen(Rest3),
            {Body, Rest5} = parse_loop_body(Rest4, t_endforeach, Line),
            Node = ast(foreach_stmt, #{
                expr => Expr,
                key => Key,
                value => Val,
                by_ref => ByRef,
                body => Body,
                line => Line
            }),
            {Node, Rest5};
        _ ->
            syntax_error(Rest1)
    end;
parse_foreach(Tokens, _Line) ->
    syntax_error(Tokens).

parse_foreach_target([{'&', L} | Rest]) ->
    {Val, Rest1} = pinchpi_parser_expr:parse_expr(Rest),
    case Rest1 of
        [{t_double_arrow, _} | _] -> compile_error(L, <<"Key element cannot be a reference">>);
        _ -> {undefined, Val, true, Rest1}
    end;
parse_foreach_target(Tokens) ->
    {First, Rest} = pinchpi_parser_expr:parse_expr(Tokens),
    case Rest of
        [{t_double_arrow, _}, {'&', _} | Rest1] ->
            {Val, Rest2} = pinchpi_parser_expr:parse_expr(Rest1),
            {First, Val, true, Rest2};
        [{t_double_arrow, _} | Rest1] ->
            {Val, Rest2} = pinchpi_parser_expr:parse_expr(Rest1),
            {First, Val, false, Rest2};
        _ ->
            {undefined, First, false, Rest}
    end.

parse_try(Tokens, Line) ->
    {Body, Rest1} = parse_block(Tokens),
    {Catches, Rest2} = parse_catches(Rest1, []),
    {Finally, Rest3} =
        case Rest2 of
            [{t_finally, _} | R] -> parse_block(R);
            _ -> {undefined, Rest2}
        end,
    {
        ast(try_stmt, #{body => Body, catches => Catches, finally_body => Finally, line => Line}),
        Rest3
    }.

parse_catches([{t_catch, Line}, {'(', _} | Rest], Acc) ->
    {Types, Rest1} = parse_catch_types(Rest, []),
    {Var, Rest2} =
        case Rest1 of
            [{t_variable, VLine, VName} | R2] ->
                {ast(variable, #{name => VName, line => VLine}), R2};
            _ ->
                {undefined, Rest1}
        end,
    Rest3 = expect_rparen(Rest2),
    {Body, Rest4} = parse_block(Rest3),
    Clause = ast(catch_clause, #{types => Types, var => Var, body => Body, line => Line}),
    parse_catches(Rest4, [Clause | Acc]);
parse_catches(Tokens, Acc) ->
    {lists:reverse(Acc), Tokens}.

parse_catch_types(Tokens, Acc) ->
    {Name, Rest} = parse_name(Tokens),
    Acc1 = [Name | Acc],
    case Rest of
        [{'|', _} | R] -> parse_catch_types(R, Acc1);
        _ -> {lists:reverse(Acc1), Rest}
    end.

%%--------------------------------------------------------------------
%% Helpers
%%--------------------------------------------------------------------

parse_break_continue(Kind, Line, [{t_lnumber, _, Level} | Rest]) ->
    {ast(Kind, #{level => Level, line => Line}), expect_stmt_end(Rest)};
parse_break_continue(Kind, Line, Rest) ->
    {ast(Kind, #{level => 1, line => Line}), expect_stmt_end(Rest)}.

parse_namespace([{'{', _} | _] = Tokens, Line) ->
    {Block, Rest} = parse_block(Tokens),
    {[ast(namespace_stmt, #{name => <<>>, line => Line}), Block], Rest};
parse_namespace(Tokens, Line) ->
    {Name, Rest} = parse_name(Tokens),
    case Rest of
        [{'{', _} | _] ->
            {Block, Rest1} = parse_block(Rest),
            {[ast(namespace_stmt, #{name => Name, line => Line}), Block], Rest1};
        _ ->
            {ast(namespace_stmt, #{name => Name, line => Line}), expect_stmt_end(Rest)}
    end.

parse_var_list([{'$', _} | Rest], Acc) ->
    {Inner, Rest1} = pinchpi_parser_expr:parse_expr(Rest, 1900),
    parse_var_list_tail(Rest1, [{var_var, Inner} | Acc]);
parse_var_list([{t_variable, _Line, Name} | Rest], Acc) ->
    parse_var_list_tail(Rest, [Name | Acc]);
parse_var_list(Tokens, _Acc) ->
    syntax_error(Tokens).

parse_var_list_tail([{',', _} | R], Acc) ->
    parse_var_list(R, Acc);
parse_var_list_tail(Rest, Acc) ->
    {lists:reverse(Acc), Rest}.

parse_static_var_list([{t_variable, _, Name} | Rest], Acc) ->
    {Entry, Rest1} =
        case Rest of
            [{'=', _} | R] ->
                {Expr, R1} = pinchpi_parser_expr:parse_expr(R),
                {{static, Name, Expr}, R1};
            _ ->
                {{static, Name, undefined}, Rest}
        end,
    Acc1 = [Entry | Acc],
    case Rest1 of
        [{',', _} | R2] -> parse_static_var_list(R2, Acc1);
        _ -> {lists:reverse(Acc1), Rest1}
    end;
parse_static_var_list(Tokens, _Acc) ->
    syntax_error(Tokens).

is_stmt_end([{';', _} | _]) -> true;
is_stmt_end([{t_close_tag, _} | _]) -> true;
is_stmt_end([]) -> true;
is_stmt_end(_) -> false.

expect_stmt_end([{';', _} | Rest]) -> Rest;
expect_stmt_end([{t_close_tag, _} | _] = Tokens) -> Tokens;
expect_stmt_end([]) -> [];
expect_stmt_end(Tokens) -> syntax_error(Tokens).

expect_rparen([{')', _} | Rest]) -> Rest;
expect_rparen(Tokens) -> syntax_error(Tokens, <<")">>).

skip_parens([{')', _} | Rest], 1) -> Rest;
skip_parens([{')', _} | Rest], D) -> skip_parens(Rest, D - 1);
skip_parens([{'(', _} | Rest], D) -> skip_parens(Rest, D + 1);
skip_parens([_ | Rest], D) -> skip_parens(Rest, D);
skip_parens([], _D) -> syntax_error([]).

skip_until_semi([{';', _} | Rest]) -> Rest;
skip_until_semi([_ | Rest]) -> skip_until_semi(Rest);
skip_until_semi([]) -> [].

parse_use_stmt([{t_function, _} | Rest]) ->
    {[], skip_until_semi(Rest)};
parse_use_stmt([{t_const, _} | Rest]) ->
    {[], skip_until_semi(Rest)};
parse_use_stmt(Tokens) ->
    {Imports, Rest} = parse_use_list(Tokens, []),
    Rest1 = expect_stmt_end(Rest),
    case Imports of
        [] -> {[], Rest1};
        _ -> {#{kind => use_imports, imports => Imports}, Rest1}
    end.

parse_use_list(Tokens, Acc) ->
    {Name, Rest} = parse_name(Tokens),
    CleanName = string:trim(Name, leading, [$\\]),
    case Rest of
        [{t_ns_separator, _}, {'{', _} | R1] ->
            {GroupImports, R2} = parse_use_group(<<CleanName/binary, "\\">>, R1, []),
            {lists:reverse(Acc) ++ GroupImports, R2};
        [{'{', _} | R1] ->
            Prefix =
                case binary:last(CleanName) of
                    $\\ -> CleanName;
                    _ -> <<CleanName/binary, "\\">>
                end,
            {GroupImports, R2} = parse_use_group(Prefix, R1, []),
            {lists:reverse(Acc) ++ GroupImports, R2};
        [{t_as, _}, {t_string, _, Alias} | R1] ->
            Acc1 = [{Alias, <<"\\", CleanName/binary>>} | Acc],
            parse_use_list_next(R1, Acc1);
        _ ->
            Alias = last_ns_part(CleanName),
            Acc1 = [{Alias, <<"\\", CleanName/binary>>} | Acc],
            parse_use_list_next(Rest, Acc1)
    end.

parse_use_list_next([{',', _} | Rest], Acc) ->
    parse_use_list(Rest, Acc);
parse_use_list_next(Rest, Acc) ->
    {lists:reverse(Acc), Rest}.

parse_use_group(_Prefix, [{'}', _} | Rest], Acc) ->
    {lists:reverse(Acc), Rest};
parse_use_group(Prefix, [{Tag, _} | Rest], Acc) when Tag =:= t_function; Tag =:= t_const ->
    {_Name, R1} = parse_name(Rest),
    R2 = skip_use_alias(R1),
    parse_use_group_next(Prefix, R2, Acc);
parse_use_group(Prefix, Tokens, Acc) ->
    {Sub, Rest} = parse_name(Tokens),
    Full = <<Prefix/binary, Sub/binary>>,
    {Alias, R1} =
        case Rest of
            [{t_as, _}, {t_string, _, A} | R] -> {A, R};
            _ -> {last_ns_part(Sub), Rest}
        end,
    parse_use_group_next(Prefix, R1, [{Alias, <<"\\", Full/binary>>} | Acc]).

parse_use_group_next(Prefix, [{',', _} | Rest], Acc) ->
    parse_use_group(Prefix, Rest, Acc);
parse_use_group_next(_Prefix, [{'}', _} | Rest], Acc) ->
    {lists:reverse(Acc), Rest};
parse_use_group_next(_Prefix, Rest, Acc) ->
    {lists:reverse(Acc), Rest}.

skip_use_alias([{t_as, _}, {t_string, _, _} | Rest]) -> Rest;
skip_use_alias(Rest) -> Rest.

last_ns_part(Name) ->
    case binary:split(Name, <<"\\">>, [global]) of
        [] -> Name;
        Parts -> lists:last(Parts)
    end.
