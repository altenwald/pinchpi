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
schema(StructName) when is_atom(StructName) ->
    maps:find(StructName, schemas()).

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
ast_struct_name(block) -> 'Elixir.PinchPi.AST.Block';
ast_struct_name(if_stmt) -> 'Elixir.PinchPi.AST.IfStmt';
ast_struct_name(while_stmt) -> 'Elixir.PinchPi.AST.WhileStmt';
ast_struct_name(return_stmt) -> 'Elixir.PinchPi.AST.ReturnStmt';
ast_struct_name(function_def) -> 'Elixir.PinchPi.AST.FunctionDef';
ast_struct_name(class_def) -> 'Elixir.PinchPi.AST.ClassDef';
ast_struct_name(Other) -> Other.

-spec runtime_struct_name(atom()) -> atom().
runtime_struct_name(array) -> 'Elixir.PinchPi.Runtime.Array';
runtime_struct_name(object) -> 'Elixir.PinchPi.Runtime.Object';
runtime_struct_name(mem_ref) -> 'Elixir.PinchPi.Runtime.MemRef';
runtime_struct_name(closure) -> 'Elixir.PinchPi.Runtime.Closure';
runtime_struct_name(resource) -> 'Elixir.PinchPi.Runtime.Resource';
runtime_struct_name(php_enum) -> 'Elixir.PinchPi.Runtime.PhpEnum';
runtime_struct_name(Other) -> Other.

-spec schemas() -> #{atom() => map()}.
schemas() ->
    #{
        'Elixir.PinchPi.AST.Literal' => #{value => undefined, kind => string, line => 1},
        'Elixir.PinchPi.AST.Variable' => #{name => <<>>, line => 1},
        'Elixir.PinchPi.AST.BinaryOp' => #{
            op => undefined, left => undefined, right => undefined, line => 1
        },
        'Elixir.PinchPi.AST.UnaryOp' => #{op => undefined, expr => undefined, line => 1},
        'Elixir.PinchPi.AST.Call' => #{name => <<>>, args => [], line => 1},
        'Elixir.PinchPi.AST.Assign' => #{var => undefined, expr => undefined, line => 1},
        'Elixir.PinchPi.AST.Block' => #{stmts => [], line => 1},
        'Elixir.PinchPi.AST.IfStmt' => #{
            'cond' => undefined, then_branch => undefined, else_branch => undefined, line => 1
        },
        'Elixir.PinchPi.AST.WhileStmt' => #{
            'cond' => undefined, body => undefined, line => 1
        },
        'Elixir.PinchPi.AST.ReturnStmt' => #{expr => undefined, line => 1},
        'Elixir.PinchPi.AST.FunctionDef' => #{
            name => <<>>, params => [], return_type => undefined, body => undefined, line => 1
        },
        'Elixir.PinchPi.AST.ClassDef' => #{
            name => <<>>,
            extends => undefined,
            implements => [],
            members => [],
            attributes => [],
            line => 1
        },
        'Elixir.PinchPi.Runtime.Array' => #{elements => #{}, next_index => 0},
        'Elixir.PinchPi.Runtime.Object' => #{class => <<>>, properties => #{}, id => 0},
        'Elixir.PinchPi.Runtime.MemRef' => #{id => 0},
        'Elixir.PinchPi.Runtime.Closure' => #{
            params => [], use_vars => [], body => [], static => false, line => 1
        },
        'Elixir.PinchPi.Runtime.Resource' => #{type => undefined, handle => undefined},
        'Elixir.PinchPi.Runtime.PhpEnum' => #{
            name => <<>>, backed_type => undefined, cases => #{}
        }
    }.
