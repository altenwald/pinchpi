-module(pinchpi_parser_tests).

-include_lib("eunit/include/eunit.hrl").

html_and_echo_test() ->
    {ok, AST} = pinchpi_parser:parse(<<"<p>Hi</p><?= $x; ?><?php echo 1, 2; ?>">>),
    ?assertMatch(
        [
            #{'__struct__' := 'Elixir.PinchPi.AST.InlineHtml', text := <<"<p>Hi</p>">>},
            #{
                '__struct__' := 'Elixir.PinchPi.AST.EchoStmt',
                exprs := [#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := <<"x">>}]
            },
            #{
                '__struct__' := 'Elixir.PinchPi.AST.EchoStmt',
                exprs := [
                    #{'__struct__' := 'Elixir.PinchPi.AST.Literal', value := 1, kind := int},
                    #{'__struct__' := 'Elixir.PinchPi.AST.Literal', value := 2, kind := int}
                ]
            }
        ],
        AST
    ).

operator_precedence_test() ->
    {ok, [Expr]} = pinchpi_parser:parse(<<"<?php 1 + 2 * 3 ** 2;">>),
    ?assertMatch(
        #{
            '__struct__' := 'Elixir.PinchPi.AST.BinaryOp',
            op := '+',
            left := #{value := 1},
            right := #{
                op := '*',
                left := #{value := 2},
                right := #{op := '**', left := #{value := 3}, right := #{value := 2}}
            }
        },
        Expr
    ).

arrays_and_access_test() ->
    Code = <<"<?php $a = [1, 'k' => $v, ...$rest]; return $a[0];">>,
    {ok, [Assign, Ret]} = pinchpi_parser:parse(Code),
    ?assertMatch(
        #{
            '__struct__' := 'Elixir.PinchPi.AST.Assign',
            var := #{name := <<"a">>},
            expr := #{
                '__struct__' := 'Elixir.PinchPi.AST.ArrayLit',
                items := [
                    #{key := undefined, value := #{value := 1}},
                    #{key := #{value := <<"k">>}, value := #{name := <<"v">>}},
                    #{unpack := true, value := #{name := <<"rest">>}}
                ]
            }
        },
        Assign
    ),
    ?assertMatch(
        #{
            '__struct__' := 'Elixir.PinchPi.AST.ReturnStmt',
            expr := #{
                '__struct__' := 'Elixir.PinchPi.AST.ArrayAccess',
                target := #{name := <<"a">>},
                index := #{value := 0}
            }
        },
        Ret
    ).

control_flow_and_try_catch_test() ->
    Code =
        <<
            "<?php if ($a) { while ($b) { $b--; } } elseif ($c) { return 1; } else { return 0; } "
            "for ($i = 0; $i < 3; $i++) {} "
            "foreach ($xs as $k => $v) {} "
            "try { throw new Exception('e'); } catch (Exception|Error $e) {} finally {}"
        >>,
    [IfStmt, ForStmt, ForeachStmt, TryStmt] = parse_ok(Code),
    ?assert(pinchpi_struct:is_struct(IfStmt, 'Elixir.PinchPi.AST.IfStmt')),
    ?assert(pinchpi_struct:is_struct(ForStmt, 'Elixir.PinchPi.AST.ForStmt')),
    ?assertMatch(
        #{'__struct__' := 'Elixir.PinchPi.AST.ForeachStmt', key := #{name := <<"k">>}}, ForeachStmt
    ),
    ?assertMatch(
        #{
            '__struct__' := 'Elixir.PinchPi.AST.TryStmt',
            catches := [
                #{
                    '__struct__' := 'Elixir.PinchPi.AST.CatchClause',
                    types := [<<"Exception">>, <<"Error">>]
                }
            ],
            finally_body := #{'__struct__' := 'Elixir.PinchPi.AST.Block'}
        },
        TryStmt
    ).

php8_features_test() ->
    Code =
        <<
            "<?php "
            "$name = $u?->profile?->getName(upper: true) ?? 'anon'; "
            "$m = match ($x) { 1, 2 => 'low', default => 'high' }; "
            "$f = fn(int $n): int => $n * 2; "
            "$c = function($x) use ($y) { return $x + $y; };"
        >>,
    Stmts = parse_ok(Code),
    ?assertEqual(4, length(Stmts)),
    [S1, S2, S3, S4] = Stmts,
    ?assertMatch(
        #{
            expr := #{
                op := '??',
                left := #{
                    '__struct__' := 'Elixir.PinchPi.AST.MethodCall',
                    method := <<"getName">>,
                    nullsafe := true,
                    args := [#{'__struct__' := 'Elixir.PinchPi.AST.Arg', name := <<"upper">>}]
                }
            }
        },
        S1
    ),
    ?assert(pinchpi_struct:is_struct(maps:get(expr, S2), 'Elixir.PinchPi.AST.MatchExpr')),
    ?assertMatch(
        #{expr := #{'__struct__' := 'Elixir.PinchPi.AST.ArrowFn', return_type := <<"int">>}}, S3
    ),
    ?assertMatch(
        #{expr := #{'__struct__' := 'Elixir.PinchPi.AST.ClosureExpr', use_vars := [_]}}, S4
    ).

functions_classes_and_enums_test() ->
    Code =
        <<
            "<?php\n"
            "function add(int $a, int $b = 0): int { return $a + $b; }\n"
            "#[Route('/users')]\n"
            "class User extends Base implements Named {\n"
            "    public function __construct(public readonly string $name) {}\n"
            "}\n"
            "enum Status: string {\n"
            "    case Open = 'open';\n"
            "}"
        >>,
    [FnDef, ClsDef, EnumDef] = parse_ok(Code),
    ?assertMatch(#{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', name := <<"add">>}, FnDef),
    ?assertMatch(
        #{
            '__struct__' := 'Elixir.PinchPi.AST.ClassDef',
            name := <<"User">>,
            extends := <<"Base">>,
            implements := [<<"Named">>],
            attributes := [#{'__struct__' := 'Elixir.PinchPi.AST.Attribute', name := <<"Route">>}]
        },
        ClsDef
    ),
    ?assertMatch(
        #{
            '__struct__' := 'Elixir.PinchPi.AST.EnumDef',
            name := <<"Status">>,
            backed_type := <<"string">>,
            cases := [#{'__struct__' := 'Elixir.PinchPi.AST.EnumCase', name := <<"Open">>}]
        },
        EnumDef
    ).

interp_string_and_heredoc_test() ->
    [StrAssign] = parse_ok(<<"<?php $s = \"hi $name, {$u?->id}!\";">>),
    ?assert(pinchpi_struct:is_struct(maps:get(expr, StrAssign), 'Elixir.PinchPi.AST.InterpString')),
    [HeredocAssign] = parse_ok(<<"<?php\n$h = <<<EOF\nhello $x\nEOF;\n">>),
    ?assert(
        pinchpi_struct:is_struct(maps:get(expr, HeredocAssign), 'Elixir.PinchPi.AST.InterpString')
    ).

parser_errors_test() ->
    ?assertMatch({error, {syntax_error, 1, _}}, pinchpi_parser:parse(<<"<?php $x = ;">>)),
    ?assertMatch({error, {unterminated_string, 1}}, pinchpi_parser:parse(<<"<?php 'abc">>)).

php8_rd_unlocked_syntax_test() ->
    Code =
        <<
            "<?php "
            "$a = namespace\\Sub\\helper(); "
            "function dnf((Countable&Traversable)|null $x): (A&B)|C { return $x; } "
            "class Box { "
            "  public const int|string VER = 1; "
            "  public string $label { get => 'ok'; set($v) { $this->label = $v; } } "
            "}"
        >>,
    {ok, [CallAssign, FnDef, ClsDef]} = pinchpi_parser:parse(Code),
    CallExpr = maps:get(expr, CallAssign),
    ?assertEqual(<<"namespace\\Sub\\helper">>, maps:get(name, CallExpr)),
    ?assertEqual(<<"(A&B)|C">>, maps:get(return_type, FnDef)),
    [Param] = maps:get(params, FnDef),
    ?assertEqual(<<"(Countable&Traversable)|null">>, maps:get(type, Param)),
    [ConstDef, PropDef] = maps:get(members, ClsDef),
    ?assertEqual(<<"VER">>, maps:get(name, ConstDef)),
    ?assertEqual(2, length(maps:get(hooks, PropDef))).

parse_ok(Code) ->
    {ok, AST} = pinchpi_parser:parse(Code),
    AST.
