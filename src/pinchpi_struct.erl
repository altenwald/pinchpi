-module(pinchpi_struct).

-export([
    new/2,
    ast/2,
    runtime/2,
    schema/1,
    is_struct/1,
    is_struct/2,
    struct_name/1,
    to_map/1
]).

-export_type([struct_map/0]).

-type struct_map() :: #{'__struct__' => atom(), term() => term()}.

-spec new(atom(), map()) -> struct_map().
new(StructName, Fields) when is_atom(StructName), is_map(Fields) ->
    case schema(StructName) of
        {ok, Defaults} ->
            build_validated(StructName, Defaults, Fields);
        error ->
            Fields#{'__struct__' => StructName}
    end.

-spec ast(atom(), map()) -> struct_map().
ast(Kind, Fields) when is_atom(Kind), is_map(Fields) ->
    build_known(Kind, ast_struct_name(Kind), Fields).

-spec runtime(atom(), map()) -> struct_map().
runtime(Kind, Fields) when is_atom(Kind), is_map(Fields) ->
    build_known(Kind, runtime_struct_name(Kind), Fields).

-spec schema(atom()) -> {ok, map()} | error.
schema('Elixir.PinchPi.AST.Literal') ->
    {ok, #{value => undefined, kind => string, line => 1}};
schema('Elixir.PinchPi.AST.Variable') ->
    {ok, #{name => <<>>, line => 1}};
schema('Elixir.PinchPi.AST.BinaryOp') ->
    {ok, #{op => undefined, left => undefined, right => undefined, line => 1}};
schema('Elixir.PinchPi.AST.UnaryOp') ->
    {ok, #{op => undefined, expr => undefined, line => 1}};
schema('Elixir.PinchPi.AST.Call') ->
    {ok, #{name => <<>>, args => [], line => 1}};
schema('Elixir.PinchPi.AST.Assign') ->
    {ok, #{var => undefined, expr => undefined, line => 1}};
schema('Elixir.PinchPi.AST.AssignRef') ->
    {ok, #{var => undefined, expr => undefined, line => 1}};
schema('Elixir.PinchPi.AST.Block') ->
    {ok, #{stmts => [], line => 1}};
schema('Elixir.PinchPi.AST.IfStmt') ->
    {ok, #{'cond' => undefined, then_branch => undefined, else_branch => undefined, line => 1}};
schema('Elixir.PinchPi.AST.WhileStmt') ->
    {ok, #{'cond' => undefined, body => undefined, line => 1}};
schema('Elixir.PinchPi.AST.DoWhileStmt') ->
    {ok, #{'cond' => undefined, body => undefined, line => 1}};
schema('Elixir.PinchPi.AST.SwitchStmt') ->
    {ok, #{expr => undefined, cases => [], line => 1}};
schema('Elixir.PinchPi.AST.SwitchCase') ->
    {ok, #{'cond' => undefined, stmts => [], line => 1}};
schema('Elixir.PinchPi.AST.BreakStmt') ->
    {ok, #{level => 1, line => 1}};
schema('Elixir.PinchPi.AST.ContinueStmt') ->
    {ok, #{level => 1, line => 1}};
schema('Elixir.PinchPi.AST.InterfaceDef') ->
    {ok, #{name => <<>>, extends => [], members => [], line => 1}};
schema('Elixir.PinchPi.AST.TraitDef') ->
    {ok, #{name => <<>>, members => [], line => 1}};
schema('Elixir.PinchPi.AST.TraitUse') ->
    {ok, #{traits => [], line => 1}};
schema('Elixir.PinchPi.AST.NamespaceStmt') ->
    {ok, #{name => <<>>, line => 1}};
schema('Elixir.PinchPi.AST.ForStmt') ->
    {ok, #{init => [], 'cond' => [], step => [], body => undefined, line => 1}};
schema('Elixir.PinchPi.AST.ForeachStmt') ->
    {ok, #{
        expr => undefined,
        key => undefined,
        value => undefined,
        by_ref => false,
        body => undefined,
        line => 1
    }};
schema('Elixir.PinchPi.AST.ReturnStmt') ->
    {ok, #{expr => undefined, line => 1}};
schema('Elixir.PinchPi.AST.EchoStmt') ->
    {ok, #{exprs => [], line => 1}};
schema('Elixir.PinchPi.AST.InlineHtml') ->
    {ok, #{text => <<>>, line => 1}};
schema('Elixir.PinchPi.AST.ArrayLit') ->
    {ok, #{items => [], line => 1}};
schema('Elixir.PinchPi.AST.ArrayItem') ->
    {ok, #{key => undefined, value => undefined, by_ref => false, unpack => false, line => 1}};
schema('Elixir.PinchPi.AST.ArrayAccess') ->
    {ok, #{target => undefined, index => undefined, line => 1}};
schema('Elixir.PinchPi.AST.PropAccess') ->
    {ok, #{target => undefined, prop => <<>>, nullsafe => false, line => 1}};
schema('Elixir.PinchPi.AST.MethodCall') ->
    {ok, #{target => undefined, method => <<>>, args => [], nullsafe => false, line => 1}};
schema('Elixir.PinchPi.AST.StaticAccess') ->
    {ok, #{class => <<>>, member => undefined, line => 1}};
schema('Elixir.PinchPi.AST.StaticCall') ->
    {ok, #{class => <<>>, method => <<>>, args => [], line => 1}};
schema('Elixir.PinchPi.AST.PropDef') ->
    {ok, #{
        name => <<>>,
        type => undefined,
        default => undefined,
        visibility => public,
        readonly => false,
        static => false,
        hooks => [],
        line => 1
    }};
schema('Elixir.PinchPi.AST.CastExpr') ->
    {ok, #{type => int, expr => undefined, line => 1}};
schema('Elixir.PinchPi.AST.GlobalStmt') ->
    {ok, #{vars => [], line => 1}};
schema('Elixir.PinchPi.AST.UnsetStmt') ->
    {ok, #{vars => [], line => 1}};
schema('Elixir.PinchPi.AST.IssetExpr') ->
    {ok, #{exprs => [], line => 1}};
schema('Elixir.PinchPi.AST.EmptyExpr') ->
    {ok, #{expr => undefined, line => 1}};
schema('Elixir.PinchPi.AST.ConstDef') ->
    {ok, #{
        name => <<>>,
        value => undefined,
        visibility => public,
        doc_comment => false,
        line => 1
    }};
schema('Elixir.PinchPi.AST.NewExpr') ->
    {ok, #{class => <<>>, args => [], line => 1}};
schema('Elixir.PinchPi.AST.Ternary') ->
    {ok, #{'cond' => undefined, then_expr => undefined, else_expr => undefined, line => 1}};
schema('Elixir.PinchPi.AST.MatchExpr') ->
    {ok, #{subject => undefined, arms => [], line => 1}};
schema('Elixir.PinchPi.AST.ArrowFn') ->
    {ok, #{
        params => [],
        return_type => undefined,
        expr => undefined,
        static => false,
        by_ref => false,
        line => 1
    }};
schema('Elixir.PinchPi.AST.ClosureExpr') ->
    {ok, #{
        params => [],
        use_vars => [],
        return_type => undefined,
        body => undefined,
        static => false,
        by_ref => false,
        line => 1
    }};
schema('Elixir.PinchPi.AST.Param') ->
    {ok, #{
        name => <<>>,
        type => undefined,
        default => undefined,
        by_ref => false,
        variadic => false,
        visibility => undefined,
        readonly => false,
        line => 1
    }};
schema('Elixir.PinchPi.AST.Arg') ->
    {ok, #{name => undefined, value => undefined, by_ref => false, unpack => false, line => 1}};
schema('Elixir.PinchPi.AST.TryStmt') ->
    {ok, #{body => undefined, catches => [], finally_body => undefined, line => 1}};
schema('Elixir.PinchPi.AST.CatchClause') ->
    {ok, #{types => [], var => undefined, body => undefined, line => 1}};
schema('Elixir.PinchPi.AST.ThrowExpr') ->
    {ok, #{expr => undefined, line => 1}};
schema('Elixir.PinchPi.AST.InterpString') ->
    {ok, #{parts => [], line => 1}};
schema('Elixir.PinchPi.AST.FunctionDef') ->
    {ok, #{
        name => <<>>,
        params => [],
        return_type => undefined,
        body => undefined,
        by_ref => false,
        static => false,
        is_final => false,
        visibility => public,
        line => 1
    }};
schema('Elixir.PinchPi.AST.ClassDef') ->
    {ok, #{
        name => <<>>,
        extends => undefined,
        implements => [],
        members => [],
        attributes => [],
        is_abstract => false,
        is_final => false,
        line => 1
    }};
schema('Elixir.PinchPi.AST.EnumDef') ->
    {ok, #{
        name => <<>>,
        backed_type => undefined,
        implements => [],
        cases => [],
        members => [],
        attributes => [],
        line => 1
    }};
schema('Elixir.PinchPi.AST.EnumCase') ->
    {ok, #{name => <<>>, value => undefined, line => 1}};
schema('Elixir.PinchPi.AST.Attribute') ->
    {ok, #{name => <<>>, args => [], line => 1}};
schema('Elixir.PinchPi.AST.GotoStmt') ->
    {ok, #{label => <<>>, line => 1}};
schema('Elixir.PinchPi.AST.LabelStmt') ->
    {ok, #{name => <<>>, line => 1}};
schema('Elixir.PinchPi.Runtime.Array') ->
    {ok, #{elements => #{}, order => [], next_index => 0}};
schema('Elixir.PinchPi.Runtime.Object') ->
    {ok, #{class => <<>>, properties => #{}, id => 0}};
schema('Elixir.PinchPi.Runtime.MemRef') ->
    {ok, #{id => 0}};
schema('Elixir.PinchPi.Runtime.Closure') ->
    {ok, #{
        params => [],
        use_vars => [],
        env => #{},
        body => [],
        static => false,
        line => 1,
        scope_class => undefined
    }};
schema('Elixir.PinchPi.Runtime.Resource') ->
    {ok, #{type => undefined, handle => undefined}};
schema('Elixir.PinchPi.Runtime.PhpEnum') ->
    {ok, #{name => <<>>, backed_type => undefined, cases => #{}}};
schema(_) ->
    error.

-spec is_struct(term()) -> boolean().
is_struct(#{'__struct__' := Name}) when is_atom(Name) ->
    true;
is_struct(_) ->
    false.

-spec is_struct(term(), atom()) -> boolean().
is_struct(#{'__struct__' := Name}, Expected) when is_atom(Name), is_atom(Expected) ->
    Name =:= Expected;
is_struct(_, _) ->
    false.

-spec struct_name(term()) -> {ok, atom()} | error.
struct_name(#{'__struct__' := Name}) when is_atom(Name) ->
    {ok, Name};
struct_name(_) ->
    error.

-spec to_map(struct_map()) -> map().
to_map(Struct) when is_map(Struct) ->
    maps:remove('__struct__', Struct).

%% Internal helpers

-spec build_known(atom(), atom(), map()) -> struct_map().
build_known(Kind, StructName, Fields) ->
    case schema(StructName) of
        {ok, Defaults} ->
            build_validated(StructName, Defaults, Fields);
        error ->
            erlang:error({unknown_struct, Kind})
    end.

-spec build_validated(atom(), map(), map()) -> struct_map().
build_validated(StructName, Defaults, Fields) ->
    Unknown = [K || K <- maps:keys(Fields), not maps:is_key(K, Defaults)],
    case Unknown of
        [] ->
            Merged = maps:merge(Defaults, Fields),
            Merged#{'__struct__' => StructName};
        _ ->
            erlang:error({unknown_fields, Unknown})
    end.

-spec ast_struct_name(atom()) -> atom().
ast_struct_name(literal) -> 'Elixir.PinchPi.AST.Literal';
ast_struct_name(variable) -> 'Elixir.PinchPi.AST.Variable';
ast_struct_name(binary_op) -> 'Elixir.PinchPi.AST.BinaryOp';
ast_struct_name(unary_op) -> 'Elixir.PinchPi.AST.UnaryOp';
ast_struct_name(call) -> 'Elixir.PinchPi.AST.Call';
ast_struct_name(assign) -> 'Elixir.PinchPi.AST.Assign';
ast_struct_name(assign_ref) -> 'Elixir.PinchPi.AST.AssignRef';
ast_struct_name(block) -> 'Elixir.PinchPi.AST.Block';
ast_struct_name(if_stmt) -> 'Elixir.PinchPi.AST.IfStmt';
ast_struct_name(while_stmt) -> 'Elixir.PinchPi.AST.WhileStmt';
ast_struct_name(do_while_stmt) -> 'Elixir.PinchPi.AST.DoWhileStmt';
ast_struct_name(switch_stmt) -> 'Elixir.PinchPi.AST.SwitchStmt';
ast_struct_name(switch_case) -> 'Elixir.PinchPi.AST.SwitchCase';
ast_struct_name(break_stmt) -> 'Elixir.PinchPi.AST.BreakStmt';
ast_struct_name(continue_stmt) -> 'Elixir.PinchPi.AST.ContinueStmt';
ast_struct_name(for_stmt) -> 'Elixir.PinchPi.AST.ForStmt';
ast_struct_name(foreach_stmt) -> 'Elixir.PinchPi.AST.ForeachStmt';
ast_struct_name(return_stmt) -> 'Elixir.PinchPi.AST.ReturnStmt';
ast_struct_name(interface_def) -> 'Elixir.PinchPi.AST.InterfaceDef';
ast_struct_name(trait_def) -> 'Elixir.PinchPi.AST.TraitDef';
ast_struct_name(trait_use) -> 'Elixir.PinchPi.AST.TraitUse';
ast_struct_name(namespace_stmt) -> 'Elixir.PinchPi.AST.NamespaceStmt';
ast_struct_name(echo_stmt) -> 'Elixir.PinchPi.AST.EchoStmt';
ast_struct_name(inline_html) -> 'Elixir.PinchPi.AST.InlineHtml';
ast_struct_name(array_lit) -> 'Elixir.PinchPi.AST.ArrayLit';
ast_struct_name(array_item) -> 'Elixir.PinchPi.AST.ArrayItem';
ast_struct_name(array_access) -> 'Elixir.PinchPi.AST.ArrayAccess';
ast_struct_name(prop_access) -> 'Elixir.PinchPi.AST.PropAccess';
ast_struct_name(method_call) -> 'Elixir.PinchPi.AST.MethodCall';
ast_struct_name(static_access) -> 'Elixir.PinchPi.AST.StaticAccess';
ast_struct_name(static_call) -> 'Elixir.PinchPi.AST.StaticCall';
ast_struct_name(prop_def) -> 'Elixir.PinchPi.AST.PropDef';
ast_struct_name(cast_expr) -> 'Elixir.PinchPi.AST.CastExpr';
ast_struct_name(global_stmt) -> 'Elixir.PinchPi.AST.GlobalStmt';
ast_struct_name(unset_stmt) -> 'Elixir.PinchPi.AST.UnsetStmt';
ast_struct_name(isset_expr) -> 'Elixir.PinchPi.AST.IssetExpr';
ast_struct_name(empty_expr) -> 'Elixir.PinchPi.AST.EmptyExpr';
ast_struct_name(const_def) -> 'Elixir.PinchPi.AST.ConstDef';
ast_struct_name(new_expr) -> 'Elixir.PinchPi.AST.NewExpr';
ast_struct_name(ternary) -> 'Elixir.PinchPi.AST.Ternary';
ast_struct_name(match_expr) -> 'Elixir.PinchPi.AST.MatchExpr';
ast_struct_name(arrow_fn) -> 'Elixir.PinchPi.AST.ArrowFn';
ast_struct_name(closure_expr) -> 'Elixir.PinchPi.AST.ClosureExpr';
ast_struct_name(param) -> 'Elixir.PinchPi.AST.Param';
ast_struct_name(arg) -> 'Elixir.PinchPi.AST.Arg';
ast_struct_name(try_stmt) -> 'Elixir.PinchPi.AST.TryStmt';
ast_struct_name(catch_clause) -> 'Elixir.PinchPi.AST.CatchClause';
ast_struct_name(throw_expr) -> 'Elixir.PinchPi.AST.ThrowExpr';
ast_struct_name(interp_string) -> 'Elixir.PinchPi.AST.InterpString';
ast_struct_name(function_def) -> 'Elixir.PinchPi.AST.FunctionDef';
ast_struct_name(class_def) -> 'Elixir.PinchPi.AST.ClassDef';
ast_struct_name(enum_def) -> 'Elixir.PinchPi.AST.EnumDef';
ast_struct_name(enum_case) -> 'Elixir.PinchPi.AST.EnumCase';
ast_struct_name(attribute) -> 'Elixir.PinchPi.AST.Attribute';
ast_struct_name(goto_stmt) -> 'Elixir.PinchPi.AST.GotoStmt';
ast_struct_name(label_stmt) -> 'Elixir.PinchPi.AST.LabelStmt';
ast_struct_name(Other) -> Other.

-spec runtime_struct_name(atom()) -> atom().
runtime_struct_name(array) -> 'Elixir.PinchPi.Runtime.Array';
runtime_struct_name(object) -> 'Elixir.PinchPi.Runtime.Object';
runtime_struct_name(mem_ref) -> 'Elixir.PinchPi.Runtime.MemRef';
runtime_struct_name(closure) -> 'Elixir.PinchPi.Runtime.Closure';
runtime_struct_name(resource) -> 'Elixir.PinchPi.Runtime.Resource';
runtime_struct_name(php_enum) -> 'Elixir.PinchPi.Runtime.PhpEnum';
runtime_struct_name(Other) -> Other.
