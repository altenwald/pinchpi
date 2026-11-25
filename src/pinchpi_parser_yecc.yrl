Nonterminals
    program top_items top_item stmt_list stmt block
    else_if_list opt_else opt_finally catch_list catch_clause catch_types
    opt_expr_list expr_list expr primary
    opt_expr foreach_target
    array_items array_item_list array_item
    arg_list arg_nonempty arg
    param_list param_nonempty param opt_visibility opt_readonly opt_type opt_return_type opt_default
    type_expr simple_type
    opt_use use_list use_var
    attr_list attribute
    class_members class_member enum_members enum_member
    opt_extends opt_implements opt_iface_extends name_list use_imports use_import const_decls const_decl
    match_arms match_arm_list match_arm match_conds
    switch_cases switch_case
    iface_members iface_member
    encapsed_parts encapsed_part
    name member_name close_echo var_list declare_list declare_item.

Terminals
    t_inline_html t_open_tag t_open_tag_with_echo t_close_tag
    t_lnumber t_dnumber t_constant_encapsed_string t_encapsed_and_whitespace
    t_start_heredoc t_end_heredoc t_curly_open
    t_variable t_string t_ns_separator t_attribute t_cast
    t_echo t_print t_return t_if t_elseif t_else t_while t_do t_for t_foreach t_as
    t_switch t_break t_continue t_goto
    t_try t_catch t_finally t_throw
    t_declare t_global t_unset t_isset t_empty t_const t_var t_list t_clone
    t_include t_include_once t_require t_require_once
    t_function t_fn t_use t_match t_new t_class t_interface t_trait t_abstract t_final t_yield
    t_namespace t_extends t_implements
    t_enum t_case t_default t_array t_callable t_public t_protected t_private t_static t_readonly
    t_line t_file t_dir t_func_c t_class_c t_method_c t_ns_c t_trait_c
    t_is_identical t_is_not_identical t_spaceship t_ellipsis
    t_sl_equal t_sr_equal t_pow_equal t_coalesce_equal
    t_nullsafe_object_operator t_object_operator t_paamayim_nekudotayim
    t_is_equal t_is_not_equal t_is_smaller_or_equal t_is_greater_or_equal
    t_boolean_and t_boolean_or t_coalesce t_double_arrow
    t_inc t_dec t_plus_equal t_minus_equal t_mul_equal t_div_equal t_mod_equal
    t_concat_equal t_and_equal t_or_equal t_xor_equal t_sl t_sr t_pow
    t_logical_or t_logical_xor t_logical_and t_instanceof
    ';' ',' ':' '?' '(' ')' '[' ']' '{' '}' '"'
    '+' '-' '*' '/' '%' '=' '<' '>' '!' '&' '|' '^' '~' '.' '@'.

Rootsymbol program.

Expect 13.

Right 25 t_yield.
Right 50 t_double_arrow.
Left 100 t_logical_or.
Left 200 t_logical_xor.
Left 300 t_logical_and.
Right 350 t_print t_include t_include_once t_require t_require_once.
Right 400 '=' t_plus_equal t_minus_equal t_mul_equal t_div_equal t_mod_equal
      t_concat_equal t_and_equal t_or_equal t_xor_equal t_sl_equal t_sr_equal
      t_pow_equal t_coalesce_equal.
Left 500 '?' ':'.
Right 600 t_coalesce.
Left 700 t_boolean_or.
Left 800 t_boolean_and.
Left 900 '|'.
Left 1000 '^'.
Left 1100 '&'.
Nonassoc 1200 t_is_equal t_is_not_equal t_is_identical t_is_not_identical t_spaceship.
Nonassoc 1300 '<' t_is_smaller_or_equal '>' t_is_greater_or_equal.
Left 1400 t_sl t_sr.
Left 1500 '+' '-' '.'.
Left 1600 '*' '/' '%'.
Right 1700 '!' '~' '@' t_throw t_cast t_clone.
Nonassoc 1800 t_instanceof.
Right 1900 t_pow.
Left 2000 t_inc t_dec '[' '(' t_object_operator t_nullsafe_object_operator.

program -> top_items : lists:flatten('$1').

top_items -> '$empty' : [].
top_items -> top_items top_item : '$1' ++ ['$2'].

top_item -> t_inline_html : ast(inline_html, #{text => val('$1'), line => line('$1')}).
top_item -> t_open_tag stmt_list t_close_tag : lists:flatten('$2').
top_item -> t_open_tag stmt_list : lists:flatten('$2').
top_item -> t_open_tag_with_echo expr_list close_echo :
    ast(echo_stmt, #{exprs => '$2', line => line('$1')}).

close_echo -> t_close_tag : ok.
close_echo -> ';' t_close_tag : ok.

stmt_list -> '$empty' : [].
stmt_list -> stmt_list stmt : '$1' ++ lists:flatten(['$2']).

block -> '{' stmt_list '}' :
    ast(block, #{stmts => lists:flatten('$2'), line => line('$1')}).

stmt -> ';' : [].
stmt -> block : '$1'.
stmt -> expr ';' : '$1'.
stmt -> t_echo expr_list ';' : ast(echo_stmt, #{exprs => '$2', line => line('$1')}).
stmt -> t_declare '(' declare_list ')' ';' : [].
stmt -> t_global var_list ';' : ast(global_stmt, #{vars => '$2', line => line('$1')}).
stmt -> t_static t_variable ';' :
    ast(global_stmt, #{vars => [{static, val('$2'), undefined}], line => line('$1')}).
stmt -> t_static t_variable '=' expr ';' :
    ast(global_stmt, #{vars => [{static, val('$2'), '$4'}], line => line('$1')}).
stmt -> t_unset '(' expr_list ')' ';' : ast(unset_stmt, #{vars => '$3', line => line('$1')}).
stmt -> t_const const_decls ';' : '$2'.
stmt -> attr_list t_const const_decls ';' : '$3'.
stmt -> t_return ';' : ast(return_stmt, #{expr => undefined, line => line('$1')}).
stmt -> t_return expr ';' : ast(return_stmt, #{expr => '$2', line => line('$1')}).
stmt -> t_goto t_string ';' : ast(goto_stmt, #{label => val('$2'), line => line('$1')}).
stmt -> t_string ':' : ast(label_stmt, #{name => val('$1'), line => line('$1')}).
stmt -> t_if '(' expr ')' stmt else_if_list opt_else :
    build_if('$3', '$5', '$6', '$7', line('$1')).
stmt -> t_while '(' expr ')' stmt :
    ast(while_stmt, #{'cond' => '$3', body => '$5', line => line('$1')}).
stmt -> t_do stmt t_while '(' expr ')' ';' :
    ast(do_while_stmt, #{'cond' => '$5', body => '$2', line => line('$1')}).
stmt -> t_switch '(' expr ')' '{' switch_cases '}' :
    ast(switch_stmt, #{expr => '$3', cases => '$6', line => line('$1')}).
stmt -> t_break ';' : ast(break_stmt, #{level => 1, line => line('$1')}).
stmt -> t_break t_lnumber ';' : ast(break_stmt, #{level => val('$2'), line => line('$1')}).
stmt -> t_continue ';' : ast(continue_stmt, #{level => 1, line => line('$1')}).
stmt -> t_continue t_lnumber ';' : ast(continue_stmt, #{level => val('$2'), line => line('$1')}).
stmt -> t_namespace name ';' : ast(namespace_stmt, #{name => '$2', line => line('$1')}).
stmt -> t_namespace name block : [ast(namespace_stmt, #{name => '$2', line => line('$1')}), '$3'].
stmt -> t_namespace block : [ast(namespace_stmt, #{name => <<>>, line => line('$1')}), '$2'].
stmt -> t_use use_imports ';' : [].
stmt -> t_for '(' opt_expr_list ';' opt_expr_list ';' opt_expr_list ')' stmt :
    ast(for_stmt, #{init => '$3', 'cond' => '$5', step => '$7', body => '$9', line => line('$1')}).
stmt -> t_foreach '(' expr t_as foreach_target ')' stmt :
    build_foreach('$3', '$5', '$7', line('$1')).
stmt -> t_try block catch_list opt_finally :
    ast(try_stmt, #{body => '$2', catches => '$3', finally_body => '$4', line => line('$1')}).
stmt -> t_function t_string '(' param_list ')' opt_return_type block :
    ast(function_def, #{name => val('$2'), params => '$4', return_type => '$6', body => '$7', line => line('$1')}).
stmt -> t_function '&' t_string '(' param_list ')' opt_return_type block :
    ast(function_def, #{name => val('$3'), params => '$5', return_type => '$7', body => '$8', line => line('$1')}).
stmt -> attr_list t_function t_string '(' param_list ')' opt_return_type block :
    ast(function_def, #{name => val('$3'), params => '$5', return_type => '$7', body => '$8', line => line('$2')}).
stmt -> t_class t_string opt_extends opt_implements '{' class_members '}' :
    ast(class_def, #{
        name => val('$2'),
        extends => '$3',
        implements => '$4',
        members => '$6',
        attributes => [],
        line => line('$1')
    }).
stmt -> attr_list t_class t_string opt_extends opt_implements '{' class_members '}' :
    ast(class_def, #{
        name => val('$3'),
        extends => '$4',
        implements => '$5',
        members => '$7',
        attributes => '$1',
        line => line('$2')
    }).
stmt -> t_abstract t_class t_string opt_extends opt_implements '{' class_members '}' :
    ast(class_def, #{
        name => val('$3'),
        extends => '$4',
        implements => '$5',
        members => '$7',
        attributes => [],
        is_abstract => true,
        line => line('$2')
    }).
stmt -> t_final t_class t_string opt_extends opt_implements '{' class_members '}' :
    ast(class_def, #{
        name => val('$3'),
        extends => '$4',
        implements => '$5',
        members => '$7',
        attributes => [],
        is_final => true,
        line => line('$2')
    }).
stmt -> t_readonly t_class t_string opt_extends opt_implements '{' class_members '}' :
    ast(class_def, #{
        name => val('$3'),
        extends => '$4',
        implements => '$5',
        members => '$7',
        attributes => [],
        line => line('$2')
    }).
stmt -> t_interface t_string opt_iface_extends '{' iface_members '}' :
    ast(interface_def, #{name => val('$2'), extends => '$3', members => '$5', line => line('$1')}).
stmt -> t_trait t_string '{' class_members '}' :
    ast(trait_def, #{name => val('$2'), members => '$4', line => line('$1')}).
stmt -> t_enum t_string opt_return_type opt_implements '{' enum_members '}' :
    {Cases, Members} = lists:partition(fun is_enum_case/1, '$6'),
    ast(enum_def, #{
        name => val('$2'),
        backed_type => '$3',
        implements => '$4',
        cases => Cases,
        members => Members,
        attributes => [],
        line => line('$1')
    }).
stmt -> attr_list t_enum t_string opt_return_type opt_implements '{' enum_members '}' :
    {Cases, Members} = lists:partition(fun is_enum_case/1, '$7'),
    ast(enum_def, #{
        name => val('$3'),
        backed_type => '$4',
        implements => '$5',
        cases => Cases,
        members => Members,
        attributes => '$1',
        line => line('$2')
    }).

else_if_list -> '$empty' : [].
else_if_list -> else_if_list t_elseif '(' expr ')' stmt :
    '$1' ++ [{line('$2'), '$4', '$6'}].

opt_else -> '$empty' : undefined.
opt_else -> t_else stmt : '$2'.

opt_finally -> '$empty' : undefined.
opt_finally -> t_finally block : '$2'.

catch_list -> '$empty' : [].
catch_list -> catch_list catch_clause : '$1' ++ ['$2'].

catch_clause -> t_catch '(' catch_types t_variable ')' block :
    ast(catch_clause, #{
        types => '$3',
        var => ast(variable, #{name => val('$4'), line => line('$4')}),
        body => '$6',
        line => line('$1')
    }).

catch_types -> name : ['$1'].
catch_types -> catch_types '|' name : '$1' ++ ['$3'].

foreach_target -> expr : {undefined, '$1', false}.
foreach_target -> expr t_double_arrow expr : {'$1', '$3', false}.
foreach_target -> '&' expr : {undefined, '$2', true}.
foreach_target -> expr t_double_arrow '&' expr : {'$1', '$4', true}.

opt_expr_list -> '$empty' : [].
opt_expr_list -> expr_list : '$1'.

expr_list -> expr : ['$1'].
expr_list -> expr_list ',' expr : '$1' ++ ['$3'].

opt_expr -> '$empty' : undefined.
opt_expr -> expr : '$1'.

%% Expressions

expr -> primary : '$1'.
expr -> '(' expr ')' : '$2'.
expr -> t_fn '(' param_list ')' opt_return_type t_double_arrow expr :
    ast(arrow_fn, #{params => '$3', return_type => '$5', expr => '$7', static => false, line => line('$1')}).
expr -> t_fn '&' '(' param_list ')' opt_return_type t_double_arrow expr :
    ast(arrow_fn, #{params => '$4', return_type => '$6', expr => '$8', static => false, by_ref => true, line => line('$1')}).
expr -> t_static t_fn '(' param_list ')' opt_return_type t_double_arrow expr :
    ast(arrow_fn, #{params => '$4', return_type => '$6', expr => '$8', static => true, line => line('$2')}).
expr -> t_static t_fn '&' '(' param_list ')' opt_return_type t_double_arrow expr :
    ast(arrow_fn, #{params => '$5', return_type => '$7', expr => '$9', static => true, by_ref => true, line => line('$2')}).
expr -> t_cast expr : ast(cast_expr, #{type => val('$1'), expr => '$2', line => line('$1')}).
expr -> t_print expr : ast(echo_stmt, #{exprs => ['$2'], line => line('$1')}).
expr -> t_throw expr : ast(throw_expr, #{expr => '$2', line => line('$1')}).
expr -> expr '=' expr : ast(assign, #{var => '$1', expr => '$3', line => line('$2')}).
expr -> expr '=' '&' expr : ast(assign_ref, #{var => '$1', expr => '$4', line => line('$2')}).
expr -> expr t_plus_equal expr : compound_assign('+', '$1', '$3', line('$2')).
expr -> expr t_minus_equal expr : compound_assign('-', '$1', '$3', line('$2')).
expr -> expr t_mul_equal expr : compound_assign('*', '$1', '$3', line('$2')).
expr -> expr t_div_equal expr : compound_assign('/', '$1', '$3', line('$2')).
expr -> expr t_mod_equal expr : compound_assign('%', '$1', '$3', line('$2')).
expr -> expr t_concat_equal expr : compound_assign('.', '$1', '$3', line('$2')).
expr -> expr t_and_equal expr : compound_assign('&', '$1', '$3', line('$2')).
expr -> expr t_or_equal expr : compound_assign('|', '$1', '$3', line('$2')).
expr -> expr t_xor_equal expr : compound_assign('^', '$1', '$3', line('$2')).
expr -> expr t_sl_equal expr : compound_assign('<<', '$1', '$3', line('$2')).
expr -> expr t_sr_equal expr : compound_assign('>>', '$1', '$3', line('$2')).
expr -> expr t_pow_equal expr : compound_assign('**', '$1', '$3', line('$2')).
expr -> expr t_coalesce_equal expr : compound_assign('??', '$1', '$3', line('$2')).
expr -> expr '?' expr ':' expr : ast(ternary, #{'cond' => '$1', then_expr => '$3', else_expr => '$5', line => line('$2')}).
expr -> expr '?' ':' expr : ast(ternary, #{'cond' => '$1', then_expr => '$1', else_expr => '$4', line => line('$2')}).
expr -> expr '+' expr : binop('+', '$1', '$3', line('$2')).
expr -> expr '-' expr : binop('-', '$1', '$3', line('$2')).
expr -> expr '*' expr : binop('*', '$1', '$3', line('$2')).
expr -> expr '/' expr : binop('/', '$1', '$3', line('$2')).
expr -> expr '%' expr : binop('%', '$1', '$3', line('$2')).
expr -> expr '.' expr : binop('.', '$1', '$3', line('$2')).
expr -> expr t_pow expr : binop('**', '$1', '$3', line('$2')).
expr -> expr t_sl expr : binop('<<', '$1', '$3', line('$2')).
expr -> expr t_sr expr : binop('>>', '$1', '$3', line('$2')).
expr -> expr t_is_equal expr : binop('==', '$1', '$3', line('$2')).
expr -> expr t_is_not_equal expr : binop('!=', '$1', '$3', line('$2')).
expr -> expr t_is_identical expr : binop('===', '$1', '$3', line('$2')).
expr -> expr t_is_not_identical expr : binop('!==', '$1', '$3', line('$2')).
expr -> expr t_spaceship expr : binop('<=>', '$1', '$3', line('$2')).
expr -> expr '<' expr : binop('<', '$1', '$3', line('$2')).
expr -> expr t_is_smaller_or_equal expr : binop('<=', '$1', '$3', line('$2')).
expr -> expr '>' expr : binop('>', '$1', '$3', line('$2')).
expr -> expr t_is_greater_or_equal expr : binop('>=', '$1', '$3', line('$2')).
expr -> expr t_boolean_and expr : binop('&&', '$1', '$3', line('$2')).
expr -> expr t_boolean_or expr : binop('||', '$1', '$3', line('$2')).
expr -> expr t_logical_and expr : binop('and', '$1', '$3', line('$2')).
expr -> expr t_logical_or expr : binop('or', '$1', '$3', line('$2')).
expr -> expr t_logical_xor expr : binop('xor', '$1', '$3', line('$2')).
expr -> expr '&' expr : binop('&', '$1', '$3', line('$2')).
expr -> expr '|' expr : binop('|', '$1', '$3', line('$2')).
expr -> expr '^' expr : binop('^', '$1', '$3', line('$2')).
expr -> expr t_coalesce expr : binop('??', '$1', '$3', line('$2')).
expr -> expr t_instanceof name : binop(instanceof, '$1', '$3', line('$2')).
expr -> '!' expr : ast(unary_op, #{op => '!', expr => '$2', line => line('$1')}).
expr -> '~' expr : ast(unary_op, #{op => '~', expr => '$2', line => line('$1')}).
expr -> '-' expr : ast(unary_op, #{op => '-', expr => '$2', line => line('$1')}).
expr -> '+' expr : ast(unary_op, #{op => '+', expr => '$2', line => line('$1')}).
expr -> '@' expr : ast(unary_op, #{op => '@', expr => '$2', line => line('$1')}).
expr -> t_clone expr : ast(unary_op, #{op => clone, expr => '$2', line => line('$1')}).
expr -> t_yield : ast(unary_op, #{op => yield, expr => undefined, line => line('$1')}).
expr -> t_yield expr : ast(unary_op, #{op => yield, expr => '$2', line => line('$1')}).
expr -> t_yield expr t_double_arrow expr : binop(yield_kv, '$2', '$4', line('$1')).
expr -> t_include expr :
    binop(include, ast(literal, #{value => include, kind => raw, line => line('$1')}), '$2', line('$1')).
expr -> t_include_once expr :
    binop(include, ast(literal, #{value => include_once, kind => raw, line => line('$1')}), '$2', line('$1')).
expr -> t_require expr :
    binop(include, ast(literal, #{value => require, kind => raw, line => line('$1')}), '$2', line('$1')).
expr -> t_require_once expr :
    binop(include, ast(literal, #{value => require_once, kind => raw, line => line('$1')}), '$2', line('$1')).
expr -> t_inc expr : ast(unary_op, #{op => pre_inc, expr => '$2', line => line('$1')}).
expr -> t_dec expr : ast(unary_op, #{op => pre_dec, expr => '$2', line => line('$1')}).
expr -> expr t_inc : ast(unary_op, #{op => post_inc, expr => '$1', line => line('$2')}).
expr -> expr t_dec : ast(unary_op, #{op => post_dec, expr => '$1', line => line('$2')}).
expr -> expr '[' opt_expr ']' :
    ast(array_access, #{target => '$1', index => '$3', line => line('$2')}).
expr -> expr '(' arg_list ')' :
    make_call('$1', '$3', line('$2')).
expr -> expr t_object_operator member_name :
    ast(prop_access, #{target => '$1', prop => '$3', nullsafe => false, line => line('$2')}).
expr -> expr t_nullsafe_object_operator member_name :
    ast(prop_access, #{target => '$1', prop => '$3', nullsafe => true, line => line('$2')}).

primary -> t_lnumber : ast(literal, #{value => val('$1'), kind => int, line => line('$1')}).
primary -> t_dnumber : ast(literal, #{value => val('$1'), kind => float, line => line('$1')}).
primary -> t_constant_encapsed_string : ast(literal, #{value => val('$1'), kind => string, line => line('$1')}).
primary -> t_variable : ast(variable, #{name => val('$1'), line => line('$1')}).
primary -> name : ident_or_const('$1', 1).
primary -> name '(' arg_list ')' : ast(call, #{name => '$1', args => '$3', line => line('$2')}).
primary -> name t_paamayim_nekudotayim member_name '(' arg_list ')' :
    ast(static_call, #{class => '$1', method => '$3', args => '$5', line => line('$2')}).
primary -> t_variable t_paamayim_nekudotayim member_name '(' arg_list ')' :
    ast(static_call, #{class => ast(variable, #{name => val('$1'), line => line('$1')}), method => '$3', args => '$5', line => line('$2')}).
primary -> t_static t_paamayim_nekudotayim member_name '(' arg_list ')' :
    ast(static_call, #{class => <<"static">>, method => '$3', args => '$5', line => line('$2')}).
primary -> name t_paamayim_nekudotayim member_name :
    ast(static_access, #{class => '$1', member => '$3', line => line('$2')}).
primary -> t_static t_paamayim_nekudotayim member_name :
    ast(static_access, #{class => <<"static">>, member => '$3', line => line('$2')}).
primary -> name t_paamayim_nekudotayim t_variable :
    ast(static_access, #{class => '$1', member => <<"$", (val('$3'))/binary>>, line => line('$2')}).
primary -> t_static t_paamayim_nekudotayim t_variable :
    ast(static_access, #{class => <<"static">>, member => <<"$", (val('$3'))/binary>>, line => line('$2')}).
primary -> name t_paamayim_nekudotayim t_class :
    ast(static_access, #{class => '$1', member => <<"class">>, line => line('$2')}).
primary -> name t_paamayim_nekudotayim '{' expr '}' :
    ast(static_access, #{class => '$1', member => '$4', line => line('$2')}).
primary -> t_static t_paamayim_nekudotayim '{' expr '}' :
    ast(static_access, #{class => <<"static">>, member => '$4', line => line('$2')}).
primary -> t_variable t_paamayim_nekudotayim t_class :
    ast(static_access, #{class => ast(variable, #{name => val('$1'), line => line('$1')}), member => <<"class">>, line => line('$2')}).
primary -> t_static t_paamayim_nekudotayim t_class :
    ast(static_access, #{class => <<"static">>, member => <<"class">>, line => line('$2')}).
primary -> t_line : ast(literal, #{value => line('$1'), kind => int, line => line('$1')}).
primary -> t_file : ast(literal, #{value => <<"/eval">>, kind => string, line => line('$1')}).
primary -> t_dir : ast(literal, #{value => <<"/">>, kind => string, line => line('$1')}).
primary -> t_func_c : ast(literal, #{value => <<>>, kind => string, line => line('$1')}).
primary -> t_class_c : ast(literal, #{value => <<>>, kind => string, line => line('$1')}).
primary -> t_method_c : ast(literal, #{value => <<>>, kind => string, line => line('$1')}).
primary -> t_ns_c : ast(literal, #{value => <<>>, kind => string, line => line('$1')}).
primary -> t_trait_c : ast(literal, #{value => <<>>, kind => string, line => line('$1')}).
primary -> t_isset '(' expr_list ')' :
    ast(isset_expr, #{exprs => '$3', line => line('$1')}).
primary -> t_empty '(' expr ')' :
    ast(empty_expr, #{expr => '$3', line => line('$1')}).
primary -> '[' array_items ']' : ast(array_lit, #{items => '$2', line => line('$1')}).
primary -> t_array '(' array_items ')' : ast(array_lit, #{items => '$3', line => line('$1')}).
primary -> t_list '(' array_items ')' : ast(array_lit, #{items => '$3', line => line('$1')}).
primary -> t_new name : ast(new_expr, #{class => '$2', args => [], line => line('$1')}).
primary -> t_new name '(' arg_list ')' : ast(new_expr, #{class => '$2', args => '$4', line => line('$1')}).
primary -> t_new t_class opt_extends opt_implements '{' class_members '}' :
    ast(new_expr, #{
        class => ast(class_def, #{name => <<"anonymous">>, extends => '$3', implements => '$4', members => '$6', attributes => [], line => line('$2')}),
        args => [],
        line => line('$1')
    }).
primary -> t_new t_class '(' arg_list ')' opt_extends opt_implements '{' class_members '}' :
    ast(new_expr, #{
        class => ast(class_def, #{name => <<"anonymous">>, extends => '$6', implements => '$7', members => '$9', attributes => [], line => line('$2')}),
        args => '$4',
        line => line('$1')
    }).
primary -> t_match '(' expr ')' '{' match_arms '}' :
    ast(match_expr, #{subject => '$3', arms => '$6', line => line('$1')}).
primary -> attr_list t_function '(' param_list ')' opt_use opt_return_type block :
    ast(closure_expr, #{params => '$4', use_vars => '$6', return_type => '$7', body => '$8', static => false, line => line('$2')}).
primary -> t_function '(' param_list ')' opt_use opt_return_type block :
    ast(closure_expr, #{params => '$3', use_vars => '$5', return_type => '$6', body => '$7', static => false, line => line('$1')}).
primary -> t_function '&' '(' param_list ')' opt_use opt_return_type block :
    ast(closure_expr, #{params => '$4', use_vars => '$6', return_type => '$7', body => '$8', static => false, by_ref => true, line => line('$1')}).
primary -> t_static t_function '(' param_list ')' opt_use opt_return_type block :
    ast(closure_expr, #{params => '$4', use_vars => '$6', return_type => '$7', body => '$8', static => true, line => line('$2')}).
primary -> t_static t_function '&' '(' param_list ')' opt_use opt_return_type block :
    ast(closure_expr, #{params => '$5', use_vars => '$7', return_type => '$8', body => '$9', static => true, by_ref => true, line => line('$2')}).
primary -> '"' encapsed_parts '"' :
    ast(interp_string, #{parts => '$2', line => line('$1')}).
primary -> t_start_heredoc encapsed_parts t_end_heredoc :
    ast(interp_string, #{parts => '$2', line => line('$1')}).

%% Arrays & Arguments

array_items -> '$empty' : [].
array_items -> array_item_list : '$1'.
array_items -> array_item_list ',' : '$1'.

array_item_list -> array_item : ['$1'].
array_item_list -> array_item_list ',' array_item : '$1' ++ ['$3'].

array_item -> expr : ast(array_item, #{value => '$1', line => maps:get(line, '$1', 1)}).
array_item -> '&' expr : ast(array_item, #{value => '$2', by_ref => true, line => line('$1')}).
array_item -> expr t_double_arrow expr : ast(array_item, #{key => '$1', value => '$3', line => line('$2')}).
array_item -> expr t_double_arrow '&' expr : ast(array_item, #{key => '$1', value => '$4', by_ref => true, line => line('$2')}).
array_item -> t_ellipsis expr : ast(array_item, #{value => '$2', unpack => true, line => line('$1')}).

arg_list -> '$empty' : [].
arg_list -> t_ellipsis : first_class_callable.
arg_list -> arg_nonempty : '$1'.
arg_list -> arg_nonempty ',' : '$1'.

arg_nonempty -> arg : ['$1'].
arg_nonempty -> arg_nonempty ',' arg : '$1' ++ ['$3'].

arg -> expr : ast(arg, #{value => '$1', line => maps:get(line, '$1', 1)}).
arg -> t_string ':' expr : ast(arg, #{name => val('$1'), value => '$3', line => line('$2')}).
arg -> t_ellipsis expr : ast(arg, #{value => '$2', unpack => true, line => line('$1')}).

%% Parameters & Types

param_list -> '$empty' : [].
param_list -> param_nonempty : '$1'.
param_list -> param_nonempty ',' : '$1'.

param_nonempty -> param : ['$1'].
param_nonempty -> param_nonempty ',' param : '$1' ++ ['$3'].

param -> attr_list opt_visibility opt_readonly opt_type t_variable opt_default :
    ast(param, #{
        name => val('$5'),
        type => '$4',
        default => '$6',
        visibility => '$2',
        readonly => '$3',
        line => line('$5')
    }).
param -> opt_visibility opt_readonly opt_type t_ellipsis t_variable :
    ast(param, #{
        name => val('$5'),
        type => '$3',
        variadic => true,
        visibility => '$1',
        readonly => '$2',
        line => line('$5')
    }).
param -> opt_visibility opt_readonly opt_type '&' t_variable opt_default :
    ast(param, #{
        name => val('$5'),
        type => '$3',
        default => '$6',
        by_ref => true,
        visibility => '$1',
        readonly => '$2',
        line => line('$5')
    }).
param -> opt_visibility opt_readonly opt_type t_variable opt_default :
    ast(param, #{
        name => val('$4'),
        type => '$3',
        default => '$5',
        visibility => '$1',
        readonly => '$2',
        line => line('$4')
    }).

opt_visibility -> '$empty' : undefined.
opt_visibility -> t_public : public.
opt_visibility -> t_protected : protected.
opt_visibility -> t_private : private.

opt_readonly -> '$empty' : false.
opt_readonly -> t_readonly : true.

opt_type -> '$empty' : undefined.
opt_type -> type_expr : '$1'.

opt_return_type -> '$empty' : undefined.
opt_return_type -> ':' type_expr : '$2'.
opt_return_type -> ':' t_static : <<"static">>.
opt_return_type -> ':' '?' t_static : <<"?static">>.

type_expr -> simple_type : '$1'.
type_expr -> '?' simple_type : <<"?", ('$2')/binary>>.
type_expr -> type_expr '|' simple_type : <<('$1')/binary, "|", ('$3')/binary>>.

simple_type -> name : '$1'.
simple_type -> t_array : <<"array">>.
simple_type -> t_callable : <<"callable">>.

opt_default -> '$empty' : undefined.
opt_default -> '=' expr : '$2'.

opt_use -> '$empty' : [].
opt_use -> t_use '(' use_list ')' : '$3'.

use_list -> use_var : ['$1'].
use_list -> use_list ',' use_var : '$1' ++ ['$3'].

use_var -> t_variable : ast(variable, #{name => val('$1'), line => line('$1')}).
use_var -> '&' t_variable : ast(variable, #{name => val('$2'), line => line('$1')}).

%% Attributes, Classes, Enums

attr_list -> attribute : ['$1'].
attr_list -> attr_list attribute : '$1' ++ ['$2'].

attribute -> t_attribute name ']' : ast(attribute, #{name => '$2', args => [], line => line('$1')}).
attribute -> t_attribute name '(' arg_list ')' ']' : ast(attribute, #{name => '$2', args => '$4', line => line('$1')}).

opt_extends -> '$empty' : undefined.
opt_extends -> t_extends name : '$2'.

opt_implements -> '$empty' : [].
opt_implements -> t_implements name_list : '$2'.

name_list -> name : ['$1'].
name_list -> name_list ',' name : '$1' ++ ['$3'].

class_members -> '$empty' : [].
class_members -> class_members class_member : '$1' ++ lists:flatten(['$2']).

class_member -> opt_visibility t_function t_string '(' param_list ')' opt_return_type block :
    ast(function_def, #{name => val('$3'), params => '$5', return_type => '$7', body => '$8', visibility => default_pub('$1'), line => line('$2')}).
class_member -> opt_visibility t_function '&' t_string '(' param_list ')' opt_return_type block :
    ast(function_def, #{name => val('$4'), params => '$6', return_type => '$8', body => '$9', visibility => default_pub('$1'), line => line('$2')}).
class_member -> opt_visibility t_static t_function t_string '(' param_list ')' opt_return_type block :
    ast(function_def, #{name => val('$4'), params => '$6', return_type => '$8', body => '$9', visibility => default_pub('$1'), line => line('$3')}).
class_member -> t_static opt_visibility t_function t_string '(' param_list ')' opt_return_type block :
    ast(function_def, #{name => val('$4'), params => '$6', return_type => '$8', body => '$9', visibility => default_pub('$2'), line => line('$3')}).
class_member -> attr_list opt_visibility t_function t_string '(' param_list ')' opt_return_type block :
    ast(function_def, #{name => val('$4'), params => '$6', return_type => '$8', body => '$9', visibility => default_pub('$2'), line => line('$3')}).
class_member -> opt_visibility opt_readonly opt_type t_variable opt_default ';' :
    ast(prop_def, #{
        name => val('$4'),
        type => '$3',
        default => '$5',
        visibility => default_pub('$1'),
        readonly => '$2',
        line => line('$4')
    }).
class_member -> opt_visibility t_static opt_readonly opt_type t_variable opt_default ';' :
    ast(prop_def, #{
        name => val('$5'),
        type => '$4',
        default => '$6',
        visibility => default_pub('$1'),
        readonly => '$3',
        static => true,
        line => line('$5')
    }).
class_member -> t_var t_variable opt_default ';' :
    ast(prop_def, #{name => val('$2'), default => '$3', visibility => public, line => line('$2')}).
class_member -> opt_visibility t_const const_decls ';' :
    '$3'.
class_member -> attr_list opt_visibility t_const const_decls ';' :
    '$4'.
class_member -> t_use name_list ';' :
    ast(trait_use, #{traits => '$2', line => line('$1')}).
class_member -> t_abstract opt_visibility t_function t_string '(' param_list ')' opt_return_type ';' :
    ast(function_def, #{name => val('$4'), params => '$6', return_type => '$8', body => undefined, line => line('$3')}).
class_member -> t_abstract opt_visibility t_static t_function t_string '(' param_list ')' opt_return_type ';' :
    ast(function_def, #{name => val('$5'), params => '$7', return_type => '$9', body => undefined, line => line('$4')}).

opt_iface_extends -> '$empty' : [].
opt_iface_extends -> t_extends name_list : '$2'.

use_imports -> use_import : ['$1'].
use_imports -> use_imports ',' use_import : '$1' ++ ['$3'].
use_import -> name : '$1'.
use_import -> name t_as t_string : '$1'.

const_decls -> const_decl : ['$1'].
const_decl -> t_string '=' expr :
    ast(const_def, #{name => val('$1'), value => '$3', line => line('$1')}).
const_decls -> const_decls ',' const_decl : '$1' ++ ['$3'].

iface_members -> '$empty' : [].
iface_members -> iface_members iface_member : '$1' ++ ['$2'].
iface_member -> opt_visibility t_function t_string '(' param_list ')' opt_return_type ';' :
    ast(function_def, #{name => val('$3'), params => '$5', return_type => '$7', body => undefined, line => line('$2')}).

switch_cases -> '$empty' : [].
switch_cases -> switch_cases switch_case : '$1' ++ ['$2'].
switch_case -> t_case expr ':' stmt_list :
    ast(switch_case, #{'cond' => '$2', stmts => lists:flatten('$4'), line => line('$1')}).
switch_case -> t_default ':' stmt_list :
    ast(switch_case, #{'cond' => undefined, stmts => lists:flatten('$3'), line => line('$1')}).

var_list -> t_variable : [val('$1')].
var_list -> var_list ',' t_variable : '$1' ++ [val('$3')].

declare_list -> declare_item : ['$1'].
declare_list -> declare_list ',' declare_item : '$1' ++ ['$3'].
declare_item -> t_string '=' expr : {val('$1'), '$3'}.

enum_members -> '$empty' : [].
enum_members -> enum_members enum_member : '$1' ++ ['$2'].

enum_member -> t_case t_string ';' : ast(enum_case, #{name => val('$2'), line => line('$1')}).
enum_member -> t_case t_string '=' expr ';' : ast(enum_case, #{name => val('$2'), value => '$4', line => line('$1')}).
enum_member -> class_member : '$1'.

%% Match

match_arms -> '$empty' : [].
match_arms -> match_arm_list : '$1'.
match_arms -> match_arm_list ',' : '$1'.

match_arm_list -> match_arm : ['$1'].
match_arm_list -> match_arm_list ',' match_arm : '$1' ++ ['$3'].

match_arm -> match_conds t_double_arrow expr : {'$1', '$3'}.
match_arm -> t_default t_double_arrow expr : {default, '$3'}.

match_conds -> expr : ['$1'].
match_conds -> match_conds ',' expr : '$1' ++ ['$3'].

%% Interpolated strings

encapsed_parts -> '$empty' : [].
encapsed_parts -> encapsed_parts encapsed_part : '$1' ++ ['$2'].

encapsed_part -> t_encapsed_and_whitespace :
    ast(literal, #{value => val('$1'), kind => string, line => line('$1')}).
encapsed_part -> t_variable :
    ast(variable, #{name => val('$1'), line => line('$1')}).
encapsed_part -> t_curly_open expr '}' : '$2'.

%% Names

name -> t_string : val('$1').
name -> t_ns_separator t_string : <<"\\", (val('$2'))/binary>>.
name -> name t_ns_separator t_string : <<('$1')/binary, "\\", (val('$3'))/binary>>.

member_name -> t_string : val('$1').
member_name -> t_throw : <<"throw">>.
member_name -> t_list : <<"list">>.
member_name -> t_match : <<"match">>.
member_name -> t_fn : <<"fn">>.
member_name -> t_empty : <<"empty">>.
member_name -> t_isset : <<"isset">>.
member_name -> t_clone : <<"clone">>.
member_name -> t_new : <<"new">>.
member_name -> t_default : <<"default">>.
member_name -> t_yield : <<"yield">>.
member_name -> t_use : <<"use">>.
member_name -> t_enum : <<"enum">>.
member_name -> t_readonly : <<"readonly">>.
member_name -> t_array : <<"array">>.
member_name -> t_callable : <<"callable">>.

Erlang code.

ast(Kind, Fields) ->
    pinchpi_struct:ast(Kind, Fields).

val({_, _, V}) -> V.

line({_, L}) -> L;
line({_, L, _}) -> L.

make_call(#{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', target := Target, prop := Method, nullsafe := NS}, Args, Line) ->
    ast(method_call, #{target => Target, method => Method, args => Args, nullsafe => NS, line => Line});
make_call(Callee, Args, Line) ->
    ast(call, #{name => Callee, args => Args, line => Line}).

binop(Op, L, R, Line) ->
    ast(binary_op, #{op => Op, left => L, right => R, line => Line}).

compound_assign(Op, Var, Expr, Line) ->
    ast(assign, #{var => Var, expr => binop(Op, Var, Expr, Line), line => Line}).

ident_or_const(Name, Line) ->
    case string:lowercase(Name) of
        <<"true">> -> ast(literal, #{value => true, kind => bool, line => Line});
        <<"false">> -> ast(literal, #{value => false, kind => bool, line => Line});
        <<"null">> -> ast(literal, #{value => null, kind => null, line => Line});
        _ -> ast(literal, #{value => Name, kind => const, line => Line})
    end.

build_if(Cond, Then, ElseIfs, Else, Line) ->
    FinalElse = lists:foldr(
        fun({EILine, EICond, EIThen}, Acc) ->
            ast(if_stmt, #{'cond' => EICond, then_branch => EIThen, else_branch => Acc, line => EILine})
        end,
        Else,
        ElseIfs
    ),
    ast(if_stmt, #{'cond' => Cond, then_branch => Then, else_branch => FinalElse, line => Line}).

build_foreach(Expr, {Key, Val, ByRef}, Body, Line) ->
    ast(foreach_stmt, #{expr => Expr, key => Key, value => Val, by_ref => ByRef, body => Body, line => Line}).

is_enum_case(#{'__struct__' := 'Elixir.PinchPi.AST.EnumCase'}) -> true;
is_enum_case(_) -> false.

default_pub(undefined) -> public;
default_pub(Vis) -> Vis.
