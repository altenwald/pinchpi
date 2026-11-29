-module(pinchpi_parser_decl).

-export([
    parse_attr_list/1,
    parse_name/1,
    parse_type/1,
    parse_type_opt/1,
    parse_return_type_opt/1,
    parse_param_list/1,
    parse_extends_opt/1,
    parse_implements_opt/1,
    parse_function_def/3,
    parse_class_like/3,
    parse_class_members/1,
    parse_const_decls/1
]).

-spec ast(atom(), map()) -> pinchpi_struct:struct_map().
ast(Kind, Fields) ->
    pinchpi_struct:ast(Kind, Fields).

%%--------------------------------------------------------------------
%% Attributes: #[Attr1(arg), Attr2]
%%--------------------------------------------------------------------

-spec parse_attr_list([pinchpi_lexer:token()]) ->
    {[pinchpi_struct:struct_map()], [pinchpi_lexer:token()]}.
parse_attr_list([{t_attribute, _} | Rest]) ->
    {Group, Rest1} = parse_attr_group(Rest, []),
    {More, Rest2} = parse_attr_list(Rest1),
    {Group ++ More, Rest2};
parse_attr_list(Tokens) ->
    {[], Tokens}.

parse_attr_group(Tokens, Acc) ->
    Line = pinchpi_parser_rd:tok_line(hd(Tokens)),
    {Name, Rest1} = parse_name(Tokens),
    {Args, Rest2} =
        case Rest1 of
            [{'(', _} | R1] ->
                {A, R1a} = pinchpi_parser_expr:parse_arg_list(R1),
                case R1a of
                    [{')', _} | R1b] -> {A, R1b};
                    _ -> pinchpi_parser_rd:syntax_error(R1a)
                end;
            _ ->
                {[], Rest1}
        end,
    Attr = ast(attribute, #{name => Name, args => Args, line => Line}),
    Acc1 = [Attr | Acc],
    case Rest2 of
        [{',', _}, {']', _} | R2] -> {lists:reverse(Acc1), R2};
        [{',', _} | R2] -> parse_attr_group(R2, Acc1);
        [{']', _} | R2] -> {lists:reverse(Acc1), R2};
        _ -> pinchpi_parser_rd:syntax_error(Rest2)
    end.

%%--------------------------------------------------------------------
%% Names: Foo, \Foo\Bar, Foo\Bar, namespace\Foo
%%--------------------------------------------------------------------

-spec parse_name([pinchpi_lexer:token()]) -> {binary(), [pinchpi_lexer:token()]}.
parse_name([{t_namespace, _}, {t_ns_separator, _} | Rest]) ->
    {Tail, Rest1} = parse_name_segments(Rest, []),
    {<<"namespace\\", Tail/binary>>, Rest1};
parse_name([{t_ns_separator, _} | Rest]) ->
    {Tail, Rest1} = parse_name_segments(Rest, []),
    {<<"\\", Tail/binary>>, Rest1};
parse_name([{t_string, _, _} | _] = Tokens) ->
    parse_name_segments(Tokens, []);
parse_name(Tokens) ->
    pinchpi_parser_rd:syntax_error(Tokens).

parse_name_segments(
    [{t_string, _, Seg}, {t_ns_separator, _} = Sep, {'{', _} = Brace | Rest], Acc
) ->
    Parts = lists:reverse([Seg | Acc]),
    {iolist_to_binary(lists:join(<<"\\">>, Parts)), [Sep, Brace | Rest]};
parse_name_segments([{t_string, _, Seg}, {t_ns_separator, _} | Rest], Acc) ->
    parse_name_segments(Rest, [Seg | Acc]);
parse_name_segments([{t_string, _, Seg} | Rest], Acc) ->
    Parts = lists:reverse([Seg | Acc]),
    {iolist_to_binary(lists:join(<<"\\">>, Parts)), Rest};
parse_name_segments(Tokens, _Acc) ->
    pinchpi_parser_rd:syntax_error(Tokens).

%%--------------------------------------------------------------------
%% Types (PHP 8.x: ?T, A|B, A&B, (A&B)|C)
%%--------------------------------------------------------------------

-spec parse_type_opt([pinchpi_lexer:token()]) ->
    {binary() | undefined, [pinchpi_lexer:token()]}.
parse_type_opt([{'?', _} | _] = Tokens) ->
    {T, Rest} = parse_type(Tokens),
    {T, Rest};
parse_type_opt([{'(', _} | _] = Tokens) ->
    {T, Rest} = parse_type(Tokens),
    {T, Rest};
parse_type_opt([{t_callable, _} | _] = Tokens) ->
    parse_type(Tokens);
parse_type_opt([{t_array, _} | _] = Tokens) ->
    parse_type(Tokens);
parse_type_opt([{t_static, _} | _] = Tokens) ->
    parse_type(Tokens);
parse_type_opt([{t_ns_separator, _} | _] = Tokens) ->
    parse_type(Tokens);
parse_type_opt([{t_namespace, _}, {t_ns_separator, _} | _] = Tokens) ->
    parse_type(Tokens);
parse_type_opt([{t_string, _, _} | _] = Tokens) ->
    parse_type(Tokens);
parse_type_opt(Tokens) ->
    {undefined, Tokens}.

-spec parse_return_type_opt([pinchpi_lexer:token()]) ->
    {binary() | undefined, [pinchpi_lexer:token()]}.
parse_return_type_opt([{':', _} | Rest]) ->
    parse_type(Rest);
parse_return_type_opt(Tokens) ->
    {undefined, Tokens}.

-spec parse_type([pinchpi_lexer:token()]) -> {binary(), [pinchpi_lexer:token()]}.
parse_type([{'?', _} | Rest]) ->
    {Inner, Rest1} = parse_simple_type(Rest),
    {<<"?", Inner/binary>>, Rest1};
parse_type(Tokens) ->
    {First, Rest} = parse_intersection_or_paren(Tokens),
    parse_union_tail(Rest, [First]).

parse_union_tail([{'|', _} | Rest], Acc) ->
    {Next, Rest1} = parse_intersection_or_paren(Rest),
    parse_union_tail(Rest1, [Next | Acc]);
parse_union_tail(Tokens, [Single]) ->
    {Single, Tokens};
parse_union_tail(Tokens, Acc) ->
    Parts = lists:reverse(Acc),
    {iolist_to_binary(lists:join(<<"|">>, Parts)), Tokens}.

parse_intersection_or_paren([{'(', _} | Rest]) ->
    {Inner, Rest1} = parse_intersection(Rest),
    case Rest1 of
        [{')', _} | Rest2] -> {<<"(", Inner/binary, ")">>, Rest2};
        _ -> pinchpi_parser_rd:syntax_error(Rest1)
    end;
parse_intersection_or_paren(Tokens) ->
    parse_intersection(Tokens).

parse_intersection(Tokens) ->
    {First, Rest} = parse_simple_type(Tokens),
    parse_intersection_tail(Rest, [First]).

parse_intersection_tail([{'&', _}, {t_variable, _, _} | _] = Tokens, [Single]) ->
    %% `& $var` is by-ref parameter, not intersection type!
    {Single, Tokens};
parse_intersection_tail([{'&', _}, {t_ellipsis, _} | _] = Tokens, [Single]) ->
    {Single, Tokens};
parse_intersection_tail([{'&', _} | Rest], Acc) ->
    {Next, Rest1} = parse_simple_type(Rest),
    parse_intersection_tail(Rest1, [Next | Acc]);
parse_intersection_tail(Tokens, [Single]) ->
    {Single, Tokens};
parse_intersection_tail(Tokens, Acc) ->
    Parts = lists:reverse(Acc),
    {iolist_to_binary(lists:join(<<"&">>, Parts)), Tokens}.

parse_simple_type([{t_callable, _} | Rest]) ->
    {<<"callable">>, Rest};
parse_simple_type([{t_array, _} | Rest]) ->
    {<<"array">>, Rest};
parse_simple_type([{t_static, _} | Rest]) ->
    {<<"static">>, Rest};
parse_simple_type(Tokens) ->
    parse_name(Tokens).

%%--------------------------------------------------------------------
%% Parameters
%%--------------------------------------------------------------------

-spec parse_param_list([pinchpi_lexer:token()]) ->
    {[pinchpi_struct:struct_map()], [pinchpi_lexer:token()]}.
parse_param_list([{')', _} | Rest]) ->
    {[], Rest};
parse_param_list(Tokens) ->
    parse_params_loop(Tokens, []).

parse_params_loop(Tokens, Acc) ->
    {Param, Rest} = parse_param(Tokens),
    Acc1 = [Param | Acc],
    case Rest of
        [{',', _}, {')', _} | R2] -> {lists:reverse(Acc1), R2};
        [{',', _} | R2] -> parse_params_loop(R2, Acc1);
        [{')', _} | R2] -> {lists:reverse(Acc1), R2};
        _ -> pinchpi_parser_rd:syntax_error(Rest)
    end.

parse_param(Tokens) ->
    {_Attrs, Rest0} = parse_attr_list(Tokens),
    {Mods, Rest1} = parse_modifiers(Rest0, #{}),
    Vis = maps:get(visibility, Mods, undefined),
    Readonly = maps:get(readonly, Mods, false),
    {Type, Rest2} = parse_type_opt(Rest1),
    {ByRef, Rest3} = opt_amp(Rest2),
    {Variadic, Rest4} =
        case Rest3 of
            [{t_ellipsis, _} | R4] -> {true, R4};
            _ -> {false, Rest3}
        end,
    case Rest4 of
        [{t_variable, Line, Name} | Rest5] ->
            {Default, Rest6} = parse_opt_default(Rest5),
            Param = ast(param, #{
                name => Name,
                type => Type,
                default => Default,
                by_ref => ByRef,
                variadic => Variadic,
                visibility => Vis,
                readonly => Readonly,
                line => Line
            }),
            {Param, Rest6};
        _ ->
            pinchpi_parser_rd:syntax_error(Rest4)
    end.

%%--------------------------------------------------------------------
%% Functions & Classes / Interfaces / Traits / Enums
%%--------------------------------------------------------------------

-spec parse_function_def([pinchpi_lexer:token()], pos_integer(), map()) ->
    {pinchpi_struct:struct_map(), [pinchpi_lexer:token()]}.
parse_function_def(Tokens, Line, Opts) ->
    {ByRef, Rest0} = opt_amp(Tokens),
    case Rest0 of
        [{t_string, _, Name}, {'(', _} | Rest1] ->
            {Params, Rest2} = parse_param_list(Rest1),
            {RetType, Rest3} = parse_return_type_opt(Rest2),
            {Body, Rest4} = parse_func_body(Rest3),
            Fields = #{
                name => Name,
                params => Params,
                return_type => RetType,
                body => Body,
                by_ref => ByRef,
                line => Line
            },
            Fields1 =
                case maps:find(visibility, Opts) of
                    {ok, Vis} -> Fields#{visibility => Vis};
                    error -> Fields
                end,
            Fields2 =
                case maps:find(static, Opts) of
                    {ok, IsStatic} -> Fields1#{static => IsStatic};
                    error -> Fields1
                end,
            Fields3 =
                case maps:find(is_final, Opts) of
                    {ok, IsFinal} -> Fields2#{is_final => IsFinal};
                    error -> Fields2
                end,
            {ast(function_def, Fields3), Rest4};
        _ ->
            pinchpi_parser_rd:syntax_error(Rest0)
    end.

opt_amp([{'&', _} | Rest]) -> {true, Rest};
opt_amp(Tokens) -> {false, Tokens}.

parse_func_body([{';', _} | Rest]) ->
    {undefined, Rest};
parse_func_body([{'{', _} | _] = Tokens) ->
    pinchpi_parser_rd:parse_block(Tokens);
parse_func_body(Tokens) ->
    pinchpi_parser_rd:syntax_error(Tokens).

-spec parse_extends_opt([pinchpi_lexer:token()]) ->
    {binary() | undefined, [pinchpi_lexer:token()]}.
parse_extends_opt([{t_extends, _} | Rest]) ->
    parse_name(Rest);
parse_extends_opt(Tokens) ->
    {undefined, Tokens}.

-spec parse_implements_opt([pinchpi_lexer:token()]) ->
    {[binary()], [pinchpi_lexer:token()]}.
parse_implements_opt([{t_implements, _} | Rest]) ->
    parse_name_list(Rest, []);
parse_implements_opt(Tokens) ->
    {[], Tokens}.

parse_name_list(Tokens, Acc) ->
    {Name, Rest} = parse_name(Tokens),
    Acc1 = [Name | Acc],
    case Rest of
        [{',', _} | R1] -> parse_name_list(R1, Acc1);
        _ -> {lists:reverse(Acc1), Rest}
    end.

-spec parse_class_like([pinchpi_lexer:token()], [pinchpi_struct:struct_map()], map()) ->
    {pinchpi_struct:struct_map(), [pinchpi_lexer:token()]}.
parse_class_like([{t_class, Line}, {t_string, _, Name} | Rest], Attrs, Mods) ->
    {Ext, Rest1} = parse_extends_opt(Rest),
    {Impl, Rest2} = parse_implements_opt(Rest1),
    Rest3 = expect_lbrace(Rest2),
    {Members, Rest4} = parse_class_members(Rest3),
    Def = ast(class_def, #{
        name => Name,
        extends => Ext,
        implements => Impl,
        members => Members,
        attributes => Attrs,
        is_abstract => maps:get(abstract, Mods, false),
        is_final => maps:get(final, Mods, false),
        line => Line
    }),
    {Def, Rest4};
parse_class_like([{t_interface, Line}, {t_string, _, Name} | Rest], _Attrs, _Mods) ->
    {Ext, Rest1} =
        case Rest of
            [{t_extends, _} | R0] -> parse_name_list(R0, []);
            _ -> {[], Rest}
        end,
    Rest2 = expect_lbrace(Rest1),
    {Members, Rest3} = parse_class_members(Rest2),
    {ast(interface_def, #{name => Name, extends => Ext, members => Members, line => Line}), Rest3};
parse_class_like([{t_trait, Line}, {t_string, _, Name} | Rest], _Attrs, _Mods) ->
    Rest1 = expect_lbrace(Rest),
    {Members, Rest2} = parse_class_members(Rest1),
    {ast(trait_def, #{name => Name, members => Members, line => Line}), Rest2};
parse_class_like([{t_enum, Line}, {t_string, _, Name} | Rest], Attrs, _Mods) ->
    {Backed, Rest1} = parse_return_type_opt(Rest),
    {Impl, Rest2} = parse_implements_opt(Rest1),
    Rest3 = expect_lbrace(Rest2),
    {AllMembers, Rest4} = parse_class_members(Rest3),
    {Cases, Members} = lists:partition(fun is_enum_case/1, AllMembers),
    Def = ast(enum_def, #{
        name => Name,
        backed_type => Backed,
        implements => Impl,
        cases => Cases,
        members => Members,
        attributes => Attrs,
        line => Line
    }),
    {Def, Rest4};
parse_class_like(Tokens, _Attrs, _Mods) ->
    pinchpi_parser_rd:syntax_error(Tokens).

expect_lbrace([{'{', _} | Rest]) -> Rest;
expect_lbrace(Tokens) -> pinchpi_parser_rd:syntax_error(Tokens).

is_enum_case(#{'__struct__' := 'Elixir.PinchPi.AST.EnumCase'}) -> true;
is_enum_case(_) -> false.

%%--------------------------------------------------------------------
%% Class Members
%%--------------------------------------------------------------------

-spec parse_class_members([pinchpi_lexer:token()]) ->
    {[pinchpi_struct:struct_map()], [pinchpi_lexer:token()]}.
parse_class_members(Tokens) ->
    parse_class_members_loop(Tokens, []).

parse_class_members_loop([{'}', _} | Rest], Acc) ->
    {lists:reverse(lists:flatten(Acc)), Rest};
parse_class_members_loop([{';', _} | Rest], Acc) ->
    parse_class_members_loop(Rest, Acc);
parse_class_members_loop([], Acc) ->
    {lists:reverse(lists:flatten(Acc)), []};
parse_class_members_loop(Tokens, Acc) ->
    {Member, Rest} = parse_class_member(Tokens),
    parse_class_members_loop(Rest, [Member | Acc]).

parse_class_member(Tokens) ->
    {_Attrs, Rest0} = parse_attr_list(Tokens),
    case Rest0 of
        [{t_use, Line} | R1] ->
            {Traits, R2} = parse_name_list(R1, []),
            R3 = skip_trait_use_tail(R2),
            {ast(trait_use, #{traits => Traits, line => Line}), R3};
        [{t_case, Line}, {t_string, _, Name} | R1] ->
            {Val, R2} = parse_opt_default(R1),
            R3 = expect_semi(R2),
            {ast(enum_case, #{name => Name, value => Val, line => Line}), R3};
        _ ->
            {Mods, Rest1} = parse_modifiers(Rest0, #{}),
            parse_member_after_mods(Rest1, Mods)
    end.

parse_member_after_mods([{t_function, Line} | Rest], Mods) ->
    case maps:get(abstract, Mods, false) andalso maps:get(final, Mods, false) of
        true ->
            pinchpi_parser_rd:compile_error(
                Line, <<"Cannot use the final modifier on an abstract method">>
            );
        false ->
            ok
    end,
    Vis = maps:get(visibility, Mods, public),
    IsStatic = maps:get(static, Mods, false),
    IsFinal = maps:get(final, Mods, false),
    parse_function_def(Rest, Line, #{visibility => Vis, static => IsStatic, is_final => IsFinal});
parse_member_after_mods([{t_const, Line} | Rest], Mods) ->
    case maps:get(static, Mods, false) of
        true ->
            pinchpi_parser_rd:compile_error(
                Line, <<"Cannot use the static modifier on a class constant">>
            );
        false ->
            ok
    end,
    case maps:get(abstract, Mods, false) of
        true ->
            pinchpi_parser_rd:compile_error(
                Line, <<"Cannot use the abstract modifier on a class constant">>
            );
        false ->
            ok
    end,
    %% PHP 8.3 typed class constants: `const int FOO = 1;` vs `const FOO = 1;`
    Rest1 =
        case Rest of
            [{t_string, _, _}, {'=', _} | _] ->
                Rest;
            _ ->
                {_Type, R} = parse_type(Rest),
                R
        end,
    {Decls0, Rest2} = parse_const_decls(Rest1),
    Vis = maps:get(visibility, Mods, public),
    Decls = [D#{visibility => Vis} || D <- Decls0],
    {Decls, expect_semi(Rest2)};
parse_member_after_mods(Tokens, Mods) ->
    {Type, Rest1} = parse_type_opt(Tokens),
    parse_prop_decls(Rest1, Type, Mods, []).

parse_prop_decls([{t_variable, Line, Name} | Rest], Type, Mods, Acc) ->
    {Default, Rest1} = parse_opt_default(Rest),
    {Hooks, Rest2} =
        case Rest1 of
            [{'{', _} | R2] -> parse_prop_hooks(R2, []);
            _ -> {[], Rest1}
        end,
    Prop = ast(prop_def, #{
        name => Name,
        type => Type,
        default => Default,
        visibility => maps:get(visibility, Mods, public),
        readonly => maps:get(readonly, Mods, false),
        static => maps:get(static, Mods, false),
        hooks => Hooks,
        line => Line
    }),
    Acc1 = [Prop | Acc],
    case Rest2 of
        [{',', _} | R3] -> parse_prop_decls(R3, Type, Mods, Acc1);
        [{';', _} | R3] -> {lists:reverse(Acc1), R3};
        _ when Hooks =/= [] -> {lists:reverse(Acc1), Rest2};
        _ -> pinchpi_parser_rd:syntax_error(Rest2)
    end;
parse_prop_decls(Tokens, _Type, _Mods, _Acc) ->
    pinchpi_parser_rd:syntax_error(Tokens).

parse_prop_hooks([{'}', _} | Rest], Acc) ->
    {lists:reverse(Acc), Rest};
parse_prop_hooks([{t_string, Line, HookName} | Rest], Acc) ->
    {Params, Rest1} =
        case Rest of
            [{'(', _} | R1] -> parse_param_list(R1);
            _ -> {[], Rest}
        end,
    {Body, Rest2} =
        case Rest1 of
            [{t_double_arrow, _} | R2] ->
                {E, R3} = pinchpi_parser_expr:parse_expr(R2),
                {E, expect_semi(R3)};
            [{'{', _} | _] ->
                pinchpi_parser_rd:parse_block(Rest1);
            [{';', _} | R2] ->
                {undefined, R2};
            _ ->
                pinchpi_parser_rd:syntax_error(Rest1)
        end,
    Hook = #{name => HookName, params => Params, body => Body, line => Line},
    parse_prop_hooks(Rest2, [Hook | Acc]);
parse_prop_hooks(Tokens, _Acc) ->
    pinchpi_parser_rd:syntax_error(Tokens).

skip_trait_use_tail([{';', _} | Rest]) ->
    Rest;
skip_trait_use_tail([{'{', _} | Rest]) ->
    skip_braced(Rest, 1);
skip_trait_use_tail(Tokens) ->
    pinchpi_parser_rd:syntax_error(Tokens).

skip_braced([{'}', _} | Rest], 1) -> Rest;
skip_braced([{'}', _} | Rest], D) -> skip_braced(Rest, D - 1);
skip_braced([{'{', _} | Rest], D) -> skip_braced(Rest, D + 1);
skip_braced([_ | Rest], D) -> skip_braced(Rest, D);
skip_braced([], _D) -> pinchpi_parser_rd:syntax_error([]).

%%--------------------------------------------------------------------
%% Modifiers & Constants
%%--------------------------------------------------------------------

parse_modifiers([{t_public, _}, {'(', _}, {t_string, _, <<"set">>}, {')', _} | Rest], Acc) ->
    parse_modifiers(Rest, Acc);
parse_modifiers([{t_protected, _}, {'(', _}, {t_string, _, <<"set">>}, {')', _} | Rest], Acc) ->
    parse_modifiers(Rest, Acc);
parse_modifiers([{t_private, _}, {'(', _}, {t_string, _, <<"set">>}, {')', _} | Rest], Acc) ->
    parse_modifiers(Rest, Acc);
parse_modifiers([{t_public, Line} | Rest], Acc) ->
    check_dup_vis(Line, Acc),
    parse_modifiers(Rest, Acc#{visibility => public});
parse_modifiers([{t_protected, Line} | Rest], Acc) ->
    check_dup_vis(Line, Acc),
    parse_modifiers(Rest, Acc#{visibility => protected});
parse_modifiers([{t_private, Line} | Rest], Acc) ->
    check_dup_vis(Line, Acc),
    parse_modifiers(Rest, Acc#{visibility => private});
parse_modifiers([{t_var, Line} | Rest], Acc) ->
    check_dup_vis(Line, Acc),
    parse_modifiers(Rest, Acc#{visibility => public});
parse_modifiers([{t_static, Line} | Rest], Acc) ->
    check_dup_mod(static, Line, <<"static">>, Acc),
    parse_modifiers(Rest, Acc#{static => true});
parse_modifiers([{t_abstract, Line} | Rest], Acc) ->
    check_dup_mod(abstract, Line, <<"abstract">>, Acc),
    parse_modifiers(Rest, Acc#{abstract => true});
parse_modifiers([{t_final, Line} | Rest], Acc) ->
    check_dup_mod(final, Line, <<"final">>, Acc),
    parse_modifiers(Rest, Acc#{final => true});
parse_modifiers([{t_readonly, Line} | Rest], Acc) ->
    check_dup_mod(readonly, Line, <<"readonly">>, Acc),
    parse_modifiers(Rest, Acc#{readonly => true});
parse_modifiers(Tokens, Acc) ->
    {Acc, Tokens}.

-spec parse_const_decls([pinchpi_lexer:token()]) ->
    {[pinchpi_struct:struct_map()], [pinchpi_lexer:token()]}.
parse_const_decls(Tokens) ->
    parse_const_decls_loop(Tokens, []).

parse_const_decls_loop([{t_string, Line, Name}, {'=', _} | Rest], Acc) ->
    {Val, Rest1} = pinchpi_parser_expr:parse_expr(Rest),
    Doc =
        case erlang:get(pinchpi_doc_comments) of
            M when is_map(M) -> maps:get(Line - 1, M, false);
            _ -> false
        end,
    Def = ast(const_def, #{name => Name, value => Val, doc_comment => Doc, line => Line}),
    Acc1 = [Def | Acc],
    case Rest1 of
        [{',', _} | R2] -> parse_const_decls_loop(R2, Acc1);
        _ -> {lists:reverse(Acc1), Rest1}
    end;
parse_const_decls_loop(Tokens, _Acc) ->
    pinchpi_parser_rd:syntax_error(Tokens).

expect_semi([{';', _} | Rest]) -> Rest;
expect_semi(Tokens) -> pinchpi_parser_rd:syntax_error(Tokens).

parse_opt_default([{'=', _} | Rest]) ->
    pinchpi_parser_expr:parse_expr(Rest);
parse_opt_default(Tokens) ->
    {undefined, Tokens}.

check_dup_vis(Line, #{visibility := _}) ->
    pinchpi_parser_rd:compile_error(Line, <<"Multiple access type modifiers are not allowed">>);
check_dup_vis(_, _) ->
    ok.

check_dup_mod(Key, Line, Label, Acc) ->
    case maps:is_key(Key, Acc) of
        true ->
            pinchpi_parser_rd:compile_error(
                Line, <<"Multiple ", Label/binary, " modifiers are not allowed">>
            );
        false ->
            ok
    end.
