-module(pinchpi_compiler).

-export([
    compile_ast/2,
    call_compiled/3
]).

-callback compiled_entry(term()) -> term().
-optional_callbacks([compiled_entry/1]).

-spec call_compiled(module(), atom(), pinchpi_context:ctx()) ->
    {term(), pinchpi_context:ctx()}.
call_compiled(Mod, FnAtom, Ctx) ->
    Mod:FnAtom(Ctx).

-spec compile_ast(binary(), term()) -> term().
compile_ast(FilePath, AST) ->
    Mod = mod_name(FilePath, AST),
    {AST1, FunForms, Exports} = collect_funs(AST, Mod, 0, [], []),
    case code:is_loaded(Mod) of
        false -> compile_and_load(Mod, AST, AST1, FunForms, Exports);
        _ -> AST1
    end.

mod_name(FilePath, AST) ->
    Hash = erlang:phash2({FilePath, AST}),
    list_to_atom("pinchpi_c_" ++ integer_to_list(Hash)).

compile_and_load(_Mod, AST, _AST1, [], _Exports) ->
    AST;
compile_and_load(Mod, AST, AST1, FunForms, Exports) ->
    Forms =
        [
            {attribute, 1, module, Mod},
            {attribute, 1, export, Exports}
        ] ++ lists:reverse(FunForms),
    case compile:forms(Forms, [binary, no_copt, no_bool_opt, no_ssa_opt]) of
        {ok, Mod, Bin} ->
            _ = code:load_binary(Mod, atom_to_list(Mod) ++ ".erl", Bin),
            AST1;
        _ ->
            AST
    end.

collect_funs(
    #{'__struct__' := 'Elixir.PinchPi.AST.FunctionDef', body := Body} = FnDef,
    Mod,
    Idx,
    FormsAcc,
    ExpAcc
) when is_map(Body) ->
    case should_compile(FnDef, Body) of
        true ->
            FnAtom = list_to_atom("fn_" ++ integer_to_list(Idx)),
            {MainForm, ExtraForms} = compile_fun_form(FnAtom, Body),
            FnDef1 = FnDef#{body := Body#{compiled_mfa => {Mod, FnAtom}}},
            {FnDef1, ExtraForms ++ [MainForm | FormsAcc], [{FnAtom, 1} | ExpAcc]};
        false ->
            {FnDef, FormsAcc, ExpAcc}
    end;
collect_funs(Map, Mod, Idx, FormsAcc, ExpAcc) when is_map(Map) ->
    Keys = maps:keys(Map),
    {Vals, FA1, EA1} = collect_list([maps:get(K, Map) || K <- Keys], Mod, Idx, FormsAcc, ExpAcc),
    {maps:from_list(lists:zip(Keys, Vals)), FA1, EA1};
collect_funs(List, Mod, Idx, FormsAcc, ExpAcc) when is_list(List) ->
    collect_list(List, Mod, Idx, FormsAcc, ExpAcc);
collect_funs(Other, _Mod, _Idx, FormsAcc, ExpAcc) ->
    {Other, FormsAcc, ExpAcc}.

collect_list(List, Mod, Idx, FormsAcc, ExpAcc) ->
    {RevList, FA2, EA2} = lists:foldl(
        fun(E, {Acc, FA, EA}) ->
            NextIdx = Idx + length(FA),
            {E1, FA1, EA1} = collect_funs(E, Mod, NextIdx, FA, EA),
            {[E1 | Acc], FA1, EA1}
        end,
        {[], FormsAcc, ExpAcc},
        List
    ),
    {lists:reverse(RevList), FA2, EA2}.

should_compile(FnDef, Body) ->
    not maps:get(by_ref, FnDef, false) andalso
        not maps:get(has_yield, Body, false) andalso
        not has_unsupported_construct(Body).

has_unsupported_construct(#{'__struct__' := S}) when
    S =:= 'Elixir.PinchPi.AST.GotoStmt';
    S =:= 'Elixir.PinchPi.AST.LabelStmt';
    S =:= 'Elixir.PinchPi.AST.ClosureExpr'
->
    true;
has_unsupported_construct(#{'__struct__' := 'Elixir.PinchPi.AST.Call', name := N}) when
    N =:= <<"eval">>; N =:= <<"compact">>; N =:= <<"extract">>; N =:= <<"get_defined_vars">>
->
    true;
has_unsupported_construct(M) when is_map(M) ->
    maps:fold(fun(_K, V, Acc) -> Acc orelse has_unsupported_construct(V) end, false, M);
has_unsupported_construct(L) when is_list(L) ->
    lists:any(fun has_unsupported_construct/1, L);
has_unsupported_construct(_) ->
    false.

compile_fun_form(FnAtom, Body) ->
    St0 = #{vc => 1, lc => 0, prefix => atom_to_list(FnAtom), helpers => []},
    {ExprForm, St1} = compile_node(Body, {var, 1, 'Ctx0'}, St0),
    Main = {function, 1, FnAtom, 1, [{clause, 1, [{var, 1, 'Ctx0'}], [], [ExprForm]}]},
    {Main, maps:get(helpers, St1)}.

compile_node(#{'__struct__' := 'Elixir.PinchPi.AST.Block', stmts := Stmts}, CtxVar, St) ->
    compile_stmts(Stmts, CtxVar, St);
compile_node(#{'__struct__' := 'Elixir.PinchPi.AST.InlineHtml', text := Text}, CtxVar, St) ->
    Call = remote_call(pinchpi_context, write_output, [CtxVar, erl_parse:abstract(Text)]),
    {pair({atom, 1, undefined}, Call), St};
compile_node(#{'__struct__' := 'Elixir.PinchPi.AST.EchoStmt', exprs := Exprs}, CtxVar, St) ->
    compile_echo_list(Exprs, CtxVar, St);
compile_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', value := Val}, CtxVar, St) when
    is_integer(Val), Val > 9223372036854775807
->
    {pair({float, 1, float(Val)}, CtxVar), St};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := K, value := Val}, CtxVar, St
) when K =:= int; K =:= float; K =:= string; K =:= bool; K =:= null ->
    Lit =
        case K of
            null -> {atom, 1, undefined};
            _ -> erl_parse:abstract(Val)
        end,
    {pair(Lit, CtxVar), St};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name, line := Line}, CtxVar, St
) when is_binary(Name) ->
    Args = [erl_parse:abstract(Name), {integer, 1, Line}, CtxVar],
    {remote_call(pinchpi_eval, lookup_var, Args), St};
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.Assign',
        var := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name},
        expr := Expr
    },
    CtxVar,
    St
) when is_binary(Name) ->
    {ValV, C1, St1} = fresh_pair(St),
    {EForm, St2} = compile_node(Expr, CtxVar, St1),
    {wrap_sig_case(EForm, ValV, C1, pair(ValV, set_var_call(C1, Name, ValV)), St2), St2};
compile_node(#{'__struct__' := 'Elixir.PinchPi.AST.ReturnStmt', expr := undefined}, CtxVar, St) ->
    {pair(pair({atom, 1, return}, {atom, 1, undefined}), CtxVar), St};
compile_node(#{'__struct__' := 'Elixir.PinchPi.AST.ReturnStmt', expr := Expr}, CtxVar, St) ->
    {ValV, C1, St1} = fresh_pair(St),
    {EForm, St2} = compile_node(Expr, CtxVar, St1),
    RetTuple = pair(pair({atom, 1, return}, ValV), C1),
    {wrap_sig_case(EForm, ValV, C1, RetTuple, St2), St2};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.UnaryOp', op := '!', expr := Expr}, CtxVar, St
) ->
    {ValV, C1, St1} = fresh_pair(St),
    {EForm, St2} = compile_node(Expr, CtxVar, St1),
    {wrap_sig_case(EForm, ValV, C1, pair({op, 1, 'not', bool_call(ValV)}, C1), St2), St2};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := Op, left := L, right := R},
    CtxVar,
    St
) when Op =:= '&&'; Op =:= 'and'; Op =:= '||'; Op =:= 'or' ->
    compile_short_circuit(Op, L, R, CtxVar, St);
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := Op, left := L, right := R},
    CtxVar,
    St
) when Op =:= '==='; Op =:= '!==' ->
    {LV, C1, St1} = fresh_pair(St),
    {RV, C2, St2} = fresh_pair(St1),
    {LForm, St3} = compile_node(L, CtxVar, St2),
    {RForm, St4} = compile_node(R, C1, St3),
    ErlOp =
        case Op of
            '===' -> '=:=';
            '!==' -> '=/='
        end,
    Inner = wrap_sig_case(RForm, RV, C2, pair({op, 1, ErlOp, LV, RV}, C2), St4),
    {wrap_sig_case(LForm, LV, C1, Inner, St4), St4};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := Op, left := L, right := R},
    CtxVar,
    St
) when Op =/= '??', Op =/= instanceof ->
    {LV, C1, St1} = fresh_pair(St),
    {RV, C2, St2} = fresh_pair(St1),
    {LForm, St3} = compile_node(L, CtxVar, St2),
    {RForm, St4} = compile_node(R, C1, St3),
    BinCall = remote_call(pinchpi_eval, eval_binop_checked, [{atom, 1, Op}, LV, RV, C2]),
    Inner = wrap_sig_case(RForm, RV, C2, BinCall, St4),
    {wrap_sig_case(LForm, LV, C1, Inner, St4), St4};
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.PropAccess',
        target := Target,
        prop := Prop,
        nullsafe := NS
    },
    CtxVar,
    St
) when is_binary(Prop) ->
    {ObjV, C1, St1} = fresh_pair(St),
    {TForm, St2} = compile_node(Target, CtxVar, St1),
    GetCall = remote_call(pinchpi_object, get_prop, [
        ObjV, erl_parse:abstract(Prop), {atom, 1, NS}, C1
    ]),
    {wrap_sig_case(TForm, ObjV, C1, GetCall, St2), St2};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.ArrayAccess', target := Target, index := Idx} = Node,
    CtxVar,
    St
) when Idx =/= undefined ->
    {TV, C1, St1} = fresh_pair(St),
    {KV, C2, St2} = fresh_pair(St1),
    {TForm, St3} = compile_node(Target, CtxVar, St2),
    {IForm, St4} = compile_node(Idx, C1, St3),
    {FallbackForm, St5} = fallback_eval(Node, C2, St4),
    IdxGet = pair(remote_call(pinchpi_eval, eval_index_get, [TV, KV]), C2),
    Branch = case_is_array(TV, IdxGet, FallbackForm),
    Inner = wrap_sig_case(IForm, KV, C2, Branch, St5),
    {wrap_sig_case(TForm, TV, C1, Inner, St5), St5};
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.IssetExpr',
        exprs := [#{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name}]
    },
    CtxVar,
    St
) when is_binary(Name) ->
    Call = remote_call(pinchpi_context, isset_var, [CtxVar, erl_parse:abstract(Name)]),
    {pair(Call, CtxVar), St};
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.IssetExpr',
        exprs := [
            #{
                '__struct__' := 'Elixir.PinchPi.AST.ArrayAccess',
                target := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name},
                index := Idx
            }
        ]
    } = Node,
    CtxVar,
    St
) when is_binary(Name), Idx =/= undefined ->
    {KV, C1, St1} = fresh_pair(St),
    {IForm, St2} = compile_node(Idx, CtxVar, St1),
    GetVar = remote_call(pinchpi_context, get_var, [C1, erl_parse:abstract(Name)]),
    {FallbackForm, St3} = fallback_eval(Node, C1, St2),
    ArrGet = remote_call(pinchpi_array, get, [GetVar, KV]),
    NotUndef = {op, 1, '=/=', ArrGet, {atom, 1, undefined}},
    Branch = case_is_array(GetVar, pair(NotUndef, C1), FallbackForm),
    {wrap_sig_case(IForm, KV, C1, Branch, St3), St3};
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.MethodCall',
        target := Target,
        method := Method,
        args := Args,
        nullsafe := NS
    },
    CtxVar,
    St
) when is_binary(Method), is_list(Args) ->
    {ObjV, C1, St1} = fresh_pair(St),
    {TForm, St2} = compile_node(Target, CtxVar, St1),
    CallArgs = [ObjV | call_tail_args(Method, Args, [{atom, 1, NS}, C1])],
    UnwrapCall = unwrap_call(remote_call(pinchpi_object, call_method, CallArgs)),
    {wrap_sig_case(TForm, ObjV, C1, UnwrapCall, St2), St2};
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.StaticCall',
        class := Class,
        method := Method,
        args := Args
    },
    CtxVar,
    St
) when is_binary(Class), is_binary(Method), is_list(Args) ->
    CallArgs = [erl_parse:abstract(Class) | call_tail_args(Method, Args, [CtxVar])],
    {unwrap_call(remote_call(pinchpi_object, call_static, CallArgs)), St};
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.IfStmt',
        'cond' := Cond,
        then_branch := Then,
        else_branch := Else
    },
    CtxVar,
    St
) ->
    {CV, C1, St1} = fresh_pair(St),
    {CondForm, St2} = compile_node(Cond, CtxVar, St1),
    {ThenForm, St3} = compile_node(Then, C1, St2),
    {ElseForm, St4} = compile_else(Else, C1, St3),
    Branch = case_bool(CV, ThenForm, ElseForm),
    {wrap_sig_case(CondForm, CV, C1, Branch, St4), St4};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.WhileStmt', 'cond' := Cond, body := Body},
    CtxVar,
    St
) ->
    compile_while(Cond, Body, CtxVar, St);
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ForeachStmt',
        expr := Expr,
        key := undefined,
        value := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ValName},
        by_ref := false,
        body := Body
    } = Node,
    CtxVar,
    St
) when is_binary(ValName) ->
    compile_foreach(Expr, undefined, ValName, Body, Node, CtxVar, St);
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.ForeachStmt',
        expr := Expr,
        key := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := KName},
        value := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := ValName},
        by_ref := false,
        body := Body
    } = Node,
    CtxVar,
    St
) when is_binary(KName), is_binary(ValName) ->
    compile_foreach(Expr, KName, ValName, Body, Node, CtxVar, St);
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Call', name := Name, args := Args}, CtxVar, St
) when is_binary(Name), is_list(Args) ->
    CallArgs = [erl_parse:abstract(Name), erl_parse:abstract(Args), CtxVar],
    {remote_call(pinchpi_func, call, CallArgs), St};
compile_node(Node, CtxVar, St) ->
    fallback_eval(Node, CtxVar, St).

fallback_eval(Node, CtxVar, St) ->
    {remote_call(pinchpi_eval, eval_expr, [erl_parse:abstract(Node), CtxVar]), St}.

compile_short_circuit(Op, L, R, CtxVar, St) ->
    IsAnd = (Op =:= '&&') orelse (Op =:= 'and'),
    {LV, C1, St1} = fresh_pair(St),
    {RV, C2, St2} = fresh_pair(St1),
    {LForm, St3} = compile_node(L, CtxVar, St2),
    {RForm, St4} = compile_node(R, C1, St3),
    RBool = pair(remote_call(pinchpi_eval, to_php_bool, [RV]), C2),
    RCase = wrap_sig_case(RForm, RV, C2, RBool, St4),
    LBool = remote_call(pinchpi_eval, to_php_bool, [LV]),
    {ShortBool, ContBool} =
        case IsAnd of
            true -> {false, true};
            false -> {true, false}
        end,
    Branch =
        {'case', 1, LBool, [
            {clause, 1, [{atom, 1, ShortBool}], [], [pair({atom, 1, ShortBool}, C1)]},
            {clause, 1, [{atom, 1, ContBool}], [], [RCase]}
        ]},
    {wrap_sig_case(LForm, LV, C1, Branch, St4), St4}.

compile_echo_list([], CtxVar, St) ->
    {pair({atom, 1, undefined}, CtxVar), St};
compile_echo_list([E | Rest], CtxVar, St) ->
    {ValV, C1, St1} = fresh_pair(St),
    {SV, C2, St2} = fresh_pair(St1),
    {EForm, St3} = compile_node(E, CtxVar, St2),
    StrCall = remote_call(pinchpi_eval, to_php_string_ctx, [ValV, C1]),
    WriteCall = remote_call(pinchpi_context, write_output, [C2, SV]),
    {RestForm, St4} = compile_echo_list(Rest, WriteCall, St3),
    Inner = wrap_sig_case(StrCall, SV, C2, RestForm, St4),
    {wrap_sig_case(EForm, ValV, C1, Inner, St4), St4}.

compile_while(Cond, Body, CtxVar, St) ->
    {LoopFn, St1} = fresh_loop_name(St, "while"),
    Lc0 = {var, 1, 'LCtx'},
    {CV, C1, St2} = fresh_pair(St1),
    {CondForm, St3} = compile_node(Cond, Lc0, St2),
    {BodyForm, St4} = compile_node(Body, C1, St3),
    BodyCase = compile_loop_body_case(BodyForm, local_call(LoopFn, [C1]), C1, St4),
    CondBranch = case_bool(CV, BodyCase, pair({atom, 1, undefined}, C1)),
    LoopBody = wrap_sig_case(CondForm, CV, C1, CondBranch, St4),
    Helper = {function, 1, LoopFn, 1, [{clause, 1, [Lc0], [], [LoopBody]}]},
    St5 = add_helper(St4, Helper),
    {local_call(LoopFn, [CtxVar]), St5}.

compile_foreach(Expr, KeyName, ValName, Body, OrigNode, CtxVar, St) ->
    {LoopFn, St1} = fresh_loop_name(St, "foreach"),
    {ArrV, C1, St2} = fresh_pair(St1),
    {EForm, St3} = compile_node(Expr, CtxVar, St2),
    {ItemsVar, C2, St4} = fresh_pair(St3),
    {KeyVar, ValVar, St4b} = fresh_pair(St4),
    {_, C2b, St5} = fresh_pair(St4b),
    {BodyForm, St6} = compile_node(Body, C2b, St5),
    StepBody = compile_loop_body_case(
        BodyForm, local_call(LoopFn, [ItemsVar, C2b]), C2b, St6
    ),
    SetVal = set_var_call(C2, ValName, ValVar),
    BindCtx =
        case KeyName of
            undefined -> SetVal;
            _ -> set_var_call(SetVal, KeyName, KeyVar)
        end,
    ClauseDone = {clause, 1, [{nil, 1}, C2], [], [pair({atom, 1, undefined}, C2)]},
    ClauseStep =
        {clause, 1, [{cons, 1, pair(KeyVar, ValVar), ItemsVar}, C2], [], [
            {match, 1, C2b, BindCtx},
            StepBody
        ]},
    Helper = {function, 1, LoopFn, 2, [ClauseDone, ClauseStep]},
    St7 = add_helper(St6, Helper),
    ToListCall = remote_call(pinchpi_array, to_list, [ArrV]),
    {FallbackForm, St8} = fallback_eval(OrigNode, C1, St7),
    ArrBranch = case_is_array(ArrV, local_call(LoopFn, [ToListCall, C1]), FallbackForm),
    {wrap_sig_case(EForm, ArrV, C1, ArrBranch, St8), St8}.

call_tail_args(Name, Args, Tail) ->
    [erl_parse:abstract(Name), erl_parse:abstract(Args) | Tail].

local_call(Fn, Args) ->
    {call, 1, {atom, 1, Fn}, Args}.

case_is_array(ExprForm, ArrForm, FallbackForm) ->
    {'case', 1, ExprForm, [
        {clause, 1, [arr_type_pat()], [], [ArrForm]},
        {clause, 1, [{var, 1, '_'}], [], [FallbackForm]}
    ]}.

arr_type_pat() ->
    {map, 1, [
        {map_field_exact, 1, {atom, 1, '__struct__'}, {atom, 1, 'Elixir.PinchPi.Runtime.Array'}}
    ]}.

set_var_call(CtxForm, Name, ValForm) ->
    remote_call(pinchpi_context, set_var, [CtxForm, erl_parse:abstract(Name), ValForm]).

bool_call(ValForm) ->
    remote_call(pinchpi_eval, to_php_bool, [ValForm]).

unwrap_call(CallForm) ->
    remote_call(pinchpi_eval, unwrap_ref_return, [CallForm]).

case_bool(ValForm, TrueForm, FalseForm) ->
    {'case', 1, bool_call(ValForm), [
        {clause, 1, [{atom, 1, true}], [], [TrueForm]},
        {clause, 1, [{atom, 1, false}], [], [FalseForm]}
    ]}.

compile_loop_body_case(BodyForm, RecurCall, CtxVar, St) ->
    Vc = maps:get(vc, St),
    {'case', 1, BodyForm, [
        sig_clause(return, Vc),
        sig_clause(throw, Vc),
        sig_clause(exit, Vc),
        sig_clause(fatal, Vc),
        {clause, 1, [pair(pair({atom, 1, break}, {integer, 1, 1}), CtxVar)], [], [
            pair({atom, 1, undefined}, CtxVar)
        ]},
        {clause, 1, [pair(pair({atom, 1, break}, {var, 1, 'BLvl'}), CtxVar)], [], [
            pair(pair({atom, 1, break}, {op, 1, '-', {var, 1, 'BLvl'}, {integer, 1, 1}}), CtxVar)
        ]},
        {clause, 1, [pair(pair({atom, 1, continue}, {integer, 1, 1}), CtxVar)], [], [RecurCall]},
        {clause, 1, [pair(pair({atom, 1, continue}, {var, 1, 'CLvl'}), CtxVar)], [], [
            pair(
                pair({atom, 1, continue}, {op, 1, '-', {var, 1, 'CLvl'}, {integer, 1, 1}}),
                CtxVar
            )
        ]},
        {clause, 1, [pair({var, 1, '_'}, CtxVar)], [], [RecurCall]}
    ]}.

compile_else(undefined, CtxVar, St) ->
    {pair({atom, 1, undefined}, CtxVar), St};
compile_else(Else, CtxVar, St) ->
    compile_node(Else, CtxVar, St).

compile_stmts([], CtxVar, St) ->
    compile_else(undefined, CtxVar, St);
compile_stmts([Stmt], CtxVar, St) ->
    compile_node(Stmt, CtxVar, St);
compile_stmts([Stmt | Rest], CtxVar, St) ->
    {ValV, C1, St1} = fresh_pair(St),
    {SForm, St2} = compile_node(Stmt, CtxVar, St1),
    {RestForm, St3} = compile_stmts(Rest, C1, St2),
    Vc = maps:get(vc, St3),
    ExtraClauses = [
        sig_clause(return, Vc),
        sig_clause(fatal, Vc),
        sig_clause(break, Vc),
        sig_clause(continue, Vc)
    ],
    {wrap_sig_case(SForm, ValV, C1, RestForm, St3, ExtraClauses), St3}.

wrap_sig_case(ExprForm, ValVar, CtxVar, BodyForm, St) ->
    wrap_sig_case(ExprForm, ValVar, CtxVar, BodyForm, St, []).

wrap_sig_case(ExprForm, ValVar, CtxVar, BodyForm, St, ExtraClauses) ->
    Vc = maps:get(vc, St),
    {'case', 1, ExprForm,
        ExtraClauses ++
            [
                sig_clause(throw, Vc),
                sig_clause(exit, Vc),
                {clause, 1, [pair(ValVar, CtxVar)], [], [BodyForm]}
            ]}.

remote_call(Mod, Fn, Args) ->
    {call, 1, {remote, 1, {atom, 1, Mod}, {atom, 1, Fn}}, Args}.

pair(A, B) ->
    {tuple, 1, [A, B]}.

sig_clause(Tag, Vc) ->
    Suffix = integer_to_list(Vc) ++ "_" ++ atom_to_list(Tag),
    SigV = {var, 1, list_to_atom("Sig_" ++ Suffix)},
    CtxV = {var, 1, list_to_atom("Sc_" ++ Suffix)},
    Pat =
        case Tag of
            fatal -> {tuple, 1, [{atom, 1, fatal}, {var, 1, '_'}, {var, 1, '_'}]};
            _ -> pair({atom, 1, Tag}, {var, 1, '_'})
        end,
    {clause, 1, [pair({match, 1, SigV, Pat}, CtxV)], [], [pair(SigV, CtxV)]}.

fresh_pair(#{vc := Vc} = St) ->
    N = integer_to_list(Vc),
    {{var, 1, list_to_atom("V" ++ N)}, {var, 1, list_to_atom("C" ++ N)}, St#{vc := Vc + 1}}.

fresh_loop_name(#{lc := Lc, prefix := Prefix} = St, Kind) ->
    Name = list_to_atom(Prefix ++ "_" ++ Kind ++ "_" ++ integer_to_list(Lc)),
    {Name, St#{lc := Lc + 1}}.

add_helper(#{helpers := H} = St, Form) ->
    St#{helpers := [Form | H]}.
