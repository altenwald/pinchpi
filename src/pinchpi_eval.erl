-module(pinchpi_eval).

-export([
    run/1,
    run/2,
    snapshot/2,
    run_snapshot/3,
    eval_ast/2,
    eval_expr/2,
    eval_binop_checked/4,
    eval_index_get/2,
    unwrap_ref_return/1,
    to_php_string_ctx/2,
    lookup_var/3,
    to_php_bool/1,
    to_php_string/1,
    emit_php_error/4,
    emit_php_error_or_throw/4,
    throw_php_error/3,
    current_line/0,
    current_file/0,
    write_error_log/1,
    format_trace_entries/3,
    format_trace/1,
    eval_pass_by_ref_arg/5
]).

-spec run(binary()) -> {ok, binary(), term()} | {error, pinchpi_parser:parse_error()}.
run(Source) when is_binary(Source) ->
    run(Source, #{}).

-spec run(binary(), map()) -> {ok, binary(), term()} | {error, pinchpi_parser:parse_error()}.
run(Source, Opts) when is_binary(Source) andalso is_map(Opts) ->
    parse_and_run(Source, Opts, fun(AST, O) -> run_validated(AST, O, normal) end).

-spec snapshot(binary(), map()) ->
    {ok, binary(), map()} | {error, pinchpi_parser:parse_error()}.
snapshot(Source, Opts) when is_binary(Source) andalso is_map(Opts) ->
    parse_and_run(Source, Opts, fun(AST, O) -> run_validated(AST, O, snapshot) end).

-spec run_snapshot(map(), binary(), map()) ->
    {ok, binary(), term()}
    | {ok, binary(), binary(), term()}
    | {error, pinchpi_parser:parse_error()}.
run_snapshot(
    #{ctx := CtxSnap, heap := HeapSnap, pdict := PdictSnap}, Source, Opts
) when is_binary(Source) andalso is_map(Opts) ->
    parse_and_run(Source, Opts, fun(AST0, O) ->
        AST = prepare_entry_ast(AST0, O),
        restore_snapshot_pdict(PdictSnap),
        init_ini_opts(O),
        CtxRestored = pinchpi_context:io_op({restore_snapshot, HeapSnap, O}, CtxSnap),
        Ctx0 = hoist_functions(AST, CtxRestored),
        exec_in_ctx(AST, Ctx0, CtxRestored, O, normal)
    end).

parse_and_run(Source, Opts, Fun) ->
    PrevShort = erlang:put(pinchpi_short_open_tag, maps:get(short_open_tag, Opts, false)),
    try
        case pinchpi_parser:parse(Source) of
            {ok, AST} ->
                case pinchpi_validator:validate(AST) of
                    ok ->
                        Fun(AST, Opts);
                    {error, _} = Err ->
                        Err
                end;
            {error, _} = Err ->
                Err
        end
    after
        case PrevShort of
            undefined -> erlang:erase(pinchpi_short_open_tag);
            _ -> erlang:put(pinchpi_short_open_tag, PrevShort)
        end
    end.

run_validated(AST0, Opts, Mode) ->
    AST = prepare_entry_ast(AST0, Opts),
    erlang:put(pinchpi_obj_id_counter, 0),
    erlang:put(pinchpi_free_obj_ids, []),
    init_ini_opts(Opts),
    Ctx00 = hoist_functions(AST, init_extensions(Opts, pinchpi_context:new(Opts))),
    Ctx01 = emit_startup_warnings(Opts, Ctx00),
    Ctx0 = emit_parser_warnings(Ctx01),
    exec_in_ctx(AST, Ctx0, Ctx0, Opts, Mode).

prepare_entry_ast(AST0, Opts) ->
    EntryFile = maps:get(file, Opts, maps:get(filename, Opts, <<"/eval">>)),
    erlang:put(pinchpi_current_file, EntryFile),
    stamp_file(AST0, EntryFile).

exec_in_ctx(AST, Ctx0, CleanupCtx, Opts, Mode) ->
    try
        {Result0, Ctx1} = eval_stmts(AST, Ctx0),
        case Mode of
            snapshot ->
                PdictSnap = capture_snapshot_pdict(),
                {HeapSnap, CtxSnap} = pinchpi_context:io_op(snapshot, Ctx1),
                Out = pinchpi_context:get_output(Ctx1),
                {ok, Out, #{
                    ctx => CtxSnap,
                    heap => HeapSnap,
                    pdict => PdictSnap,
                    result => unwrap_val(Result0)
                }};
            normal ->
                Ctx1a = run_header_callback(Result0, Ctx1),
                {Result, Ctx1b} =
                    case pinchpi_object:run_destructors(Ctx1a) of
                        {{throw, _} = DtorSig, DtorCtx} when
                            element(1, Result0) =/= throw andalso element(1, Result0) =/= fatal
                        ->
                            {DtorSig, DtorCtx};
                        {{throw, _}, DtorCtx} ->
                            {Result0, DtorCtx};
                        DtorCtx ->
                            {Result0, DtorCtx}
                    end,
                {Output, Ctx2} = format_uncaught_ctx(Result, Ctx1b),
                Ctx3 = flush_ob_stack(Ctx2),
                FinalOut0 =
                    case Result of
                        {throw, _} -> Output;
                        {fatal, _, _} -> Output;
                        _ -> pinchpi_context:get_output(Ctx3)
                    end,
                ShutOut = run_shutdown_functions(Ctx3),
                FinalOut = <<FinalOut0/binary, ShutOut/binary>>,
                Ctx4 = flush_eval_stderr(Ctx3),
                case {maps:get(capture_http, Opts, false), maps:get(capture_stderr, Opts, false)} of
                    {true, _} ->
                        HttpMeta = #{
                            status => pinchpi_lib_sys:get_http_status(),
                            headers => pinchpi_lib_sys:get_http_headers(),
                            stderr => pinchpi_context:io_op(get_stderr, Ctx4)
                        },
                        {ok, FinalOut, HttpMeta, unwrap_val(Result)};
                    {false, true} ->
                        {ok, FinalOut, pinchpi_context:io_op(get_stderr, Ctx4), unwrap_val(Result)};
                    {false, false} ->
                        {ok, FinalOut, unwrap_val(Result)}
                end
        end
    after
        cleanup_eval(CleanupCtx)
    end.

capture_snapshot_pdict() ->
    [
        {K, V}
     || {K, V} <- erlang:get(),
        is_snapshot_pdict_key(K)
    ].

is_snapshot_pdict_key({pinchpi_static, _, _, _}) ->
    true;
is_snapshot_pdict_key({pinchpi_static_prop, _, _}) ->
    true;
is_snapshot_pdict_key({pinchpi_handler, _}) ->
    true;
is_snapshot_pdict_key(pinchpi_autoloaders) ->
    true;
is_snapshot_pdict_key(pinchpi_local_included) ->
    true;
is_snapshot_pdict_key(pinchpi_obj_id_counter) ->
    true;
is_snapshot_pdict_key(pinchpi_ini_vars) ->
    true;
is_snapshot_pdict_key(pinchpi_extensions) ->
    true;
is_snapshot_pdict_key(pinchpi_error_reporting) ->
    true;
is_snapshot_pdict_key(pinchpi_display_errors) ->
    true;
is_snapshot_pdict_key(pinchpi_compile) ->
    true;
is_snapshot_pdict_key(K) when is_atom(K) ->
    lists:prefix("pinchpi_wp_", atom_to_list(K));
is_snapshot_pdict_key(_) ->
    false.

restore_snapshot_pdict(Pairs) ->
    lists:foreach(fun({K, V}) -> erlang:put(K, V) end, Pairs).

cleanup_eval(Ctx0) ->
    [erlang:erase(K) || {pinchpi_static, _, _, _} = K <- erlang:get_keys()],
    [erlang:erase(K) || {pinchpi_static_prop, _, _} = K <- erlang:get_keys()],
    [erlang:erase(K) || {pinchpi_low, _} = K <- erlang:get_keys()],
    [erlang:erase(K) || {R, _} = K <- erlang:get_keys(), is_reference(R)],
    [
        erlang:erase(K)
     || K <- erlang:get_keys(), is_atom(K), lists:prefix("pinchpi_wp_", atom_to_list(K))
    ],
    erlang:erase(pinchpi_obj_id_counter),
    erlang:erase(pinchpi_free_obj_ids),
    erlang:erase(pinchpi_eval_stderr),
    erlang:erase(pinchpi_current_file),
    erlang:erase(pinchpi_http_headers),
    erlang:erase(pinchpi_http_status),
    erlang:erase(pinchpi_destructors),
    erlang:erase(pinchpi_extensions),
    erlang:erase(pinchpi_ob_stack),
    erlang:erase(pinchpi_strict_types),
    erlang:erase(pinchpi_called_class),
    erlang:erase(pinchpi_current_method),
    erlang:erase(pinchpi_call_stack),
    erlang:erase(pinchpi_call_args),
    erlang:erase(pinchpi_last_trace),
    erlang:erase(pinchpi_last_trace_args),
    erlang:erase(pinchpi_next_call_internal),
    erlang:erase(pinchpi_error_reporting),
    erlang:erase(pinchpi_html_errors),
    erlang:erase(pinchpi_docref_root),
    erlang:erase(pinchpi_precision),
    erlang:erase(pinchpi_serialize_precision),
    erlang:erase(pinchpi_memory_limit),
    erlang:erase(pinchpi_memory_limit_str),
    erlang:erase(pinchpi_max_memory_limit),
    erlang:erase(pinchpi_header_callback),
    erlang:erase(pinchpi_raw_input),
    erlang:erase(pinchpi_sys_temp_dir),
    erlang:erase(pinchpi_uploaded_files),
    erlang:erase(pinchpi_variables_order),
    erlang:erase(pinchpi_ini_vars),
    erlang:erase(pinchpi_time_limit),
    erlang:erase(pinchpi_error_log),
    erlang:erase(pinchpi_error_log_mode),
    erlang:erase(pinchpi_log_errors),
    erlang:erase(pinchpi_display_errors),
    erlang:erase(pinchpi_compile),
    erlang:erase(pinchpi_xmlrpc_errors),
    erlang:erase(pinchpi_umask),
    erlang:erase(pinchpi_strtok_state),
    erlang:erase(pinchpi_shutdown_funcs),
    erlang:erase(pinchpi_in_ob_handler),
    erlang:erase(pinchpi_pending_signal),
    erlang:erase(pinchpi_autoloaders),
    erlang:erase(pinchpi_autoloading),
    erlang:erase(pinchpi_local_included),
    erlang:erase(pinchpi_open_basedir),
    erlang:erase(pinchpi_cwd),
    pinchpi_lib:handler_op(clear, exception),
    pinchpi_lib:handler_op(clear, error),
    pinchpi_context:destroy(Ctx0).

-spec eval_ast([pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_ast(AST, Ctx) ->
    eval_stmts(AST, Ctx).

-spec eval_expr(pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_expr(Node, Ctx) ->
    eval_node(Node, Ctx).

%% Statement evaluation

-spec eval_stmts([pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_stmts([], Ctx) ->
    {undefined, Ctx};
eval_stmts([Stmt | Rest], Ctx) ->
    set_node_line(Stmt),
    case eval_node(Stmt, Ctx) of
        {{return, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{exit, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{fatal, _, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{break, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{continue, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{goto, Label} = Sig, Ctx1} ->
            case drop_until_label(Rest, Label) of
                {ok, AfterLabel} -> eval_stmts(AfterLabel, Ctx1);
                error -> {Sig, Ctx1}
            end;
        {Val, Ctx1} when Rest =:= [] ->
            case erlang:erase(pinchpi_pending_signal) of
                undefined -> {Val, Ctx1};
                Sig -> {Sig, Ctx1}
            end;
        {Val, Ctx1} ->
            case erlang:erase(pinchpi_pending_signal) of
                undefined ->
                    case pinchpi_object:maybe_destruct(Val, Ctx1) of
                        {{throw, _} = Sig, Ctx2} -> {Sig, Ctx2};
                        Ctx2 -> eval_stmts(Rest, Ctx2)
                    end;
                Sig ->
                    {Sig, Ctx1}
            end
    end.

-spec drop_until_label([pinchpi_struct:struct_map()], binary()) ->
    {ok, [pinchpi_struct:struct_map()]} | error.
drop_until_label([], _Label) ->
    error;
drop_until_label([#{'__struct__' := 'Elixir.PinchPi.AST.LabelStmt', name := L} | Rest], L) ->
    {ok, Rest};
drop_until_label([_ | Rest], Label) ->
    drop_until_label(Rest, Label).

-spec eval_node(
    pinchpi_struct:struct_map() | {resolved_prop, term(), binary()}, pinchpi_context:ctx()
) ->
    {term(), pinchpi_context:ctx()}.
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.InlineHtml', text := Text}, Ctx) ->
    {undefined, pinchpi_context:write_output(Ctx, Text)};
eval_node({resolved_prop, Obj, PropName}, Ctx) ->
    pinchpi_object:get_prop(Obj, PropName, false, Ctx);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.EchoStmt', exprs := Exprs}, Ctx) ->
    eval_echo_list(Exprs, Ctx);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.GotoStmt', label := Label}, Ctx) ->
    {{goto, Label}, Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.LabelStmt'}, Ctx) ->
    {undefined, Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Block', stmts := Stmts}, Ctx) ->
    eval_stmts(Stmts, Ctx);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.ReturnStmt', expr := undefined}, Ctx) ->
    {{return, undefined}, Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.ReturnStmt', expr := Expr} = Node, Ctx) ->
    case erlang:get(pinchpi_in_ref_func) of
        true ->
            eval_return_by_ref(Expr, maps:get(line, Node, current_line()), Ctx);
        _ ->
            case eval_node(Expr, Ctx) of
                {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
                {Val, Ctx1} -> {{return, Val}, Ctx1}
            end
    end;
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.ThrowExpr', expr := Expr} = Node, Ctx) ->
    set_node_line(Node),
    case eval_node(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Val, Ctx1} ->
            erlang:put(pinchpi_last_trace, pinchpi_func:get_call_stack()),
            erlang:put(pinchpi_last_trace_args, pinchpi_func:get_call_args()),
            {{throw, Val}, Ctx1}
    end;
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.TryStmt',
        body := Body,
        catches := Catches,
        finally_body := Fin
    },
    Ctx
) ->
    {Res1, Ctx1} = eval_node(Body, Ctx),
    {Res2, Ctx2} = handle_try_catch(Res1, Catches, Ctx1),
    run_finally(Fin, Res2, Ctx2);
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.IfStmt',
        'cond' := Cond,
        then_branch := Then,
        else_branch := Else
    },
    Ctx
) ->
    {CondVal, Ctx1} = eval_node(Cond, Ctx),
    case to_php_bool(CondVal) of
        true -> eval_node(Then, Ctx1);
        false when Else =/= undefined -> eval_node(Else, Ctx1);
        false -> {undefined, Ctx1}
    end;
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.WhileStmt', 'cond' := Cond, body := Body}, Ctx) ->
    eval_while(Cond, Body, Ctx);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.DoWhileStmt', 'cond' := Cond, body := Body}, Ctx) ->
    eval_do_while(Cond, Body, Ctx);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.SwitchStmt', expr := Expr, cases := Cases}, Ctx) ->
    {Val, Ctx1} = eval_node(Expr, Ctx),
    eval_switch(Val, Cases, Ctx1);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.BreakStmt', level := Lvl}, Ctx) ->
    {{break, Lvl}, Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.ContinueStmt', level := Lvl}, Ctx) ->
    {{continue, Lvl}, Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.NamespaceStmt', name := NS}, Ctx) ->
    {undefined, pinchpi_context:set_current_ns(Ctx, NS)};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef', name := Name} = Def, Ctx) ->
    {undefined, pinchpi_context:register_class(Ctx, Name, Def)};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.TraitDef', name := Name} = Def, Ctx) ->
    {undefined, pinchpi_context:register_class(Ctx, Name, Def)};
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.AssignRef',
        var := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := TargetName},
        expr := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := SourceName}
    },
    Ctx
) ->
    Ctx1 = pinchpi_context:bind_ref(Ctx, TargetName, SourceName),
    {pinchpi_context:get_var(Ctx1, TargetName), Ctx1};
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.AssignRef', var := Target, expr := Expr, line := Line},
    Ctx
) ->
    erlang:put(pinchpi_current_line, Line),
    case check_assign_ref_target(Target, Line, Ctx) of
        {{throw, _} = Sig, CtxErr} ->
            {Sig, CtxErr};
        {ok, Ctx0} ->
            case eval_assign_ref_expr(Expr, Line, Ctx0) of
                {{throw, _} = Sig, Ctx1} ->
                    {Sig, Ctx1};
                {ok, Ref, Ctx1} ->
                    case Target of
                        #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := TargetName} ->
                            Ctx2 = pinchpi_context:set_var(
                                Ctx1, TargetName, {pinchpi_bind_ref, Ref}
                            ),
                            {deref_val(Ref, Ctx2), Ctx2};
                        #{
                            '__struct__' := 'Elixir.PinchPi.AST.PropAccess',
                            target := ObjExpr,
                            prop := Prop
                        } ->
                            {Obj, Ctx2} = eval_node(ObjExpr, Ctx1),
                            {PropName, Ctx3} = resolve_member_name(Prop, Ctx2),
                            pinchpi_object:bind_prop_ref(Obj, PropName, Ref, Ctx3);
                        _ ->
                            assign_target(Target, deref_val(Ref, Ctx1), Ctx1)
                    end;
                {val, Val, Ctx1} ->
                    assign_target(Target, Val, Ctx1)
            end
    end;
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ForStmt',
        init := Init,
        'cond' := Cond,
        step := Step,
        body := Body
    },
    Ctx
) ->
    {_, Ctx1} = eval_stmts(Init, Ctx),
    eval_for(Cond, Step, Body, Ctx1);
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ForeachStmt',
        expr := Expr,
        key := KeyNode,
        value := ValNode,
        by_ref := ByRef,
        body := Body
    } = Node,
    Ctx
) ->
    erlang:put(pinchpi_current_line, maps:get(line, Node, 1)),
    {ArrVal, Ctx1} = eval_node(Expr, Ctx),
    RefTarget =
        case ByRef of
            true -> Expr;
            false -> undefined
        end,
    eval_foreach(ArrVal, KeyNode, ValNode, RefTarget, Body, Ctx1);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.ArrayLit', items := Items}, Ctx) ->
    eval_array_lit(Items, pinchpi_array:new(), Ctx);
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ArrayAccess',
        target := _Target,
        index := undefined,
        line := Line
    },
    Ctx
) ->
    {{fatal, <<"Cannot use [] for reading">>, Line}, Ctx};
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ArrayAccess',
        target := Target,
        index := Idx,
        line := Line
    },
    Ctx
) ->
    {Arr, Ctx1} = eval_node(Target, Ctx),
    {Key, Ctx2} = eval_node(Idx, Ctx1),
    case pinchpi_struct:is_struct(Arr, 'Elixir.PinchPi.Runtime.Array') of
        true ->
            lookup_array_key(Arr, Key, Line, Ctx2);
        false ->
            case pinchpi_struct:is_struct(Arr, 'Elixir.PinchPi.Runtime.Object') of
                true ->
                    Arg = pinchpi_struct:ast(arg, #{
                        value => pinchpi_struct:ast(literal, #{value => Key, kind => raw})
                    }),
                    pinchpi_object:call_method(Arr, <<"offsetGet">>, [Arg], false, Ctx2);
                false when is_binary(Arr) andalso is_binary(Key) ->
                    eval_string_offset(Arr, Key, Line, Ctx2);
                false ->
                    Ctx3 = warn_invalid_index(Arr, Key, Line, Ctx2),
                    {eval_index_get(Arr, Key), Ctx3}
            end
    end;
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', name := Name} = FnDef, Ctx) ->
    {undefined, pinchpi_context:register_func(Ctx, Name, FnDef)};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.ClosureExpr'} = ClosureNode, Ctx) ->
    pinchpi_func:make_closure(ClosureNode, Ctx);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.ArrowFn'} = ArrowNode, Ctx) ->
    {pinchpi_func:make_arrow(ArrowNode, Ctx), Ctx};
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Call', name := Name, args := first_class_callable},
    Ctx
) ->
    {make_fcc(fun(Args) -> pinchpi_struct:ast(call, #{name => Name, args => Args}) end, #{}), Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Call'} = Node, Ctx) ->
    unwrap_ref_return(eval_call_raw(Node, Ctx));
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ClassDef',
        name := Name,
        extends := Ext,
        members := Members,
        is_abstract := IsAbs,
        line := Line
    } = ClassDef,
    Ctx
) ->
    HasAbsMethod = lists:any(
        fun
            (#{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', body := undefined}) -> true;
            (_) -> false
        end,
        Members
    ),
    case (not IsAbs) andalso HasAbsMethod of
        true ->
            Msg =
                <<"Class ", Name/binary,
                    " contains 1 abstract method and must therefore be declared abstract">>,
            {{fatal, Msg, Line}, Ctx};
        false ->
            case expand_traits(Name, Members, Ctx) of
                {{throw, _} = Sig, CtxErr} ->
                    {Sig, CtxErr};
                {ExpandedMembers, Ctx1} ->
                    ClassDef1 = ClassDef#{members := ExpandedMembers},
                    register_checked_class(Name, Ext, ClassDef1, Ctx1)
            end
    end;
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.EnumDef',
        name := Name,
        members := Members,
        line := Line
    } = EnumDef,
    Ctx
) ->
    HasProp = lists:any(
        fun
            (#{'__struct__' := 'Elixir.PinchPi.AST.PropDef'}) -> true;
            (_) -> false
        end,
        Members
    ),
    case HasProp of
        true ->
            {{fatal, <<"Enum ", Name/binary, " cannot include properties">>, Line}, Ctx};
        false ->
            {undefined, pinchpi_context:register_class(Ctx, Name, EnumDef)}
    end;
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.NewExpr',
        class := #{'__struct__' := 'Elixir.PinchPi.AST.ClassDef'} = Def,
        args := Args
    },
    Ctx
) ->
    AnonName =
        <<"class@anonymous_", (integer_to_binary(erlang:unique_integer([positive])))/binary>>,
    Ctx1 = pinchpi_context:register_class(Ctx, <<"\\", AnonName/binary>>, Def#{name := AnonName}),
    pinchpi_object:new_instance(AnonName, Args, Ctx1);
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.NewExpr', class := ClassExpr, args := Args}, Ctx
) when
    is_map(ClassExpr)
->
    {ClsVal, Ctx1} = eval_node(ClassExpr, Ctx),
    ClassName =
        case ClsVal of
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := C} -> C;
            _ -> to_php_string(ClsVal)
        end,
    pinchpi_object:new_instance(ClassName, Args, Ctx1);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.NewExpr', class := ClassName, args := Args}, Ctx) ->
    pinchpi_object:new_instance(ClassName, Args, Ctx);
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.PropAccess',
        target := Target,
        prop := Prop,
        nullsafe := NS
    },
    Ctx
) ->
    case eval_node(Target, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Obj, Ctx1} ->
            {PropName, Ctx2} = resolve_member_name(Prop, Ctx1),
            pinchpi_object:get_prop(Obj, PropName, NS, Ctx2)
    end;
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.MethodCall',
        target := Target,
        method := Method,
        args := first_class_callable
    },
    Ctx
) ->
    {Obj, Ctx1} = eval_node(Target, Ctx),
    TargetVar = pinchpi_struct:ast(variable, #{name => <<"__fcc_obj">>}),
    Closure = make_fcc(
        fun(Args) ->
            pinchpi_struct:ast(method_call, #{target => TargetVar, method => Method, args => Args})
        end,
        #{<<"__fcc_obj">> => Obj}
    ),
    {Closure, Ctx1};
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.MethodCall'} = Node,
    Ctx
) ->
    unwrap_ref_return(eval_call_raw(Node, Ctx));
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.StaticAccess', class := Class, member := Member} = Node,
    Ctx
) when is_map(Member) ->
    set_node_line(Node),
    case eval_node(Member, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {Val, Ctx1} -> pinchpi_object:static_access(Class, to_php_string(Val), Ctx1)
    end;
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.StaticAccess', class := Class, member := Member} = Node,
    Ctx
) ->
    set_node_line(Node),
    pinchpi_object:static_access(Class, Member, Ctx);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.InterpString', parts := Parts}, Ctx) ->
    {RevBins, Ctx1} = lists:foldl(
        fun(Part, {Acc, CurCtx}) ->
            {Val, NextCtx} = eval_node(Part, CurCtx),
            {[to_php_string(Val) | Acc], NextCtx}
        end,
        {[], Ctx},
        Parts
    ),
    {iolist_to_binary(lists:reverse(RevBins)), Ctx1};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.MatchExpr', subject := Subj, arms := Arms}, Ctx) ->
    {SubjVal, Ctx1} = eval_node(Subj, Ctx),
    eval_match_arms(SubjVal, Arms, Ctx1);
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.StaticCall',
        class := Class,
        method := Method,
        args := first_class_callable
    },
    Ctx
) ->
    Closure = make_fcc(
        fun(Args) ->
            pinchpi_struct:ast(static_call, #{class => Class, method => Method, args => Args})
        end,
        #{}
    ),
    {Closure, Ctx};
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.StaticCall'} = Node,
    Ctx
) ->
    unwrap_ref_return(eval_call_raw(Node, Ctx));
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.GlobalStmt',
        vars := [{static, _, _} | _] = Vars,
        line := Line
    },
    Ctx
) ->
    Scope =
        case erlang:get(pinchpi_call_stack) of
            [{<<"eval">>, _}, {Caller, _} | _] -> {eval, Caller};
            [{<<"eval">>, _} | _] -> {eval, global};
            [{Fn, _} | _] -> Fn;
            _ -> global
        end,
    Ctx1 = lists:foldl(
        fun({static, Name, DefaultExpr}, Acc) ->
            Key = {pinchpi_static, Scope, Name, Line},
            case erlang:get(Key) of
                undefined ->
                    {InitVal, Acc1} =
                        case DefaultExpr of
                            undefined -> {undefined, Acc};
                            _ -> eval_node(DefaultExpr, Acc)
                        end,
                    Ref = pinchpi_context:alloc_heap(Acc1, InitVal),
                    erlang:put(Key, Ref),
                    pinchpi_context:set_var(Acc1, Name, {pinchpi_bind_ref, Ref});
                Ref ->
                    pinchpi_context:set_var(Acc, Name, {pinchpi_bind_ref, Ref})
            end
        end,
        Ctx,
        Vars
    ),
    {undefined, Ctx1};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.GlobalStmt', vars := Vars}, Ctx) ->
    Ctx1 = lists:foldl(
        fun
            ({var_var, Inner}, Acc) ->
                {NameVal, Acc1} = eval_node(Inner, Acc),
                pinchpi_context:bind_global(Acc1, to_php_string(NameVal));
            (V, Acc) ->
                pinchpi_context:bind_global(Acc, V)
        end,
        Ctx,
        Vars
    ),
    {undefined, Ctx1};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.UnsetStmt', vars := Vars}, Ctx) ->
    Res = lists:foldl(
        fun
            (_, {{throw, _}, _} = Err) ->
                Err;
            (#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := N}, Acc) when is_binary(N) ->
                Old = pinchpi_context:get_var(Acc, N),
                Acc1 = pinchpi_context:unset_var(Acc, N),
                pinchpi_object:maybe_destruct(Old, Acc1);
            (#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := NExpr}, Acc) ->
                {NVal, Acc1} = eval_node(NExpr, Acc),
                pinchpi_context:unset_var(Acc1, to_php_string(NVal));
            (
                #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := Idx},
                Acc
            ) ->
                unset_array_access(Target, Idx, Acc);
            (
                #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', target := Target, prop := Prop},
                Acc
            ) ->
                unset_prop_access(Target, Prop, Acc);
            (_, Acc) ->
                Acc
        end,
        Ctx,
        Vars
    ),
    case Res of
        {{throw, _} = Sig, CtxErr} -> {Sig, CtxErr};
        Ctx1 -> {undefined, Ctx1}
    end;
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ConstDef',
        name := <<"__pinchpi_strict_types__">>,
        value := ValExpr
    },
    Ctx
) ->
    {Val, Ctx1} = eval_node(ValExpr, Ctx),
    erlang:put(pinchpi_strict_types, Val),
    {undefined, Ctx1};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.ConstDef', name := Name, value := ValExpr}, Ctx) ->
    {Val, Ctx1} = eval_node(ValExpr, Ctx),
    {undefined, pinchpi_context:define_const(Ctx1, Name, Val)};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.CastExpr', type := array, expr := Expr}, Ctx) ->
    {Val, Ctx1} = eval_node(Expr, Ctx),
    case Val of
        #{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} ->
            {pinchpi_object:object_to_php_array(Val, Ctx1), Ctx1};
        _ ->
            {eval_cast(array, Val), Ctx1}
    end;
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.CastExpr', type := string, expr := Expr}, Ctx) ->
    case eval_node(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {Val, Ctx1} -> to_php_string_ctx(Val, Ctx1)
    end;
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.CastExpr', type := object, expr := Expr}, Ctx) ->
    case eval_node(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {Val, Ctx1} -> {cast_to_object(Val, Ctx1), Ctx1}
    end;
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.CastExpr', type := Type, expr := Expr}, Ctx) ->
    {Val, Ctx1} = eval_node(Expr, Ctx),
    {eval_cast(Type, Val), Ctx1};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.IssetExpr', exprs := Exprs}, Ctx) ->
    {AllSet, Ctx1} = lists:foldl(
        fun
            (_, {{throw, _}, _} = Err) ->
                Err;
            (_, {false, AccCtx}) ->
                {false, AccCtx};
            (#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := N}, {true, AccCtx}) ->
                {pinchpi_context:get_var(AccCtx, N) =/= undefined, AccCtx};
            (
                #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := Idx},
                {true, AccCtx}
            ) ->
                isset_array_access(Target, Idx, AccCtx);
            (
                #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', target := Target, prop := Prop},
                {true, AccCtx}
            ) ->
                {Obj, Acc1} = eval_quiet(Target, AccCtx),
                {PropName, Acc2} = resolve_member_name(Prop, Acc1),
                pinchpi_object:isset_prop(Obj, PropName, Acc2);
            (E, {true, AccCtx}) ->
                case eval_quiet(E, AccCtx) of
                    {{throw, _}, NextCtx} -> {false, NextCtx};
                    {V, NextCtx} -> {V =/= undefined, NextCtx}
                end
        end,
        {true, Ctx},
        Exprs
    ),
    {AllSet, Ctx1};
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.EmptyExpr',
        expr := #{
            '__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := Idx
        } = Expr
    },
    Ctx
) ->
    case isset_array_access(Target, Idx, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {false, Ctx1} ->
            {true, Ctx1};
        {true, Ctx1} ->
            {Val, Ctx2} = with_quiet(fun() -> eval_node(Expr, Ctx1) end),
            {not to_php_bool(Val), Ctx2}
    end;
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.EmptyExpr', expr := Expr}, Ctx) ->
    {Val, Ctx1} = eval_quiet(Expr, Ctx),
    {not to_php_bool(Val), Ctx1};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := const, value := Name}, Ctx) ->
    case pinchpi_context:get_const(Ctx, Name) of
        {ok, Val} ->
            {Val, Ctx};
        error ->
            Msg = <<"Undefined constant \"", Name/binary, "\"">>,
            throw_php_error(<<"Error">>, Msg, Ctx)
    end;
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := null}, Ctx) ->
    {undefined, Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := class_c}, Ctx) ->
    Cls =
        case pinchpi_context:get_current_class(Ctx) of
            C when is_binary(C) -> C;
            _ -> <<>>
        end,
    {Cls, Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := func_c}, Ctx) ->
    Raw = current_method_or_fn(),
    FnName =
        case binary:split(Raw, <<"::">>) of
            [_, Method] -> Method;
            _ -> Raw
        end,
    {FnName, Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := method_c}, Ctx) ->
    {current_method_or_fn(), Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := file_c}, Ctx) ->
    {current_file(), Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := dir_c}, Ctx) ->
    Dir =
        case current_file() of
            <<"/eval">> -> <<"/">>;
            F -> filename:dirname(F)
        end,
    {Dir, Ctx};
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.Literal',
        kind := raw,
        value := #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref
    },
    Ctx
) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, Val} -> {Val, Ctx};
        error -> {undefined, Ctx}
    end;
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', value := Val}, Ctx) when
    is_integer(Val) andalso Val > 9223372036854775807
->
    {int_to_php_float(Val), Ctx};
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', value := Val}, Ctx) ->
    {Val, Ctx};
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := NameExpr, line := Line}, Ctx
) when
    is_map(NameExpr)
->
    {NameVal, Ctx0} = eval_node(NameExpr, Ctx),
    lookup_var(to_php_string(NameVal), Line, Ctx0);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name, line := Line}, Ctx) ->
    lookup_var(Name, Line, Ctx);
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.Assign',
        var :=
            #{
                '__struct__' := 'Elixir.PinchPi.AST.ArrayAccess',
                target := ArrTarget,
                index := IdxExpr
            } = Target,
        expr := #{
            '__struct__' := 'Elixir.PinchPi.AST.BinaryOp',
            op := Op,
            left := Target,
            right := Right
        }
    },
    Ctx
) ->
    eval_compound_array_assign(ArrTarget, IdxExpr, Target, Op, Right, Ctx);
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Assign', var := Target, expr := Expr},
    Ctx
) ->
    case resolve_assign_target(Target, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {ResTarget, Ctx1} ->
            case eval_node(Expr, Ctx1) of
                {{throw, _} = Sig, Ctx2} -> {Sig, Ctx2};
                {Val, Ctx2} -> assign_target(ResTarget, Val, Ctx2)
            end
    end;
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.Ternary',
        'cond' := Cond,
        then_expr := Then,
        else_expr := Else
    },
    Ctx
) ->
    case eval_node(Cond, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{exit, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{fatal, _, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {CondVal, Ctx1} ->
            case to_php_bool(CondVal) of
                true -> eval_node(Then, Ctx1);
                false -> eval_node(Else, Ctx1)
            end
    end;
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := '??', left := L, right := R}, Ctx
) ->
    {LVal, Ctx1} = eval_quiet(L, Ctx),
    case LVal of
        undefined -> eval_node(R, Ctx1);
        _ -> {LVal, Ctx1}
    end;
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := instanceof, left := L, right := Class},
    Ctx
) ->
    {Val, Ctx1} = eval_node(L, Ctx),
    {ClsName, Ctx2} =
        case is_map(Class) of
            true ->
                {CVal, NextC} = eval_node(Class, Ctx1),
                case CVal of
                    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := CN} ->
                        {CN, NextC};
                    _ ->
                        {to_php_string(CVal), NextC}
                end;
            false ->
                {Class, Ctx1}
        end,
    {pinchpi_object:instance_of(Val, ClsName, Ctx2), Ctx2};
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := yield_kv, left := KExpr, right := VExpr},
    Ctx
) ->
    {K, Ctx1} = eval_node(KExpr, Ctx),
    {V, Ctx2} = eval_node(VExpr, Ctx1),
    case erlang:get(pinchpi_gen_parent) of
        undefined ->
            record_yield({kv, K, V}),
            {V, Ctx2};
        _ ->
            pinchpi_generator:suspend_yield(K, V, Ctx2)
    end;
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.BinaryOp',
        op := include,
        left := #{value := Kind},
        right := PathExpr
    } = Node,
    Ctx
) ->
    set_node_line(Node),
    {PathVal, Ctx1} = eval_node(PathExpr, Ctx),
    RawPath = to_php_string(PathVal),
    eval_include(Kind, RawPath, Ctx1);
eval_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.BinaryOp',
        op := '%',
        left := L,
        right := R,
        line := Line
    },
    Ctx
) ->
    {LVal, Ctx1} = eval_node(L, Ctx),
    {RVal, Ctx2} = eval_node(R, Ctx1),
    case is_bad_arith_operand(LVal) orelse is_bad_arith_operand(RVal) of
        true -> unsupported_binop_error('%', LVal, RVal, Ctx2);
        false -> eval_mod_op(LVal, RVal, Line, Ctx2)
    end;
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := '.', left := L, right := R}, Ctx
) ->
    case eval_node(L, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{exit, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{fatal, _, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {LVal, Ctx1} ->
            case eval_node(R, Ctx1) of
                {{throw, _} = Sig, Ctx2} ->
                    {Sig, Ctx2};
                {RVal, Ctx2} ->
                    concat_php_values(LVal, RVal, Ctx2)
            end
    end;
eval_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := Op, left := L, right := R}, Ctx
) when
    Op =:= '&&' orelse Op =:= 'and' orelse Op =:= '||' orelse Op =:= 'or'
->
    eval_short_circuit(Op, L, R, Ctx);
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := Op, left := L, right := R}, Ctx) ->
    case eval_node(L, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{exit, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{fatal, _, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {LVal, Ctx1} ->
            case eval_node(R, Ctx1) of
                {{throw, _} = Sig, Ctx2} ->
                    {Sig, Ctx2};
                {RVal, Ctx2} ->
                    eval_binop_checked(Op, LVal, RVal, Ctx2)
            end
    end;
eval_node(#{'__struct__' := 'Elixir.PinchPi.AST.UnaryOp', op := Op, expr := Expr}, Ctx) ->
    eval_unary(Op, Expr, Ctx).

resolve_member_name(Name, Ctx) when is_binary(Name) ->
    {Name, Ctx};
resolve_member_name(Expr, Ctx) ->
    {Val, Ctx1} = eval_node(Expr, Ctx),
    {to_php_string(Val), Ctx1}.

eval_opt_idx(undefined, Ctx) -> {undefined, Ctx};
eval_opt_idx(Expr, Ctx) -> eval_node(Expr, Ctx).

expand_traits(ClassName, Members, Ctx) ->
    expand_traits(ClassName, Members, [], Ctx).

expand_traits(_ClassName, [], Acc, Ctx) ->
    {lists:reverse(Acc), Ctx};
expand_traits(
    ClassName,
    [#{'__struct__' := 'Elixir.PinchPi.AST.TraitUse', traits := Traits} | Rest],
    Acc,
    Ctx
) ->
    case collect_trait_members(ClassName, Traits, [], Ctx) of
        {{throw, _} = Sig, CtxErr} ->
            {Sig, CtxErr};
        {TMembers, Ctx1} ->
            expand_traits(ClassName, Rest, lists:reverse(TMembers) ++ Acc, Ctx1)
    end;
expand_traits(ClassName, [M | Rest], Acc, Ctx) ->
    expand_traits(ClassName, Rest, [M | Acc], Ctx).

collect_trait_members(_ClassName, [], Acc, Ctx) ->
    {lists:reverse(Acc), Ctx};
collect_trait_members(ClassName, [T | Rest], Acc, Ctx) ->
    case pinchpi_context:get_class(Ctx, T) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.AST.TraitDef', members := TMembers}} ->
            collect_trait_members(ClassName, Rest, lists:reverse(TMembers) ++ Acc, Ctx);
        _ ->
            Msg = <<"Class ", ClassName/binary, " cannot use ", T/binary, " - it is not a trait">>,
            throw_php_error(<<"Error">>, Msg, Ctx)
    end.

register_checked_class(Name, Parent, ClassDef, Ctx0) when is_binary(Parent) ->
    case autoload_implements(Name, maps:get(implements, ClassDef, []), Ctx0) of
        {{throw, _} = Sig, CtxErr} ->
            {Sig, CtxErr};
        {fatal, _, _} = Fatal ->
            {Fatal, Ctx0};
        {ok, Ctx1} ->
            {_, Ctx2} = pinchpi_object:try_autoload(Parent, Ctx1),
            case pinchpi_context:get_class(Ctx2, Parent) of
                error ->
                    throw_php_error(
                        <<"Error">>, <<"Class \"", Parent/binary, "\" not found">>, Ctx2
                    );
                {ok, #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef'}} ->
                    Msg = <<"Class ", Name/binary, " cannot extend interface ", Parent/binary>>,
                    {{fatal, Msg, current_line()}, Ctx2};
                {ok, #{is_final := true}} ->
                    Msg = <<"Class ", Name/binary, " cannot extend final class ", Parent/binary>>,
                    {{fatal, Msg, current_line()}, Ctx2};
                {ok, _} ->
                    finish_class_reg(Name, ClassDef, Ctx2)
            end
    end;
register_checked_class(Name, _Ext, ClassDef, Ctx0) ->
    case autoload_implements(Name, maps:get(implements, ClassDef, []), Ctx0) of
        {{throw, _} = Sig, CtxErr} ->
            {Sig, CtxErr};
        {fatal, _, _} = Fatal ->
            {Fatal, Ctx0};
        {ok, Ctx1} ->
            finish_class_reg(Name, ClassDef, Ctx1)
    end.

finish_class_reg(Name, ClassDef, Ctx) ->
    case pinchpi_object:validate_class_inheritance(Name, ClassDef, Ctx) of
        ok ->
            Ctx1 = warn_magic_method_visibility(Name, ClassDef, Ctx),
            Ctx2 = pinchpi_context:register_class(Ctx1, Name, ClassDef),
            Ctx3 = warn_serializable_deprecated(Name, ClassDef, Ctx2),
            {undefined, Ctx3};
        {fatal, _, _} = Fatal ->
            {Fatal, Ctx}
    end.

warn_serializable_deprecated(Name, ClassDef, Ctx) ->
    case pinchpi_object:is_subclass_or_impl(Name, <<"Serializable">>, Ctx) of
        true ->
            HasSer = pinchpi_object:find_method(Name, <<"__serialize">>, Ctx) =/= error,
            HasUnser = pinchpi_object:find_method(Name, <<"__unserialize">>, Ctx) =/= error,
            case HasSer andalso HasUnser of
                true ->
                    Ctx;
                false ->
                    L = maps:get(line, ClassDef, 1),
                    Msg =
                        <<Name/binary,
                            " implements the Serializable interface, which is deprecated. "
                            "Implement __serialize() and __unserialize() instead "
                            "(or in addition, if support for old PHP versions is necessary)">>,
                    emit_php_error(8192, Msg, L, Ctx)
            end;
        false ->
            Ctx
    end.

warn_magic_method_visibility(Cls, #{members := Members}, Ctx) ->
    lists:foldl(
        fun
            (
                #{
                    '__struct__' := 'Elixir.PinchPi.AST.FunctionDef',
                    name := MName,
                    visibility := Vis,
                    line := L
                } = M,
                Acc
            ) ->
                Acc1 =
                    case Vis =/= public andalso is_public_magic_method(string:lowercase(MName)) of
                        true ->
                            Msg =
                                <<"The magic method ", Cls/binary, "::", MName/binary,
                                    "() must have public visibility">>,
                            emit_php_error(2, Msg, L, Acc);
                        false ->
                            Acc
                    end,
                IsFinalPriv =
                    maps:get(is_final, M, false) andalso Vis =:= private andalso
                        string:lowercase(MName) =/= <<"__construct">>,
                case IsFinalPriv of
                    true ->
                        FMsg =
                            <<"Private methods cannot be final as they are never ",
                                "overridden by other classes">>,
                        emit_php_error(2, FMsg, L, Acc1);
                    false ->
                        Acc1
                end;
            (_, Acc) ->
                Acc
        end,
        Ctx,
        Members
    );
warn_magic_method_visibility(_Cls, _, Ctx) ->
    Ctx.

is_public_magic_method(<<"__call">>) -> true;
is_public_magic_method(<<"__callstatic">>) -> true;
is_public_magic_method(<<"__get">>) -> true;
is_public_magic_method(<<"__set">>) -> true;
is_public_magic_method(<<"__isset">>) -> true;
is_public_magic_method(<<"__unset">>) -> true;
is_public_magic_method(<<"__tostring">>) -> true;
is_public_magic_method(<<"__invoke">>) -> true;
is_public_magic_method(<<"__debuginfo">>) -> true;
is_public_magic_method(<<"__set_state">>) -> true;
is_public_magic_method(<<"__serialize">>) -> true;
is_public_magic_method(<<"__unserialize">>) -> true;
is_public_magic_method(_) -> false.

autoload_implements(Name, [Iface | Rest], Ctx) ->
    {_, Next} = pinchpi_object:try_autoload(Iface, Ctx),
    case pinchpi_context:get_class(Next, Iface) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef'}} ->
            autoload_implements(Name, Rest, Next);
        {ok, _} ->
            Msg = <<Name/binary, " cannot implement ", Iface/binary, " - it is not an interface">>,
            {fatal, Msg, current_line()};
        error ->
            case is_builtin_interface(string:lowercase(Iface)) of
                true ->
                    autoload_implements(Name, Rest, Next);
                false ->
                    throw_php_error(
                        <<"Error">>, <<"Interface \"", Iface/binary, "\" not found">>, Next
                    )
            end
    end;
autoload_implements(_Name, _, Ctx) ->
    {ok, Ctx}.

is_builtin_interface(<<"arrayaccess">>) -> true;
is_builtin_interface(<<"iterator">>) -> true;
is_builtin_interface(<<"iteratoraggregate">>) -> true;
is_builtin_interface(<<"traversable">>) -> true;
is_builtin_interface(<<"countable">>) -> true;
is_builtin_interface(<<"serializable">>) -> true;
is_builtin_interface(<<"stringable">>) -> true;
is_builtin_interface(<<"throwable">>) -> true;
is_builtin_interface(<<"jsonserializable">>) -> true;
is_builtin_interface(<<"reflector">>) -> true;
is_builtin_interface(<<"seekableiterator">>) -> true;
is_builtin_interface(<<"outeriterator">>) -> true;
is_builtin_interface(<<"recursiveiterator">>) -> true;
is_builtin_interface(<<"splobserver">>) -> true;
is_builtin_interface(<<"splsubject">>) -> true;
is_builtin_interface(<<"backedenum">>) -> true;
is_builtin_interface(<<"unitenum">>) -> true;
is_builtin_interface(_) -> false.

unset_prop_access(Target, Prop, Ctx) ->
    {Obj, Ctx1} = eval_quiet(Target, Ctx),
    {PropName, Ctx2} = resolve_member_name(Prop, Ctx1),
    case Obj of
        #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls, properties := Props} ->
            case pinchpi_object:check_instance_prop_access(Cls, PropName, Ctx2) of
                {error_vis, VisStr, Owner} ->
                    case pinchpi_object:find_method(Cls, <<"__unset">>, Ctx2) of
                        {ok, _} ->
                            {_, Ctx3} = pinchpi_object:call_method(
                                Obj,
                                <<"__unset">>,
                                [
                                    pinchpi_struct:ast(arg, #{
                                        value => pinchpi_struct:ast(literal, #{
                                            value => PropName, kind => string
                                        })
                                    })
                                ],
                                false,
                                Ctx2
                            ),
                            Ctx3;
                        error ->
                            throw_php_error(
                                <<"Error">>,
                                <<"Cannot access ", VisStr/binary, " property ", Owner/binary,
                                    "::$", PropName/binary>>,
                                Ctx2
                            )
                    end;
                {ok, Ctx3} ->
                    update_obj_prop_map(
                        Props,
                        PropName,
                        fun(Map, ActualKey) -> {ok, maps:remove(ActualKey, Map)} end,
                        Ctx3
                    )
            end;
        _ ->
            Ctx2
    end.

unset_array_access(Target, Idx, Ctx) ->
    {Container, Ctx1} = eval_quiet(Target, Ctx),
    {Key, Ctx2} = eval_node(Idx, Ctx1),
    case pinchpi_struct:is_struct(Container, 'Elixir.PinchPi.Runtime.Object') of
        true ->
            Arg = pinchpi_struct:ast(arg, #{
                value => pinchpi_struct:ast(literal, #{value => Key, kind => raw})
            }),
            case pinchpi_object:call_method(Container, <<"offsetUnset">>, [Arg], false, Ctx2) of
                {{throw, _} = Sig, Ctx3} -> {Sig, Ctx3};
                {_, Ctx3} -> Ctx3
            end;
        false ->
            case pinchpi_struct:is_struct(Container, 'Elixir.PinchPi.Runtime.Array') of
                true ->
                    Arr1 = pinchpi_array:delete(Container, Key),
                    {_, Ctx3} = assign_target(Target, Arr1, Ctx2),
                    Ctx3;
                false ->
                    Ctx2
            end
    end.

isset_array_access(Target, Idx, Ctx) ->
    {Container, Ctx1} = eval_quiet(Target, Ctx),
    {Key, Ctx2} = eval_node(Idx, Ctx1),
    case pinchpi_struct:is_struct(Container, 'Elixir.PinchPi.Runtime.Object') of
        true ->
            Arg = pinchpi_struct:ast(arg, #{
                value => pinchpi_struct:ast(literal, #{value => Key, kind => raw})
            }),
            case pinchpi_object:call_method(Container, <<"offsetExists">>, [Arg], false, Ctx2) of
                {{throw, _} = Sig, Ctx3} -> {Sig, Ctx3};
                {Res, Ctx3} -> {to_php_bool(Res), Ctx3}
            end;
        false ->
            case pinchpi_struct:is_struct(Container, 'Elixir.PinchPi.Runtime.Array') of
                true ->
                    Ctx3 =
                        case Key of
                            undefined -> warn_null_offset(current_line(), Ctx2);
                            _ -> Ctx2
                        end,
                    case pinchpi_array:find(Container, Key) of
                        {ok, V} -> {V =/= undefined, Ctx3};
                        error -> {false, Ctx3}
                    end;
                false when is_binary(Container) ->
                    {isset_string_offset(Container, Key), Ctx2};
                false ->
                    {false, Ctx2}
            end
    end.

%% Loops & try/catch

-spec eval_while(pinchpi_struct:struct_map(), pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_while(Cond, Body, Ctx) ->
    {CondVal, Ctx1} = eval_node(Cond, Ctx),
    case to_php_bool(CondVal) of
        true ->
            case eval_node(Body, Ctx1) of
                {{return, _} = Sig, Ctx2} ->
                    {Sig, Ctx2};
                {{throw, _} = Sig, Ctx2} ->
                    {Sig, Ctx2};
                {{fatal, _, _} = Sig, Ctx2} ->
                    {Sig, Ctx2};
                {{break, 1}, Ctx2} ->
                    {undefined, Ctx2};
                {{break, L}, Ctx2} ->
                    {{break, L - 1}, Ctx2};
                {{continue, 1}, Ctx2} ->
                    eval_while_next(Cond, Body, Ctx2);
                {{continue, L}, Ctx2} ->
                    {{continue, L - 1}, Ctx2};
                {_, Ctx2} ->
                    eval_while_next(Cond, Body, Ctx2)
            end;
        false ->
            {undefined, Ctx1}
    end.

eval_while_next(Cond, Body, Ctx) ->
    case check_memory_limit(Ctx) of
        ok -> eval_while(Cond, Body, Ctx);
        {oom, Msg} -> {{fatal, Msg, current_line()}, Ctx}
    end.

check_memory_limit(Ctx) ->
    case check_time_limit() of
        {oom, _} = TimeErr ->
            TimeErr;
        ok ->
            do_check_memory_limit(Ctx)
    end.

check_time_limit() ->
    case erlang:get(pinchpi_time_limit) of
        {Secs, StartMs} when is_integer(Secs), Secs > 0 ->
            case erlang:monotonic_time(millisecond) - StartMs >= Secs * 1000 of
                true ->
                    S = integer_to_binary(Secs),
                    {oom, <<"Maximum execution time of ", S/binary, " second exceeded">>};
                false ->
                    ok
            end;
        _ ->
            ok
    end.

do_check_memory_limit(Ctx) ->
    case erlang:get(pinchpi_memory_limit) of
        {Limit, BaseMem} when is_integer(Limit), Limit > 0 ->
            {memory, ProcMem} = erlang:process_info(self(), memory),
            OutBytes = byte_size(pinchpi_context:get_output(Ctx)),
            Used = max(0, ProcMem - BaseMem) + OutBytes,
            case Used > Limit of
                true ->
                    Msg = iolist_to_binary(
                        io_lib:format(
                            "Allowed memory size of ~p bytes exhausted "
                            "(tried to allocate ~p bytes)",
                            [Limit, Used]
                        )
                    ),
                    {oom, Msg};
                false ->
                    ok
            end;
        _ ->
            ok
    end.

-spec eval_do_while(
    pinchpi_struct:struct_map(), pinchpi_struct:struct_map(), pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
eval_do_while(Cond, Body, Ctx) ->
    case eval_node(Body, Ctx) of
        {{return, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{exit, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{fatal, _, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{break, 1}, Ctx1} ->
            {undefined, Ctx1};
        {{break, L}, Ctx1} ->
            {{break, L - 1}, Ctx1};
        {{continue, L}, Ctx1} when L > 1 ->
            {{continue, L - 1}, Ctx1};
        {_, Ctx1} ->
            {CondVal, Ctx2} = eval_node(Cond, Ctx1),
            case to_php_bool(CondVal) of
                true -> eval_do_while(Cond, Body, Ctx2);
                false -> {undefined, Ctx2}
            end
    end.

-spec eval_switch(term(), [pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_switch(Val, Cases, Ctx) ->
    {MatchedIdx, Ctx1} = find_switch_case(Val, Cases, 1, undefined, Ctx),
    case MatchedIdx of
        none ->
            {undefined, Ctx1};
        Idx ->
            Remaining = lists:nthtail(Idx - 1, Cases),
            run_switch_fallthrough(Remaining, Ctx1)
    end.

-spec find_switch_case(
    term(),
    [pinchpi_struct:struct_map()],
    pos_integer(),
    pos_integer() | undefined,
    pinchpi_context:ctx()
) -> {pos_integer() | none, pinchpi_context:ctx()}.
find_switch_case(_Val, [], _Idx, undefined, Ctx) ->
    {none, Ctx};
find_switch_case(_Val, [], _Idx, DefIdx, Ctx) when is_integer(DefIdx) ->
    {DefIdx, Ctx};
find_switch_case(Val, [#{'cond' := undefined} | Rest], Idx, _DefIdx, Ctx) ->
    find_switch_case(Val, Rest, Idx + 1, Idx, Ctx);
find_switch_case(Val, [#{'cond' := CondExpr} | Rest], Idx, DefIdx, Ctx) ->
    {CondVal, Ctx1} = eval_node(CondExpr, Ctx),
    case loose_eq(Val, CondVal) of
        true -> {Idx, Ctx1};
        false -> find_switch_case(Val, Rest, Idx + 1, DefIdx, Ctx1)
    end.

-spec run_switch_fallthrough([pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
run_switch_fallthrough([], Ctx) ->
    {undefined, Ctx};
run_switch_fallthrough([#{stmts := Stmts} | Rest], Ctx) ->
    case eval_stmts(Stmts, Ctx) of
        {{break, 1}, Ctx1} -> {undefined, Ctx1};
        {{continue, 1}, Ctx1} -> {undefined, Ctx1};
        {{break, L}, Ctx1} -> {{break, L - 1}, Ctx1};
        {{continue, L}, Ctx1} -> {{continue, L - 1}, Ctx1};
        {{return, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {_, Ctx1} -> run_switch_fallthrough(Rest, Ctx1)
    end.

-spec eval_for(
    [pinchpi_struct:struct_map()],
    [pinchpi_struct:struct_map()],
    pinchpi_struct:struct_map(),
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
eval_for(Conds, Step, Body, Ctx) ->
    {CondVal, Ctx1} = eval_for_cond(Conds, Ctx),
    case to_php_bool(CondVal) of
        true ->
            case eval_node(Body, Ctx1) of
                {{return, _} = Sig, Ctx2} ->
                    {Sig, Ctx2};
                {{throw, _} = Sig, Ctx2} ->
                    {Sig, Ctx2};
                {{fatal, _, _} = Sig, Ctx2} ->
                    {Sig, Ctx2};
                {{break, 1}, Ctx2} ->
                    {undefined, Ctx2};
                {{break, L}, Ctx2} ->
                    {{break, L - 1}, Ctx2};
                {{continue, 1}, Ctx2} ->
                    {_, Ctx3} = eval_stmts(Step, Ctx2),
                    eval_for_next(Conds, Step, Body, Ctx3);
                {{continue, L}, Ctx2} ->
                    {{continue, L - 1}, Ctx2};
                {_, Ctx2} ->
                    {_, Ctx3} = eval_stmts(Step, Ctx2),
                    eval_for_next(Conds, Step, Body, Ctx3)
            end;
        false ->
            {undefined, Ctx1}
    end.

eval_for_next(Conds, Step, Body, Ctx) ->
    case check_memory_limit(Ctx) of
        ok -> eval_for(Conds, Step, Body, Ctx);
        {oom, Msg} -> {{fatal, Msg, current_line()}, Ctx}
    end.

-spec eval_for_cond([pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_for_cond([], Ctx) -> {true, Ctx};
eval_for_cond(Conds, Ctx) -> eval_stmts(Conds, Ctx).

-spec eval_foreach(
    pinchpi_array:php_array(),
    pinchpi_struct:struct_map() | undefined,
    pinchpi_struct:struct_map(),
    pinchpi_struct:struct_map() | undefined,
    pinchpi_struct:struct_map(),
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
eval_foreach(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := <<"Generator">>} = Gen,
    KeyNode,
    ValNode,
    RefTarget,
    Body,
    Ctx
) ->
    {_, Ctx1} = pinchpi_generator:call_method(Gen, <<"rewind">>, [], Ctx),
    eval_foreach_gen(Gen, KeyNode, ValNode, RefTarget, Body, Ctx1);
eval_foreach(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := <<"InfiniteIterator">>},
    _KeyNode,
    _ValNode,
    _RefTarget,
    _Body,
    Ctx
) ->
    eval_foreach_infinite(Ctx);
eval_foreach(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} = Obj,
    KeyNode,
    ValNode,
    RefTarget,
    Body,
    Ctx
) when Cls =:= <<"ArrayIterator">> orelse Cls =:= <<"ArrayObject">> ->
    Pairs = pinchpi_spl:to_pairs(Obj, Ctx),
    eval_foreach_pairs(Pairs, KeyNode, ValNode, RefTarget, Body, Ctx);
eval_foreach(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls, properties := Props} = Obj,
    KeyNode,
    ValNode,
    RefTarget,
    Body,
    Ctx
) ->
    IsAgg = pinchpi_object:instance_of(Obj, <<"IteratorAggregate">>, Ctx),
    IsIter = pinchpi_object:instance_of(Obj, <<"Iterator">>, Ctx),
    case (IsAgg orelse IsIter) andalso RefTarget =/= undefined of
        true ->
            throw_php_error(
                <<"Error">>, <<"An iterator cannot be used with foreach by reference">>, Ctx
            );
        false when IsAgg ->
            eval_foreach_agg(Obj, Cls, KeyNode, ValNode, RefTarget, Body, Ctx);
        false when IsIter ->
            call_obj_noargs_then(Obj, <<"rewind">>, Ctx, fun(Ctx1) ->
                eval_foreach_iter(Obj, KeyNode, ValNode, RefTarget, Body, Ctx1)
            end);
        false ->
            eval_foreach_obj_props(Cls, Props, KeyNode, ValNode, RefTarget, Body, Ctx)
    end;
eval_foreach(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr,
    KeyNode,
    ValNode,
    undefined,
    Body,
    Ctx
) ->
    Pairs = pinchpi_array:to_list(Arr),
    eval_foreach_pairs(Pairs, KeyNode, ValNode, undefined, Body, Ctx);
eval_foreach(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'},
    KeyNode,
    ValNode,
    RefTarget,
    Body,
    Ctx
) ->
    eval_foreach_arr_ref(RefTarget, KeyNode, ValNode, Body, Ctx);
eval_foreach(Other, _KeyNode, _ValNode, _RefTarget, _Body, Ctx) ->
    Type = php_type_name(Other),
    Msg = <<"foreach() argument must be of type array|object, ", Type/binary, " given">>,
    Line = current_line(),
    {undefined, emit_php_error(2, Msg, Line, Ctx)}.

eval_foreach_agg(Obj, Cls, KeyNode, ValNode, RefTarget, Body, Ctx) ->
    ForeachLine = current_line(),
    case pinchpi_object:call_method(Obj, <<"getIterator">>, [], false, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {IterObj, Ctx1} ->
            erlang:put(pinchpi_current_line, ForeachLine),
            case
                pinchpi_object:instance_of(
                    IterObj, <<"Traversable">>, Ctx1
                ) orelse
                    pinchpi_object:instance_of(IterObj, <<"Iterator">>, Ctx1) orelse
                    pinchpi_object:instance_of(IterObj, <<"IteratorAggregate">>, Ctx1)
            of
                true ->
                    case eval_foreach(IterObj, KeyNode, ValNode, RefTarget, Body, Ctx1) of
                        {{throw, _} = Sig, Ctx2} ->
                            {Sig, pinchpi_object:maybe_destruct(IterObj, Ctx2)};
                        {Res, Ctx2} ->
                            destruct_with_result(Res, IterObj, Ctx2)
                    end;
                false ->
                    Msg =
                        <<"Objects returned by ", Cls/binary,
                            "::getIterator() must be traversable or implement interface Iterator">>,
                    throw_php_error(<<"Exception">>, Msg, Ctx1)
            end
    end.

destruct_with_result(Res, Obj, Ctx) ->
    case pinchpi_object:maybe_destruct(Obj, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        Ctx1 -> {Res, Ctx1}
    end.

eval_foreach_iter(Obj, KeyNode, ValNode, RefTarget, Body, Ctx) ->
    case pinchpi_object:call_method(Obj, <<"valid">>, [], false, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Valid, Ctx1} ->
            case to_php_bool(Valid) of
                true ->
                    eval_foreach_iter_step(Obj, KeyNode, ValNode, RefTarget, Body, Ctx1);
                false ->
                    {undefined, Ctx1}
            end
    end.

eval_foreach_iter_step(Obj, KeyNode, ValNode, RefTarget, Body, Ctx) ->
    case pinchpi_object:call_method(Obj, <<"current">>, [], false, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {V, Ctx1} -> eval_foreach_iter_with_val(Obj, V, KeyNode, ValNode, RefTarget, Body, Ctx1)
    end.

eval_foreach_iter_with_val(Obj, V, KeyNode, ValNode, RefTarget, Body, Ctx) ->
    KeyRes =
        case KeyNode of
            undefined -> {0, Ctx};
            _ -> pinchpi_object:call_method(Obj, <<"key">>, [], false, Ctx)
        end,
    case KeyRes of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {K, Ctx1} ->
            foreach_single_step(K, V, KeyNode, ValNode, RefTarget, Body, Ctx1, fun(C) ->
                call_obj_noargs_then(Obj, <<"next">>, C, fun(C1) ->
                    eval_foreach_iter(Obj, KeyNode, ValNode, RefTarget, Body, C1)
                end)
            end)
    end.

foreach_single_step(K, V, KeyNode, ValNode, RefTarget, Body, Ctx, Next) when is_map(ValNode) ->
    Ctx1 = assign_foreach_key(KeyNode, K, Ctx),
    {_, Ctx2} = assign_target(ValNode, V, Ctx1),
    {Res, Ctx3} = eval_node(Body, Ctx2),
    Ctx4 = writeback_foreach_ref(RefTarget, K, ValNode, Ctx3),
    foreach_step_dispatch(Res, Ctx4, Next).

call_obj_noargs_then(Obj, Method, Ctx, Next) ->
    case pinchpi_object:call_method(Obj, Method, [], false, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {_, Ctx1} -> Next(Ctx1)
    end.

foreach_step_dispatch({break, 1}, Ctx, _Next) ->
    {undefined, Ctx};
foreach_step_dispatch({break, N}, Ctx, _Next) when N > 1 ->
    {{break, N - 1}, Ctx};
foreach_step_dispatch({continue, N}, Ctx, _Next) when N > 1 ->
    {{continue, N - 1}, Ctx};
foreach_step_dispatch({return, _} = Sig, Ctx, _Next) ->
    {Sig, Ctx};
foreach_step_dispatch({throw, _} = Sig, Ctx, _Next) ->
    {Sig, Ctx};
foreach_step_dispatch(_, Ctx, Next) ->
    Next(Ctx).

eval_foreach_obj_props(Cls, Props, KeyNode, ValNode, RefTarget, Body, Ctx) ->
    Fetch = fun(C) -> {ok, obj_visible_pairs(Cls, Props, C), C} end,
    case RefTarget of
        undefined ->
            Writeback = fun(_K, _OldV, _ValName, C) -> C end,
            eval_foreach_live(Fetch, KeyNode, ValNode, Writeback, Body, -1, undefined, [], Ctx);
        _ ->
            Unbind = fun(PrevKey, _PrevRef, C) -> unbind_obj_prop_ref(Props, PrevKey, C) end,
            Bind = fun(K, V, C) -> {K, bind_obj_prop_ref(Props, K, V, ValNode, C)} end,
            eval_foreach_ref(Fetch, Unbind, Bind, KeyNode, Body, Ctx)
    end.

eval_foreach_arr_ref(RefTarget, KeyNode, ValNode, Body, Ctx) ->
    Fetch = fun(C) -> fetch_arr_pairs(RefTarget, C) end,
    Unbind = fun(_PrevKey, PrevRef, C) -> unbind_arr_elem_ref(RefTarget, PrevRef, C) end,
    Bind = fun(K, V, C) -> bind_arr_elem_ref(RefTarget, K, V, ValNode, C) end,
    eval_foreach_ref(Fetch, Unbind, Bind, KeyNode, Body, Ctx).

eval_foreach_ref(Fetch, Unbind, Bind, KeyNode, Body, Ctx) ->
    eval_foreach_ref_loop(Fetch, Unbind, Bind, KeyNode, Body, -1, undefined, [], undefined, Ctx).

eval_foreach_ref_loop(
    Fetch, Unbind, Bind, KeyNode, Body, PrevIdx, PrevKey, PrevPairs, PrevRef, Ctx
) ->
    case Fetch(Ctx) of
        {stop, Ctx1} ->
            {undefined, Ctx1};
        {ok, RawPairs, Ctx1} ->
            Pairs = [{PK, deref_val(PV, Ctx1)} || {PK, PV} <- RawPairs],
            case next_live_entry(Pairs, PrevIdx, PrevKey, PrevPairs) of
                done ->
                    {undefined, Ctx1};
                {ok, Idx, K, V} ->
                    Ctx1a =
                        case PrevIdx >= 0 of
                            true -> Unbind(PrevKey, PrevRef, Ctx1);
                            false -> Ctx1
                        end,
                    Ctx2 = assign_foreach_key(KeyNode, K, Ctx1a),
                    {NewRef, Ctx3} = Bind(K, V, Ctx2),
                    {Res, Ctx4} = eval_node(Body, Ctx3),
                    foreach_step_dispatch(Res, Ctx4, fun(C) ->
                        eval_foreach_ref_loop(
                            Fetch, Unbind, Bind, KeyNode, Body, Idx, K, Pairs, NewRef, C
                        )
                    end)
            end
    end.

assign_foreach_key(undefined, _K, Ctx) ->
    Ctx;
assign_foreach_key(KeyNode, K, Ctx) ->
    element(2, assign_target(KeyNode, K, Ctx)).

bind_obj_prop_ref(
    Props, K, V, #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ValName}, Ctx
) ->
    Ref = pinchpi_context:alloc_heap(Ctx, V),
    Ctx1 = update_obj_prop_map(
        Props, K, fun(Map, ActualKey) -> {ok, Map#{ActualKey => Ref}} end, Ctx
    ),
    pinchpi_context:set_var(Ctx1, ValName, {pinchpi_bind_ref, Ref});
bind_obj_prop_ref(_Props, _K, V, ValNode, Ctx) ->
    element(2, assign_target(ValNode, V, Ctx)).

unbind_obj_prop_ref(Props, K, Ctx) ->
    update_obj_prop_map(
        Props,
        K,
        fun(Map, ActualKey) ->
            case maps:find(ActualKey, Map) of
                {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref} ->
                    {ok, Map#{ActualKey => deref_val(Ref, Ctx)}};
                _ ->
                    keep
            end
        end,
        Ctx
    ).

update_obj_prop_map(Props, K, Fun, Ctx) ->
    case pinchpi_struct:is_struct(Props, 'Elixir.PinchPi.Runtime.MemRef') of
        true ->
            case pinchpi_context:read_heap(Ctx, Props) of
                {ok, Map} when is_map(Map) ->
                    CurCls = pinchpi_context:get_current_class(Ctx),
                    ActualKey = resolve_obj_write_key(Map, K, CurCls),
                    case Fun(Map, ActualKey) of
                        {ok, NewMap} ->
                            ok = pinchpi_context:write_heap(Ctx, Props, NewMap),
                            Ctx;
                        keep ->
                            Ctx
                    end;
                _ ->
                    Ctx
            end;
        false ->
            Ctx
    end.

obj_visible_pairs(Cls, Props, Ctx) ->
    PropMap =
        case pinchpi_struct:is_struct(Props, 'Elixir.PinchPi.Runtime.MemRef') of
            true ->
                case pinchpi_context:read_heap(Ctx, Props) of
                    {ok, M} when is_map(M) -> M;
                    _ -> #{}
                end;
            false when is_map(Props) ->
                Props;
            _ ->
                #{}
        end,
    CurCls = pinchpi_context:get_current_class(Ctx),
    VisMap = pinchpi_lib_misc:class_prop_vis(Cls, Ctx),
    lists:filtermap(
        fun({K, V}) -> visible_obj_pair(K, V, Cls, CurCls, VisMap, Ctx) end,
        pinchpi_lib_misc:sort_by_prop_order(Cls, maps:to_list(PropMap), Ctx)
    ).

bind_arr_elem_ref(
    RefTarget, K, V, #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ValName}, Ctx
) ->
    Ref = pinchpi_context:alloc_heap(Ctx, V),
    Ctx1 = update_arr_var(RefTarget, fun(CurArr) -> pinchpi_array:put(CurArr, K, Ref) end, Ctx),
    {Ref, pinchpi_context:set_var(Ctx1, ValName, {pinchpi_bind_ref, Ref})};
bind_arr_elem_ref(_RefTarget, _K, V, ValNode, Ctx) ->
    {undefined, element(2, assign_target(ValNode, V, Ctx))}.

unbind_arr_elem_ref(RefTarget, PrevRef, Ctx) ->
    Val = deref_val(PrevRef, Ctx),
    update_arr_var(
        RefTarget,
        fun(CurArr) ->
            lists:foldl(
                fun
                    ({EK, EV}, Acc) when EV =:= PrevRef -> pinchpi_array:put(Acc, EK, Val);
                    (_, Acc) -> Acc
                end,
                CurArr,
                pinchpi_array:to_list(CurArr)
            )
        end,
        Ctx
    ).

update_arr_var(RefTarget, Fun, Ctx) ->
    case resolve_arr_var_name(RefTarget, Ctx) of
        {ok, ArrName, Ctx1} ->
            case pinchpi_context:find_var(Ctx1, ArrName) of
                {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = CurArr} ->
                    pinchpi_context:set_var(Ctx1, ArrName, Fun(CurArr));
                _ ->
                    Ctx1
            end;
        error ->
            Ctx
    end.

resolve_arr_var_name(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ArrNameExpr}, Ctx
) when is_map(ArrNameExpr) ->
    {NameVal, Ctx1} = eval_node(ArrNameExpr, Ctx),
    {ok, to_php_string(NameVal), Ctx1};
resolve_arr_var_name(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ArrName}, Ctx) ->
    {ok, ArrName, Ctx};
resolve_arr_var_name(_, _Ctx) ->
    error.

fetch_arr_pairs(RefTarget, Ctx) ->
    {Val, Ctx1} = eval_node(RefTarget, Ctx),
    case pinchpi_struct:is_struct(Val, 'Elixir.PinchPi.Runtime.Array') of
        true -> {ok, pinchpi_array:to_list(Val), Ctx1};
        false -> {stop, Ctx1}
    end.

eval_foreach_live(Fetch, KeyNode, ValNode, Writeback, Body, PrevIdx, PrevKey, PrevPairs, Ctx) ->
    case Fetch(Ctx) of
        {stop, Ctx1} ->
            {undefined, Ctx1};
        {ok, Pairs, Ctx1} ->
            case next_live_entry(Pairs, PrevIdx, PrevKey, PrevPairs) of
                done ->
                    {undefined, Ctx1};
                {ok, Idx, K, V} ->
                    Ctx2 = assign_foreach_key(KeyNode, K, Ctx1),
                    {_, Ctx3} = assign_target(ValNode, V, Ctx2),
                    {Res, Ctx4} = eval_node(Body, Ctx3),
                    Ctx5 = apply_live_writeback(Writeback, K, V, ValNode, Ctx4),
                    foreach_step_dispatch(Res, Ctx5, fun(C) ->
                        eval_foreach_live(
                            Fetch, KeyNode, ValNode, Writeback, Body, Idx, K, Pairs, C
                        )
                    end)
            end
    end.

next_live_entry([], _PrevIdx, _PrevKey, _PrevPairs) ->
    done;
next_live_entry([{K, V} | _], -1, _PrevKey, _PrevPairs) ->
    {ok, 0, K, V};
next_live_entry(Pairs, PrevIdx, PrevKey, PrevPairs) ->
    Len = length(Pairs),
    PrevLen = length(PrevPairs),
    NextIdx =
        case {Len > PrevLen, Len < PrevLen} of
            {true, _} ->
                case lists:nth(PrevIdx + 1, Pairs) =:= lists:nth(PrevIdx + 1, PrevPairs) of
                    true -> PrevIdx + 1;
                    false -> PrevIdx + (Len - PrevLen) + 1
                end;
            {_, true} ->
                case find_pair_idx(Pairs, PrevKey, 0) of
                    {ok, Pos} ->
                        {_, OldV} = lists:nth(PrevIdx + 1, PrevPairs),
                        case lists:nth(Pos + 1, Pairs) of
                            {PrevKey, OldV} -> Pos + 1;
                            _ when Pos =:= PrevIdx -> PrevIdx;
                            _ -> Pos + 1
                        end;
                    error ->
                        PrevIdx
                end;
            _ ->
                PrevIdx + 1
        end,
    case NextIdx >= 0 andalso NextIdx < Len of
        true ->
            {K, V} = lists:nth(NextIdx + 1, Pairs),
            {ok, NextIdx, K, V};
        false ->
            done
    end.

find_pair_idx([], _Key, _Idx) -> error;
find_pair_idx([{Key, _} | _], Key, Idx) -> {ok, Idx};
find_pair_idx([_ | Rest], Key, Idx) -> find_pair_idx(Rest, Key, Idx + 1).

apply_live_writeback(
    Writeback, K, OldV, #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ValName}, Ctx
) ->
    Writeback(K, OldV, ValName, Ctx);
apply_live_writeback(_, _, _, _, Ctx) ->
    Ctx.

resolve_obj_write_key(Map, K, CurCls) when is_binary(CurCls) ->
    PrivKey = <<"__priv:", CurCls/binary, ":", K/binary>>,
    case maps:is_key(PrivKey, Map) of
        true -> PrivKey;
        false -> K
    end;
resolve_obj_write_key(_Map, K, _CurCls) ->
    K.

visible_obj_pair(<<"__priv:", Rest/binary>>, V, _Cls, CurCls, _VisMap, _Ctx) ->
    case CurCls =/= undefined andalso binary:split(Rest, <<":">>) of
        [Owner, Name] when Owner =:= CurCls -> {true, {Name, V}};
        _ -> false
    end;
visible_obj_pair(<<"__", _/binary>>, _V, _Cls, _CurCls, _VisMap, _Ctx) ->
    false;
visible_obj_pair(K, V, Cls, CurCls, VisMap, Ctx) ->
    case maps:get(K, VisMap, public) of
        public ->
            {true, {K, V}};
        protected when CurCls =/= undefined ->
            case
                pinchpi_object:instance_of(
                    #{class => CurCls, '__struct__' => 'Elixir.PinchPi.Runtime.Object'}, Cls, Ctx
                ) orelse
                    pinchpi_object:instance_of(
                        #{class => Cls, '__struct__' => 'Elixir.PinchPi.Runtime.Object'},
                        CurCls,
                        Ctx
                    )
            of
                true -> {true, {K, V}};
                false -> false
            end;
        _ ->
            false
    end.

eval_foreach_infinite(Ctx) ->
    case check_memory_limit(Ctx) of
        ok -> eval_foreach_infinite(Ctx);
        {oom, Msg} -> {{fatal, Msg, current_line()}, Ctx}
    end.

eval_foreach_gen(Gen, KeyNode, ValNode, RefTarget, Body, Ctx) ->
    case pinchpi_generator:call_method(Gen, <<"valid">>, [], Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{exit, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{fatal, _, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {true, Ctx1} ->
            {K, Ctx2} = pinchpi_generator:call_method(Gen, <<"key">>, [], Ctx1),
            {V, Ctx3} = pinchpi_generator:call_method(Gen, <<"current">>, [], Ctx2),
            foreach_single_step(K, V, KeyNode, ValNode, RefTarget, Body, Ctx3, fun(C) ->
                {_, C1} = pinchpi_generator:call_method(Gen, <<"next">>, [], C),
                eval_foreach_gen(Gen, KeyNode, ValNode, RefTarget, Body, C1)
            end);
        {false, Ctx1} ->
            {undefined, Ctx1}
    end.

-spec eval_foreach_pairs(
    [{pinchpi_array:array_key(), term()}],
    pinchpi_struct:struct_map() | undefined,
    pinchpi_struct:struct_map(),
    pinchpi_struct:struct_map() | undefined,
    pinchpi_struct:struct_map(),
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
eval_foreach_pairs([], _KeyNode, _ValNode, _RefTarget, _Body, Ctx) ->
    {undefined, Ctx};
eval_foreach_pairs([{K, V} | Rest], KeyNode, ValNode, RefTarget, Body, Ctx) ->
    Ctx1 =
        case KeyNode of
            undefined -> Ctx;
            _ -> element(2, assign_target(KeyNode, K, Ctx))
        end,
    {_, Ctx2} = assign_target(ValNode, V, Ctx1),
    {Res, Ctx3} = eval_node(Body, Ctx2),
    Ctx4 = writeback_foreach_ref(RefTarget, K, ValNode, Ctx3),
    case Res of
        {break, 1} -> {undefined, Ctx4};
        {break, N} when N > 1 -> {{break, N - 1}, Ctx4};
        {continue, N} when N > 1 -> {{continue, N - 1}, Ctx4};
        {return, _} -> {Res, Ctx4};
        {throw, _} -> {Res, Ctx4};
        _ -> eval_foreach_pairs(Rest, KeyNode, ValNode, RefTarget, Body, Ctx4)
    end.

-spec writeback_foreach_ref(
    pinchpi_struct:struct_map() | undefined,
    pinchpi_array:array_key(),
    pinchpi_struct:struct_map(),
    pinchpi_context:ctx()
) -> pinchpi_context:ctx().
writeback_foreach_ref(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ArrNameExpr},
    K,
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ValName},
    Ctx
) when is_map(ArrNameExpr) ->
    {NameVal, Ctx1} = eval_node(ArrNameExpr, Ctx),
    writeback_foreach_var(to_php_string(NameVal), K, ValName, Ctx1);
writeback_foreach_ref(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ArrName},
    K,
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ValName},
    Ctx
) ->
    writeback_foreach_var(ArrName, K, ValName, Ctx);
writeback_foreach_ref(_, _, _, Ctx) ->
    Ctx.

writeback_foreach_var(ArrName, K, ValName, Ctx) ->
    NewVal = pinchpi_context:get_var(Ctx, ValName),
    case pinchpi_context:find_var(Ctx, ArrName) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = CurArr} ->
            pinchpi_context:set_var(Ctx, ArrName, pinchpi_array:put(CurArr, K, NewVal));
        _ ->
            Ctx
    end.

-spec eval_array_lit(
    [pinchpi_struct:struct_map()], pinchpi_array:php_array(), pinchpi_context:ctx()
) ->
    {pinchpi_array:php_array() | {throw, term()}, pinchpi_context:ctx()}.
eval_array_lit([], Arr, Ctx) ->
    {Arr, Ctx};
eval_array_lit(
    [#{'__struct__' := 'Elixir.PinchPi.AST.ArrayItem', unpack := true, value := Expr} | Rest],
    Arr,
    Ctx
) ->
    {SpreadArr, Ctx1} = eval_node(Expr, Ctx),
    Arr1 = lists:foldl(
        fun
            ({K, V}, Acc) when is_integer(K) -> pinchpi_array:append(Acc, V);
            ({K, V}, Acc) -> pinchpi_array:put(Acc, K, V)
        end,
        Arr,
        pinchpi_array:to_list(SpreadArr)
    ),
    eval_array_lit(Rest, Arr1, Ctx1);
eval_array_lit(
    [
        #{
            '__struct__' := 'Elixir.PinchPi.AST.ArrayItem',
            by_ref := true,
            key := undefined,
            value := Expr
        }
        | Rest
    ],
    Arr,
    Ctx
) ->
    case eval_ref_expr(Expr, Ctx) of
        {ref, Ref, Ctx1} ->
            eval_array_lit(Rest, pinchpi_array:append(Arr, Ref), Ctx1);
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {_, Val, Ctx1} ->
            eval_array_lit(Rest, pinchpi_array:append(Arr, Val), Ctx1)
    end;
eval_array_lit(
    [
        #{
            '__struct__' := 'Elixir.PinchPi.AST.ArrayItem',
            by_ref := true,
            key := KeyExpr,
            value := Expr
        }
        | Rest
    ],
    Arr,
    Ctx
) ->
    {Key, Ctx1} = eval_node(KeyExpr, Ctx),
    case eval_ref_expr(Expr, Ctx1) of
        {ref, Ref, Ctx2} ->
            eval_array_lit(Rest, pinchpi_array:put(Arr, Key, Ref), Ctx2);
        {{throw, _} = Sig, Ctx2} ->
            {Sig, Ctx2};
        {_, Val, Ctx2} ->
            eval_array_lit(Rest, pinchpi_array:put(Arr, Key, Val), Ctx2)
    end;
eval_array_lit(
    [#{'__struct__' := 'Elixir.PinchPi.AST.ArrayItem', key := undefined, value := Expr} | Rest],
    Arr,
    Ctx
) ->
    {Val, Ctx1} = eval_node(Expr, Ctx),
    eval_array_lit(Rest, pinchpi_array:append(Arr, Val), Ctx1);
eval_array_lit(
    [#{'__struct__' := 'Elixir.PinchPi.AST.ArrayItem', key := KeyExpr, value := Expr} | Rest],
    Arr,
    Ctx
) ->
    {Key, Ctx1} = eval_node(KeyExpr, Ctx),
    {Val, Ctx2} = eval_node(Expr, Ctx1),
    eval_array_lit(Rest, pinchpi_array:put(Arr, Key, Val), Ctx2).

-spec assign_target(
    pinchpi_struct:struct_map() | {resolved_prop, term(), binary()},
    term(),
    pinchpi_context:ctx()
) ->
    {term(), pinchpi_context:ctx()}.
assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := <<"this">>, line := L}, _Val, Ctx
) ->
    {{fatal, <<"Cannot re-assign $this">>, L}, Ctx};
assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := <<"GLOBALS">>, line := L}, _Val, Ctx
) ->
    {
        {fatal, <<"$GLOBALS can only be modified using the $GLOBALS[$name] = $value syntax">>, L},
        Ctx
    };
assign_target(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := NameExpr}, Val, Ctx) when
    is_map(NameExpr)
->
    {NameVal, Ctx1} = eval_node(NameExpr, Ctx),
    {Val, pinchpi_context:set_var(Ctx1, to_php_string(NameVal), Val)};
assign_target(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name}, Val, Ctx) ->
    Old = pinchpi_context:get_var(Ctx, Name),
    Ctx1 = pinchpi_context:set_var(Ctx, Name, Val),
    destruct_with_result(Val, Old, Ctx1);
assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', nullsafe := true, line := L}, _Val, Ctx
) ->
    {{fatal, <<"Can't use nullsafe operator in write context">>, L}, Ctx};
assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', target := Target, prop := Prop}, Val, Ctx
) ->
    {Obj, Ctx1} = eval_node(Target, Ctx),
    {PropName, Ctx2} = resolve_member_name(Prop, Ctx1),
    pinchpi_object:set_prop(Obj, PropName, Val, Ctx2);
assign_target(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ArrayAccess',
        target := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := <<"GLOBALS">>},
        index := IdxExpr
    },
    Val,
    Ctx
) when IdxExpr =/= undefined ->
    {Key, Ctx1} = eval_node(IdxExpr, Ctx),
    KeyBin = to_php_string(Key),
    {Val, pinchpi_context:set_var(Ctx1, {global, KeyBin}, Val)};
assign_target(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ArrayAccess',
        target := #{
            '__struct__' := 'Elixir.PinchPi.AST.ArrayAccess',
            target := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := <<"GLOBALS">>},
            index := OuterIdx
        },
        index := InnerIdx
    },
    Val,
    Ctx
) when OuterIdx =/= undefined ->
    {OuterKey, Ctx1} = eval_node(OuterIdx, Ctx),
    KeyBin = to_php_string(OuterKey),
    {ok, GlobArr0} =
        case pinchpi_context:find_var(Ctx1, {global, KeyBin}) of
            {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = A} -> {ok, A};
            _ -> {ok, pinchpi_array:new()}
        end,
    {GlobArr1, Ctx2} = update_array_elem(GlobArr0, InnerIdx, Val, Ctx1),
    {Val, pinchpi_context:set_var(Ctx2, {global, KeyBin}, GlobArr1)};
assign_target({resolved_prop, Obj, PropName}, Val, Ctx) ->
    pinchpi_object:set_prop(Obj, PropName, Val, Ctx);
assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := IdxExpr},
    Val,
    Ctx
) ->
    {CurTarget, Ctx1} = eval_or_empty_array(Target, Ctx),
    case pinchpi_struct:is_struct(CurTarget, 'Elixir.PinchPi.Runtime.Object') of
        true ->
            {Key, CtxK} = eval_opt_idx(IdxExpr, Ctx1),
            KeyArg = pinchpi_struct:ast(arg, #{
                value => pinchpi_struct:ast(literal, #{value => Key, kind => raw})
            }),
            ValArg = pinchpi_struct:ast(arg, #{
                value => pinchpi_struct:ast(literal, #{value => Val, kind => raw})
            }),
            case
                pinchpi_object:call_method(
                    CurTarget, <<"offsetSet">>, [KeyArg, ValArg], false, CtxK
                )
            of
                {{throw, _} = Sig, Ctx2} -> {Sig, Ctx2};
                {_, Ctx2} -> {Val, Ctx2}
            end;
        false ->
            assign_non_object_index(Target, CurTarget, IdxExpr, Val, Ctx1)
    end;
assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.StaticAccess', class := Class, member := Member} = Node,
    Val,
    Ctx
) when is_binary(Member) ->
    set_node_line(Node),
    pinchpi_object:set_static(Class, Member, Val, Ctx);
assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.StaticAccess', class := Class, member := MemberExpr} =
        Node,
    Val,
    Ctx
) ->
    set_node_line(Node),
    {MemberVal, Ctx1} = eval_node(MemberExpr, Ctx),
    pinchpi_object:set_static(Class, to_php_string(MemberVal), Val, Ctx1);
assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayLit', items := Items},
    Val,
    Ctx
) ->
    {_, Ctx1} = destructure_items(Items, 0, Val, Ctx),
    {Val, Ctx1};
assign_target(_, Val, Ctx) ->
    {Val, Ctx}.

update_array_elem(Arr, undefined, Val, Ctx) ->
    {pinchpi_array:append(Arr, Val), Ctx};
update_array_elem(Arr, IdxExpr, Val, Ctx) ->
    {Key, CtxK} = eval_node(IdxExpr, Ctx),
    case pinchpi_array:find(Arr, Key) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref} ->
            ok = pinchpi_context:write_heap(CtxK, Ref, Val),
            {Arr, CtxK};
        _ ->
            {pinchpi_array:put(Arr, Key, Val), CtxK}
    end.

deref_val(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, V} -> V;
        error -> undefined
    end;
deref_val(V, _Ctx) ->
    V.

-spec destructure_items(
    [pinchpi_struct:struct_map()],
    integer(),
    term(),
    pinchpi_context:ctx()
) -> {integer(), pinchpi_context:ctx()}.
destructure_items([], Idx, _Arr, Ctx) ->
    {Idx, Ctx};
destructure_items(
    [#{'__struct__' := 'Elixir.PinchPi.AST.ArrayItem', value := undefined} | Rest], Idx, Arr, Ctx
) ->
    destructure_items(Rest, Idx + 1, Arr, Ctx);
destructure_items(
    [
        #{'__struct__' := 'Elixir.PinchPi.AST.ArrayItem', key := KeyNode, value := Target} = Item
        | Rest
    ],
    Idx,
    Arr,
    Ctx
) when
    KeyNode =/= undefined
->
    {Key, Ctx1} = eval_node(KeyNode, Ctx),
    destructure_step(Target, Arr, Key, Idx, maps:get(line, Item, current_line()), Rest, Ctx1);
destructure_items(
    [#{'__struct__' := 'Elixir.PinchPi.AST.ArrayItem', value := Target} = Item | Rest],
    Idx,
    Arr,
    Ctx
) ->
    destructure_step(Target, Arr, Idx, Idx + 1, maps:get(line, Item, current_line()), Rest, Ctx).

destructure_step(Target, Arr, Key, NextIdx, Line, Rest, Ctx) ->
    {ItemVal, Ctx1} = get_destructure_elem(Arr, Key, Line, Ctx),
    {_, Ctx2} = assign_target(Target, ItemVal, Ctx1),
    destructure_items(Rest, NextIdx, Arr, Ctx2).

get_destructure_elem(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr, Key, Line, Ctx) ->
    lookup_array_key(Arr, Key, Line, Ctx);
get_destructure_elem(Other, _Key, Line, Ctx) ->
    Type = php_type_name(Other),
    {undefined, emit_php_error(2, <<"Cannot use ", Type/binary, " as array">>, Line, Ctx)}.

lookup_array_key(Arr, undefined, Line, Ctx) ->
    Ctx1 = warn_null_offset(Line, Ctx),
    lookup_array_key(Arr, <<>>, Line, Ctx1);
lookup_array_key(
    _Arr, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}, Line, Ctx
) ->
    erlang:put(pinchpi_current_line, Line),
    throw_php_error(
        <<"TypeError">>, <<"Cannot access offset of type ", Cls/binary, " on array">>, Ctx
    );
lookup_array_key(Arr, Key, Line, Ctx) ->
    case pinchpi_array:find(Arr, Key) of
        {ok, Val} -> {deref_val(Val, Ctx), Ctx};
        error -> {undefined, warn_undef_array_key(Key, Line, Ctx)}
    end.

warn_null_offset(Line, Ctx) ->
    emit_php_error(
        8192,
        <<"Using null as an array offset is deprecated, use an empty string instead">>,
        Line,
        Ctx
    ).

warn_undef_array_key(Key, Line, Ctx) ->
    KMsg =
        case is_integer(Key) of
            true -> integer_to_binary(Key);
            false -> <<"\"", (to_php_string(Key))/binary, "\"">>
        end,
    emit_php_error(2, <<"Undefined array key ", KMsg/binary>>, Line, Ctx).

-spec eval_or_empty_array(
    pinchpi_struct:struct_map() | {resolved_prop, term(), binary()}, pinchpi_context:ctx()
) ->
    {term(), pinchpi_context:ctx()}.
eval_or_empty_array({resolved_prop, Obj, PropName}, Ctx) ->
    with_quiet(fun() ->
        case pinchpi_object:get_prop(Obj, PropName, false, Ctx) of
            {undefined, Ctx1} -> {pinchpi_array:new(), Ctx1};
            {Val, Ctx1} -> {Val, Ctx1}
        end
    end);
eval_or_empty_array(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name}, Ctx) ->
    case pinchpi_context:get_var(Ctx, Name) of
        undefined -> {pinchpi_array:new(), Ctx};
        Val -> {Val, Ctx}
    end;
eval_or_empty_array(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := Idx}, Ctx
) ->
    {Arr, Ctx1} = eval_or_empty_array(Target, Ctx),
    {Key, Ctx2} = eval_node(Idx, Ctx1),
    case pinchpi_struct:is_struct(Arr, 'Elixir.PinchPi.Runtime.Array') of
        true ->
            case deref_val(pinchpi_array:get(Arr, Key), Ctx2) of
                undefined -> {pinchpi_array:new(), Ctx2};
                Val -> {Val, Ctx2}
            end;
        false ->
            case pinchpi_struct:is_struct(Arr, 'Elixir.PinchPi.Runtime.Object') of
                true ->
                    Arg = pinchpi_struct:ast(arg, #{
                        value => pinchpi_struct:ast(literal, #{value => Key, kind => raw})
                    }),
                    case pinchpi_object:call_method(Arr, <<"offsetGet">>, [Arg], false, Ctx2) of
                        {{throw, _} = Sig, Ctx3} -> {Sig, Ctx3};
                        {undefined, Ctx3} -> {pinchpi_array:new(), Ctx3};
                        {Val, Ctx3} -> {Val, Ctx3}
                    end;
                false ->
                    {pinchpi_array:new(), Ctx2}
            end
    end;
eval_or_empty_array(
    #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess'} = Node, Ctx
) ->
    case eval_quiet(Node, Ctx) of
        {undefined, Ctx1} -> {pinchpi_array:new(), Ctx1};
        {Val, Ctx1} -> {Val, Ctx1}
    end;
eval_or_empty_array(Node, Ctx) ->
    eval_node(Node, Ctx).

-spec handle_try_catch(term(), [pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
handle_try_catch(
    {throw, ErrVal},
    [
        #{
            '__struct__' := 'Elixir.PinchPi.AST.CatchClause',
            types := Types,
            var := VarNode,
            body := CatchBody
        }
        | Rest
    ],
    Ctx
) ->
    case matches_catch_types(ErrVal, Types, Ctx) of
        true ->
            Ctx1 =
                case VarNode of
                    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := VarName} ->
                        Old = pinchpi_context:get_var(Ctx, VarName),
                        CtxTmp = pinchpi_context:set_var(Ctx, VarName, ErrVal),
                        case pinchpi_object:maybe_destruct(Old, CtxTmp) of
                            {{throw, _}, CtxErr} -> CtxErr;
                            CtxNext -> CtxNext
                        end;
                    _ ->
                        Ctx
                end,
            eval_node(CatchBody, Ctx1);
        false ->
            handle_try_catch({throw, ErrVal}, Rest, Ctx)
    end;
handle_try_catch(Res, _Catches, Ctx) ->
    {Res, Ctx}.

-spec matches_catch_types(term(), [binary()], pinchpi_context:ctx()) -> boolean().
matches_catch_types(_ErrVal, [], _Ctx) ->
    true;
matches_catch_types(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = ErrVal, Types, Ctx) ->
    lists:any(fun(T) -> pinchpi_object:instance_of(ErrVal, T, Ctx) end, Types);
matches_catch_types(_NonObjErrVal, _Types, _Ctx) ->
    true.

concat_php_values(LVal, RVal, Ctx) ->
    case to_php_string_ctx(LVal, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {LStr, Ctx1} when is_binary(LStr) ->
            case to_php_string_ctx(RVal, Ctx1) of
                {{throw, _} = Sig, Ctx2} -> {Sig, Ctx2};
                {RStr, Ctx2} when is_binary(RStr) -> {<<LStr/binary, RStr/binary>>, Ctx2}
            end
    end.

-spec to_php_string_ctx(term(), pinchpi_context:ctx()) ->
    {binary() | {throw, term()}, pinchpi_context:ctx()}.
to_php_string_ctx(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} = Obj, Ctx) ->
    case pinchpi_object:to_string(Obj, Ctx) of
        {ok, {throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {ok, Bin, Ctx1} when is_binary(Bin) ->
            {Bin, Ctx1};
        {ok, Other, Ctx1} ->
            T = php_type_name(Other),
            Msg =
                <<Cls/binary, "::__toString(): Return value must be of type string, ", T/binary,
                    " returned">>,
            throw_php_error(<<"TypeError">>, Msg, Ctx1);
        error ->
            Msg = <<"Object of class ", Cls/binary, " could not be converted to string">>,
            throw_php_error(<<"Error">>, Msg, Ctx)
    end;
to_php_string_ctx(Val, Ctx) ->
    {to_php_string(Val), Ctx}.

-spec run_finally(pinchpi_struct:struct_map() | undefined, term(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
run_finally(undefined, Res, Ctx) ->
    {Res, Ctx};
run_finally(FinBody, Res, Ctx) ->
    {_, Ctx1} = eval_node(FinBody, Ctx),
    {Res, Ctx1}.

%% Operators & PHP coercions

-spec eval_unary(atom(), pinchpi_struct:struct_map() | undefined, pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_unary(
    Op, #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target} = Expr, Ctx
) when
    Op =:= pre_inc orelse Op =:= post_inc orelse Op =:= pre_dec orelse Op =:= post_dec
->
    {Container, Ctx0} = eval_quiet_or_var(Target, Ctx),
    case Container of
        #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} ->
            case pinchpi_object:offset_get_by_ref(Cls, Ctx0) of
                false ->
                    {Val, Ctx1} = eval_quiet_or_var(Expr, Ctx),
                    Line = maps:get(line, Expr, current_line()),
                    Msg =
                        <<"Indirect modification of overloaded element of ", Cls/binary,
                            " has no effect">>,
                    Ctx2 = emit_php_error(8, Msg, Line, Ctx1),
                    {Val, Ctx2};
                true ->
                    eval_unary_std(Op, Expr, Ctx)
            end;
        _ ->
            eval_unary_std(Op, Expr, Ctx)
    end;
eval_unary(Op, Expr, Ctx) when
    Op =:= pre_inc orelse Op =:= post_inc orelse Op =:= pre_dec orelse Op =:= post_dec
->
    eval_unary_std(Op, Expr, Ctx);
eval_unary(clone, Expr, Ctx) when is_map(Expr) ->
    {Val, Ctx1} = eval_node(Expr, Ctx),
    pinchpi_object:clone_instance(Val, Ctx1);
eval_unary(yield, undefined, Ctx) ->
    case erlang:get(pinchpi_gen_parent) of
        undefined ->
            record_yield({auto, undefined}),
            {undefined, Ctx};
        _ ->
            pinchpi_generator:suspend_yield(auto, undefined, Ctx)
    end;
eval_unary(yield, Expr, Ctx) when is_map(Expr) ->
    {Val, Ctx1} = eval_node(Expr, Ctx),
    case erlang:get(pinchpi_gen_parent) of
        undefined ->
            record_yield({auto, Val}),
            {Val, Ctx1};
        _ ->
            pinchpi_generator:suspend_yield(auto, Val, Ctx1)
    end;
eval_unary(
    '-', #{'__struct__' := 'Elixir.PinchPi.AST.Literal', value := 9223372036854775808}, Ctx
) ->
    {-9223372036854775808, Ctx};
eval_unary('-', Expr, Ctx) when is_map(Expr) ->
    {Val, Ctx1} = eval_node(Expr, Ctx),
    case is_bad_arith_operand(Val) of
        true ->
            T1 = php_type_name(Val),
            throw_php_error(
                <<"TypeError">>, <<"Unsupported operand types: ", T1/binary, " * int">>, Ctx1
            );
        false ->
            Ctx2 = maybe_warn_non_numeric(Val, maps:get(line, Expr, 1), Ctx1),
            {normalize_php_num(-to_php_arith_num(Val)), Ctx2}
    end;
eval_unary('~', Expr, Ctx) when is_map(Expr) ->
    {Val, Ctx1} = eval_node(Expr, Ctx),
    case is_binary(Val) of
        true ->
            {<<<<(bnot B)>> || <<B>> <= Val>>, Ctx1};
        false ->
            {IntVal, Ctx2} = mod_int_operand(Val, maps:get(line, Expr, 1), Ctx1),
            {wrap_int64(bnot IntVal), Ctx2}
    end;
eval_unary('@', Expr, Ctx) when is_map(Expr) ->
    with_quiet(fun() -> eval_node(Expr, Ctx) end);
eval_unary(Op, Expr, Ctx) when is_map(Expr) ->
    {Val, Ctx1} = eval_node(Expr, Ctx),
    Res =
        case Op of
            '!' -> not to_php_bool(Val);
            '+' -> to_php_arith_num(Val)
        end,
    {Res, Ctx1}.

eval_unary_std(Op, Expr, Ctx) ->
    case eval_quiet_or_var(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Val, Ctx1} ->
            Line = maps:get(line, Expr, 1),
            {New, Ret, Ctx2} = eval_inc_dec_val(Op, Val, Line, Ctx1),
            case assign_target(Expr, New, Ctx2) of
                {{throw, _} = Sig, Ctx3} -> {Sig, Ctx3};
                {_, Ctx3} -> {Ret, Ctx3}
            end
    end.

-spec record_yield({auto, term()} | {kv, term(), term()}) -> ok.
record_yield(Item) ->
    Cur =
        case erlang:get(pinchpi_yields) of
            L when is_list(L) -> L;
            _ -> []
        end,
    erlang:put(pinchpi_yields, [Item | Cur]),
    ok.

-spec apply_inc_dec(atom(), term()) -> {term(), term()}.
apply_inc_dec(pre_inc, <<>>) ->
    {<<"1">>, <<"1">>};
apply_inc_dec(post_inc, <<>>) ->
    {<<"1">>, <<>>};
apply_inc_dec(pre_inc, Old) when is_number(Old) ->
    N = normalize_php_num(Old + 1),
    {N, N};
apply_inc_dec(post_inc, Old) when is_number(Old) ->
    {normalize_php_num(Old + 1), Old};
apply_inc_dec(pre_dec, Old) when is_number(Old) ->
    N = normalize_php_num(Old - 1),
    {N, N};
apply_inc_dec(post_dec, Old) when is_number(Old) ->
    {normalize_php_num(Old - 1), Old};
apply_inc_dec(Op, Old) ->
    apply_inc_dec(Op, to_php_arith_num(Old)).

eval_string_offset(Arr, Key, Line, Ctx) ->
    case parse_php_num_strict(Key) of
        {ok, N} ->
            {eval_index_get(Arr, trunc(N)), Ctx};
        error ->
            case parse_php_leading_num(Key) of
                {ok, N} ->
                    Ctx1 = warn_invalid_index(Arr, Key, Line, Ctx),
                    {eval_index_get(Arr, trunc(N)), Ctx1};
                error ->
                    throw_php_error(
                        <<"TypeError">>,
                        <<"Cannot access offset of type string on string">>,
                        Ctx
                    )
            end
    end.

isset_string_offset(Container, I) when is_integer(I) ->
    I >= 0 andalso I < byte_size(Container);
isset_string_offset(Container, B) when is_binary(B) ->
    case parse_php_num_strict(B) of
        {ok, N} ->
            I = trunc(N),
            I >= 0 andalso I < byte_size(Container);
        error ->
            false
    end;
isset_string_offset(_Container, _Key) ->
    false.

current_method_or_fn() ->
    case erlang:get(pinchpi_current_method) of
        M when is_binary(M) ->
            M;
        _ ->
            case erlang:get(pinchpi_call_stack) of
                [{Fn, _} | _] -> Fn;
                _ -> <<>>
            end
    end.

eval_short_circuit(Op, L, R, Ctx) ->
    IsAnd = (Op =:= '&&') orelse (Op =:= 'and'),
    case eval_node(L, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{exit, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{fatal, _, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {LVal, Ctx1} ->
            eval_short_circuit_rhs(IsAnd, to_php_bool(LVal), R, Ctx1)
    end.

eval_short_circuit_rhs(true, false, _R, Ctx) ->
    {false, Ctx};
eval_short_circuit_rhs(false, true, _R, Ctx) ->
    {true, Ctx};
eval_short_circuit_rhs(_IsAnd, _LBool, R, Ctx) ->
    case eval_node(R, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {{fatal, _, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {{exit, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {RVal, Ctx1} -> {to_php_bool(RVal), Ctx1}
    end.

-spec eval_binop(atom(), term(), term()) -> term().
eval_binop(
    '+',
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = L,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = R
) ->
    lists:foldl(
        fun({K, V}, Acc) ->
            case pinchpi_array:exists(Acc, K) of
                true -> Acc;
                false -> pinchpi_array:put(Acc, K, V)
            end
        end,
        L,
        pinchpi_array:to_list(R)
    );
eval_binop('+', L, R) ->
    normalize_php_num(to_php_arith_num(L) + to_php_arith_num(R));
eval_binop('-', L, R) ->
    normalize_php_num(to_php_arith_num(L) - to_php_arith_num(R));
eval_binop('*', L, R) ->
    normalize_php_num(to_php_arith_num(L) * to_php_arith_num(R));
eval_binop('/', L, R) ->
    LN = to_php_arith_num(L),
    RN = to_php_arith_num(R),
    case is_integer(LN) andalso is_integer(RN) andalso LN rem RN =:= 0 of
        true -> normalize_php_num(LN div RN);
        false -> LN / RN
    end;
eval_binop('%', L, R) ->
    to_php_int(L) rem to_php_int(R);
eval_binop('**', L, R) ->
    trunc(math:pow(to_php_arith_num(L), to_php_arith_num(R)));
eval_binop('.', L, R) ->
    <<(to_php_string(L))/binary, (to_php_string(R))/binary>>;
eval_binop('===', L, R) ->
    L =/= nan andalso R =/= nan andalso L =:= R;
eval_binop('!==', L, R) ->
    L =:= nan orelse R =:= nan orelse L =/= R;
eval_binop('==', L, R) ->
    loose_eq(L, R);
eval_binop('!=', L, R) ->
    not loose_eq(L, R);
eval_binop('<', L, R) ->
    php_cmp(L, R) =:= lt;
eval_binop('<=', L, R) ->
    Cmp = php_cmp(L, R),
    Cmp =:= lt orelse Cmp =:= eq;
eval_binop('>', L, R) ->
    php_cmp(L, R) =:= gt;
eval_binop('>=', L, R) ->
    Cmp = php_cmp(L, R),
    Cmp =:= gt orelse Cmp =:= eq;
eval_binop('<=>', L, R) ->
    case php_cmp(L, R) of
        lt -> -1;
        gt -> 1;
        _ -> 0
    end;
eval_binop('&&', L, R) ->
    to_php_bool(L) andalso to_php_bool(R);
eval_binop('||', L, R) ->
    to_php_bool(L) orelse to_php_bool(R);
eval_binop('and', L, R) ->
    to_php_bool(L) andalso to_php_bool(R);
eval_binop('or', L, R) ->
    to_php_bool(L) orelse to_php_bool(R);
eval_binop('xor', L, R) ->
    to_php_bool(L) xor to_php_bool(R);
eval_binop('??', undefined, R) ->
    R;
eval_binop('??', L, _R) ->
    L;
eval_binop('&', L, R) when is_binary(L) andalso is_binary(R) ->
    str_bitop(bit_and, L, R, <<>>);
eval_binop('&', L, R) ->
    wrap_int64(wrap_int64(trunc(to_php_arith_num(L))) band wrap_int64(trunc(to_php_arith_num(R))));
eval_binop('|', L, R) when is_binary(L) andalso is_binary(R) ->
    str_bitop_or(L, R, <<>>);
eval_binop('|', L, R) ->
    wrap_int64(wrap_int64(trunc(to_php_arith_num(L))) bor wrap_int64(trunc(to_php_arith_num(R))));
eval_binop('^', L, R) when is_binary(L) andalso is_binary(R) ->
    str_bitop(bit_xor, L, R, <<>>);
eval_binop('^', L, R) ->
    wrap_int64(wrap_int64(trunc(to_php_arith_num(L))) bxor wrap_int64(trunc(to_php_arith_num(R))));
eval_binop('<<', L, R) ->
    Shift = trunc(to_php_arith_num(R)),
    case Shift >= 64 of
        true -> 0;
        false -> wrap_int64(wrap_int64(trunc(to_php_arith_num(L))) bsl Shift)
    end;
eval_binop('>>', L, R) ->
    Shift = trunc(to_php_arith_num(R)),
    Val = wrap_int64(trunc(to_php_arith_num(L))),
    case Shift >= 64 of
        true when Val < 0 -> -1;
        true -> 0;
        false -> wrap_int64(Val bsr Shift)
    end.

str_bitop(bit_and, <<A, RA/binary>>, <<B, RB/binary>>, Acc) ->
    str_bitop(bit_and, RA, RB, <<Acc/binary, (A band B)>>);
str_bitop(bit_xor, <<A, RA/binary>>, <<B, RB/binary>>, Acc) ->
    str_bitop(bit_xor, RA, RB, <<Acc/binary, (A bxor B)>>);
str_bitop(_, _, _, Acc) ->
    Acc.

str_bitop_or(<<A, RA/binary>>, <<B, RB/binary>>, Acc) ->
    str_bitop_or(RA, RB, <<Acc/binary, (A bor B)>>);
str_bitop_or(<<A, RA/binary>>, <<>>, Acc) ->
    str_bitop_or(RA, <<>>, <<Acc/binary, A>>);
str_bitop_or(<<>>, <<B, RB/binary>>, Acc) ->
    str_bitop_or(<<>>, RB, <<Acc/binary, B>>);
str_bitop_or(<<>>, <<>>, Acc) ->
    Acc.

-spec loose_eq(term(), term()) -> boolean().
loose_eq(nan, _) ->
    false;
loose_eq(_, nan) ->
    false;
loose_eq(L, R) when is_boolean(L) orelse is_boolean(R) ->
    to_php_bool(L) =:= to_php_bool(R);
loose_eq(undefined, R) ->
    R =:= undefined orelse R =:= <<>> orelse R =:= 0 orelse R == 0.0 orelse
        is_empty_php_array(R);
loose_eq(L, undefined) ->
    loose_eq(undefined, L);
loose_eq(L, R) when is_number(L) andalso is_binary(R) ->
    case parse_php_num_strict(R) of
        {ok, RN} -> loose_num_eq(L, RN);
        error -> false
    end;
loose_eq(L, R) when is_binary(L) andalso is_number(R) ->
    loose_eq(R, L);
loose_eq(L, R) when is_number(L) andalso is_number(R) ->
    loose_num_eq(L, R);
loose_eq(L, R) ->
    L == R.

loose_num_eq(A, B) when is_integer(A) andalso is_float(B) ->
    erlang:float(A) == B;
loose_num_eq(A, B) when is_float(A) andalso is_integer(B) ->
    A == erlang:float(B);
loose_num_eq(A, B) ->
    A == B.

is_empty_php_array(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr) ->
    pinchpi_array:size(Arr) =:= 0;
is_empty_php_array(_) ->
    false.

php_cmp(nan, _) ->
    nan;
php_cmp(_, nan) ->
    nan;
php_cmp(L, R) when is_boolean(L) orelse is_boolean(R) ->
    cmp_term(to_php_bool(L), to_php_bool(R));
php_cmp(L, R) when is_binary(L) andalso is_binary(R) ->
    case {parse_php_num_strict(L), parse_php_num_strict(R)} of
        {{ok, LN}, {ok, RN}} -> cmp_term(LN, RN);
        _ -> cmp_term(L, R)
    end;
php_cmp(L, R) when is_number(L) andalso is_binary(R) ->
    case parse_php_num_strict(R) of
        {ok, RN} -> cmp_term(L, RN);
        error -> cmp_term(to_php_string(L), R)
    end;
php_cmp(L, R) when is_binary(L) andalso is_number(R) ->
    case php_cmp(R, L) of
        lt -> gt;
        gt -> lt;
        Other -> Other
    end;
php_cmp(undefined, R) ->
    case loose_eq(undefined, R) of
        true -> eq;
        false -> lt
    end;
php_cmp(L, undefined) ->
    case loose_eq(L, undefined) of
        true -> eq;
        false -> gt
    end;
php_cmp(L, R) ->
    cmp_term(L, R).

cmp_term(A, B) when is_integer(A) andalso is_float(B) ->
    cmp_term(erlang:float(A), B);
cmp_term(A, B) when is_float(A) andalso is_integer(B) ->
    cmp_term(A, erlang:float(B));
cmp_term(A, B) when A < B -> lt;
cmp_term(A, B) when A > B -> gt;
cmp_term(_, _) ->
    eq.

-spec to_php_bool(term()) -> boolean().
to_php_bool(false) -> false;
to_php_bool(undefined) -> false;
to_php_bool(0) -> false;
to_php_bool(F) when is_float(F) andalso F == 0.0 -> false;
to_php_bool(<<>>) -> false;
to_php_bool(<<"0">>) -> false;
to_php_bool(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = A) -> pinchpi_array:size(A) > 0;
to_php_bool(_) -> true.

-spec to_php_int(term()) -> integer().
to_php_int(N) when is_integer(N) -> N;
to_php_int(F) when is_float(F) -> trunc(F);
to_php_int(true) ->
    1;
to_php_int(false) ->
    0;
to_php_int(undefined) ->
    0;
to_php_int(Bin) when is_binary(Bin) ->
    try
        binary_to_integer(Bin)
    catch
        error:badarg -> 0
    end;
to_php_int(_) ->
    0.

-spec to_php_num(term()) -> number().
to_php_num(N) when is_number(N) ->
    N;
to_php_num(Bin) when is_binary(Bin) ->
    case parse_php_num_strict(Bin) of
        {ok, N} -> N;
        error -> 0
    end;
to_php_num(Other) ->
    to_php_int(Other).

-spec parse_php_num_strict(binary()) -> {ok, number()} | error.
parse_php_num_strict(Bin) ->
    Trimmed = string:trim(Bin),
    Norm0 =
        case Trimmed of
            <<".", R/binary>> -> <<"0.", R/binary>>;
            <<"-.", R/binary>> -> <<"-0.", R/binary>>;
            <<"+.", R/binary>> -> <<"+0.", R/binary>>;
            _ -> Trimmed
        end,
    try
        {ok, normalize_php_num(binary_to_integer(Norm0))}
    catch
        error:badarg ->
            Norm = ensure_float_dot(Norm0),
            try
                {ok, binary_to_float(Norm)}
            catch
                error:badarg -> error
            end
    end.

ensure_float_dot(Bin) ->
    case binary:match(Bin, <<".">>) of
        {_, _} ->
            case binary:last(Bin) of
                $. -> <<Bin/binary, "0">>;
                _ -> binary:replace(binary:replace(Bin, <<".e">>, <<".0e">>), <<".E">>, <<".0E">>)
            end;
        nomatch ->
            case binary:split(Bin, [<<"e">>, <<"E">>]) of
                [Mant, Exp] -> <<Mant/binary, ".0e", Exp/binary>>;
                _ -> Bin
            end
    end.

-spec to_php_string(term()) -> binary().
to_php_string(Bin) when is_binary(Bin) -> Bin;
to_php_string(N) when is_integer(N) -> integer_to_binary(N);
to_php_string(F) when is_float(F) -> pinchpi_lib_misc:format_php_float(F);
to_php_string(true) -> <<"1">>;
to_php_string(false) -> <<>>;
to_php_string(undefined) -> <<>>;
to_php_string(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'}) -> <<"Array">>;
to_php_string(_) -> <<>>.

-spec make_fcc(fun(([pinchpi_struct:struct_map()]) -> pinchpi_struct:struct_map()), map()) ->
    pinchpi_struct:struct_map().
make_fcc(BuildCall, Env) ->
    Param = pinchpi_struct:ast(param, #{name => <<"__fcc_args">>, variadic => true}),
    SpreadArg = pinchpi_struct:ast(arg, #{
        value => pinchpi_struct:ast(variable, #{name => <<"__fcc_args">>}),
        unpack => true
    }),
    Body = pinchpi_struct:ast(block, #{
        stmts => [pinchpi_struct:ast(return_stmt, #{expr => BuildCall([SpreadArg])})]
    }),
    pinchpi_struct:runtime(closure, #{params => [Param], env => Env, body => Body}).

-spec unwrap_val(term()) -> term().
unwrap_val({return, V}) -> V;
unwrap_val({exit, V}) -> V;
unwrap_val(V) -> V.

-spec format_uncaught(term(), binary(), pinchpi_context:ctx()) -> binary().
format_uncaught(
    {throw,
        #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls, properties := Ref} =
            ExcObj},
    Out,
    Ctx
) ->
    case pinchpi_lib:handler_op(get, exception) of
        {ok, Handler} ->
            case pinchpi_func:invoke_callable(Handler, [{undefined, ExcObj}], Ctx) of
                {{throw, _} = Nested, Ctx1} ->
                    _ = pinchpi_lib:handler_op(pop, exception),
                    format_uncaught(
                        Nested,
                        pinchpi_context:get_output(Ctx1),
                        Ctx1
                    );
                {_, Ctx1} ->
                    pinchpi_context:get_output(Ctx1)
            end;
        error ->
            {Msg, ErrLine, ErrFile} =
                case pinchpi_context:read_heap(Ctx, Ref) of
                    {ok, #{<<"message">> := M} = Props} when is_binary(M) ->
                        {M, maps:get(<<"line">>, Props, 1),
                            maps:get(<<"file">>, Props, current_file())};
                    {ok, Props} when is_map(Props) ->
                        {<<>>, maps:get(<<"line">>, Props, 1),
                            maps:get(<<"file">>, Props, current_file())};
                    _ ->
                        {<<>>, 1, current_file()}
                end,
            Sep =
                case Msg of
                    <<>> -> <<>>;
                    _ -> <<": ", Msg/binary>>
                end,
            File = ErrFile,
            LineBin = integer_to_binary(ErrLine),
            case Cls of
                <<"ParseError">> ->
                    <<Out/binary, "\nParse error: ", Msg/binary, " in ", File/binary, " on line ",
                        LineBin/binary, "\n">>;
                _ ->
                    TraceBin = format_trace(erlang:get(pinchpi_last_trace)),
                    LocSuffix =
                        case
                            {
                                binary:match(Msg, <<" and defined in ">>),
                                binary:match(Msg, <<", called in ">>)
                            }
                        of
                            {nomatch, nomatch} ->
                                <<" in ", File/binary, ":", LineBin/binary>>;
                            {nomatch, _} ->
                                <<" and defined in ", File/binary, ":", LineBin/binary>>;
                            _ ->
                                <<>>
                        end,
                    ErrMsg =
                        case erlang:get(pinchpi_html_errors) of
                            true ->
                                <<"<br />\n<b>Fatal error</b>:  Uncaught ", Cls/binary, Sep/binary,
                                    LocSuffix/binary, "\nStack trace:\n", TraceBin/binary,
                                    "  thrown in <b>", File/binary, "</b> on line <b>",
                                    LineBin/binary, "</b><br />\n">>;
                            _ ->
                                <<"\nFatal error: Uncaught ", Cls/binary, Sep/binary,
                                    LocSuffix/binary, "\nStack trace:\n", TraceBin/binary,
                                    "  thrown in ", File/binary, " on line ", LineBin/binary, "\n">>
                        end,
                    case erlang:get(pinchpi_display_errors) of
                        Mode when Mode =:= stderr; Mode =:= <<"stderr">> ->
                            append_eval_stderr(ErrMsg),
                            Out;
                        false ->
                            Out;
                        _ ->
                            <<Out/binary, ErrMsg/binary>>
                    end
            end
    end;
format_uncaught({fatal, Msg, Line}, Out, _Ctx) ->
    BaseOut =
        case erlang:get(pinchpi_ob_stack) of
            [_ | _] = Stack ->
                #{prev := Prev} = lists:last(Stack),
                Prev;
            _ ->
                Out
        end,
    File =
        case erlang:erase(pinchpi_fatal_file) of
            F when is_binary(F) -> F;
            _ -> current_file()
        end,
    LineBin = integer_to_binary(Line),
    ErrMsg =
        case {erlang:get(pinchpi_xmlrpc_errors), erlang:get(pinchpi_html_errors)} of
            {true, _} ->
                <<
                    "<?xml version=\"1.0\"?><methodResponse><fault><value><struct>"
                    "<member><name>faultCode</name><value><int>0</int></value></member>"
                    "<member><name>faultString</name><value><string>Fatal error:",
                    Msg/binary,
                    " in ",
                    File/binary,
                    " on line ",
                    LineBin/binary,
                    "</string></value></member></struct></value></fault></methodResponse>"
                >>;
            {_, true} ->
                <<"<br />\n<b>Fatal error</b>:  ", Msg/binary, " in <b>", File/binary,
                    "</b> on line <b>", LineBin/binary, "</b><br />\n">>;
            _ ->
                <<"\nFatal error: ", Msg/binary, " in ", File/binary, " on line ", LineBin/binary,
                    "\n">>
        end,
    case erlang:get(pinchpi_display_errors) of
        Mode when Mode =:= stderr; Mode =:= <<"stderr">> ->
            append_eval_stderr(ErrMsg),
            BaseOut;
        false ->
            BaseOut;
        _ ->
            <<BaseOut/binary, ErrMsg/binary>>
    end;
format_uncaught(_Res, Out, _Ctx) ->
    Out.

format_uncaught_ctx({throw, _} = Res, Ctx) ->
    case pinchpi_lib:handler_op(get, exception) of
        {ok, Handler} ->
            {throw, ErrVal} = Res,
            case pinchpi_func:invoke_callable(Handler, [{undefined, ErrVal}], Ctx) of
                {{throw, _} = Nested, Ctx1} ->
                    Ctx2 = flush_ob_stack(Ctx1),
                    {format_uncaught_throw(Nested, pinchpi_context:get_output(Ctx2), Ctx2), Ctx2};
                {_, Ctx1} ->
                    Ctx2 = flush_ob_stack(Ctx1),
                    {pinchpi_context:get_output(Ctx2), Ctx2}
            end;
        error ->
            Ctx1 = flush_ob_stack(Ctx),
            {format_uncaught_throw(Res, pinchpi_context:get_output(Ctx1), Ctx1), Ctx1}
    end;
format_uncaught_ctx({fatal, _, _} = Res, Ctx) ->
    {format_uncaught(Res, pinchpi_context:get_output(Ctx), Ctx), Ctx};
format_uncaught_ctx(_Res, Ctx) ->
    {<<>>, Ctx}.

format_uncaught_throw({throw, ErrVal}, Out, Ctx) ->
    format_uncaught({throw, ErrVal}, Out, Ctx).

append_eval_stderr(Bin) when is_binary(Bin) ->
    Prev =
        case erlang:get(pinchpi_eval_stderr) of
            B when is_binary(B) -> B;
            _ -> <<>>
        end,
    erlang:put(pinchpi_eval_stderr, <<Prev/binary, Bin/binary>>).

flush_eval_stderr(Ctx) ->
    case erlang:erase(pinchpi_eval_stderr) of
        Bin when is_binary(Bin), Bin =/= <<>> ->
            pinchpi_context:io_op({write_stderr, Bin}, Ctx);
        _ ->
            Ctx
    end.

format_trace(Stack) when is_list(Stack), Stack =/= [] ->
    format_trace_entries(Stack, erlang:get(pinchpi_last_trace_args), true);
format_trace(_) ->
    <<"#0 {main}\n">>.

-spec format_trace_entries(
    [{binary(), integer()}],
    [{binary(), [term()]}] | undefined,
    boolean()
) -> binary().
format_trace_entries([], _ArgsList, true) ->
    <<"#0 {main}\n">>;
format_trace_entries([], _ArgsList, false) ->
    <<>>;
format_trace_entries(Stack, ArgsList, IncludeMain) ->
    DefFile = current_file(),
    AlignedArgs =
        case is_list(ArgsList) andalso length(ArgsList) =:= length(Stack) of
            true -> ArgsList;
            false -> [{DefFile, []} || _ <- Stack]
        end,
    Pairs = lists:zip(Stack, AlignedArgs),
    Indexed = lists:enumerate(0, Pairs),
    Lines = [
        format_trace_line(I, Fn, L, F, Args)
     || {I, {{Fn, L}, {F, Args}}} <- Indexed
    ],
    Tail =
        case IncludeMain of
            true -> io_lib:format("#~p {main}~n", [length(Stack)]);
            false -> <<>>
        end,
    iolist_to_binary([Lines, Tail]).

format_trace_line(I, Fn, _L, <<"[internal function]">>, Args) ->
    ArgsBin = format_trace_args(Args),
    io_lib:format("#~p [internal function]: ~s(~s)~n", [I, Fn, ArgsBin]);
format_trace_line(I, Fn, L, F, Args) ->
    ArgsBin = format_trace_args(Args),
    io_lib:format("#~p ~s(~p): ~s(~s)~n", [I, F, L, Fn, ArgsBin]).

format_trace_args([]) ->
    <<>>;
format_trace_args(Args) ->
    iolist_to_binary(lists:join(<<", ">>, [format_trace_arg(A) || A <- Args])).

format_trace_arg(undefined) ->
    <<"null">>;
format_trace_arg(true) ->
    <<"true">>;
format_trace_arg(false) ->
    <<"false">>;
format_trace_arg(V) when is_integer(V) ->
    integer_to_binary(V);
format_trace_arg(V) when is_float(V) ->
    to_php_string(V);
format_trace_arg(B) when is_binary(B) ->
    case byte_size(B) > 15 of
        true ->
            Prefix = binary:part(B, 0, 15),
            <<"'", Prefix/binary, "...'">>;
        false ->
            <<"'", B/binary, "'">>
    end;
format_trace_arg(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'}) ->
    <<"Array">>;
format_trace_arg(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}) ->
    <<"Object(", Cls/binary, ")">>;
format_trace_arg(#{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'}) ->
    <<"Object(Closure)">>;
format_trace_arg(_) ->
    <<"mixed">>.

-spec eval_quiet(pinchpi_struct:struct_map(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_quiet(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name}, Ctx) ->
    {pinchpi_context:get_var(Ctx, Name), Ctx};
eval_quiet(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := Idx}, Ctx
) ->
    {Arr, Ctx1} = eval_quiet(Target, Ctx),
    {Key, Ctx2} = eval_node(Idx, Ctx1),
    case pinchpi_struct:is_struct(Arr, 'Elixir.PinchPi.Runtime.Object') of
        true -> eval_obj_offset_get(Arr, Key, Ctx2);
        false -> {eval_index_get(Arr, Key), Ctx2}
    end;
eval_quiet(#{'__struct__' := 'Elixir.PinchPi.AST.PropAccess'} = Node, Ctx) ->
    with_quiet(fun() -> eval_node(Node, Ctx) end);
eval_quiet(Node, Ctx) ->
    eval_node(Node, Ctx).

with_quiet(Fun) ->
    Prev = erlang:put(pinchpi_quiet, true),
    try
        Fun()
    after
        case Prev of
            undefined -> erlang:erase(pinchpi_quiet);
            _ -> erlang:put(pinchpi_quiet, Prev)
        end
    end.

-spec emit_php_error(integer(), binary(), non_neg_integer(), pinchpi_context:ctx()) ->
    pinchpi_context:ctx().
emit_php_error(Level, Msg, Line, Ctx) ->
    case erlang:get(pinchpi_quiet) of
        true ->
            Ctx;
        _ ->
            {_Status, Ctx1} = emit_php_error_or_throw(Level, Msg, Line, Ctx),
            Ctx1
    end.

-spec emit_php_error_or_throw(integer(), binary(), non_neg_integer(), pinchpi_context:ctx()) ->
    {ok | {throw, term()}, pinchpi_context:ctx()}.
emit_php_error_or_throw(Level, Msg, Line, Ctx) ->
    Handled =
        case pinchpi_lib:handler_op(get, error) of
            {ok, Handler} ->
                Args = [
                    {undefined, Level},
                    {undefined, Msg},
                    {undefined, current_file()},
                    {undefined, Line}
                ],
                case pinchpi_func:invoke_callable(Handler, Args, Ctx) of
                    {false, Ctx1} -> {false, Ctx1};
                    {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
                    {_, Ctx1} -> {true, Ctx1}
                end;
            error ->
                {false, Ctx}
        end,
    case Handled of
        {{throw, _} = ThrowSig, Ctx2} ->
            {ThrowSig, Ctx2};
        {true, Ctx2} ->
            {ok, Ctx2};
        {false, Ctx2} ->
            CurMask =
                case erlang:get(pinchpi_error_reporting) of
                    M when is_integer(M) -> M;
                    _ -> 32767
                end,
            case erlang:get(pinchpi_quiet) of
                true ->
                    {ok, Ctx2};
                _ when (CurMask band Level) =/= 0 ->
                    Prefix = error_level_prefix(Level),
                    LineBin = integer_to_binary(Line),
                    File = current_file(),
                    _ = maybe_log_php_error(Prefix, Msg, File, LineBin),
                    case erlang:get(pinchpi_display_errors) of
                        false ->
                            {ok, Ctx2};
                        Mode when Mode =:= stderr; Mode =:= <<"stderr">> ->
                            Formatted = format_php_error_msg(Prefix, Msg, File, LineBin),
                            {ok, pinchpi_context:io_op({write_stderr, Formatted}, Ctx2)};
                        _ ->
                            Formatted = format_php_error_msg(Prefix, Msg, File, LineBin),
                            {ok, pinchpi_context:write_output(Ctx2, Formatted)}
                    end;
                _ ->
                    {ok, Ctx2}
            end
    end.

-spec error_level_prefix(integer()) -> binary().
error_level_prefix(2) -> <<"Warning">>;
error_level_prefix(512) -> <<"Warning">>;
error_level_prefix(8) -> <<"Notice">>;
error_level_prefix(1024) -> <<"Notice">>;
error_level_prefix(8192) -> <<"Deprecated">>;
error_level_prefix(16384) -> <<"Deprecated">>;
error_level_prefix(256) -> <<"Fatal error">>;
error_level_prefix(_) -> <<"Warning">>.

-spec eval_include(atom(), binary(), pinchpi_context:ctx()) -> {term(), pinchpi_context:ctx()}.
eval_include(Kind, RawPath, Ctx) ->
    case pinchpi_context:resolve_include(Ctx, Kind, RawPath) of
        {already_included, Ctx1} ->
            {true, Ctx1};
        {ok, NormPath, FsMod, FsOpts, Ctx1} ->
            case pinchpi_fs:read_file(FsMod, NormPath, FsOpts) of
                {ok, Bin} -> eval_included_in_stack(Kind, NormPath, Bin, Ctx1);
                {error, _} -> {false, Ctx1}
            end;
        error ->
            case try_local_include(Kind, RawPath, Ctx) of
                {ok, Res, Ctx1} -> {Res, Ctx1};
                error -> handle_include_error(Kind, RawPath, Ctx)
            end
    end.

eval_included_in_stack(Kind, FilePath, Bin, Ctx) ->
    Line = current_line(),
    PrevFile = erlang:get(pinchpi_current_file),
    erlang:put(pinchpi_current_file, FilePath),
    try
        pinchpi_func:with_call_stack(
            atom_to_binary(Kind),
            Line,
            [],
            fun() -> eval_included_bin(FilePath, Bin, Ctx) end
        )
    after
        erlang:put(pinchpi_current_file, PrevFile)
    end.

try_local_include(Kind, RawPath, Ctx) ->
    case pinchpi_lib_stream:is_local_test_file(RawPath) of
        true ->
            DiskPath = pinchpi_lib_stream:resolve_disk_path(RawPath),
            IsOnce = Kind =:= include_once orelse Kind =:= require_once,
            case IsOnce andalso is_local_included(DiskPath) of
                true -> {ok, true, Ctx};
                false -> read_local_include(Kind, DiskPath, Ctx)
            end;
        false ->
            error
    end.

is_local_included(DiskPath) ->
    case erlang:get(pinchpi_local_included) of
        M when is_map(M) -> maps:is_key(DiskPath, M);
        _ -> false
    end.

read_local_include(Kind, DiskPath, Ctx) ->
    case file:read_file(DiskPath) of
        {ok, Bin} ->
            PrevMap =
                case erlang:get(pinchpi_local_included) of
                    M when is_map(M) -> M;
                    _ -> #{}
                end,
            erlang:put(pinchpi_local_included, PrevMap#{DiskPath => true}),
            {Res, Ctx1} = eval_included_in_stack(Kind, DiskPath, Bin, Ctx),
            {ok, Res, Ctx1};
        {error, _} ->
            error
    end.

handle_include_error(Kind, RawPath, Ctx) when Kind =:= require orelse Kind =:= require_once ->
    Line = current_line(),
    FnTag = atom_to_binary(Kind),
    WarnPrefix = format_docref_prefix(FnTag),
    WarnMsg = <<WarnPrefix/binary, ": Failed to open stream: No such file or directory">>,
    case emit_php_error_or_throw(2, WarnMsg, Line, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {ok, Ctx1} ->
            Msg = <<"Failed opening required '", RawPath/binary, "' (include_path='.')">>,
            throw_php_error(<<"Error">>, Msg, Ctx1)
    end;
handle_include_error(_Kind, RawPath, Ctx) ->
    Line = current_line(),
    pinchpi_func:with_call_stack(<<"include">>, Line, [], fun() ->
        emit_include_warnings(RawPath, Line, Ctx)
    end).

init_extensions(Opts, Ctx) ->
    OptExts = maps:get(extensions, Opts, []),
    EnvExts = application:get_env(pinchpi, extensions, []),
    Exts = lists:uniq(OptExts ++ EnvExts),
    erlang:put(pinchpi_extensions, Exts),
    pinchpi_extension:register_all(Exts, Ctx).

init_ini_opts(Opts) ->
    maybe_put_ini(pinchpi_html_errors, html_errors, Opts),
    maybe_put_ini(pinchpi_docref_root, docref_root, Opts),
    maybe_put_ini(pinchpi_error_reporting, error_reporting, Opts),
    maybe_put_ini(pinchpi_precision, precision, Opts),
    maybe_put_ini(pinchpi_serialize_precision, serialize_precision, Opts),
    maybe_put_ini(pinchpi_max_memory_limit, max_memory_limit, Opts),
    maybe_put_ini(pinchpi_memory_limit_str, memory_limit, Opts),
    maybe_put_ini(pinchpi_raw_input, raw_input, Opts),
    maybe_put_ini(pinchpi_sys_temp_dir, sys_temp_dir, Opts),
    maybe_put_ini(pinchpi_uploaded_files, uploaded_files, Opts),
    maybe_put_ini(pinchpi_variables_order, variables_order, Opts),
    maybe_put_ini(pinchpi_error_log, error_log, Opts),
    maybe_put_ini(pinchpi_error_log_mode, error_log_mode, Opts),
    maybe_put_ini(pinchpi_log_errors, log_errors, Opts),
    maybe_put_ini(pinchpi_display_errors, display_errors, Opts),
    maybe_put_ini(pinchpi_compile, compile, Opts),
    maybe_put_ini(pinchpi_xmlrpc_errors, xmlrpc_errors, Opts),
    maybe_put_ini(pinchpi_open_basedir, open_basedir, Opts),
    maybe_put_ini(pinchpi_cwd, cwd, Opts),
    maybe_put_ini_var(<<"arg_separator.input">>, arg_separator_input, Opts),
    maybe_put_ini_var(<<"default_charset">>, default_charset, Opts).

maybe_put_ini_var(IniKey, OptKey, Opts) ->
    case maps:find(OptKey, Opts) of
        {ok, Val} ->
            Map =
                case erlang:get(pinchpi_ini_vars) of
                    M when is_map(M) -> M;
                    _ -> #{}
                end,
            erlang:put(pinchpi_ini_vars, Map#{IniKey => Val});
        error ->
            ok
    end.

format_php_error_msg(Prefix, Msg, File, LineBin) ->
    case erlang:get(pinchpi_html_errors) of
        true ->
            <<"<br />\n<b>", Prefix/binary, "</b>:  ", Msg/binary, " in <b>", File/binary,
                "</b> on line <b>", LineBin/binary, "</b><br />\n">>;
        _ ->
            <<"\n", Prefix/binary, ": ", Msg/binary, " in ", File/binary, " on line ",
                LineBin/binary, "\n">>
    end.

maybe_log_php_error(Prefix, Msg, File, LineBin) ->
    case erlang:get(pinchpi_log_errors) of
        true ->
            Line =
                <<"PHP ", Prefix/binary, ":  ", Msg/binary, " in ", File/binary, " on line ",
                    LineBin/binary>>,
            write_error_log(Line);
        _ ->
            ok
    end.

-spec write_error_log(binary()) -> ok | {error, term()}.
write_error_log(Msg) ->
    case erlang:get(pinchpi_error_log) of
        LogPath when is_binary(LogPath), LogPath =/= <<>> ->
            Existed = filelib:is_regular(LogPath),
            EscMsg = binary:replace(Msg, <<0>>, <<"\\0">>, [global]),
            {{Y, M, D}, {H, Min, S}} = calendar:universal_time(),
            Mon = month_name(M),
            Ts = iolist_to_binary(
                io_lib:format(
                    "[~2..0B-~s-~4..0B ~2..0B:~2..0B:~2..0B UTC] ",
                    [D, Mon, Y, H, Min, S]
                )
            ),
            Res = file:write_file(LogPath, <<Ts/binary, EscMsg/binary, "\n">>, [append]),
            case (not Existed) andalso Res =:= ok of
                true ->
                    Mode =
                        case erlang:get(pinchpi_error_log_mode) of
                            ModeInt when is_integer(ModeInt) -> ModeInt;
                            _ -> 8#0644
                        end,
                    Umask =
                        case erlang:get(pinchpi_umask) of
                            U when is_integer(U) -> U;
                            _ -> 8#0022
                        end,
                    _ = file:change_mode(LogPath, Mode band (bnot Umask)),
                    ok;
                false ->
                    Res
            end;
        _ ->
            ok
    end.

month_name(1) -> <<"Jan">>;
month_name(2) -> <<"Feb">>;
month_name(3) -> <<"Mar">>;
month_name(4) -> <<"Apr">>;
month_name(5) -> <<"May">>;
month_name(6) -> <<"Jun">>;
month_name(7) -> <<"Jul">>;
month_name(8) -> <<"Aug">>;
month_name(9) -> <<"Sep">>;
month_name(10) -> <<"Oct">>;
month_name(11) -> <<"Nov">>;
month_name(12) -> <<"Dec">>.

run_header_callback({throw, _}, Ctx) ->
    Ctx;
run_header_callback({fatal, _, _}, Ctx) ->
    Ctx;
run_header_callback(_, Ctx) ->
    case erlang:erase(pinchpi_header_callback) of
        undefined ->
            Ctx;
        Cb ->
            {_Res, Ctx1} = pinchpi_func:invoke_callable(Cb, [], Ctx),
            Ctx1
    end.

run_shutdown_functions(Ctx) ->
    case erlang:erase(pinchpi_shutdown_funcs) of
        Funcs when is_list(Funcs) andalso Funcs =/= [] ->
            erlang:erase(pinchpi_time_limit),
            PrevLen = byte_size(pinchpi_context:get_output(Ctx)),
            Ctx1 = lists:foldl(
                fun({Cb, Args}, CtxAcc) ->
                    CallArgs = [{undefined, A} || A <- Args],
                    {_Res, CtxNext} = pinchpi_func:invoke_callable(Cb, CallArgs, CtxAcc),
                    CtxNext
                end,
                Ctx,
                Funcs
            ),
            OutAfter = pinchpi_context:get_output(Ctx1),
            binary:part(OutAfter, PrevLen, byte_size(OutAfter) - PrevLen);
        _ ->
            <<>>
    end.

emit_startup_warnings(Opts, Ctx) ->
    Ctx0 = lists:foldl(
        fun(W, Acc) -> pinchpi_context:write_output(Acc, W) end,
        Ctx,
        maps:get(startup_warnings, Opts, [])
    ),
    Ctx1 =
        case maps:is_key(report_memleaks, Opts) of
            true ->
                Msg0 =
                    <<"Deprecated: PHP Startup: Directive 'report_memleaks' is deprecated ",
                        "in Unknown on line 0\n">>,
                pinchpi_context:write_output(Ctx0, Msg0);
            false ->
                Ctx0
        end,
    MaxStr = maps:get(max_memory_limit, Opts, <<"-1">>),
    MemStr = maps:get(memory_limit, Opts, <<"128M">>),
    MaxBytes = pinchpi_lib_misc:parse_memory_limit(MaxStr),
    ReqBytes = pinchpi_lib_misc:parse_memory_limit(MemStr),
    case {ReqBytes, MaxBytes} of
        {unlimited, M} when is_integer(M), M > 0 ->
            erlang:put(pinchpi_memory_limit_str, MaxStr),
            Ctx1;
        {R, M} when is_integer(R), is_integer(M), M > 0, R > M ->
            erlang:put(pinchpi_memory_limit_str, MaxStr),
            Warn = iolist_to_binary(
                io_lib:format(
                    "Warning: Failed to set memory_limit to ~p bytes. "
                    "Setting to max_memory_limit instead (currently: ~p bytes) "
                    "in Unknown on line 0\n",
                    [R, M]
                )
            ),
            pinchpi_context:write_output(Ctx1, Warn);
        _ ->
            Ctx1
    end.

maybe_put_ini(ProcKey, OptKey, Opts) ->
    case maps:find(OptKey, Opts) of
        {ok, Val} -> erlang:put(ProcKey, Val);
        error -> ok
    end.

format_docref_prefix(FnTag) ->
    case {erlang:get(pinchpi_html_errors), erlang:get(pinchpi_docref_root)} of
        {true, Root} when is_binary(Root), Root =/= <<>> ->
            Slug = binary:replace(FnTag, <<"_">>, <<"-">>, [global]),
            Href = <<Root/binary, "function.", Slug/binary, ".html">>,
            <<FnTag/binary, "() [<a href='", Href/binary, "'>function.", Slug/binary,
                ".html</a>]">>;
        _ ->
            <<FnTag/binary, "()">>
    end.

emit_include_warnings(RawPath, Line, Ctx) ->
    Msg1 = <<"include(): Failed to open stream: No such file or directory">>,
    case emit_php_error_or_throw(2, Msg1, Line, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {ok, Ctx1} ->
            Msg2 =
                <<"include(): Failed opening '", RawPath/binary,
                    "' for inclusion (include_path='.')">>,
            case emit_php_error_or_throw(2, Msg2, Line, Ctx1) of
                {{throw, _} = Sig2, Ctx2} -> {Sig2, Ctx2};
                {ok, Ctx2} -> {false, Ctx2}
            end
    end.

emit_parser_warnings(Ctx) ->
    case erlang:erase(pinchpi_parser_warnings) of
        Warnings when is_list(Warnings) ->
            lists:foldl(
                fun({Lvl, Msg, L}, Acc) -> emit_php_error(Lvl, Msg, L, Acc) end,
                Ctx,
                lists:reverse(Warnings)
            );
        _ ->
            Ctx
    end.

-spec current_file() -> binary().
current_file() ->
    case erlang:get(pinchpi_current_file) of
        F when is_binary(F) -> F;
        _ -> <<"/eval">>
    end.

-spec current_line() -> pos_integer().
current_line() ->
    case erlang:get(pinchpi_current_line) of
        L when is_integer(L), L > 0 -> L;
        _ -> 1
    end.

-spec throw_php_error(binary(), binary(), pinchpi_context:ctx()) ->
    {{throw, term()}, pinchpi_context:ctx()}.
throw_php_error(Cls, Msg, Ctx) ->
    erlang:put(pinchpi_last_trace, pinchpi_func:get_call_stack()),
    erlang:put(pinchpi_last_trace_args, pinchpi_func:get_call_args()),
    Arg = pinchpi_struct:ast(arg, #{
        value => pinchpi_struct:ast(literal, #{value => Msg, kind => string})
    }),
    {ErrObj, Ctx1} = pinchpi_object:new_instance(Cls, [Arg], Ctx),
    _ =
        case ErrObj of
            #{properties := Ref} ->
                case pinchpi_context:read_heap(Ctx1, Ref) of
                    {ok, Props} when is_map(Props) ->
                        pinchpi_context:write_heap(Ctx1, Ref, Props#{<<"line">> => current_line()});
                    _ ->
                        ok
                end;
            _ ->
                ok
        end,
    {{throw, ErrObj}, Ctx1}.

-spec eval_included_bin(binary(), binary(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_included_bin(FilePath, Bin, Ctx) ->
    Cache = pinchpi_context:io_op(get_code_cache, Ctx),
    case parse_and_stamp_cached(FilePath, Bin, Cache) of
        {ok, AST} ->
            PrevNs = pinchpi_context:io_op(get_current_ns, Ctx),
            Ctx0 = hoist_functions(AST, pinchpi_context:set_current_ns(Ctx, <<>>)),
            {Res, Ctx1} =
                case eval_stmts(AST, Ctx0) of
                    {{return, V}, C1} -> {V, C1};
                    {{throw, _} = Sig, C1} -> {Sig, C1};
                    {{exit, _} = Sig, C1} -> {Sig, C1};
                    {_, C1} -> {1, C1}
                end,
            {Res, pinchpi_context:set_current_ns(Ctx1, PrevNs)};
        {error, _} ->
            {false, Ctx}
    end.

parse_and_stamp_cached(FilePath, Bin, undefined) ->
    parse_and_stamp(FilePath, Bin);
parse_and_stamp_cached(FilePath, Bin, Cache) ->
    Key = {FilePath, byte_size(Bin), erlang:phash2(Bin)},
    case Cache =:= pinchpi_default_code_cache of
        true ->
            case persistent_term:get({pinchpi_ast, Key}, undefined) of
                undefined ->
                    lookup_or_parse_ets(FilePath, Bin, Cache, Key, true);
                AST ->
                    {ok, AST}
            end;
        false ->
            lookup_or_parse_ets(FilePath, Bin, Cache, Key, false)
    end.

lookup_or_parse_ets(FilePath, Bin, Cache, Key, PromotePt) ->
    try ets:lookup(Cache, Key) of
        [{_, AST}] ->
            maybe_promote_pt(PromotePt, Key, AST),
            {ok, AST};
        [] ->
            case parse_and_stamp(FilePath, Bin) of
                {ok, AST} ->
                    _ = ets:insert(Cache, {Key, AST}),
                    maybe_promote_pt(PromotePt, Key, AST),
                    {ok, AST};
                Err ->
                    Err
            end
    catch
        _:_ ->
            parse_and_stamp(FilePath, Bin)
    end.

maybe_promote_pt(true, Key, AST) ->
    persistent_term:put({pinchpi_ast, Key}, AST);
maybe_promote_pt(false, _Key, _AST) ->
    ok.

parse_and_stamp(FilePath, Bin) ->
    case pinchpi_parser:parse(Bin) of
        {ok, AST0} ->
            AST1 = stamp_file(AST0, FilePath),
            case erlang:get(pinchpi_compile) of
                true -> {ok, pinchpi_compiler:compile_ast(FilePath, AST1)};
                _ -> {ok, AST1}
            end;
        Err ->
            Err
    end.

-spec stamp_file(term(), binary()) -> term().
stamp_file(AST, FilePath) when is_list(AST) ->
    {AST1, _} = stamp_stmts(AST, FilePath, dir_for_file(FilePath), #{}),
    AST1;
stamp_file(AST, FilePath) ->
    stamp_file_node(AST, FilePath, dir_for_file(FilePath), #{}).

dir_for_file(<<"/eval">>) -> <<"/">>;
dir_for_file(FilePath) -> filename:dirname(FilePath).

stamp_stmts([], _File, _Dir, UseMap) ->
    {[], UseMap};
stamp_stmts([#{kind := use_imports, imports := Pairs} | Rest], File, Dir, UseMap) ->
    UseMap1 = lists:foldl(
        fun({Alias, Fqn}, Acc) -> Acc#{string:lowercase(Alias) => Fqn} end,
        UseMap,
        Pairs
    ),
    stamp_stmts(Rest, File, Dir, UseMap1);
stamp_stmts(
    [#{'__struct__' := 'Elixir.PinchPi.AST.NamespaceStmt', body := Body} = N | Rest],
    File,
    Dir,
    _UseMap
) ->
    UseMap0 = #{},
    {Body1, UseMap1} =
        case Body of
            B when is_list(B) -> stamp_stmts(B, File, Dir, UseMap0);
            _ -> {Body, UseMap0}
        end,
    N1 = N#{body := Body1},
    {Rest1, UseMap2} = stamp_stmts(Rest, File, Dir, UseMap1),
    {[N1 | Rest1], UseMap2};
stamp_stmts([Stmt | Rest], File, Dir, UseMap) ->
    Stmt1 = stamp_file_node(Stmt, File, Dir, UseMap),
    {Rest1, UseMap1} = stamp_stmts(Rest, File, Dir, UseMap),
    {[Stmt1 | Rest1], UseMap1}.

stamp_file_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := file_c} = N, File, _Dir, _Use
) ->
    N#{kind := string, value := File};
stamp_file_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := dir_c} = N, _File, Dir, _Use
) ->
    N#{kind := string, value := Dir};
stamp_file_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.StaticCall', class := Cls} = N, File, Dir, Use
) when
    is_binary(Cls)
->
    stamp_class_ref_node(N, File, Dir, Use);
stamp_file_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.StaticAccess', class := Cls} = N, File, Dir, Use
) when
    is_binary(Cls)
->
    stamp_class_ref_node(N, File, Dir, Use);
stamp_file_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.NewExpr', class := Cls} = N, File, Dir, Use
) when
    is_binary(Cls)
->
    stamp_class_ref_node(N, File, Dir, Use);
stamp_file_node(#{'__struct__' := 'Elixir.PinchPi.AST.ClassDef'} = N, File, Dir, Use) ->
    maps:map(
        fun
            (extends, V) when is_binary(V) -> resolve_use_name(V, Use);
            (implements, Vs) when is_list(Vs) -> [resolve_use_name(V, Use) || V <- Vs];
            (_K, V) -> stamp_file_node(V, File, Dir, Use)
        end,
        N
    );
stamp_file_node(#{'__struct__' := 'Elixir.PinchPi.AST.InterfaceDef'} = N, File, Dir, Use) ->
    maps:map(
        fun
            (extends, Vs) when is_list(Vs) -> [resolve_use_name(V, Use) || V <- Vs];
            (_K, V) -> stamp_file_node(V, File, Dir, Use)
        end,
        N
    );
stamp_file_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.TraitUse', traits := Ts} = N, _File, _Dir, Use
) when
    is_list(Ts)
->
    N#{traits := [resolve_use_name(T, Use) || T <- Ts]};
stamp_file_node(#{'__struct__' := 'Elixir.PinchPi.AST.Param'} = N, File, Dir, Use) ->
    maps:map(
        fun
            (type, V) when is_binary(V) -> resolve_type_hint(V, Use);
            (_K, V) -> stamp_file_node(V, File, Dir, Use)
        end,
        N
    );
stamp_file_node(#{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef'} = N, File, Dir, Use) ->
    N1 = maps:map(
        fun
            (return_type, V) when is_binary(V) -> resolve_type_hint(V, Use);
            (_K, V) -> stamp_file_node(V, File, Dir, Use)
        end,
        N
    ),
    case N1 of
        #{body := Body} when is_map(Body) ->
            N1#{body := Body#{has_yield => pinchpi_generator:has_yield(Body)}};
        _ ->
            N1
    end;
stamp_file_node(#{'__struct__' := 'Elixir.PinchPi.AST.CatchClause'} = N, File, Dir, Use) ->
    maps:map(
        fun
            (type, V) when is_binary(V) -> resolve_type_hint(V, Use);
            (types, Vs) when is_list(Vs) -> [resolve_use_name(V, Use) || V <- Vs];
            (_K, V) -> stamp_file_node(V, File, Dir, Use)
        end,
        N
    );
stamp_file_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := instanceof, right := R} = N,
    File,
    Dir,
    Use
) when
    is_binary(R)
->
    N#{
        left := stamp_file_node(maps:get(left, N), File, Dir, Use),
        right := resolve_use_name(R, Use)
    };
stamp_file_node(Map, File, Dir, Use) when is_map(Map) ->
    maps:map(fun(_K, V) -> stamp_file_node(V, File, Dir, Use) end, Map);
stamp_file_node(List, File, Dir, Use) when is_list(List) ->
    [stamp_file_node(E, File, Dir, Use) || E <- List];
stamp_file_node(Tuple, File, Dir, Use) when is_tuple(Tuple) ->
    list_to_tuple([stamp_file_node(E, File, Dir, Use) || E <- tuple_to_list(Tuple)]);
stamp_file_node(Other, _File, _Dir, _Use) ->
    Other.

stamp_class_ref_node(N, File, Dir, Use) ->
    maps:map(
        fun
            (class, V) -> resolve_use_name(V, Use);
            (_K, V) -> stamp_file_node(V, File, Dir, Use)
        end,
        N
    ).

resolve_use_name(<<"\\", _/binary>> = Name, _Use) ->
    Name;
resolve_use_name(Name, Use) when is_binary(Name), map_size(Use) > 0 ->
    case string:lowercase(Name) of
        <<"self">> ->
            Name;
        <<"static">> ->
            Name;
        <<"parent">> ->
            Name;
        _ ->
            case binary:split(Name, <<"\\">>) of
                [Head] ->
                    maps:get(string:lowercase(Head), Use, Name);
                [Head, Tail] ->
                    case maps:find(string:lowercase(Head), Use) of
                        {ok, Fqn} -> <<Fqn/binary, "\\", Tail/binary>>;
                        error -> Name
                    end
            end
    end;
resolve_use_name(Name, _Use) ->
    Name.

resolve_type_hint(<<"?", Rest/binary>>, Use) ->
    <<"?", (resolve_type_hint(Rest, Use))/binary>>;
resolve_type_hint(TypeBin, Use) when is_binary(TypeBin), map_size(Use) > 0 ->
    Parts = binary:split(TypeBin, <<"|">>, [global]),
    Resolved = [resolve_inter_type(P, Use) || P <- Parts],
    iolist_to_binary(lists:join(<<"|">>, Resolved));
resolve_type_hint(TypeBin, _Use) ->
    TypeBin.

resolve_inter_type(TypeBin, Use) ->
    Parts = binary:split(TypeBin, <<"&">>, [global]),
    Resolved = [resolve_single_type(P, Use) || P <- Parts],
    iolist_to_binary(lists:join(<<"&">>, Resolved)).

resolve_single_type(TypeBin, Use) ->
    case string:lowercase(TypeBin) of
        <<"int">> -> TypeBin;
        <<"integer">> -> TypeBin;
        <<"float">> -> TypeBin;
        <<"double">> -> TypeBin;
        <<"string">> -> TypeBin;
        <<"bool">> -> TypeBin;
        <<"boolean">> -> TypeBin;
        <<"array">> -> TypeBin;
        <<"object">> -> TypeBin;
        <<"callable">> -> TypeBin;
        <<"iterable">> -> TypeBin;
        <<"mixed">> -> TypeBin;
        <<"void">> -> TypeBin;
        <<"never">> -> TypeBin;
        <<"null">> -> TypeBin;
        <<"false">> -> TypeBin;
        <<"true">> -> TypeBin;
        <<"self">> -> TypeBin;
        <<"static">> -> TypeBin;
        <<"parent">> -> TypeBin;
        _ -> resolve_use_name(TypeBin, Use)
    end.

-spec unsupported_arith(atom(), term(), term()) -> {true, binary()} | false.
unsupported_arith(Op, L, R) when
    Op =:= '+' orelse Op =:= '-' orelse Op =:= '*' orelse Op =:= '/' orelse Op =:= '%' orelse
        Op =:= '**'
->
    IsLArr = pinchpi_struct:is_struct(L, 'Elixir.PinchPi.Runtime.Array'),
    IsRArr = pinchpi_struct:is_struct(R, 'Elixir.PinchPi.Runtime.Array'),
    IsLObj = pinchpi_struct:is_struct(L, 'Elixir.PinchPi.Runtime.Object'),
    IsRObj = pinchpi_struct:is_struct(R, 'Elixir.PinchPi.Runtime.Object'),
    BadArr =
        case Op of
            '+' -> (IsLArr andalso not IsRArr) orelse (IsRArr andalso not IsLArr);
            _ -> IsLArr orelse IsRArr
        end,
    case BadArr orelse IsLObj orelse IsRObj of
        true ->
            OpBin = atom_to_binary(Op, utf8),
            LType = php_type_name(L),
            RType = php_type_name(R),
            {true,
                <<"Unsupported operand types: ", LType/binary, " ", OpBin/binary, " ",
                    RType/binary>>};
        false ->
            false
    end;
unsupported_arith(_, _, _) ->
    false.

-spec php_type_name(term()) -> binary().
php_type_name(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}) -> Cls;
php_type_name(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'}) -> <<"array">>;
php_type_name(V) when is_integer(V) -> <<"int">>;
php_type_name(V) when is_float(V) -> <<"float">>;
php_type_name(V) when is_binary(V) -> <<"string">>;
php_type_name(true) -> <<"true">>;
php_type_name(false) -> <<"false">>;
php_type_name(undefined) -> <<"null">>;
php_type_name(_) -> <<"mixed">>.

-spec eval_echo_list([pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_echo_list([], Ctx) ->
    case erlang:erase(pinchpi_pending_signal) of
        undefined -> {undefined, Ctx};
        Sig -> {Sig, Ctx}
    end;
eval_echo_list([Expr | Rest], Ctx) ->
    case eval_node(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{exit, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {{fatal, _, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Val, NextCtx} ->
            case to_php_string_ctx(Val, NextCtx) of
                {{throw, _} = Sig, FinalCtx} ->
                    {Sig, FinalCtx};
                {Str, FinalCtx} when is_binary(Str) ->
                    eval_echo_list(Rest, pinchpi_context:write_output(FinalCtx, Str))
            end
    end.

-spec eval_checked_binop(atom(), term(), term(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_checked_binop(Op, LVal, RVal, Ctx) ->
    case unsupported_arith(Op, LVal, RVal) of
        {true, Msg} ->
            Arg = pinchpi_struct:ast(arg, #{
                value => pinchpi_struct:ast(literal, #{value => Msg, kind => string})
            }),
            {ErrObj, Ctx1} = pinchpi_object:new_instance(<<"TypeError">>, [Arg], Ctx),
            {{throw, ErrObj}, Ctx1};
        false ->
            case (Op =:= '/' orelse Op =:= '%') andalso to_php_arith_num(RVal) == 0 of
                true ->
                    Arg = pinchpi_struct:ast(arg, #{
                        value => pinchpi_struct:ast(literal, #{
                            value => <<"Division by zero">>, kind => string
                        })
                    }),
                    {ErrObj, Ctx1} = pinchpi_object:new_instance(
                        <<"DivisionByZeroError">>, [Arg], Ctx
                    ),
                    {{throw, ErrObj}, Ctx1};
                false ->
                    {eval_binop(Op, LVal, RVal), Ctx}
            end
    end.

-spec eval_match_arms(term(), [{term(), pinchpi_struct:struct_map()}], pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
eval_match_arms(_Subj, [], _Ctx) ->
    erlang:error(unhandled_match_error);
eval_match_arms(_Subj, [{default, BodyExpr} | _], Ctx) ->
    eval_node(BodyExpr, Ctx);
eval_match_arms(Subj, [{Conds, BodyExpr} | Rest], Ctx) ->
    case match_any_cond(Subj, Conds, Ctx) of
        {true, Ctx1} -> eval_node(BodyExpr, Ctx1);
        {false, Ctx1} -> eval_match_arms(Subj, Rest, Ctx1)
    end.

-spec match_any_cond(term(), [pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    {boolean(), pinchpi_context:ctx()}.
match_any_cond(_Subj, [], Ctx) ->
    {false, Ctx};
match_any_cond(Subj, [Cond | Rest], Ctx) ->
    {Val, Ctx1} = eval_node(Cond, Ctx),
    case Subj =:= Val of
        true -> {true, Ctx1};
        false -> match_any_cond(Subj, Rest, Ctx1)
    end.

-spec eval_cast(atom(), term()) -> term().
eval_cast(int, Val) when is_binary(Val) ->
    case parse_php_leading_num(Val) of
        {ok, N} -> trunc(N);
        error -> 0
    end;
eval_cast(int, Val) ->
    to_php_int(Val);
eval_cast(float, Val) when is_binary(Val) ->
    case parse_php_leading_num(Val) of
        {ok, N} -> float(N);
        error -> 0.0
    end;
eval_cast(float, Val) ->
    float(to_php_num(Val));
eval_cast(bool, Val) ->
    to_php_bool(Val);
eval_cast(string, Val) ->
    to_php_string(Val);
eval_cast(array, #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr) ->
    Arr;
eval_cast(array, undefined) ->
    pinchpi_array:new();
eval_cast(array, Val) ->
    pinchpi_array:append(pinchpi_array:new(), Val);
eval_cast(object, #{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = Obj) ->
    Obj;
eval_cast(object, Val) ->
    pinchpi_struct:runtime(object, #{
        class => <<"stdClass">>, properties => #{<<"scalar">> => Val}, id => 0
    }).

cast_to_object(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object'} = Obj, _Ctx) ->
    Obj;
cast_to_object(Val, Ctx) ->
    Props =
        case Val of
            undefined ->
                #{};
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} ->
                maps:from_list([{to_php_string(K), V} || {K, V} <- pinchpi_array:to_list(Val)]);
            _ ->
                #{<<"scalar">> => Val}
        end,
    Ref = pinchpi_context:alloc_heap(Ctx, Props),
    pinchpi_struct:runtime(object, #{class => <<"stdClass">>, properties => Ref, id => 0}).

-spec eval_index_get(term(), term()) -> term().
eval_index_get(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr, Key) ->
    pinchpi_array:get(Arr, Key);
eval_index_get(Bin, Key) when is_binary(Bin) ->
    Len = byte_size(Bin),
    Offset = resolve_string_offset(to_string_offset(Key), Len),
    case is_integer(Offset) andalso Offset >= 0 andalso Offset < Len of
        true -> <<(binary:at(Bin, Offset))>>;
        false -> <<>>
    end;
eval_index_get(_, _) ->
    undefined.

lookup_var(Name, Line, Ctx) ->
    case pinchpi_context:find_var(Ctx, Name) of
        {ok, Val} ->
            {Val, Ctx};
        error ->
            Ctx1 = emit_php_error(2, <<"Undefined variable $", Name/binary>>, Line, Ctx),
            {undefined, Ctx1}
    end.

warn_invalid_index(undefined, _Key, Line, Ctx) ->
    emit_php_error(2, <<"Trying to access array offset on null">>, Line, Ctx);
warn_invalid_index(Bin, Key, Line, Ctx) when is_binary(Bin) andalso is_binary(Key) ->
    case parse_php_num_strict(Key) of
        {ok, _} ->
            Ctx;
        error ->
            emit_php_error(2, <<"Illegal string offset \"", Key/binary, "\"">>, Line, Ctx)
    end;
warn_invalid_index(_, _, _, Ctx) ->
    Ctx.

eval_binop_checked(Op, LVal, RVal, Ctx) when
    Op =:= '+' orelse Op =:= '-' orelse Op =:= '*' orelse Op =:= '/' orelse Op =:= '**'
->
    case is_bad_arith_operand(LVal) orelse is_bad_arith_operand(RVal) of
        true ->
            unsupported_binop_error(Op, LVal, RVal, Ctx);
        false ->
            eval_checked_binop(Op, LVal, RVal, Ctx)
    end;
eval_binop_checked(Op, LVal, RVal, Ctx) when Op =:= '<<' orelse Op =:= '>>' ->
    case is_bad_arith_operand(LVal) orelse is_bad_arith_operand(RVal) of
        true ->
            unsupported_binop_error(Op, LVal, RVal, Ctx);
        false ->
            case wrap_int64(trunc(to_php_arith_num(RVal))) < 0 of
                true ->
                    throw_php_error(
                        <<"ArithmeticError">>, <<"Bit shift by negative number">>, Ctx
                    );
                false ->
                    {eval_binop(Op, LVal, RVal), Ctx}
            end
    end;
eval_binop_checked(
    '===',
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = L,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = R,
    Ctx
) ->
    {strict_eq_val(L, R, Ctx), Ctx};
eval_binop_checked(
    '!==',
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = L,
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = R,
    Ctx
) ->
    {not strict_eq_val(L, R, Ctx), Ctx};
eval_binop_checked(Op, LVal, RVal, Ctx) ->
    eval_checked_binop(Op, LVal, RVal, Ctx).

strict_eq_val(L0, R0, Ctx) ->
    L = deref_val(L0, Ctx),
    R = deref_val(R0, Ctx),
    case {L, R} of
        {
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'},
            #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'}
        } ->
            strict_eq_pairs(pinchpi_array:to_list(L), pinchpi_array:to_list(R), Ctx);
        _ ->
            eval_binop('===', L, R)
    end.

strict_eq_pairs([], [], _Ctx) ->
    true;
strict_eq_pairs([{K1, V1} | T1], [{K2, V2} | T2], Ctx) when K1 =:= K2 ->
    strict_eq_val(V1, V2, Ctx) andalso strict_eq_pairs(T1, T2, Ctx);
strict_eq_pairs(_, _, _Ctx) ->
    false.

unsupported_binop_error(Op, LVal, RVal, Ctx) ->
    T1 = php_type_name(LVal),
    T2 = php_type_name(RVal),
    OpBin = atom_to_binary(Op),
    Msg = <<"Unsupported operand types: ", T1/binary, " ", OpBin/binary, " ", T2/binary>>,
    throw_php_error(<<"TypeError">>, Msg, Ctx).

is_bad_arith_operand(V) when is_binary(V) ->
    parse_php_leading_num(V) =:= error;
is_bad_arith_operand(_) ->
    false.

to_php_arith_num(N) when is_number(N) ->
    N;
to_php_arith_num(Bin) when is_binary(Bin) ->
    case parse_php_leading_num(Bin) of
        {ok, N} -> N;
        error -> 0
    end;
to_php_arith_num(Other) ->
    to_php_int(Other).

parse_php_leading_num(Bin) ->
    Re = <<"^\\s*([+-]?(?:[0-9]+(?:\\.[0-9]*)?|\\.[0-9]+)(?:[eE][+-]?[0-9]+)?)">>,
    case re:run(Bin, Re, [{capture, [1], binary}]) of
        {match, [NumStr]} ->
            parse_php_num_strict(NumStr);
        nomatch ->
            error
    end.

eval_quiet_or_var(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name}, Ctx) when
    is_binary(Name)
->
    {pinchpi_context:get_var(Ctx, Name), Ctx};
eval_quiet_or_var(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := NameExpr}, Ctx) ->
    {NameVal, Ctx1} = eval_node(NameExpr, Ctx),
    {pinchpi_context:get_var(Ctx1, to_php_string(NameVal)), Ctx1};
eval_quiet_or_var(Expr, Ctx) ->
    eval_node(Expr, Ctx).

resolve_assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := NameExpr} = Node, Ctx
) when is_map(NameExpr) ->
    case eval_node(NameExpr, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {NameVal, Ctx1} -> {Node#{name => to_php_string(NameVal)}, Ctx1}
    end;
resolve_assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := undefined} =
        Node,
    Ctx
) ->
    case resolve_assign_target(Target, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {ResTarget, Ctx1} -> {Node#{target => ResTarget}, Ctx1}
    end;
resolve_assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := Idx} = Node,
    Ctx
) ->
    case resolve_assign_target(Target, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {ResTarget, Ctx1} ->
            case eval_node(Idx, Ctx1) of
                {{throw, _} = Sig, Ctx2} ->
                    {Sig, Ctx2};
                {Key, Ctx2} ->
                    Ctx3 =
                        case Key of
                            undefined ->
                                warn_null_offset(maps:get(line, Node, current_line()), Ctx2);
                            _ ->
                                Ctx2
                        end,
                    KeyLit = pinchpi_struct:ast(literal, #{value => Key, kind => raw}),
                    {Node#{target => ResTarget, index => KeyLit}, Ctx3}
            end
    end;
resolve_assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', target := Target, prop := Prop}, Ctx
) ->
    case eval_node(Target, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Obj, Ctx1} ->
            {PropName, Ctx2} = resolve_member_name(Prop, Ctx1),
            {{resolved_prop, Obj, PropName}, Ctx2}
    end;
resolve_assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.StaticAccess', member := MemberExpr} = Node,
    Ctx
) when is_map(MemberExpr) ->
    case eval_node(MemberExpr, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {MemberVal, Ctx1} -> {Node#{member => to_php_string(MemberVal)}, Ctx1}
    end;
resolve_assign_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayLit', items := Items} = Node, Ctx
) ->
    case resolve_list_targets(Items, [], Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {ResItems, Ctx1} -> {Node#{items => ResItems}, Ctx1}
    end;
resolve_assign_target(Target, Ctx) ->
    {Target, Ctx}.

resolve_list_targets([], Acc, Ctx) ->
    {lists:reverse(Acc), Ctx};
resolve_list_targets(
    [#{'__struct__' := 'Elixir.PinchPi.AST.ArrayItem', value := undefined} = Item | Rest],
    Acc,
    Ctx
) ->
    resolve_list_targets(Rest, [Item | Acc], Ctx);
resolve_list_targets(
    [#{'__struct__' := 'Elixir.PinchPi.AST.ArrayItem', value := V} = Item | Rest], Acc, Ctx
) ->
    case resolve_assign_target(V, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {ResV, Ctx1} -> resolve_list_targets(Rest, [Item#{value => ResV} | Acc], Ctx1)
    end;
resolve_list_targets([Item | Rest], Acc, Ctx) ->
    resolve_list_targets(Rest, [Item | Acc], Ctx).

maybe_warn_non_numeric(Val, Line, Ctx) when is_binary(Val) ->
    case parse_php_num_strict(Val) of
        {ok, _} -> Ctx;
        error -> emit_php_error(2, <<"A non-numeric value encountered">>, Line, Ctx)
    end;
maybe_warn_non_numeric(_, _, Ctx) ->
    Ctx.

eval_inc_dec_val(Op, Old, Line, Ctx) when is_binary(Old) ->
    case parse_php_num_strict(Old) of
        {ok, N} ->
            {New, _} = apply_inc_dec(Op, N),
            Ret = inc_dec_ret(Op, Old, New),
            {New, Ret, Ctx};
        error ->
            eval_inc_dec_str(Op, Old, Line, Ctx)
    end;
eval_inc_dec_val(Op, Old, _Line, Ctx) ->
    {New, Ret} = apply_inc_dec(Op, to_php_arith_num(Old)),
    {New, Ret, Ctx}.

inc_dec_ret(pre_inc, _Old, New) -> New;
inc_dec_ret(pre_dec, _Old, New) -> New;
inc_dec_ret(post_inc, Old, _New) -> Old;
inc_dec_ret(post_dec, Old, _New) -> Old.

eval_inc_dec_str(Op, Old, Line, Ctx) when Op =:= pre_inc orelse Op =:= post_inc ->
    Msg = <<"Increment on non-numeric string is deprecated, use str_increment() instead">>,
    Ctx1 = emit_php_error(8192, Msg, Line, Ctx),
    New = php_str_inc(Old),
    {New, inc_dec_ret(Op, Old, New), Ctx1};
eval_inc_dec_str(_Op, Old, Line, Ctx) ->
    Msg = <<"Decrement on non-numeric string has no effect and is deprecated">>,
    Ctx1 = emit_php_error(8192, Msg, Line, Ctx),
    {Old, Old, Ctx1}.

php_str_inc(<<>>) ->
    <<"1">>;
php_str_inc(Bin) ->
    Last = binary:last(Bin),
    Prefix = binary:part(Bin, 0, byte_size(Bin) - 1),
    case inc_alnum_char(Last) of
        {ok, Next} ->
            <<Prefix/binary, Next>>;
        {carry, Next} ->
            case Prefix of
                <<>> -> <<(carry_head(Next)), Next>>;
                _ -> <<(php_str_inc(Prefix))/binary, Next>>
            end;
        none ->
            Bin
    end.

inc_alnum_char(C) when C >= $0 andalso C < $9 -> {ok, C + 1};
inc_alnum_char($9) -> {carry, $0};
inc_alnum_char(C) when C >= $a andalso C < $z -> {ok, C + 1};
inc_alnum_char($z) -> {carry, $a};
inc_alnum_char(C) when C >= $A andalso C < $Z -> {ok, C + 1};
inc_alnum_char($Z) -> {carry, $A};
inc_alnum_char(_) -> none.

carry_head($0) -> $1;
carry_head($a) -> $a;
carry_head($A) -> $A.

-spec eval_mod_op(term(), term(), pos_integer(), pinchpi_context:ctx()) ->
    {integer() | {throw, term()}, pinchpi_context:ctx()}.
eval_mod_op(LVal, RVal, Line, Ctx) ->
    {LInt, Ctx1} = mod_int_operand(LVal, Line, Ctx),
    {RInt, Ctx2} = mod_int_operand(RVal, Line, Ctx1),
    case RInt =:= 0 of
        true -> throw_php_error(<<"DivisionByZeroError">>, <<"Modulo by zero">>, Ctx2);
        false -> {LInt rem RInt, Ctx2}
    end.

mod_int_operand(N, Line, Ctx) when
    is_integer(N) andalso (N > 9223372036854775807 orelse N < -9223372036854775808)
->
    mod_int_operand(erlang:float(N), Line, Ctx);
mod_int_operand(F, Line, Ctx) when
    is_float(F) andalso (F >= 9223372036854775808.0 orelse F < -9223372036854775808.0)
->
    FStr = pinchpi_lib_misc:format_php_float_full(F),
    Msg = <<"The float ", FStr/binary, " is not representable as an int, cast occurred">>,
    Ctx1 = emit_php_error(2, Msg, Line, Ctx),
    {wrap_int64(trunc(F)), Ctx1};
mod_int_operand(V, _Line, Ctx) ->
    {wrap_int64(trunc(to_php_arith_num(V))), Ctx}.

wrap_int64(N) ->
    Masked = N band 16#FFFFFFFFFFFFFFFF,
    case Masked >= 16#8000000000000000 of
        true -> Masked - 16#10000000000000000;
        false -> Masked
    end.

-spec normalize_php_num(number()) -> number().
normalize_php_num(N) when
    is_integer(N) andalso (N > 9223372036854775807 orelse N < -9223372036854775808)
->
    int_to_php_float(N);
normalize_php_num(N) ->
    N.

int_to_php_float(N) ->
    try
        erlang:float(N)
    catch
        error:badarg when N < 0 -> -1.7976931348623157e308;
        error:badarg -> 1.7976931348623157e308
    end.

-spec flush_ob_stack(pinchpi_context:ctx()) -> pinchpi_context:ctx().
flush_ob_stack(Ctx) ->
    case erlang:get(pinchpi_ob_stack) of
        [#{prev := Prev, cb := Cb, started := IsStart} | Rest] ->
            Cur = pinchpi_context:get_output(Ctx),
            erlang:put(pinchpi_ob_stack, Rest),
            Flags =
                case IsStart of
                    true -> 9;
                    false -> 8
                end,
            case pinchpi_lib:run_ob_cb(<<"ob_end_flush">>, Cb, Cur, Flags, Ctx) of
                {{throw, _}, Ctx1} ->
                    flush_ob_stack(Ctx1);
                {{fatal, _, _} = FatalSig, Ctx1} ->
                    erlang:put(pinchpi_ob_stack, []),
                    Ctx2 = pinchpi_context:io_op({set_stdout, Prev}, Ctx1),
                    OutFatal = format_uncaught(FatalSig, Prev, Ctx2),
                    pinchpi_context:io_op({set_stdout, OutFatal}, Ctx2);
                {Transformed, Ctx1} ->
                    Ctx2 = pinchpi_context:io_op(
                        {set_stdout, <<Prev/binary, Transformed/binary>>}, Ctx1
                    ),
                    flush_ob_stack(Ctx2)
            end;
        _ ->
            Ctx
    end.

-spec hoist_functions([pinchpi_struct:struct_map()], pinchpi_context:ctx()) ->
    pinchpi_context:ctx().
hoist_functions(AST, Ctx) ->
    lists:foldl(
        fun
            (#{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', name := Name} = FnDef, Acc) ->
                pinchpi_context:register_func(Acc, Name, FnDef);
            (_, Acc) ->
                Acc
        end,
        Ctx,
        AST
    ).

eval_call_raw(
    #{'__struct__' := 'Elixir.PinchPi.AST.Call', name := Name, args := Args} = Node, Ctx
) ->
    set_node_line(Node),
    pinchpi_func:call(Name, Args, Ctx);
eval_call_raw(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.MethodCall',
        target := Target,
        method := Method,
        args := Args,
        nullsafe := NS
    } = Node,
    Ctx
) ->
    set_node_line(Node),
    case eval_node(Target, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Obj, Ctx1} ->
            {MethodName, Ctx2} = resolve_member_name(Method, Ctx1),
            pinchpi_object:call_method(Obj, MethodName, Args, NS, Ctx2)
    end;
eval_call_raw(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.StaticCall',
        class := Class,
        method := Method,
        args := Args
    } = Node,
    Ctx
) ->
    set_node_line(Node),
    pinchpi_object:call_static(Class, Method, Args, Ctx).

set_node_line(Node) ->
    case maps:get(line, Node, undefined) of
        L when is_integer(L), L > 0 -> erlang:put(pinchpi_current_line, L);
        _ -> ok
    end.

unwrap_ref_return({{pinchpi_ref_return, Ref}, Ctx}) ->
    {deref_val(Ref, Ctx), Ctx};
unwrap_ref_return({{pinchpi_ref_fallback, Val}, Ctx}) ->
    {Val, Ctx};
unwrap_ref_return({Res, Ctx}) ->
    {Res, Ctx}.

eval_return_by_ref(Expr, Line, Ctx) ->
    case eval_ref_expr(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {ref, Ref, Ctx1} ->
            {{return, {pinchpi_ref_return, Ref}}, Ctx1};
        {ref_fallback, Val, Ctx1} ->
            {{return, {pinchpi_ref_fallback, Val}}, Ctx1};
        {_, Val, Ctx1} ->
            Ctx2 = emit_php_error(
                8, <<"Only variable references should be returned by reference">>, Line, Ctx1
            ),
            {{return, {pinchpi_ref_fallback, Val}}, Ctx2}
    end.

eval_assign_ref_expr(Expr, Line, Ctx) ->
    case eval_ref_expr(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {ref, Ref, Ctx1} ->
            {ok, Ref, Ctx1};
        {ref_fallback, Val, Ctx1} ->
            {val, Val, Ctx1};
        {val_call, Val, Ctx1} ->
            Ctx2 = emit_php_error(
                8, <<"Only variables should be assigned by reference">>, Line, Ctx1
            ),
            {val, Val, Ctx2};
        {val_other, Val, Ctx1} ->
            {val, Val, Ctx1}
    end.

eval_pass_by_ref_arg(Expr, FuncName, Idx, ParamName, Ctx) ->
    set_node_line(Expr),
    CallLine = current_line(),
    case eval_ref_expr(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {ref, Ref, Ctx1} ->
            {ok, Ref, Ctx1};
        {ref_fallback, Val, Ctx1} ->
            {val, Val, Ctx1};
        {val_call, Val, Ctx1} ->
            Ctx2 = emit_php_error(
                8, <<"Only variables should be passed by reference">>, CallLine, Ctx1
            ),
            {val, Val, Ctx2};
        {val_other, _Val, Ctx1} ->
            IdxBin = integer_to_binary(Idx),
            Msg =
                <<FuncName/binary, "(): Argument #", IdxBin/binary, " ($", ParamName/binary,
                    ") could not be passed by reference">>,
            throw_php_error(<<"Error">>, Msg, Ctx1)
    end.

eval_ref_expr(#{'__struct__' := 'Elixir.PinchPi.AST.AssignRef', var := Target} = Node, Ctx) ->
    case eval_node(Node, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Val, Ctx1} ->
            case Target of
                #{'__struct__' := 'Elixir.PinchPi.AST.Variable'} ->
                    eval_ref_expr(Target, Ctx1);
                _ ->
                    {val_other, Val, Ctx1}
            end
    end;
eval_ref_expr(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.Literal',
        kind := raw,
        value := #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref
    },
    Ctx
) ->
    {ref, Ref, Ctx};
eval_ref_expr(#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name}, Ctx) ->
    {Ref, Ctx1} = pinchpi_context:ensure_var_ref(Ctx, Name),
    {ref, Ref, Ctx1};
eval_ref_expr(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ArrayAccess',
        target := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := <<"GLOBALS">>},
        index := IdxExpr
    },
    Ctx
) when IdxExpr =/= undefined ->
    {Key, Ctx1} = eval_node(IdxExpr, Ctx),
    KeyBin = to_php_string(Key),
    case pinchpi_context:find_var(Ctx1, {global, KeyBin}) of
        {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref} ->
            {ref, Ref, Ctx1};
        Found ->
            InitVal = found_val_or_undef(Found),
            Ref = pinchpi_context:alloc_heap(Ctx1, InitVal),
            {ref, Ref, pinchpi_context:set_var(Ctx1, {global, KeyBin}, {pinchpi_bind_ref, Ref})}
    end;
eval_ref_expr(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := IdxExpr}, Ctx
) when IdxExpr =/= undefined ->
    {Arr0, Ctx1} = eval_or_empty_array(Target, Ctx),
    {Key, Ctx2} = eval_node(IdxExpr, Ctx1),
    ensure_arr_ref(Target, Arr0, Key, Ctx2);
eval_ref_expr(
    #{'__struct__' := 'Elixir.PinchPi.AST.PropAccess', target := Target, prop := Prop}, Ctx
) ->
    {Obj, Ctx1} = eval_node(Target, Ctx),
    {PropName, Ctx2} = resolve_member_name(Prop, Ctx1),
    ensure_obj_prop_ref(Obj, PropName, Ctx2);
eval_ref_expr(#{'__struct__' := Struct} = Node, Ctx) when
    Struct =:= 'Elixir.PinchPi.AST.Call' orelse
        Struct =:= 'Elixir.PinchPi.AST.MethodCall' orelse
        Struct =:= 'Elixir.PinchPi.AST.StaticCall'
->
    case eval_call_raw(Node, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {{pinchpi_ref_return, Ref}, Ctx1} -> {ref, Ref, Ctx1};
        {{pinchpi_ref_fallback, Val}, Ctx1} -> {ref_fallback, Val, Ctx1};
        {Val, Ctx1} -> {val_call, Val, Ctx1}
    end;
eval_ref_expr(Expr, Ctx) ->
    case eval_node(Expr, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {Val, Ctx1} -> {val_other, Val, Ctx1}
    end.

ensure_arr_ref(Target, Arr0, Key, Ctx) ->
    case pinchpi_struct:is_struct(Arr0, 'Elixir.PinchPi.Runtime.Array') of
        true ->
            case pinchpi_array:find(Arr0, Key) of
                {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref} ->
                    {ref, Ref, Ctx};
                Found ->
                    Ref = pinchpi_context:alloc_heap(Ctx, found_val_or_undef(Found)),
                    {_, Ctx1} = assign_target(Target, pinchpi_array:put(Arr0, Key, Ref), Ctx),
                    {ref, Ref, Ctx1}
            end;
        false ->
            {val_other, undefined, Ctx}
    end.

ensure_obj_prop_ref(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', properties := Props}, PropName, Ctx
) ->
    case pinchpi_struct:is_struct(Props, 'Elixir.PinchPi.Runtime.MemRef') of
        true -> ensure_prop_map_ref(Props, PropName, Ctx);
        false -> {val_other, undefined, Ctx}
    end;
ensure_obj_prop_ref(_, _PropName, Ctx) ->
    {val_other, undefined, Ctx}.

ensure_prop_map_ref(Props, PropName, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Props) of
        {ok, Map} when is_map(Map) ->
            CurCls = pinchpi_context:get_current_class(Ctx),
            ActualKey = resolve_obj_write_key(Map, PropName, CurCls),
            case maps:find(ActualKey, Map) of
                {ok, #{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref} ->
                    {ref, Ref, Ctx};
                Found ->
                    Ref = pinchpi_context:alloc_heap(Ctx, found_val_or_undef(Found)),
                    ok = pinchpi_context:write_heap(Ctx, Props, Map#{ActualKey => Ref}),
                    {ref, Ref, Ctx}
            end;
        _ ->
            {val_other, undefined, Ctx}
    end.

found_val_or_undef({ok, V}) -> V;
found_val_or_undef(error) -> undefined.

-spec assign_non_object_index(
    pinchpi_struct:struct_map() | {resolved_prop, term(), binary()},
    term(),
    pinchpi_struct:struct_map() | undefined,
    term(),
    pinchpi_context:ctx()
) -> {term(), pinchpi_context:ctx()}.
assign_non_object_index(Target, CurTarget, IdxExpr, Val, Ctx) when
    is_map(Target) andalso is_binary(CurTarget) andalso IdxExpr =/= undefined
->
    {Key, Ctx2} = eval_node(IdxExpr, Ctx),
    ValBin = to_php_string(Val),
    Ctx2b =
        case byte_size(ValBin) > 1 of
            true ->
                emit_php_error(
                    2, <<"Only the first byte will be assigned to the string offset">>, 1, Ctx2
                );
            false ->
                Ctx2
        end,
    {NewBin, AssignedByte} = set_string_byte(CurTarget, to_string_offset(Key), ValBin),
    {_, Ctx3} = assign_target(Target, NewBin, Ctx2b),
    {AssignedByte, Ctx3};
assign_non_object_index(_Target, CurTarget, _IdxExpr, _Val, Ctx) when
    is_integer(CurTarget) orelse is_float(CurTarget) orelse is_boolean(CurTarget)
->
    throw_php_error(<<"Error">>, <<"Cannot use a scalar value as an array">>, Ctx);
assign_non_object_index(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := ObjTarget} = Target,
    CurTarget,
    IdxExpr,
    Val,
    Ctx
) ->
    {Obj, Ctx0} = eval_quiet(ObjTarget, Ctx),
    case Obj of
        #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} ->
            case pinchpi_object:offset_get_by_ref(Cls, Ctx0) of
                false ->
                    NoticeLine = maps:get(line, Target, current_line()),
                    Msg =
                        <<"Indirect modification of overloaded element of ", Cls/binary,
                            " has no effect">>,
                    Ctx1 = emit_php_error(8, Msg, NoticeLine, Ctx0),
                    {Val, Ctx1};
                true ->
                    assign_non_object_index_std(Target, CurTarget, IdxExpr, Val, Ctx)
            end;
        _ ->
            assign_non_object_index_std(Target, CurTarget, IdxExpr, Val, Ctx)
    end;
assign_non_object_index(Target, CurTarget, IdxExpr, Val, Ctx) ->
    assign_non_object_index_std(Target, CurTarget, IdxExpr, Val, Ctx).

assign_non_object_index_std(Target, CurTarget, IdxExpr, Val, Ctx) ->
    Arr0 =
        case pinchpi_struct:is_struct(CurTarget, 'Elixir.PinchPi.Runtime.Array') of
            true -> CurTarget;
            false -> pinchpi_array:new()
        end,
    {Arr1, Ctx2} = update_array_elem(Arr0, IdxExpr, Val, Ctx),
    {_, Ctx3} = assign_target(Target, Arr1, Ctx2),
    {Val, Ctx3}.

-spec resolve_string_offset(integer() | error, non_neg_integer()) -> integer() | error.
resolve_string_offset(Offset, Len) when is_integer(Offset) andalso Offset < 0 ->
    Len + Offset;
resolve_string_offset(Offset, _) ->
    Offset.

-spec to_string_offset(term()) -> integer() | error.
to_string_offset(K) when is_integer(K) ->
    K;
to_string_offset(K) when is_binary(K) ->
    case string:to_integer(K) of
        {Int, _} when is_integer(Int) -> Int;
        _ -> error
    end;
to_string_offset(_) ->
    error.

-spec set_string_byte(binary(), integer() | error, binary()) -> {binary(), binary()}.
set_string_byte(Bin, RawOffset, ValBin) when is_integer(RawOffset) ->
    Len = byte_size(Bin),
    Offset = resolve_string_offset(RawOffset, Len),
    Byte =
        case ValBin of
            <<B, _/binary>> -> B;
            <<>> -> $\s
        end,
    case Offset >= 0 of
        true when Offset < Len ->
            <<Pre:Offset/binary, _, Post/binary>> = Bin,
            {<<Pre/binary, Byte, Post/binary>>, <<Byte>>};
        true ->
            PadLen = Offset - Len,
            Pad = binary:copy(<<" ">>, PadLen),
            {<<Bin/binary, Pad/binary, Byte>>, <<Byte>>};
        false ->
            {Bin, <<Byte>>}
    end;
set_string_byte(Bin, _, _) ->
    {Bin, <<>>}.

check_assign_ref_target(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := ObjTarget}, Line, Ctx
) ->
    {Obj, Ctx0} = eval_quiet(ObjTarget, Ctx),
    case Obj of
        #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} ->
            Ctx1 =
                case pinchpi_object:offset_get_by_ref(Cls, Ctx0) of
                    false ->
                        Msg =
                            <<"Indirect modification of overloaded element of ", Cls/binary,
                                " has no effect">>,
                        emit_php_error(8, Msg, Line, Ctx0);
                    true ->
                        Ctx0
                end,
            throw_php_error(
                <<"Error">>,
                <<"Cannot assign by reference to an array dimension of an object">>,
                Ctx1
            );
        _ ->
            {ok, Ctx0}
    end;
check_assign_ref_target(_, _, Ctx) ->
    {ok, Ctx}.

eval_compound_array_assign(ArrTarget, IdxExpr, Target, Op, Right, Ctx) ->
    {CurTarget, Ctx1} = eval_or_empty_array(ArrTarget, Ctx),
    case pinchpi_struct:is_struct(CurTarget, 'Elixir.PinchPi.Runtime.Object') of
        true ->
            {Key, CtxK} = eval_opt_idx(IdxExpr, Ctx1),
            eval_compound_obj_assign(CurTarget, Key, Op, Right, CtxK);
        false ->
            {LVal, Ctx2} = eval_node(Target, Ctx),
            eval_compound_rhs_and_store(LVal, Op, Right, Ctx2, fun(NewVal, Ctx4) ->
                assign_target(Target, NewVal, Ctx4)
            end)
    end.

eval_compound_obj_assign(CurTarget, Key, Op, Right, CtxK) ->
    case eval_obj_offset_get(CurTarget, Key, CtxK) of
        {{throw, _} = Sig, Ctx2} ->
            {Sig, Ctx2};
        {LVal, Ctx2} ->
            eval_compound_rhs_and_store(LVal, Op, Right, Ctx2, fun(NewVal, Ctx4) ->
                eval_obj_offset_set(CurTarget, Key, NewVal, Ctx4)
            end)
    end.

eval_obj_offset_set(Obj, Key, Val, Ctx) ->
    case
        pinchpi_object:call_method(
            Obj, <<"offsetSet">>, [raw_literal_arg(Key), raw_literal_arg(Val)], false, Ctx
        )
    of
        {{throw, _} = Sig, Ctx1} -> {Sig, Ctx1};
        {_, Ctx1} -> {Val, Ctx1}
    end.

eval_compound_rhs_and_store(LVal, Op, Right, Ctx, StoreFun) ->
    case eval_node(Right, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {RVal, Ctx1} ->
            case eval_binop_checked(Op, LVal, RVal, Ctx1) of
                {{throw, _} = Sig, Ctx2} -> {Sig, Ctx2};
                {NewVal, Ctx2} -> StoreFun(NewVal, Ctx2)
            end
    end.

eval_obj_offset_get(Obj, Key, Ctx) ->
    pinchpi_object:call_method(Obj, <<"offsetGet">>, [raw_literal_arg(Key)], false, Ctx).

raw_literal_arg(Val) ->
    pinchpi_struct:ast(arg, #{value => pinchpi_struct:ast(literal, #{value => Val, kind => raw})}).
