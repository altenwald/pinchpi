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
            Form = compile_fun_form(FnAtom, Body),
            FnDef1 = FnDef#{body := Body#{compiled_mfa => {Mod, FnAtom}}},
            {FnDef1, [Form | FormsAcc], [{FnAtom, 1} | ExpAcc]};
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
    {ExprForm, _Vc} = compile_node(Body, {var, 1, 'Ctx0'}, 1),
    {function, 1, FnAtom, 1, [{clause, 1, [{var, 1, 'Ctx0'}], [], [ExprForm]}]}.

compile_node(#{'__struct__' := 'Elixir.PinchPi.AST.Block', stmts := Stmts}, CtxVar, Vc) ->
    compile_stmts(Stmts, CtxVar, Vc);
compile_node(#{'__struct__' := 'Elixir.PinchPi.AST.Literal', value := Val}, CtxVar, Vc) when
    is_integer(Val), Val > 9223372036854775807
->
    {{tuple, 1, [{float, 1, float(Val)}, CtxVar]}, Vc};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Literal', kind := K, value := Val}, CtxVar, Vc
) when
    K =:= int; K =:= float; K =:= string; K =:= bool; K =:= null
->
    Lit =
        case K of
            null -> {atom, 1, undefined};
            _ -> erl_parse:abstract(Val)
        end,
    {{tuple, 1, [Lit, CtxVar]}, Vc};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name, line := Line}, CtxVar, Vc
) when is_binary(Name) ->
    Args = [erl_parse:abstract(Name), {integer, 1, Line}, CtxVar],
    {remote_call(pinchpi_eval, lookup_var, Args), Vc};
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.Assign',
        var := #{'__struct__' := 'Elixir.PinchPi.AST.Variable', name := Name},
        expr := Expr
    },
    CtxVar,
    Vc
) when is_binary(Name) ->
    {ValV, C1, Vc1} = fresh_pair(Vc),
    {EForm, Vc2} = compile_node(Expr, CtxVar, Vc1),
    SetCall = remote_call(pinchpi_context, set_var, [C1, erl_parse:abstract(Name), ValV]),
    {wrap_sig_case(EForm, ValV, C1, {tuple, 1, [ValV, SetCall]}, Vc2), Vc2};
compile_node(#{'__struct__' := 'Elixir.PinchPi.AST.ReturnStmt', expr := undefined}, CtxVar, Vc) ->
    {{tuple, 1, [{tuple, 1, [{atom, 1, return}, {atom, 1, undefined}]}, CtxVar]}, Vc};
compile_node(#{'__struct__' := 'Elixir.PinchPi.AST.ReturnStmt', expr := Expr}, CtxVar, Vc) ->
    {ValV, C1, Vc1} = fresh_pair(Vc),
    {EForm, Vc2} = compile_node(Expr, CtxVar, Vc1),
    RetTuple = {tuple, 1, [{tuple, 1, [{atom, 1, return}, ValV]}, C1]},
    {wrap_sig_case(EForm, ValV, C1, RetTuple, Vc2), Vc2};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.UnaryOp', op := '!', expr := Expr}, CtxVar, Vc
) ->
    {ValV, C1, Vc1} = fresh_pair(Vc),
    {EForm, Vc2} = compile_node(Expr, CtxVar, Vc1),
    BoolCall = remote_call(pinchpi_eval, to_php_bool, [ValV]),
    {wrap_sig_case(EForm, ValV, C1, {tuple, 1, [{op, 1, 'not', BoolCall}, C1]}, Vc2), Vc2};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.BinaryOp', op := Op, left := L, right := R},
    CtxVar,
    Vc
) when Op =:= '==='; Op =:= '!==' ->
    {LV, C1, Vc1} = fresh_pair(Vc),
    {RV, C2, Vc2} = fresh_pair(Vc1),
    {LForm, Vc3} = compile_node(L, CtxVar, Vc2),
    {RForm, Vc4} = compile_node(R, C1, Vc3),
    ErlOp =
        case Op of
            '===' -> '=:=';
            '!==' -> '=/='
        end,
    Inner = wrap_sig_case(RForm, RV, C2, {tuple, 1, [{op, 1, ErlOp, LV, RV}, C2]}, Vc4),
    {wrap_sig_case(LForm, LV, C1, Inner, Vc4), Vc4};
compile_node(
    #{
        '__struct__' := 'Elixir.PinchPi.AST.IfStmt',
        'cond' := Cond,
        then_branch := Then,
        else_branch := Else
    },
    CtxVar,
    Vc
) ->
    {CV, C1, Vc1} = fresh_pair(Vc),
    {CondForm, Vc2} = compile_node(Cond, CtxVar, Vc1),
    {ThenForm, Vc3} = compile_node(Then, C1, Vc2),
    {ElseForm, Vc4} = compile_else(Else, C1, Vc3),
    BoolCall = remote_call(pinchpi_eval, to_php_bool, [CV]),
    Branch =
        {'case', 1, BoolCall, [
            {clause, 1, [{atom, 1, true}], [], [ThenForm]},
            {clause, 1, [{atom, 1, false}], [], [ElseForm]}
        ]},
    {wrap_sig_case(CondForm, CV, C1, Branch, Vc4), Vc4};
compile_node(
    #{'__struct__' := 'Elixir.PinchPi.AST.Call', name := Name, args := Args}, CtxVar, Vc
) when is_binary(Name) ->
    CallArgs = [erl_parse:abstract(Name), erl_parse:abstract(Args), CtxVar],
    {remote_call(pinchpi_func, call, CallArgs), Vc};
compile_node(Node, CtxVar, Vc) ->
    {remote_call(pinchpi_eval, eval_expr, [erl_parse:abstract(Node), CtxVar]), Vc}.

compile_else(undefined, CtxVar, Vc) ->
    {{tuple, 1, [{atom, 1, undefined}, CtxVar]}, Vc};
compile_else(Else, CtxVar, Vc) ->
    compile_node(Else, CtxVar, Vc).

compile_stmts([], CtxVar, Vc) ->
    compile_else(undefined, CtxVar, Vc);
compile_stmts([Stmt], CtxVar, Vc) ->
    compile_node(Stmt, CtxVar, Vc);
compile_stmts([Stmt | Rest], CtxVar, Vc) ->
    {ValV, C1, Vc1} = fresh_pair(Vc),
    {SForm, Vc2} = compile_node(Stmt, CtxVar, Vc1),
    {RestForm, Vc3} = compile_stmts(Rest, C1, Vc2),
    ExtraClauses = [
        sig_clause(return, Vc3),
        sig_clause(fatal, Vc3),
        sig_clause(break, Vc3),
        sig_clause(continue, Vc3)
    ],
    {wrap_sig_case(SForm, ValV, C1, RestForm, Vc3, ExtraClauses), Vc3}.

wrap_sig_case(ExprForm, ValVar, CtxVar, BodyForm, Vc) ->
    wrap_sig_case(ExprForm, ValVar, CtxVar, BodyForm, Vc, []).

wrap_sig_case(ExprForm, ValVar, CtxVar, BodyForm, Vc, ExtraClauses) ->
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
    SigV = {var, 1, list_to_atom("Sig_" ++ integer_to_list(Vc) ++ "_" ++ atom_to_list(Tag))},
    CtxV = {var, 1, list_to_atom("Sc_" ++ integer_to_list(Vc) ++ "_" ++ atom_to_list(Tag))},
    Pat =
        case Tag of
            fatal -> {tuple, 1, [{atom, 1, fatal}, {var, 1, '_'}, {var, 1, '_'}]};
            _ -> pair({atom, 1, Tag}, {var, 1, '_'})
        end,
    {clause, 1, [pair({match, 1, SigV, Pat}, CtxV)], [], [pair(SigV, CtxV)]}.

fresh_pair(Vc) ->
    N = integer_to_list(Vc),
    {{var, 1, list_to_atom("V" ++ N)}, {var, 1, list_to_atom("C" ++ N)}, Vc + 1}.
