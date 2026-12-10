-module(pinchpi_validator).

-export([validate/1]).

-spec validate([pinchpi_struct:struct_map()]) ->
    ok
    | {error, {compile_error, pos_integer(), binary()}}
    | {error, {syntax_error, pos_integer(), binary()}}.
validate(AST) ->
    try
        validate_list(AST, read),
        ok
    catch
        error:{pinchpi_compile, Line, Msg} ->
            {error, {compile_error, Line, Msg}};
        error:{pinchpi_syntax, Line, Msg} ->
            {error, {syntax_error, Line, Msg}}
    end.

validate_list(Nodes, Mode) when is_list(Nodes) ->
    check_dup_statics(Nodes, #{}),
    lists:foreach(fun(N) -> validate_node(N, Mode) end, Nodes);
validate_list(_, _) ->
    ok.

check_dup_statics([], _Seen) ->
    ok;
check_dup_statics(
    [
        #{
            '__struct__' := 'Elixir.PinchPi.AST.GlobalStmt',
            vars := [{static, _, _} | _] = Vars,
            line := Line
        }
        | Rest
    ],
    Seen
) ->
    Seen1 = lists:foldl(
        fun({static, Name, _}, Acc) ->
            case maps:is_key(Name, Acc) of
                true -> fail(Line, <<"Duplicate declaration of static variable $", Name/binary>>);
                false -> Acc#{Name => true}
            end
        end,
        Seen,
        Vars
    ),
    check_dup_statics(Rest, Seen1);
check_dup_statics([_ | Rest], Seen) ->
    check_dup_statics(Rest, Seen).

validate_node(#{'__struct__' := 'Elixir.PinchPi.AST.Block', stmts := Stmts}, _Mode) ->
    validate_list(Stmts, read);
validate_node(#{'__struct__' := 'Elixir.PinchPi.AST.Assign', var := Var, expr := Expr}, _Mode) ->
    validate_write_target(Var, assign),
    validate_node(Expr, read);
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.AssignRef', var := Var, expr := Expr}, _Mode
) ->
    validate_write_target(Var, ref),
    validate_node(Expr, ref_read);
validate_node(#{'__struct__' := 'Elixir.PinchPi.AST.UnsetStmt', vars := Vars}, _Mode) ->
    lists:foreach(fun(V) -> validate_write_target(V, unset) end, Vars);
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.ForeachStmt', expr := E, key := K, value := V, body := B},
    _Mode
) ->
    validate_node(E, read),
    case K of
        undefined -> ok;
        _ -> validate_write_target(K, assign)
    end,
    validate_write_target(V, assign),
    validate_node(B, read);
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Arg', value := V}, _Mode
) ->
    case V of
        #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := T, index := undefined} ->
            validate_node(T, read);
        _ ->
            validate_node(V, read)
    end;
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := T, index := undefined, line := L},
    read
) ->
    _ = T,
    fail(L, <<"Cannot use [] for reading">>);
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := T, index := Idx}, Mode
) ->
    validate_node(T, Mode),
    case Idx of
        undefined -> ok;
        _ -> validate_node(Idx, read)
    end;
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', nullsafe := true, line := L}, ref_read
) ->
    fail(L, <<"Cannot take reference of a nullsafe chain">>);
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.StaticAccess', member := M, line := L}, ref_read
) when is_binary(M) ->
    case M of
        <<"$", _/binary>> -> ok;
        _ -> fail_syntax(L, <<"syntax error, unexpected token \";\"">>)
    end;
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.ClassDef', name := Name, members := Members} = Def,
    _Mode
) ->
    IsAbs = maps:get(is_abstract, Def, false),
    AbsMethods = [M || M <- Members, is_abstract_method(M)],
    case (not IsAbs) andalso AbsMethods =/= [] of
        true ->
            FirstAbs = hd(AbsMethods),
            MName = maps:get(name, FirstAbs, <<>>),
            fail(
                maps:get(line, Def, 1),
                <<"Class ", Name/binary, " declares abstract method ", MName/binary,
                    "() and must therefore be declared abstract">>
            );
        false ->
            check_magic_methods(Name, Members),
            validate_list(Members, read)
    end;
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef', name := Name, members := Members},
    _Mode
) ->
    validate_interface_members(Name, Members),
    validate_list(Members, read);
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.EnumDef', name := Name, members := Members, line := L},
    _Mode
) ->
    case lists:any(fun is_prop_def/1, Members) of
        true -> fail(L, <<"Enum ", Name/binary, " cannot include properties">>);
        false -> validate_list(Members, read)
    end;
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', params := Params, body := B}, _
) ->
    check_params(Params),
    validate_node(B, read);
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.ClosureExpr', params := Params, body := B}, _
) ->
    check_params(Params),
    validate_node(B, read);
validate_node(#{'__struct__' := 'Elixir.PinchPi.AST.ArrowFn', params := Params, expr := E}, _) ->
    check_params(Params),
    validate_node(E, read);
validate_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.ConstDef', value := ValExpr, line := L}, _Mode
) ->
    validate_const_expr(ValExpr, L),
    validate_child(ValExpr);
validate_node(Map, _Mode) when is_map(Map) ->
    maps:foreach(
        fun
            ('__struct__', _) -> ok;
            (line, _) -> ok;
            (_, V) -> validate_child(V)
        end,
        Map
    );
validate_node(List, Mode) when is_list(List) ->
    validate_list(List, Mode);
validate_node(_, _) ->
    ok.

validate_child(V) when is_map(V) ->
    validate_node(V, read);
validate_child(V) when is_list(V) ->
    validate_list(V, read);
validate_child(_) ->
    ok.

validate_write_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := <<"this">>, line := L}, _
) ->
    fail(L, <<"Cannot re-assign $this">>);
validate_write_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := <<"GLOBALS">>, line := L}, Kind
) when Kind =/= unset ->
    fail(L, <<"$GLOBALS can only be modified using the $GLOBALS[$name] = $value syntax">>);
validate_write_target(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.PropAccess',
        target := T,
        prop := P,
        nullsafe := true,
        line := L
    },
    Kind
) ->
    _ = {T, P},
    fail_nullsafe(L, Kind);
validate_write_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', target := T, prop := P}, Kind
) ->
    check_nullsafe_chain(T, Kind),
    validate_child(P);
validate_write_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := T, index := Idx}, Kind
) ->
    check_nullsafe_chain(T, Kind),
    validate_child(Idx);
validate_write_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayLit', items := Items}, Kind
) ->
    lists:foreach(
        fun
            (#{'__struct__' := 'Elixir.PinchPi.AST.ArrayItem', value := V}) ->
                validate_write_target(V, Kind);
            (_) ->
                ok
        end,
        Items
    );
validate_write_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.StaticAccess', member := M, line := L}, _Kind
) when is_binary(M) ->
    case M of
        <<"$", _/binary>> -> ok;
        _ -> fail_syntax(L, <<"syntax error, unexpected token \"=\"">>)
    end;
validate_write_target(Node, _Kind) ->
    validate_node(Node, write).

check_nullsafe_chain(
    #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', nullsafe := true, line := L}, Kind
) ->
    fail_nullsafe(L, Kind);
check_nullsafe_chain(#{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', target := T}, Kind) ->
    check_nullsafe_chain(T, Kind);
check_nullsafe_chain(#{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := T}, Kind) ->
    check_nullsafe_chain(T, Kind);
check_nullsafe_chain(Other, _Kind) ->
    validate_node(Other, read).

check_params(Params) ->
    lists:foreach(
        fun
            (#{'__struct__' := 'Elixir.PinchPi.AST.Param', name := <<"this">>, line := L}) ->
                fail(L, <<"Cannot use $this as parameter">>);
            (#{'__struct__' := 'Elixir.PinchPi.AST.Param', default := D}) ->
                validate_child(D);
            (_) ->
                ok
        end,
        Params
    ).

is_abstract_method(#{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', body := undefined}) ->
    true;
is_abstract_method(_) ->
    false.

is_prop_def(#{'__struct__' := 'Elixir.PinchPi.AST.PropDef'}) -> true;
is_prop_def(_) -> false.

validate_interface_members(_Iface, []) ->
    ok;
validate_interface_members(
    Iface,
    [#{'__struct__' := 'Elixir.PinchPi.AST.PropDef', hooks := Hooks, line := L} | Rest]
) ->
    case Hooks of
        [] -> fail(L, <<"Interfaces may only include hooked properties">>);
        _ -> validate_interface_members(Iface, Rest)
    end;
validate_interface_members(
    Iface,
    [
        #{
            '__struct__' := 'Elixir.PinchPi.AST.FunctionDef',
            name := MName,
            visibility := Vis,
            body := Body,
            line := L
        }
        | Rest
    ]
) ->
    case Vis of
        public ->
            ok;
        _ ->
            fail(
                L,
                <<"Access type for interface method ", Iface/binary, "::", MName/binary,
                    "() must be public">>
            )
    end,
    case Body of
        undefined ->
            validate_interface_members(Iface, Rest);
        _ ->
            fail(
                L,
                <<"Interface function ", Iface/binary, "::", MName/binary,
                    "() cannot contain body">>
            )
    end;
validate_interface_members(
    Iface,
    [#{'__struct__' := 'Elixir.PinchPi.AST.ConstDef', name := CName, line := L} = C | Rest]
) ->
    case maps:get(visibility, C, public) of
        public ->
            validate_interface_members(Iface, Rest);
        _ ->
            fail(
                L,
                <<"Access type for interface constant ", Iface/binary, "::", CName/binary,
                    " must be public">>
            )
    end;
validate_interface_members(Iface, [_ | Rest]) ->
    validate_interface_members(Iface, Rest).

fail(Line, Msg) ->
    erlang:error({pinchpi_compile, Line, Msg}).

fail_syntax(Line, Msg) ->
    erlang:error({pinchpi_syntax, Line, Msg}).

fail_nullsafe(L, ref) ->
    fail(L, <<"Cannot take reference of a nullsafe chain">>);
fail_nullsafe(L, _) ->
    fail(L, <<"Can't use nullsafe operator in write context">>).

validate_const_expr(#{'__struct__' := 'Elixir.PinchPi.AST.InterpString'}, L) ->
    fail(L, <<"Constant expression contains invalid operations">>);
validate_const_expr(#{'__struct__' := 'Elixir.PinchPi.AST.Variable'}, L) ->
    fail(L, <<"Constant expression contains invalid operations">>);
validate_const_expr(#{'__struct__' := 'Elixir.PinchPi.AST.FuncCall'}, L) ->
    fail(L, <<"Constant expression contains invalid operations">>);
validate_const_expr(#{'__struct__' := 'Elixir.PinchPi.AST.MethodCall'}, L) ->
    fail(L, <<"Constant expression contains invalid operations">>);
validate_const_expr(#{'__struct__' := 'Elixir.PinchPi.AST.StaticMethodCall'}, L) ->
    fail(L, <<"Constant expression contains invalid operations">>);
validate_const_expr(#{'__struct__' := 'Elixir.PinchPi.AST.ClosureExpr'}, L) ->
    fail(L, <<"Constant expression contains invalid operations">>);
validate_const_expr(#{'__struct__' := 'Elixir.PinchPi.AST.ArrowFn'}, L) ->
    fail(L, <<"Constant expression contains invalid operations">>);
validate_const_expr(Map, L) when is_map(Map) ->
    maps:foreach(
        fun
            ('__struct__', _) -> ok;
            (line, _) -> ok;
            (_, V) -> validate_const_expr(V, L)
        end,
        Map
    );
validate_const_expr(List, L) when is_list(List) ->
    lists:foreach(fun(V) -> validate_const_expr(V, L) end, List);
validate_const_expr(_, _) ->
    ok.

check_magic_methods(Cls, Members) ->
    lists:foreach(
        fun
            (
                #{
                    '__struct__' := 'Elixir.PinchPi.AST.FunctionDef',
                    name := N,
                    params := P,
                    line := L
                }
            ) ->
                check_magic_arity(Cls, N, length(P), L);
            (_) ->
                ok
        end,
        Members
    ).

check_magic_arity(Cls, N, Len, L) ->
    Req =
        case string:lowercase(N) of
            <<"__get">> -> {1, <<"1 argument">>};
            <<"__isset">> -> {1, <<"1 argument">>};
            <<"__unset">> -> {1, <<"1 argument">>};
            <<"__set">> -> {2, <<"2 arguments">>};
            <<"__call">> -> {2, <<"2 arguments">>};
            <<"__callstatic">> -> {2, <<"2 arguments">>};
            _ -> none
        end,
    case Req of
        {Expected, Label} when Len =/= Expected ->
            fail(
                L, <<"Method ", Cls/binary, "::", N/binary, "() must take exactly ", Label/binary>>
            );
        _ ->
            ok
    end.
