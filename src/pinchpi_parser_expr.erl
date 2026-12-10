-module(pinchpi_parser_expr).

-export([
    parse_expr/1,
    parse_expr/2,
    parse_expr_list/1,
    parse_arg_list/1,
    parse_member_name/1
]).

-type token() :: pinchpi_lexer:token().
-type ast() :: pinchpi_struct:struct_map().
-export_type([token/0, ast/0]).

-spec parse_expr([token()]) -> {ast(), [token()]}.
parse_expr(Tokens) ->
    parse_expr(Tokens, 0).

-spec parse_expr([token()], integer()) -> {ast(), [token()]}.
parse_expr(Tokens, MinBP) ->
    {LHS, Rest} = parse_prefix(Tokens),
    parse_infix(LHS, Rest, MinBP).

-spec parse_expr_list([token()]) -> {[ast()], [token()]}.
parse_expr_list(Tokens) ->
    {First, Rest} = parse_expr(Tokens),
    parse_expr_list_tail(Rest, [First]).

-spec parse_expr_list_tail([token()], [ast()]) -> {[ast()], [token()]}.
parse_expr_list_tail([{',', _} | Rest], Acc) ->
    {Next, Rest1} = parse_expr(Rest),
    parse_expr_list_tail(Rest1, [Next | Acc]);
parse_expr_list_tail(Tokens, Acc) ->
    {lists:reverse(Acc), Tokens}.

-spec parse_arg_list([token()]) -> {[ast()] | first_class_callable, [token()]}.
parse_arg_list([{t_ellipsis, _}, {')', _} | _] = Tokens) ->
    {first_class_callable, tl(Tokens)};
parse_arg_list([{')', _} | _] = Tokens) ->
    {[], Tokens};
parse_arg_list(Tokens) ->
    {First, Rest} = parse_arg(Tokens),
    parse_arg_list_tail(Rest, [First]).

-spec parse_arg_list_tail([token()], [ast()]) -> {[ast()], [token()]}.
parse_arg_list_tail([{',', _}, {')', _} | _] = Tokens, Acc) ->
    {lists:reverse(Acc), tl(Tokens)};
parse_arg_list_tail([{',', _} | Rest], Acc) ->
    {Next, Rest1} = parse_arg(Rest),
    parse_arg_list_tail(Rest1, [Next | Acc]);
parse_arg_list_tail(Tokens, Acc) ->
    {lists:reverse(Acc), Tokens}.

-spec parse_arg([token()]) -> {ast(), [token()]}.
parse_arg([{'?', L} | Rest]) ->
    {pinchpi_struct:ast(literal, #{value => <<"?">>, kind => raw, line => L}), Rest};
parse_arg([{t_ellipsis, L} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest),
    {pinchpi_struct:ast(arg, #{value => Expr, unpack => true, line => L}), Rest1};
parse_arg([{t_string, L, Name}, {':', _}, {'?', _} | Rest]) ->
    Val = pinchpi_struct:ast(literal, #{value => <<"?">>, kind => raw, line => L}),
    {pinchpi_struct:ast(arg, #{name => Name, value => Val, line => L}), Rest};
parse_arg([{t_string, L, Name}, {':', _} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest),
    {pinchpi_struct:ast(arg, #{name => Name, value => Expr, line => L}), Rest1};
parse_arg(Tokens) ->
    {Expr, Rest} = parse_expr(Tokens),
    Line = maps:get(line, Expr, 1),
    {pinchpi_struct:ast(arg, #{value => Expr, line => Line}), Rest}.

%% Prefix / Primary parsing

-spec parse_prefix([token()]) -> {ast(), [token()]}.
parse_prefix([{'(', _} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest),
    Rest2 = expect(')', Rest1),
    {Expr, Rest2};
parse_prefix([{t_cast, L, Type} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest, 1700),
    {pinchpi_struct:ast(cast_expr, #{type => Type, expr => Expr, line => L}), Rest1};
parse_prefix([{t_print, L} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest, 350),
    {pinchpi_struct:ast(echo_stmt, #{exprs => [Expr], line => L}), Rest1};
parse_prefix([{t_throw, L} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest, 1700),
    {pinchpi_struct:ast(throw_expr, #{expr => Expr, line => L}), Rest1};
parse_prefix([{OpTok, L} | Rest]) when
    OpTok =:= t_include orelse OpTok =:= t_include_once orelse
        OpTok =:= t_require orelse OpTok =:= t_require_once
->
    Kind = include_kind(OpTok),
    {Expr, Rest1} = parse_expr(Rest, 350),
    Left = pinchpi_struct:ast(literal, #{value => Kind, kind => raw, line => L}),
    {
        pinchpi_struct:ast(binary_op, #{op => include, left => Left, right => Expr, line => L}),
        Rest1
    };
parse_prefix([{t_yield, L} | Rest]) ->
    parse_yield(L, Rest);
parse_prefix([{'@', L} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest, 390),
    {pinchpi_struct:ast(unary_op, #{op => '@', expr => Expr, line => L}), Rest1};
parse_prefix([{'!', L} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest, 1600),
    {pinchpi_struct:ast(unary_op, #{op => '!', expr => Expr, line => L}), Rest1};
parse_prefix([{OpTok, L} | Rest]) when
    OpTok =:= '~' orelse
        OpTok =:= '+' orelse
        OpTok =:= '-' orelse
        OpTok =:= t_clone orelse
        OpTok =:= t_inc orelse
        OpTok =:= t_dec
->
    Op = unary_op_name(OpTok),
    {Expr, Rest1} = parse_expr(Rest, 1700),
    {pinchpi_struct:ast(unary_op, #{op => Op, expr => Expr, line => L}), Rest1};
parse_prefix([{t_attribute, _} | _] = Tokens) ->
    {_Attrs, Rest} = pinchpi_parser_rd:parse_attr_list(Tokens),
    parse_prefix(Rest);
parse_prefix([{t_fn, L} | Rest]) ->
    parse_arrow_fn(false, L, Rest);
parse_prefix([{t_static, _}, {t_fn, L} | Rest]) ->
    parse_arrow_fn(true, L, Rest);
parse_prefix([{t_function, L} | Rest]) ->
    parse_closure(false, L, Rest);
parse_prefix([{t_static, _}, {t_function, L} | Rest]) ->
    parse_closure(true, L, Rest);
parse_prefix([{t_new, L} | Rest]) ->
    parse_new(L, Rest);
parse_prefix([{t_match, L} | Rest]) ->
    parse_match(L, Rest);
parse_prefix([{'[', L} | Rest]) ->
    {Items, Rest1} = parse_array_items(']', Rest),
    {pinchpi_struct:ast(array_lit, #{items => Items, line => L}), Rest1};
parse_prefix([{t_array, L} | Rest]) ->
    Rest1 = expect('(', Rest),
    {Items, Rest2} = parse_array_items(')', Rest1),
    {pinchpi_struct:ast(array_lit, #{items => Items, line => L}), Rest2};
parse_prefix([{t_list, L} | Rest]) ->
    Rest1 = expect('(', Rest),
    {Items, Rest2} = parse_array_items(')', Rest1),
    {pinchpi_struct:ast(array_lit, #{items => Items, line => L}), Rest2};
parse_prefix([{t_isset, L} | Rest]) ->
    Rest1 = expect('(', Rest),
    {Exprs, Rest2} = parse_expr_list(Rest1),
    Rest3 = expect(')', Rest2),
    {pinchpi_struct:ast(isset_expr, #{exprs => Exprs, line => L}), Rest3};
parse_prefix([{t_empty, L} | Rest]) ->
    Rest1 = expect('(', Rest),
    {Expr, Rest2} = parse_expr(Rest1),
    Rest3 = expect(')', Rest2),
    {pinchpi_struct:ast(empty_expr, #{expr => Expr, line => L}), Rest3};
parse_prefix([{'"', L} | Rest]) ->
    {Parts, Rest1} = parse_encapsed('"', Rest, []),
    {pinchpi_struct:ast(interp_string, #{parts => Parts, line => L}), Rest1};
parse_prefix([{t_start_heredoc, L} | Rest]) ->
    {Parts, Rest1} = parse_encapsed(t_end_heredoc, Rest, []),
    {pinchpi_struct:ast(interp_string, #{parts => Parts, line => L}), Rest1};
parse_prefix(Tokens) ->
    parse_atom_or_name(Tokens).

-spec parse_atom_or_name([token()]) -> {ast(), [token()]}.
parse_atom_or_name([{t_lnumber, L, V} | Rest]) ->
    {pinchpi_struct:ast(literal, #{value => V, kind => int, line => L}), Rest};
parse_atom_or_name([{t_dnumber, L, V} | Rest]) ->
    {pinchpi_struct:ast(literal, #{value => V, kind => float, line => L}), Rest};
parse_atom_or_name([{t_constant_encapsed_string, L, V} | Rest]) ->
    {pinchpi_struct:ast(literal, #{value => V, kind => string, line => L}), Rest};
parse_atom_or_name([{t_variable, L, Name} | Rest]) ->
    {pinchpi_struct:ast(variable, #{name => Name, line => L}), Rest};
parse_atom_or_name([{'$', L} | Rest]) ->
    {Inner, Rest1} = parse_var_var_inner(Rest),
    {pinchpi_struct:ast(variable, #{name => Inner, line => L}), Rest1};
parse_atom_or_name([{t_line, L} | Rest]) ->
    {pinchpi_struct:ast(literal, #{value => L, kind => int, line => L}), Rest};
parse_atom_or_name([{t_file, L} | Rest]) ->
    {pinchpi_struct:ast(literal, #{value => <<>>, kind => file_c, line => L}), Rest};
parse_atom_or_name([{t_dir, L} | Rest]) ->
    {pinchpi_struct:ast(literal, #{value => <<>>, kind => dir_c, line => L}), Rest};
parse_atom_or_name([{t_func_c, L} | Rest]) ->
    {pinchpi_struct:ast(literal, #{value => <<>>, kind => func_c, line => L}), Rest};
parse_atom_or_name([{t_method_c, L} | Rest]) ->
    {pinchpi_struct:ast(literal, #{value => <<>>, kind => method_c, line => L}), Rest};
parse_atom_or_name([{t_class_c, L} | Rest]) ->
    {pinchpi_struct:ast(literal, #{value => <<>>, kind => class_c, line => L}), Rest};
parse_atom_or_name([{Tag, L} | Rest]) when
    Tag =:= t_ns_c orelse Tag =:= t_trait_c
->
    {pinchpi_struct:ast(literal, #{value => <<>>, kind => string, line => L}), Rest};
parse_atom_or_name([{t_exit, L}, {'(', _} | Rest]) ->
    {Args, Rest1} = parse_arg_list(Rest),
    Rest2 = expect(')', Rest1),
    {pinchpi_struct:ast(call, #{name => <<"exit">>, args => Args, line => L}), Rest2};
parse_atom_or_name([{t_exit, L} | Rest]) ->
    {pinchpi_struct:ast(call, #{name => <<"exit">>, args => [], line => L}), Rest};
parse_atom_or_name([{t_static, L}, {t_paamayim_nekudotayim, _} | Rest]) ->
    parse_static_after(<<"static">>, L, Rest);
parse_atom_or_name([Tok | _] = Tokens) when
    element(1, Tok) =:= t_string orelse element(1, Tok) =:= t_ns_separator orelse
        element(1, Tok) =:= t_namespace
->
    {Name, Rest} = pinchpi_parser_rd:parse_name(Tokens),
    Line = pinchpi_parser_rd:tok_line(Tok),
    case Rest of
        [{'(', _} | Rest1] ->
            {Args, Rest2} = parse_arg_list(Rest1),
            Rest3 = expect(')', Rest2),
            {pinchpi_struct:ast(call, #{name => Name, args => Args, line => Line}), Rest3};
        [{t_paamayim_nekudotayim, _} | Rest1] ->
            parse_static_after(Name, Line, Rest1);
        _ ->
            {ident_or_const(Name, Line), Rest}
    end;
parse_atom_or_name(Tokens) ->
    pinchpi_parser_rd:syntax_error(Tokens).

parse_var_var_inner([{'{', _} | Rest]) ->
    parse_braced_expr(Rest);
parse_var_var_inner(Tokens) ->
    parse_prefix(Tokens).

parse_braced_expr(Rest) ->
    {Expr, Rest1} = parse_expr(Rest),
    {Expr, expect('}', Rest1)}.

%% Infix / Postfix Pratt loop

-spec parse_infix(ast(), [token()], integer()) -> {ast(), [token()]}.
parse_infix(LHS, [{t_inc, L} | Rest], MinBP) when 1900 > MinBP ->
    LHS1 = pinchpi_struct:ast(unary_op, #{op => post_inc, expr => LHS, line => L}),
    parse_infix(LHS1, Rest, MinBP);
parse_infix(LHS, [{t_dec, L} | Rest], MinBP) when 1900 > MinBP ->
    LHS1 = pinchpi_struct:ast(unary_op, #{op => post_dec, expr => LHS, line => L}),
    parse_infix(LHS1, Rest, MinBP);
parse_infix(LHS, [{'[', L} | Rest], MinBP) when 1900 > MinBP ->
    {Idx, Rest2} = parse_opt_index(Rest),
    LHS1 = pinchpi_struct:ast(array_access, #{target => LHS, index => Idx, line => L}),
    parse_infix(LHS1, Rest2, MinBP);
parse_infix(LHS, [{'(', L} | Rest], MinBP) when 1900 > MinBP ->
    {Args, Rest1} = parse_arg_list(Rest),
    Rest2 = expect(')', Rest1),
    LHS1 = make_call(LHS, Args, L),
    parse_infix(LHS1, Rest2, MinBP);
parse_infix(LHS, [{Op, L} | Rest], MinBP) when
    (Op =:= t_object_operator orelse Op =:= t_nullsafe_object_operator) andalso 1900 > MinBP
->
    NS = Op =:= t_nullsafe_object_operator,
    {Member, Rest1} = parse_member_name(Rest),
    LHS1 = pinchpi_struct:ast(prop_access, #{
        target => LHS, prop => Member, nullsafe => NS, line => L
    }),
    parse_infix(LHS1, Rest1, MinBP);
parse_infix(LHS, [{t_paamayim_nekudotayim, L} | Rest], MinBP) when 1900 > MinBP ->
    {LHS1, Rest1} = parse_static_after(LHS, L, Rest),
    parse_infix(LHS1, Rest1, MinBP);
parse_infix(LHS, [{'?', L} | Rest], MinBP) when 500 >= MinBP ->
    case Rest of
        [{':', _} | Rest1] ->
            {Else, Rest2} = parse_expr(Rest1, 500),
            LHS1 = pinchpi_struct:ast(ternary, #{
                'cond' => LHS, then_expr => LHS, else_expr => Else, line => L
            }),
            parse_infix(LHS1, Rest2, MinBP);
        _ ->
            {Then, Rest1} = parse_expr(Rest),
            Rest2 = expect(':', Rest1),
            {Else, Rest3} = parse_expr(Rest2, 500),
            LHS1 = pinchpi_struct:ast(ternary, #{
                'cond' => LHS, then_expr => Then, else_expr => Else, line => L
            }),
            parse_infix(LHS1, Rest3, MinBP)
    end;
parse_infix(LHS, [{'=', L}, {'&', _} | Rest], MinBP) when 400 >= MinBP ->
    {RHS, Rest1} = parse_expr(Rest, 400),
    LHS1 = pinchpi_struct:ast(assign_ref, #{var => LHS, expr => RHS, line => L}),
    parse_infix(LHS1, Rest1, MinBP);
parse_infix(LHS, [{t_instanceof, L} | Rest], MinBP) when 1650 > MinBP ->
    {Cls, Rest1} = parse_instanceof_rhs(Rest),
    LHS1 = pinchpi_struct:ast(binary_op, #{
        op => instanceof, left => LHS, right => Cls, line => L
    }),
    parse_infix(LHS1, Rest1, MinBP);
parse_infix(LHS, [{'|', L}, {'>', _} | Rest], MinBP) when 1150 > MinBP ->
    {RHS, Rest1} = parse_expr(Rest, 1151),
    Arg = pinchpi_struct:ast(arg, #{value => LHS, line => L}),
    LHS1 = pinchpi_struct:ast(call, #{name => RHS, args => [Arg], line => L}),
    parse_infix(LHS1, Rest1, MinBP);
parse_infix(LHS, [{Tok, L} | Rest] = Tokens, MinBP) ->
    case infix_bp(Tok) of
        {LBP, RBP, Kind, Op} when LBP >= MinBP ->
            {RHS, Rest1} = parse_expr(Rest, RBP),
            LHS1 = build_infix(Kind, Op, LHS, RHS, L),
            parse_infix(LHS1, Rest1, MinBP);
        _ ->
            {LHS, Tokens}
    end;
parse_infix(LHS, Tokens, _MinBP) ->
    {LHS, Tokens}.

-spec build_infix(binop | assign | compound, atom(), ast(), ast(), pos_integer()) -> ast().
build_infix(binop, Op, L, R, Line) ->
    pinchpi_struct:ast(binary_op, #{op => Op, left => L, right => R, line => Line});
build_infix(assign, _, L, R, Line) ->
    pinchpi_struct:ast(assign, #{var => L, expr => R, line => Line});
build_infix(compound, Op, L, R, Line) ->
    RHS = pinchpi_struct:ast(binary_op, #{op => Op, left => L, right => R, line => Line}),
    pinchpi_struct:ast(assign, #{var => L, expr => RHS, line => Line}).

-spec infix_bp(atom()) -> {integer(), integer(), binop | assign | compound, atom()} | none.
infix_bp(t_logical_or) -> {100, 101, binop, 'or'};
infix_bp(t_logical_xor) -> {200, 201, binop, 'xor'};
infix_bp(t_logical_and) -> {300, 301, binop, 'and'};
infix_bp('=') -> {400, 400, assign, '='};
infix_bp(t_plus_equal) -> {400, 400, compound, '+'};
infix_bp(t_minus_equal) -> {400, 400, compound, '-'};
infix_bp(t_mul_equal) -> {400, 400, compound, '*'};
infix_bp(t_div_equal) -> {400, 400, compound, '/'};
infix_bp(t_mod_equal) -> {400, 400, compound, '%'};
infix_bp(t_concat_equal) -> {400, 400, compound, '.'};
infix_bp(t_and_equal) -> {400, 400, compound, '&'};
infix_bp(t_or_equal) -> {400, 400, compound, '|'};
infix_bp(t_xor_equal) -> {400, 400, compound, '^'};
infix_bp(t_sl_equal) -> {400, 400, compound, '<<'};
infix_bp(t_sr_equal) -> {400, 400, compound, '>>'};
infix_bp(t_pow_equal) -> {400, 400, compound, '**'};
infix_bp(t_coalesce_equal) -> {400, 400, compound, '??'};
infix_bp(t_coalesce) -> {600, 600, binop, '??'};
infix_bp(t_boolean_or) -> {700, 701, binop, '||'};
infix_bp(t_boolean_and) -> {800, 801, binop, '&&'};
infix_bp('|') -> {900, 901, binop, '|'};
infix_bp('^') -> {1000, 1001, binop, '^'};
infix_bp('&') -> {1100, 1101, binop, '&'};
infix_bp(t_is_equal) -> {1200, 1201, binop, '=='};
infix_bp(t_is_not_equal) -> {1200, 1201, binop, '!='};
infix_bp(t_is_identical) -> {1200, 1201, binop, '==='};
infix_bp(t_is_not_identical) -> {1200, 1201, binop, '!=='};
infix_bp(t_spaceship) -> {1200, 1201, binop, '<=>'};
infix_bp('<') -> {1300, 1301, binop, '<'};
infix_bp('>') -> {1300, 1301, binop, '>'};
infix_bp(t_is_smaller_or_equal) -> {1300, 1301, binop, '<='};
infix_bp(t_is_greater_or_equal) -> {1300, 1301, binop, '>='};
infix_bp(t_sl) -> {1400, 1401, binop, '<<'};
infix_bp(t_sr) -> {1400, 1401, binop, '>>'};
infix_bp('+') -> {1500, 1501, binop, '+'};
infix_bp('-') -> {1500, 1501, binop, '-'};
infix_bp('.') -> {1500, 1501, binop, '.'};
infix_bp('*') -> {1600, 1601, binop, '*'};
infix_bp('/') -> {1600, 1601, binop, '/'};
infix_bp('%') -> {1600, 1601, binop, '%'};
infix_bp(t_pow) -> {1800, 1800, binop, '**'};
infix_bp(_) -> none.

%% Special expression forms

-spec parse_static_after(binary() | ast(), pos_integer(), [token()]) -> {ast(), [token()]}.
parse_static_after(Class, L, [{t_class, _} | Rest]) ->
    {pinchpi_struct:ast(static_access, #{class => Class, member => <<"class">>, line => L}), Rest};
parse_static_after(Class, L, [{t_variable, _, VName}, {'(', _} | Rest1]) ->
    {Args, Rest2} = parse_arg_list(Rest1),
    Rest3 = expect(')', Rest2),
    MethodVar = pinchpi_struct:ast(variable, #{name => VName, line => L}),
    {
        pinchpi_struct:ast(static_call, #{
            class => Class, method => MethodVar, args => Args, line => L
        }),
        Rest3
    };
parse_static_after(Class, L, [{t_variable, _, VName} | Rest]) ->
    Member = <<"$", VName/binary>>,
    {pinchpi_struct:ast(static_access, #{class => Class, member => Member, line => L}), Rest};
parse_static_after(Class, L, [{'$', _}, {'{', _} | Rest]) ->
    {Inner, Rest1} = parse_expr(Rest),
    Rest2 = expect('}', Rest1),
    Dollar = pinchpi_struct:ast(literal, #{value => <<"$">>, kind => string, line => L}),
    MemberExpr = pinchpi_struct:ast(binary_op, #{
        op => '.', left => Dollar, right => Inner, line => L
    }),
    {pinchpi_struct:ast(static_access, #{class => Class, member => MemberExpr, line => L}), Rest2};
parse_static_after(Class, L, [{'{', _} | Rest]) ->
    {MemberExpr, Rest1} = parse_expr(Rest),
    Rest2 = expect('}', Rest1),
    {pinchpi_struct:ast(static_access, #{class => Class, member => MemberExpr, line => L}), Rest2};
parse_static_after(Class, L, Tokens) ->
    {Member, Rest} = parse_member_name(Tokens),
    case Rest of
        [{'(', _} | Rest1] ->
            {Args, Rest2} = parse_arg_list(Rest1),
            Rest3 = expect(')', Rest2),
            {
                pinchpi_struct:ast(static_call, #{
                    class => Class, method => Member, args => Args, line => L
                }),
                Rest3
            };
        _ ->
            {
                pinchpi_struct:ast(static_access, #{class => Class, member => Member, line => L}),
                Rest
            }
    end.

-spec parse_instanceof_rhs([token()]) -> {binary() | ast(), [token()]}.
parse_instanceof_rhs([{t_variable, _, _} | _] = Tokens) ->
    parse_expr(Tokens, 1700);
parse_instanceof_rhs([Tok | _] = Tokens) when
    element(1, Tok) =:= t_string orelse element(1, Tok) =:= t_ns_separator orelse
        element(1, Tok) =:= t_namespace
->
    pinchpi_parser_rd:parse_name(Tokens);
parse_instanceof_rhs(Tokens) ->
    parse_expr(Tokens, 1700).

-spec parse_yield(pos_integer(), [token()]) -> {ast(), [token()]}.
parse_yield(L, [{Tok, _} | _] = Tokens) when
    Tok =:= ';' orelse Tok =:= ')' orelse Tok =:= ']'
->
    {pinchpi_struct:ast(unary_op, #{op => yield, expr => undefined, line => L}), Tokens};
parse_yield(L, [{t_string, _, <<"from">>} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest, 25),
    {pinchpi_struct:ast(unary_op, #{op => yield, expr => Expr, line => L}), Rest1};
parse_yield(L, Tokens) ->
    {Expr1, Rest} = parse_expr(Tokens, 25),
    case Rest of
        [{t_double_arrow, _} | Rest1] ->
            {Expr2, Rest2} = parse_expr(Rest1, 25),
            {
                pinchpi_struct:ast(binary_op, #{
                    op => yield_kv, left => Expr1, right => Expr2, line => L
                }),
                Rest2
            };
        _ ->
            {pinchpi_struct:ast(unary_op, #{op => yield, expr => Expr1, line => L}), Rest}
    end.

-spec parse_arrow_fn(boolean(), pos_integer(), [token()]) -> {ast(), [token()]}.
parse_arrow_fn(Static, L, Tokens) ->
    {ByRef, Rest0} = opt_by_ref(Tokens),
    Rest1 = expect('(', Rest0),
    {Params, Rest3} = pinchpi_parser_rd:parse_param_list(Rest1),
    {RetType, Rest4} = pinchpi_parser_rd:parse_return_type_opt(Rest3),
    Rest5 = expect(t_double_arrow, Rest4),
    {Expr, Rest6} = parse_expr(Rest5),
    {
        pinchpi_struct:ast(arrow_fn, #{
            params => Params,
            return_type => RetType,
            expr => Expr,
            static => Static,
            by_ref => ByRef,
            line => L
        }),
        Rest6
    }.

-spec parse_closure(boolean(), pos_integer(), [token()]) -> {ast(), [token()]}.
parse_closure(Static, L, Tokens) ->
    {ByRef, Rest0} = opt_by_ref(Tokens),
    Rest1 = expect('(', Rest0),
    {Params, Rest3} = pinchpi_parser_rd:parse_param_list(Rest1),
    {UseVars, Rest4} = parse_use_opt(Rest3),
    {RetType, Rest5} = pinchpi_parser_rd:parse_return_type_opt(Rest4),
    {Body, Rest6} = pinchpi_parser_rd:parse_block(Rest5),
    {
        pinchpi_struct:ast(closure_expr, #{
            params => Params,
            use_vars => UseVars,
            return_type => RetType,
            body => Body,
            static => Static,
            by_ref => ByRef,
            line => L
        }),
        Rest6
    }.

opt_by_ref([{'&', _} | R]) -> {true, R};
opt_by_ref(Tokens) -> {false, Tokens}.

-spec parse_use_opt([token()]) -> {[ast()], [token()]}.
parse_use_opt([{t_use, _}, {'(', _} | Rest]) ->
    {Vars, Rest1} = parse_use_list(Rest, []),
    {Vars, expect(')', Rest1)};
parse_use_opt(Tokens) ->
    {[], Tokens}.

-spec parse_use_list([token()], [ast()]) -> {[ast()], [token()]}.
parse_use_list([{'&', _}, {t_variable, L, N} | Rest], Acc) ->
    V = (pinchpi_struct:ast(variable, #{name => N, line => L}))#{by_ref => true},
    parse_use_tail(Rest, [V | Acc]);
parse_use_list([{t_variable, L, N} | Rest], Acc) ->
    V = pinchpi_struct:ast(variable, #{name => N, line => L}),
    parse_use_tail(Rest, [V | Acc]);
parse_use_list(Tokens, _Acc) ->
    pinchpi_parser_rd:syntax_error(Tokens).

-spec parse_use_tail([token()], [ast()]) -> {[ast()], [token()]}.
parse_use_tail([{',', _} | Rest], Acc) ->
    parse_use_list(Rest, Acc);
parse_use_tail(Tokens, Acc) ->
    {lists:reverse(Acc), Tokens}.

-spec parse_new(pos_integer(), [token()]) -> {ast(), [token()]}.
parse_new(L, [{t_attribute, _} | _] = Tokens) ->
    {Attrs, Rest} = pinchpi_parser_rd:parse_attr_list(Tokens),
    parse_new_with_attrs(L, Attrs, Rest);
parse_new(L, Tokens) ->
    parse_new_with_attrs(L, [], Tokens).

-spec parse_new_with_attrs(pos_integer(), [ast()], [token()]) -> {ast(), [token()]}.
parse_new_with_attrs(L, Attrs, [{t_class, CL} | Rest]) ->
    {Args, Rest1} = opt_call_args(Rest),
    {Ext, Rest2} = pinchpi_parser_rd:parse_extends_opt(Rest1),
    {Impl, Rest3} = pinchpi_parser_rd:parse_implements_opt(Rest2),
    Rest4 = expect('{', Rest3),
    {Members, Rest6} = pinchpi_parser_rd:parse_class_members(Rest4),
    ClsDef = pinchpi_struct:ast(class_def, #{
        name => <<"anonymous">>,
        extends => Ext,
        implements => Impl,
        members => Members,
        attributes => Attrs,
        line => CL
    }),
    {pinchpi_struct:ast(new_expr, #{class => ClsDef, args => Args, line => L}), Rest6};
parse_new_with_attrs(L, _Attrs, [{t_variable, _, _} | _] = Tokens) ->
    {ClsExpr, Rest} = parse_new_target(Tokens),
    {Args, Rest1} = opt_call_args(Rest),
    {pinchpi_struct:ast(new_expr, #{class => ClsExpr, args => Args, line => L}), Rest1};
parse_new_with_attrs(L, _Attrs, [{t_static, _} | Rest]) ->
    {Args, Rest1} = opt_call_args(Rest),
    {pinchpi_struct:ast(new_expr, #{class => <<"static">>, args => Args, line => L}), Rest1};
parse_new_with_attrs(L, _Attrs, Tokens) ->
    {Name, Rest} = pinchpi_parser_rd:parse_name(Tokens),
    {Args, Rest1} = opt_call_args(Rest),
    {pinchpi_struct:ast(new_expr, #{class => Name, args => Args, line => L}), Rest1}.

opt_call_args([{'(', _} | R0]) ->
    {A, R1} = parse_arg_list(R0),
    {A, expect(')', R1)};
opt_call_args(Rest) ->
    {[], Rest}.

parse_new_target(Tokens) ->
    {LHS, Rest} = parse_prefix(Tokens),
    parse_new_postfix(LHS, Rest).

parse_new_postfix(LHS, [{Op, L} | Rest]) when
    Op =:= t_object_operator orelse Op =:= t_nullsafe_object_operator
->
    {Member, Rest1} = parse_member_name(Rest),
    LHS1 = pinchpi_struct:ast(prop_access, #{
        target => LHS, prop => Member, nullsafe => Op =:= t_nullsafe_object_operator, line => L
    }),
    parse_new_postfix(LHS1, Rest1);
parse_new_postfix(LHS, [{'[', L} | Rest]) ->
    {Idx, Rest2} = parse_opt_index(Rest),
    LHS1 = pinchpi_struct:ast(array_access, #{target => LHS, index => Idx, line => L}),
    parse_new_postfix(LHS1, Rest2);
parse_new_postfix(LHS, Rest) ->
    {LHS, Rest}.

parse_opt_index([{']', _} | Rest]) ->
    {undefined, Rest};
parse_opt_index(Tokens) ->
    {Idx, Rest1} = parse_expr(Tokens),
    {Idx, expect(']', Rest1)}.

-spec parse_match(pos_integer(), [token()]) -> {ast(), [token()]}.
parse_match(L, Tokens) ->
    Rest0 = expect('(', Tokens),
    {Subj, Rest1} = parse_expr(Rest0),
    Rest2 = expect(')', Rest1),
    Rest3 = expect('{', Rest2),
    {Arms, Rest4} = parse_match_arms(Rest3, []),
    Rest5 = expect('}', Rest4),
    {pinchpi_struct:ast(match_expr, #{subject => Subj, arms => Arms, line => L}), Rest5}.

-spec parse_match_arms([token()], [{[ast()] | default, ast()}]) ->
    {[{[ast()] | default, ast()}], [token()]}.
parse_match_arms([{'}', _} | _] = Tokens, Acc) ->
    {lists:reverse(Acc), Tokens};
parse_match_arms([{t_default, _} | Rest], Acc) ->
    {Body, Rest1} = parse_match_arm_body(Rest),
    parse_match_tail(Rest1, [{default, Body} | Acc]);
parse_match_arms(Tokens, Acc) ->
    {Conds, Rest} = parse_expr_list(Tokens),
    {Body, Rest1} = parse_match_arm_body(Rest),
    parse_match_tail(Rest1, [{Conds, Body} | Acc]).

parse_match_arm_body([{',', _} | Rest]) ->
    parse_match_arm_body(Rest);
parse_match_arm_body(Rest) ->
    Rest1 = expect(t_double_arrow, Rest),
    parse_expr(Rest1).

-spec parse_match_tail([token()], [{[ast()] | default, ast()}]) ->
    {[{[ast()] | default, ast()}], [token()]}.
parse_match_tail([{',', _} | Rest], Acc) ->
    parse_match_arms(Rest, Acc);
parse_match_tail(Tokens, Acc) ->
    {lists:reverse(Acc), Tokens}.

-spec parse_array_items(atom(), [token()]) -> {[ast()], [token()]}.
parse_array_items(EndTok, [{EndTok, _} | Rest]) ->
    {[], Rest};
parse_array_items(EndTok, Tokens) ->
    {First, Rest} = parse_array_item(Tokens),
    parse_array_tail(EndTok, Rest, [First]).

-spec parse_array_tail(atom(), [token()], [ast()]) -> {[ast()], [token()]}.
parse_array_tail(EndTok, [{',', _}, {EndTok, _} | Rest], Acc) ->
    {lists:reverse(Acc), Rest};
parse_array_tail(EndTok, [{',', _} | Rest], Acc) ->
    {Item, Rest1} = parse_array_item(Rest),
    parse_array_tail(EndTok, Rest1, [Item | Acc]);
parse_array_tail(EndTok, [{EndTok, _} | Rest], Acc) ->
    {lists:reverse(Acc), Rest};
parse_array_tail(_EndTok, Tokens, _Acc) ->
    pinchpi_parser_rd:syntax_error(Tokens).

-spec parse_array_item([token()]) -> {ast(), [token()]}.
parse_array_item([{',', L} | _] = Tokens) ->
    {pinchpi_struct:ast(array_item, #{value => undefined, line => L}), Tokens};
parse_array_item([{t_ellipsis, L} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest),
    {pinchpi_struct:ast(array_item, #{value => Expr, unpack => true, line => L}), Rest1};
parse_array_item([{'&', L} | Rest]) ->
    {Expr, Rest1} = parse_expr(Rest),
    {pinchpi_struct:ast(array_item, #{value => Expr, by_ref => true, line => L}), Rest1};
parse_array_item(Tokens) ->
    {Expr1, Rest} = parse_expr(Tokens),
    case Rest of
        [{t_double_arrow, L}, {'&', _} | Rest1] ->
            {Expr2, Rest2} = parse_expr(Rest1),
            {
                pinchpi_struct:ast(array_item, #{
                    key => Expr1, value => Expr2, by_ref => true, line => L
                }),
                Rest2
            };
        [{t_double_arrow, L} | Rest1] ->
            {Expr2, Rest2} = parse_expr(Rest1),
            {pinchpi_struct:ast(array_item, #{key => Expr1, value => Expr2, line => L}), Rest2};
        _ ->
            Line = maps:get(line, Expr1, 1),
            {pinchpi_struct:ast(array_item, #{value => Expr1, line => Line}), Rest}
    end.

-spec parse_encapsed(atom(), [token()], [ast()]) -> {[ast()], [token()]}.
parse_encapsed(EndTok, [{EndTok, _} | Rest], Acc) ->
    {lists:reverse(Acc), Rest};
parse_encapsed(EndTok, [{t_encapsed_and_whitespace, L, V} | Rest], Acc) ->
    Part = pinchpi_struct:ast(literal, #{value => V, kind => string, line => L}),
    parse_encapsed(EndTok, Rest, [Part | Acc]);
parse_encapsed(EndTok, [{t_variable, L, V}, {t_object_operator, OpL} | Rest], Acc) ->
    {Member, Rest1} = parse_member_name(Rest),
    Var = pinchpi_struct:ast(variable, #{name => V, line => L}),
    Part = pinchpi_struct:ast(prop_access, #{
        target => Var, prop => Member, nullsafe => false, line => OpL
    }),
    parse_encapsed(EndTok, Rest1, [Part | Acc]);
parse_encapsed(EndTok, [{t_variable, L, V} | Rest], Acc) ->
    Part = pinchpi_struct:ast(variable, #{name => V, line => L}),
    parse_encapsed(EndTok, Rest, [Part | Acc]);
parse_encapsed(EndTok, [{t_curly_open, _} | Rest], Acc) ->
    {Expr, Rest1} = parse_expr(Rest),
    Rest2 = expect('}', Rest1),
    parse_encapsed(EndTok, Rest2, [Expr | Acc]);
parse_encapsed(_EndTok, Tokens, _Acc) ->
    pinchpi_parser_rd:syntax_error(Tokens).

-spec parse_member_name([token()]) -> {binary() | ast(), [token()]}.
parse_member_name([{t_string, _, V} | Rest]) ->
    {V, Rest};
parse_member_name([{t_variable, L, Name} | Rest]) ->
    {pinchpi_struct:ast(variable, #{name => Name, line => L}), Rest};
parse_member_name([{'{', _} | Rest]) ->
    parse_braced_expr(Rest);
parse_member_name([{'$', L}, {'{', _} | Rest]) ->
    {Expr, Rest1} = parse_braced_expr(Rest),
    {pinchpi_struct:ast(variable, #{name => Expr, line => L}), Rest1};
parse_member_name([{Kw, _} | Rest]) ->
    case keyword_name(Kw) of
        {ok, Bin} -> {Bin, Rest};
        error -> pinchpi_parser_rd:syntax_error([{Kw, 1} | Rest])
    end;
parse_member_name(Tokens) ->
    pinchpi_parser_rd:syntax_error(Tokens).

-spec keyword_name(atom()) -> {ok, binary()} | error.
keyword_name(t_throw) -> {ok, <<"throw">>};
keyword_name(t_list) -> {ok, <<"list">>};
keyword_name(t_match) -> {ok, <<"match">>};
keyword_name(t_fn) -> {ok, <<"fn">>};
keyword_name(t_empty) -> {ok, <<"empty">>};
keyword_name(t_isset) -> {ok, <<"isset">>};
keyword_name(t_clone) -> {ok, <<"clone">>};
keyword_name(t_new) -> {ok, <<"new">>};
keyword_name(t_default) -> {ok, <<"default">>};
keyword_name(t_yield) -> {ok, <<"yield">>};
keyword_name(t_use) -> {ok, <<"use">>};
keyword_name(t_enum) -> {ok, <<"enum">>};
keyword_name(t_readonly) -> {ok, <<"readonly">>};
keyword_name(t_array) -> {ok, <<"array">>};
keyword_name(t_callable) -> {ok, <<"callable">>};
keyword_name(t_namespace) -> {ok, <<"namespace">>};
keyword_name(t_public) -> {ok, <<"public">>};
keyword_name(t_private) -> {ok, <<"private">>};
keyword_name(t_protected) -> {ok, <<"protected">>};
keyword_name(t_final) -> {ok, <<"final">>};
keyword_name(t_static) -> {ok, <<"static">>};
keyword_name(t_abstract) -> {ok, <<"abstract">>};
keyword_name(t_echo) -> {ok, <<"echo">>};
keyword_name(t_print) -> {ok, <<"print">>};
keyword_name(t_if) -> {ok, <<"if">>};
keyword_name(t_else) -> {ok, <<"else">>};
keyword_name(t_elseif) -> {ok, <<"elseif">>};
keyword_name(t_while) -> {ok, <<"while">>};
keyword_name(t_for) -> {ok, <<"for">>};
keyword_name(t_foreach) -> {ok, <<"foreach">>};
keyword_name(t_switch) -> {ok, <<"switch">>};
keyword_name(t_case) -> {ok, <<"case">>};
keyword_name(t_break) -> {ok, <<"break">>};
keyword_name(t_continue) -> {ok, <<"continue">>};
keyword_name(t_return) -> {ok, <<"return">>};
keyword_name(t_try) -> {ok, <<"try">>};
keyword_name(t_catch) -> {ok, <<"catch">>};
keyword_name(t_finally) -> {ok, <<"finally">>};
keyword_name(t_global) -> {ok, <<"global">>};
keyword_name(t_unset) -> {ok, <<"unset">>};
keyword_name(t_const) -> {ok, <<"const">>};
keyword_name(t_function) -> {ok, <<"function">>};
keyword_name(t_class) -> {ok, <<"class">>};
keyword_name(t_interface) -> {ok, <<"interface">>};
keyword_name(t_trait) -> {ok, <<"trait">>};
keyword_name(t_declare) -> {ok, <<"declare">>};
keyword_name(t_include) -> {ok, <<"include">>};
keyword_name(t_include_once) -> {ok, <<"include_once">>};
keyword_name(t_require) -> {ok, <<"require">>};
keyword_name(t_require_once) -> {ok, <<"require_once">>};
keyword_name(t_eval) -> {ok, <<"eval">>};
keyword_name(t_exit) -> {ok, <<"exit">>};
keyword_name(t_and) -> {ok, <<"and">>};
keyword_name(t_or) -> {ok, <<"or">>};
keyword_name(t_xor) -> {ok, <<"xor">>};
keyword_name(t_as) -> {ok, <<"as">>};
keyword_name(t_do) -> {ok, <<"do">>};
keyword_name(t_extends) -> {ok, <<"extends">>};
keyword_name(t_implements) -> {ok, <<"implements">>};
keyword_name(t_instanceof) -> {ok, <<"instanceof">>};
keyword_name(t_insteadof) -> {ok, <<"insteadof">>};
keyword_name(t_var) -> {ok, <<"var">>};
keyword_name(t_goto) -> {ok, <<"goto">>};
keyword_name(_) -> error.

%% Helpers

-spec expect(atom(), [token()]) -> [token()].
expect(Tag, [{Tag, _} | Rest]) ->
    Rest;
expect(Tag, [{Tag, _, _} | Rest]) ->
    Rest;
expect(Tag, Tokens) when is_atom(Tag) ->
    pinchpi_parser_rd:syntax_error(Tokens, atom_to_binary(Tag, utf8)).

-spec make_call(ast(), [ast()] | first_class_callable, pos_integer()) -> ast().
make_call(
    #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', target := T, prop := M, nullsafe := NS},
    Args,
    Line
) ->
    pinchpi_struct:ast(method_call, #{
        target => T, method => M, args => Args, nullsafe => NS, line => Line
    });
make_call(Callee, Args, Line) ->
    pinchpi_struct:ast(call, #{name => Callee, args => Args, line => Line}).

-spec ident_or_const(binary(), pos_integer()) -> ast().
ident_or_const(Name, Line) ->
    case string:lowercase(Name) of
        <<"true">> -> pinchpi_struct:ast(literal, #{value => true, kind => bool, line => Line});
        <<"false">> -> pinchpi_struct:ast(literal, #{value => false, kind => bool, line => Line});
        <<"null">> -> pinchpi_struct:ast(literal, #{value => null, kind => null, line => Line});
        <<"exit">> -> pinchpi_struct:ast(call, #{name => <<"exit">>, args => [], line => Line});
        <<"die">> -> pinchpi_struct:ast(call, #{name => <<"exit">>, args => [], line => Line});
        _ -> pinchpi_struct:ast(literal, #{value => Name, kind => const, line => Line})
    end.

-spec include_kind(atom()) -> atom().
include_kind(t_include) -> include;
include_kind(t_include_once) -> include_once;
include_kind(t_require) -> require;
include_kind(t_require_once) -> require_once.

-spec unary_op_name(atom()) -> atom().
unary_op_name('!') -> '!';
unary_op_name('~') -> '~';
unary_op_name('@') -> '@';
unary_op_name('+') -> '+';
unary_op_name('-') -> '-';
unary_op_name(t_clone) -> clone;
unary_op_name(t_inc) -> pre_inc;
unary_op_name(t_dec) -> pre_dec.
