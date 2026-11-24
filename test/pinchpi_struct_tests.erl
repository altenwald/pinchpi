-module(pinchpi_struct_tests).

-include_lib("eunit/include/eunit.hrl").

new_generic_struct_test() ->
    S = pinchpi_struct:new('Elixir.PinchPi.Custom', #{foo => 1, bar => <<"ok">>}),
    ?assertEqual('Elixir.PinchPi.Custom', maps:get('__struct__', S)),
    ?assertEqual(1, maps:get(foo, S)),
    ?assertEqual(<<"ok">>, maps:get(bar, S)),
    Known = pinchpi_struct:new('Elixir.PinchPi.AST.Variable', #{name => <<"v">>}),
    ?assertEqual(
        #{'__struct__' => 'Elixir.PinchPi.AST.Variable', name => <<"v">>, line => 1}, Known
    ).

is_struct_test() ->
    S = pinchpi_struct:new('Elixir.PinchPi.Custom', #{a => 1}),
    ?assert(pinchpi_struct:is_struct(S)),
    ?assert(pinchpi_struct:is_struct(S, 'Elixir.PinchPi.Custom')),
    ?assertNot(pinchpi_struct:is_struct(S, 'Elixir.PinchPi.Other')),
    ?assertNot(pinchpi_struct:is_struct(#{a => 1})),
    ?assertNot(pinchpi_struct:is_struct(#{'__struct__' => <<"not_an_atom">>})),
    ?assertNot(pinchpi_struct:is_struct(not_a_map)).

struct_name_test() ->
    S = pinchpi_struct:new('Elixir.PinchPi.Custom', #{}),
    ?assertEqual({ok, 'Elixir.PinchPi.Custom'}, pinchpi_struct:struct_name(S)),
    ?assertEqual(error, pinchpi_struct:struct_name(#{a => 1})),
    ?assertEqual(error, pinchpi_struct:struct_name(42)).

ast_literal_defaults_and_override_test() ->
    Lit = pinchpi_struct:ast(literal, #{value => 42, kind => int, line => 10}),
    ?assertEqual('Elixir.PinchPi.AST.Literal', maps:get('__struct__', Lit)),
    ?assertEqual(42, maps:get(value, Lit)),
    ?assertEqual(int, maps:get(kind, Lit)),
    ?assertEqual(10, maps:get(line, Lit)),
    DefaultLit = pinchpi_struct:ast(literal, #{value => <<"hi">>}),
    ?assertEqual(string, maps:get(kind, DefaultLit)),
    ?assertEqual(1, maps:get(line, DefaultLit)).

ast_core_nodes_test() ->
    Var = pinchpi_struct:ast(variable, #{name => <<"x">>, line => 2}),
    ?assertEqual('Elixir.PinchPi.AST.Variable', maps:get('__struct__', Var)),
    ?assertEqual(<<"x">>, maps:get(name, Var)),

    BinOp = pinchpi_struct:ast(binary_op, #{op => '+', left => Var, right => Var}),
    ?assertEqual('Elixir.PinchPi.AST.BinaryOp', maps:get('__struct__', BinOp)),

    UnOp = pinchpi_struct:ast(unary_op, #{op => '-', expr => Var}),
    ?assertEqual('Elixir.PinchPi.AST.UnaryOp', maps:get('__struct__', UnOp)),

    Call = pinchpi_struct:ast(call, #{name => <<"strlen">>, args => [Var]}),
    ?assertEqual('Elixir.PinchPi.AST.Call', maps:get('__struct__', Call)),

    Assign = pinchpi_struct:ast(assign, #{var => Var, expr => Call}),
    ?assertEqual('Elixir.PinchPi.AST.Assign', maps:get('__struct__', Assign)),

    Block = pinchpi_struct:ast(block, #{stmts => [Assign]}),
    ?assertEqual('Elixir.PinchPi.AST.Block', maps:get('__struct__', Block)),

    IfStmt = pinchpi_struct:ast(if_stmt, #{'cond' => Var, then_branch => Block}),
    ?assertEqual('Elixir.PinchPi.AST.IfStmt', maps:get('__struct__', IfStmt)),
    ?assertEqual(undefined, maps:get(else_branch, IfStmt)),

    WhileStmt = pinchpi_struct:ast(while_stmt, #{'cond' => Var, body => Block}),
    ?assertEqual('Elixir.PinchPi.AST.WhileStmt', maps:get('__struct__', WhileStmt)),

    Ret = pinchpi_struct:ast(return_stmt, #{expr => Var}),
    ?assertEqual('Elixir.PinchPi.AST.ReturnStmt', maps:get('__struct__', Ret)),

    Fn = pinchpi_struct:ast(function_def, #{name => <<"foo">>, body => Block}),
    ?assertEqual('Elixir.PinchPi.AST.FunctionDef', maps:get('__struct__', Fn)),
    ?assertEqual([], maps:get(params, Fn)),
    ?assertEqual(undefined, maps:get(return_type, Fn)),

    Cls = pinchpi_struct:ast(class_def, #{name => <<"User">>}),
    ?assertEqual('Elixir.PinchPi.AST.ClassDef', maps:get('__struct__', Cls)),
    ?assertEqual([], maps:get(implements, Cls)),
    ?assertEqual([], maps:get(attributes, Cls)).

runtime_structs_test() ->
    Arr = pinchpi_struct:runtime(array, #{}),
    ?assertEqual('Elixir.PinchPi.Runtime.Array', maps:get('__struct__', Arr)),
    ?assertEqual(#{}, maps:get(elements, Arr)),
    ?assertEqual(0, maps:get(next_index, Arr)),

    Obj = pinchpi_struct:runtime(object, #{class => <<"User">>, id => 1}),
    ?assertEqual('Elixir.PinchPi.Runtime.Object', maps:get('__struct__', Obj)),
    ?assertEqual(#{}, maps:get(properties, Obj)),

    MemRef = pinchpi_struct:runtime(mem_ref, #{id => 7}),
    ?assertEqual('Elixir.PinchPi.Runtime.MemRef', maps:get('__struct__', MemRef)),

    Closure = pinchpi_struct:runtime(closure, #{params => [], body => []}),
    ?assertEqual('Elixir.PinchPi.Runtime.Closure', maps:get('__struct__', Closure)),
    ?assertEqual(false, maps:get(static, Closure)),

    Res = pinchpi_struct:runtime(resource, #{type => file, handle => self()}),
    ?assertEqual('Elixir.PinchPi.Runtime.Resource', maps:get('__struct__', Res)),

    Enum = pinchpi_struct:runtime(php_enum, #{name => <<"Status">>}),
    ?assertEqual('Elixir.PinchPi.Runtime.PhpEnum', maps:get('__struct__', Enum)),
    ?assertEqual(undefined, maps:get(backed_type, Enum)),
    ?assertEqual(#{}, maps:get(cases, Enum)).

unknown_field_rejected_test() ->
    ?assertError({unknown_fields, _}, pinchpi_struct:ast(variable, #{bogus => 1})),
    ?assertError({unknown_struct, _}, pinchpi_struct:ast(nonexistent, #{})),
    ?assertError({unknown_struct, _}, pinchpi_struct:runtime(nonexistent, #{})).

schema_and_to_map_test() ->
    {ok, Schema} = pinchpi_struct:schema('Elixir.PinchPi.AST.Variable'),
    ?assertEqual(#{name => <<>>, line => 1}, Schema),
    ?assertEqual(error, pinchpi_struct:schema('Elixir.PinchPi.Unknown')),

    Var = pinchpi_struct:ast(variable, #{name => <<"a">>, line => 5}),
    ?assertEqual(#{name => <<"a">>, line => 5}, pinchpi_struct:to_map(Var)).
