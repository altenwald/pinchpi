-module(pinchpi_lib_misc).

-export([
    dispatch/2,
    var_dump/2,
    format_print_r/2,
    format_print_r/3,
    php_var_export/1,
    format_php_float/1,
    format_php_float_full/1,
    class_prop_vis/2,
    sort_by_prop_order/3,
    ini_parse_quantity/2,
    ini_set_ctx/3,
    ini_restore_ctx/2,
    parse_memory_limit/1,
    serialize_ctx/2,
    unserialize_ctx/2
]).

-spec dispatch(binary(), [term()]) -> {ok, term()} | error.
dispatch(<<"is_null">>, [V]) ->
    {ok, V =:= undefined};
dispatch(<<"is_bool">>, [V]) ->
    {ok, is_boolean(V)};
dispatch(<<"is_int">>, [V]) ->
    {ok, is_integer(V)};
dispatch(<<"is_float">>, [V]) ->
    {ok, is_float(V)};
dispatch(<<"is_string">>, [V]) ->
    {ok, is_binary(V)};
dispatch(<<"is_array">>, [V]) ->
    {ok, pinchpi_struct:is_struct(V, 'Elixir.PinchPi.Runtime.Array')};
dispatch(<<"is_object">>, [V]) ->
    {ok,
        pinchpi_struct:is_struct(V, 'Elixir.PinchPi.Runtime.Object') orelse
            pinchpi_struct:is_struct(V, 'Elixir.PinchPi.Runtime.Closure')};
dispatch(<<"get_class">>, [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}]) ->
    {ok, Cls};
dispatch(<<"get_class">>, [#{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'}]) ->
    {ok, <<"Closure">>};
dispatch(<<"get_class">>, [_]) ->
    {ok, false};
dispatch(<<"gettype">>, [V]) ->
    {ok, php_type(V)};
dispatch(<<"preg_match">>, [Pattern, Subject]) when is_binary(Pattern) andalso is_binary(Subject) ->
    {ok, preg_match(Pattern, Subject)};
dispatch(<<"preg_replace">>, [Pattern, Replacement, Subject]) when
    is_binary(Pattern) andalso is_binary(Replacement) andalso is_binary(Subject)
->
    {Regex, Opts} = parse_pcre(Pattern),
    {ok,
        iolist_to_binary(
            re:replace(Subject, Regex, Replacement, [global, {return, binary} | Opts])
        )};
dispatch(<<"error_reporting">>, []) ->
    Cur =
        case erlang:get(pinchpi_error_reporting) of
            M when is_integer(M) -> M;
            _ -> 32767
        end,
    {ok, Cur};
dispatch(<<"error_reporting">>, [NewLevel | _]) when is_integer(NewLevel) ->
    Prev =
        case erlang:put(pinchpi_error_reporting, NewLevel) of
            M when is_integer(M) -> M;
            _ -> 32767
        end,
    {ok, Prev};
dispatch(<<"error_reporting">>, _) ->
    {ok, 32767};
dispatch(<<"ini_get">>, [<<"memory_limit">>]) ->
    {ok, get_memory_limit_str()};
dispatch(<<"ini_get">>, [<<"max_memory_limit">>]) ->
    {ok, get_max_memory_limit_str()};
dispatch(<<"ini_get">>, [<<"precision">>]) ->
    {ok, integer_to_binary(get_precision())};
dispatch(<<"ini_get">>, [<<"serialize_precision">>]) ->
    {ok, integer_to_binary(get_serialize_precision())};
dispatch(<<"ini_get">>, [<<"error_reporting">>]) ->
    Mask =
        case erlang:get(pinchpi_error_reporting) of
            M when is_integer(M) -> M;
            _ -> 32767
        end,
    {ok, integer_to_binary(Mask)};
dispatch(<<"ini_get">>, [<<"include_path">>]) ->
    {ok, get_ini_var(<<"include_path">>, <<".">>)};
dispatch(<<"ini_get">>, [<<"arg_separator.input">>]) ->
    {ok, get_ini_var(<<"arg_separator.input">>, <<"&">>)};
dispatch(<<"ini_get">>, [<<"open_basedir">>]) ->
    Obd =
        case erlang:get(pinchpi_open_basedir) of
            B when is_binary(B) -> B;
            _ -> <<>>
        end,
    {ok, Obd};
dispatch(<<"ini_get">>, [<<"variables_order">>]) ->
    Vo =
        case erlang:get(pinchpi_variables_order) of
            V when is_binary(V) -> V;
            _ -> <<"EGPCS">>
        end,
    {ok, Vo};
dispatch(<<"ini_get">>, [<<"default_charset">>]) ->
    {ok, get_ini_var(<<"default_charset">>, <<"UTF-8">>)};
dispatch(<<"ini_get">>, [Key]) when
    Key =:= <<"input_encoding">> orelse
        Key =:= <<"internal_encoding">> orelse
        Key =:= <<"output_encoding">>
->
    {ok, get_ini_var(Key, <<>>)};
dispatch(<<"ini_get">>, _) ->
    {ok, <<>>};
dispatch(<<"phpversion">>, _) ->
    {ok, <<"8.4.0">>};
dispatch(<<"memory_get_usage">>, _) ->
    _ = erlang:garbage_collect(),
    {memory, Mem} = erlang:process_info(self(), memory),
    {ok, Mem};
dispatch(<<"set_time_limit">>, [Secs]) ->
    S = to_int_val(Secs),
    case S > 0 of
        true -> erlang:put(pinchpi_time_limit, {S, erlang:monotonic_time(millisecond)});
        false -> erlang:erase(pinchpi_time_limit)
    end,
    {ok, true};
dispatch(<<"error_log">>, [_Msg, 1, Dest | _]) ->
    Ok = is_binary(Dest) andalso Dest =/= <<>>,
    {ok, Ok};
dispatch(<<"error_log">>, [Msg | _]) ->
    _ = pinchpi_eval:write_error_log(to_str_val(Msg)),
    {ok, true};
dispatch(<<"is_uploaded_file">>, [Path]) when is_binary(Path) ->
    Uploaded =
        case erlang:get(pinchpi_uploaded_files) of
            M when is_map(M) -> maps:is_key(Path, M);
            _ -> false
        end,
    {ok, Uploaded};
dispatch(<<"is_uploaded_file">>, _) ->
    {ok, false};
dispatch(<<"realpath">>, [Path]) when is_binary(Path) andalso Path =/= <<>> ->
    {ok, Path};
dispatch(<<"realpath">>, _) ->
    {ok, false};
dispatch(<<"sys_get_temp_dir">>, []) ->
    Dir =
        case erlang:get(pinchpi_sys_temp_dir) of
            D when is_binary(D) andalso D =/= <<>> -> D;
            _ -> <<"/tmp">>
        end,
    {ok, Dir};
dispatch(<<"set_error_handler">>, _) ->
    {ok, undefined};
dispatch(<<"restore_error_handler">>, _) ->
    {ok, true};
dispatch(<<"gc_collect_cycles">>, _) ->
    {ok, 0};
dispatch(<<"gc_enable">>, _) ->
    {ok, undefined};
dispatch(<<"gc_disable">>, _) ->
    {ok, undefined};
dispatch(<<"gc_enabled">>, _) ->
    {ok, true};
dispatch(<<"zend_version">>, _) ->
    {ok, <<"4.4.0">>};
dispatch(<<"spl_autoload_register">>, _) ->
    {ok, true};
dispatch(<<"register_shutdown_function">>, [Cb | Args]) ->
    Prev =
        case erlang:get(pinchpi_shutdown_funcs) of
            L when is_list(L) -> L;
            _ -> []
        end,
    erlang:put(pinchpi_shutdown_funcs, Prev ++ [{Cb, Args}]),
    {ok, undefined};
dispatch(<<"register_shutdown_function">>, []) ->
    {ok, undefined};
dispatch(<<"serialize">>, [Val]) ->
    {ok, php_serialize(Val)};
dispatch(<<"unserialize">>, [Bin]) when is_binary(Bin) ->
    {ok, php_unserialize(Bin)};
dispatch(<<"setlocale">>, [_Cat | Locales]) ->
    Res =
        case
            lists:any(
                fun(L) ->
                    L =:= <<"C">> orelse L =:= <<"POSIX">> orelse L =:= <<"fr_FR.utf8">>
                end,
                Locales
            )
        of
            true -> <<"C">>;
            false -> false
        end,
    {ok, Res};
dispatch(<<"mktime">>, Args) ->
    {ok, eval_mktime(Args)};
dispatch(<<"time">>, []) ->
    {ok, erlang:system_time(second)};
dispatch(<<"is_numeric">>, [V]) ->
    {ok, is_php_numeric(V)};
dispatch(<<"is_scalar">>, [V]) ->
    {ok, is_integer(V) orelse is_float(V) orelse is_binary(V) orelse is_boolean(V)};
dispatch(<<"intval">>, [V | _]) ->
    {ok, to_int_val(V)};
dispatch(<<"floatval">>, [V]) ->
    {ok, to_float_num(V)};
dispatch(<<"strval">>, [V]) ->
    {ok, to_str_val(V)};
dispatch(<<"boolval">>, [V]) ->
    {ok, is_truthy(V)};
dispatch(_, _) ->
    error.

-spec is_truthy(term()) -> boolean().
is_truthy(false) -> false;
is_truthy(0) -> false;
is_truthy(<<>>) -> false;
is_truthy(<<"0">>) -> false;
is_truthy(undefined) -> false;
is_truthy(_) -> true.

%% Internal helpers

-spec php_type(term()) -> binary().
php_type(undefined) -> <<"NULL">>;
php_type(V) when is_boolean(V) -> <<"boolean">>;
php_type(V) when is_integer(V) -> <<"integer">>;
php_type(V) when is_float(V) -> <<"double">>;
php_type(V) when is_binary(V) -> <<"string">>;
php_type(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'}) -> <<"array">>;
php_type(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object'}) -> <<"object">>;
php_type(#{'__struct__' := 'Elixir.PinchPi.Runtime.Resource'}) -> <<"resource">>;
php_type(_) -> <<"unknown type">>.

-spec preg_match(binary(), binary()) -> 0 | 1.
preg_match(Pattern, Subject) ->
    {Regex, Opts} = parse_pcre(Pattern),
    case re:run(Subject, Regex, Opts) of
        {match, _} -> 1;
        nomatch -> 0
    end.

-spec parse_pcre(binary()) -> {binary(), [term()]}.
parse_pcre(<<Delim, Rest/binary>>) ->
    case binary:split(Rest, <<Delim>>, [global]) of
        [Regex, Modifiers] -> {Regex, pcre_opts(Modifiers)};
        _ -> {<<Delim, Rest/binary>>, []}
    end;
parse_pcre(Pattern) ->
    {Pattern, []}.

-spec pcre_opts(binary()) -> [term()].
pcre_opts(Mods) ->
    pcre_opts(Mods, []).

-spec pcre_opts(binary(), [term()]) -> [term()].
pcre_opts(<<$i, R/binary>>, Acc) -> pcre_opts(R, [caseless | Acc]);
pcre_opts(<<$m, R/binary>>, Acc) -> pcre_opts(R, [multiline | Acc]);
pcre_opts(<<$s, R/binary>>, Acc) -> pcre_opts(R, [dotall | Acc]);
pcre_opts(<<$u, R/binary>>, Acc) -> pcre_opts(R, [unicode | Acc]);
pcre_opts(<<_, R/binary>>, Acc) -> pcre_opts(R, Acc);
pcre_opts(<<>>, Acc) -> Acc.

-spec var_dump([term()], pinchpi_context:ctx()) -> {ok, term(), pinchpi_context:ctx()}.
var_dump(Args, Ctx) ->
    Out = iolist_to_binary([format_dump(Arg, 0, Ctx) || Arg <- Args]),
    {ok, undefined, pinchpi_context:write_output(Ctx, Out)}.

-spec format_dump(term(), non_neg_integer(), pinchpi_context:ctx()) -> iodata().
format_dump(undefined, Indent, _Ctx) ->
    [indent_pad(Indent), <<"NULL\n">>];
format_dump(true, Indent, _Ctx) ->
    [indent_pad(Indent), <<"bool(true)\n">>];
format_dump(false, Indent, _Ctx) ->
    [indent_pad(Indent), <<"bool(false)\n">>];
format_dump(N, Indent, _Ctx) when is_integer(N) ->
    [indent_pad(Indent), <<"int(">>, integer_to_binary(N), <<")\n">>];
format_dump(nan, Indent, _Ctx) ->
    [indent_pad(Indent), <<"float(NAN)\n">>];
format_dump(F, Indent, _Ctx) when is_float(F) ->
    Abs = abs(F),
    Clean =
        case Abs >= 1.0e15 orelse (Abs > 0.0 andalso Abs =< 1.0e-5) of
            true ->
                trim_float_zeros(format_php_float_full(F));
            false ->
                trim_float_zeros(format_float_decimal(F, 14))
        end,
    [indent_pad(Indent), <<"float(">>, Clean, <<")\n">>];
format_dump(B, Indent, _Ctx) when is_binary(B) ->
    [
        indent_pad(Indent),
        <<"string(">>,
        integer_to_binary(byte_size(B)),
        <<") \"">>,
        B,
        <<"\"\n">>
    ];
format_dump(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr, Indent, Ctx) ->
    Pairs = pinchpi_array:to_list(Arr),
    Header = [<<"array(">>, integer_to_binary(length(Pairs)), <<") {\n">>],
    format_entries(Header, Pairs, Indent, Ctx);
format_dump(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls, properties := Props, id := Id},
    Indent,
    Ctx
) ->
    RawProps = read_props(Props, Ctx),
    VisMap = class_prop_vis(Cls, Ctx),
    Entries0 = lists:filtermap(
        fun({K, V}) -> format_dump_prop(K, V, VisMap, Cls) end,
        sort_by_prop_order(Cls, maps:to_list(RawProps), Ctx)
    ),
    Header = [
        <<"object(">>,
        Cls,
        <<")#">>,
        integer_to_binary(Id),
        <<" (">>,
        integer_to_binary(length(Entries0)),
        <<") {\n">>
    ],
    format_entries(Header, Entries0, Indent, Ctx);
format_dump(#{'__struct__' := 'Elixir.PinchPi.Runtime.Resource', handle := H}, Indent, _Ctx) ->
    Id =
        case H of
            #{id := N} when is_integer(N) -> integer_to_binary(N);
            _ -> <<"1">>
        end,
    [indent_pad(Indent), <<"resource(">>, Id, <<") of type (stream)\n">>];
format_dump(#{'__struct__' := 'Elixir.PinchPi.Runtime.Closure'}, Indent, _Ctx) ->
    Pad = indent_pad(Indent),
    [Pad, <<"object(Closure)#0 (0) {\n">>, Pad, <<"}\n">>];
format_dump(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Indent, Ctx) ->
    format_dump(deref_heap(Ctx, Ref), Indent, Ctx);
format_dump(_Other, Indent, _Ctx) ->
    [indent_pad(Indent), <<"NULL\n">>].

format_dump_prop(<<"__PHP_Incomplete_Class_Name">> = K, V, _VisMap, _Cls) ->
    {true, {K, V}};
format_dump_prop(<<"__priv:", Rest/binary>>, V, _VisMap, _Cls) ->
    case binary:split(Rest, <<":">>) of
        [Owner, Name] -> {true, {format_obj_key(Name, private, Owner), V}};
        _ -> false
    end;
format_dump_prop(<<"__", _/binary>>, _V, _VisMap, _Cls) ->
    false;
format_dump_prop(K, V, VisMap, Cls) ->
    Vis =
        case maps:get(K, VisMap, public) of
            protected -> protected;
            _ -> public
        end,
    {true, {format_obj_key(K, Vis, Cls), V}}.

-spec format_entries(
    iodata(),
    [{pinchpi_array:array_key(), term()}],
    non_neg_integer(),
    pinchpi_context:ctx()
) -> iodata().
format_entries(Header, Pairs, Indent, Ctx) ->
    Pad = indent_pad(Indent),
    Body = [
        [
            indent_pad(Indent + 2),
            format_key(K, true),
            <<"=>\n">>,
            format_entry_val(V, Indent + 2, Ctx)
        ]
     || {K, V} <- Pairs
    ],
    [Pad, Header, Body, Pad, <<"}\n">>].

format_entry_val(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Indent, Ctx) ->
    case is_shared_ref(Ref, Ctx) of
        true ->
            case iolist_to_binary(format_dump(Ref, Indent, Ctx)) of
                <<>> ->
                    <<>>;
                Bin ->
                    Pad = indent_pad(Indent),
                    PadLen = byte_size(Pad),
                    case Bin of
                        <<Pad:PadLen/binary, Rest/binary>> -> [Pad, <<"&">>, Rest];
                        _ -> [<<"&">>, Bin]
                    end
            end;
        false ->
            format_dump(Ref, Indent, Ctx)
    end;
format_entry_val(V, Indent, Ctx) ->
    format_dump(V, Indent, Ctx).

is_shared_ref(Ref, Ctx) ->
    Frame = pinchpi_context:current_frame({raw, Ctx}),
    InFrame = maps:fold(
        fun
            (_K, _V, true) -> true;
            (_K, {pinchpi_bind_ref, R}, false) -> R =:= Ref;
            (_K, V, false) -> V =:= Ref
        end,
        false,
        Frame
    ),
    InFrame orelse count_ref_in_heap(Ref, Ctx) >= 2.

count_ref_in_heap(Ref, Ctx) ->
    count_ref_scan(Ref, Ctx, 1, 0, 0).

count_ref_scan(_Ref, _Ctx, _Id, Misses, Cnt) when Misses >= 16 orelse Cnt >= 2 ->
    Cnt;
count_ref_scan(Ref, Ctx, Id, Misses, Cnt) ->
    Probe = pinchpi_struct:runtime(mem_ref, #{id => Id}),
    case pinchpi_context:read_heap(Ctx, Probe) of
        {ok, Val} ->
            Cnt1 = count_ref_in_term(Ref, Val, Cnt),
            count_ref_scan(Ref, Ctx, Id + 1, 0, Cnt1);
        error ->
            count_ref_scan(Ref, Ctx, Id + 1, Misses + 1, Cnt)
    end.

count_ref_in_term(_Ref, _Term, Cnt) when Cnt >= 2 ->
    Cnt;
count_ref_in_term(Ref, Ref, Cnt) ->
    Cnt + 1;
count_ref_in_term(Ref, List, Cnt) when is_list(List) ->
    lists:foldl(fun(E, Acc) -> count_ref_in_term(Ref, E, Acc) end, Cnt, List);
count_ref_in_term(Ref, Tuple, Cnt) when is_tuple(Tuple) ->
    count_ref_in_term(Ref, tuple_to_list(Tuple), Cnt);
count_ref_in_term(Ref, Map, Cnt) when is_map(Map) ->
    maps:fold(fun(_K, V, Acc) -> count_ref_in_term(Ref, V, Acc) end, Cnt, Map);
count_ref_in_term(_Ref, _Other, Cnt) ->
    Cnt.

sort_by_prop_order(Cls, Pairs, Ctx) ->
    OrderMap = build_order_map(class_prop_order(Cls, Ctx)),
    lists:sort(
        fun({K1, _}, {K2, _}) ->
            P1 = maps:get(prop_order_key(K1), OrderMap, 999999),
            P2 = maps:get(prop_order_key(K2), OrderMap, 999999),
            case P1 =:= P2 of
                true -> nat_le(K1, K2);
                false -> P1 < P2
            end
        end,
        Pairs
    ).

build_order_map(Order) ->
    {OrderMap, _} = lists:foldl(
        fun(Name, {Acc, Idx}) ->
            case maps:is_key(Name, Acc) of
                true -> {Acc, Idx};
                false -> {Acc#{Name => Idx}, Idx + 1}
            end
        end,
        {#{}, 1},
        Order
    ),
    OrderMap.

prop_order_key(<<"__priv:", _/binary>> = K) ->
    K;
prop_order_key(K) ->
    K.

nat_le(A, B) ->
    nat_split(A) =< nat_split(B).

nat_split(Bin) ->
    case re:run(Bin, <<"^(.*?)([0-9]+)$">>, [{capture, all_but_first, binary}]) of
        {match, [Prefix, Num]} -> {Prefix, binary_to_integer(Num)};
        _ -> {Bin, -1}
    end.

class_prop_order(Cls, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, #{members := Members} = Def} ->
            ParentOrder =
                case maps:get(extends, Def, undefined) of
                    P when is_binary(P) -> class_prop_order(P, Ctx);
                    _ -> []
                end,
            Own = [
                case maps:get(visibility, M, public) of
                    private -> <<"__priv:", Cls/binary, ":", N/binary>>;
                    _ -> N
                end
             || #{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N} = M <- Members
            ],
            ParentOrder ++ Own;
        error ->
            []
    end.

class_prop_vis(Cls, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, #{members := Members} = Def} ->
            ParentVis =
                case maps:get(extends, Def, undefined) of
                    P when is_binary(P) -> class_prop_vis(P, Ctx);
                    _ -> #{}
                end,
            lists:foldl(
                fun
                    (
                        #{'__struct__' := 'Elixir.PinchPi.AST.PropDef', name := N, visibility := V},
                        Acc
                    ) ->
                        Acc#{N => V};
                    (_, Acc) ->
                        Acc
                end,
                ParentVis,
                Members
            );
        _ ->
            #{}
    end.

format_obj_key(K, private, Cls) -> {raw, <<"\"", K/binary, "\":\"", Cls/binary, "\":private">>};
format_obj_key(K, protected, _Cls) -> {raw, <<"\"", K/binary, "\":protected">>};
format_obj_key(K, _, _Cls) -> K.

-spec indent_pad(non_neg_integer()) -> binary().
indent_pad(N) ->
    binary:copy(<<" ">>, N).

-spec format_key(pinchpi_array:array_key() | {raw, binary()}, boolean()) -> iodata().
format_key({raw, Bin}, _Quoted) ->
    [<<"[">>, Bin, <<"]">>];
format_key(K, _Quoted) when is_integer(K) ->
    [<<"[">>, integer_to_binary(K), <<"]">>];
format_key(K, true) when is_binary(K) ->
    [<<"[\"">>, K, <<"\"]">>];
format_key(K, false) when is_binary(K) ->
    [<<"[">>, K, <<"]">>].

-spec read_props(pinchpi_struct:struct_map() | map(), pinchpi_context:ctx()) -> map().
read_props(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, M} -> M;
        error -> #{}
    end;
read_props(M, _Ctx) when is_map(M) ->
    M.

-spec format_print_r(term(), non_neg_integer()) -> binary().
format_print_r(Val, Indent) ->
    format_print_r(Val, Indent, undefined).

-spec format_print_r(term(), non_neg_integer(), pinchpi_context:ctx() | undefined) -> binary().
format_print_r(Val, Indent, Ctx) ->
    iolist_to_binary(print_r_io(Val, Indent, Ctx)).

deref_heap(Ctx, Ref) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, V} -> V;
        error -> undefined
    end.

get_memory_limit_str() ->
    case erlang:get(pinchpi_memory_limit_str) of
        P when is_binary(P) -> P;
        _ -> <<"128M">>
    end.

get_max_memory_limit_str() ->
    case erlang:get(pinchpi_max_memory_limit) of
        P when is_binary(P) -> P;
        _ -> <<"-1">>
    end.

-spec ini_set_ctx(term(), term(), pinchpi_context:ctx()) -> {ok, term(), pinchpi_context:ctx()}.
ini_set_ctx(<<"max_memory_limit">>, _Val, Ctx) ->
    {ok, false, Ctx};
ini_set_ctx(<<"memory_limit">>, Val, Ctx) ->
    Prev = get_memory_limit_str(),
    ValBin = to_str_val(Val),
    MaxStr = get_max_memory_limit_str(),
    MaxBytes = parse_memory_limit(MaxStr),
    ReqBytes = parse_memory_limit(ValBin),
    {EffStr, EffBytes, Ctx1} = clamp_memory_limit(ValBin, ReqBytes, MaxStr, MaxBytes, Ctx),
    erlang:put(pinchpi_memory_limit_str, EffStr),
    case EffBytes of
        unlimited ->
            erlang:erase(pinchpi_memory_limit);
        Limit when is_integer(Limit) andalso Limit > 0 ->
            {memory, BaseMem} = erlang:process_info(self(), memory),
            erlang:put(pinchpi_memory_limit, {Limit, BaseMem});
        _ ->
            ok
    end,
    {ok, Prev, Ctx1};
ini_set_ctx(<<"precision">>, Val, Ctx) ->
    Prev = integer_to_binary(get_precision()),
    erlang:put(pinchpi_precision, to_int_val(Val)),
    {ok, Prev, Ctx};
ini_set_ctx(<<"serialize_precision">>, Val, Ctx) ->
    Prev = integer_to_binary(get_serialize_precision()),
    erlang:put(pinchpi_serialize_precision, to_int_val(Val)),
    {ok, Prev, Ctx};
ini_set_ctx(<<"error_reporting">>, Val, Ctx) ->
    Prev =
        case erlang:get(pinchpi_error_reporting) of
            M when is_integer(M) -> integer_to_binary(M);
            _ -> <<"32767">>
        end,
    erlang:put(pinchpi_error_reporting, to_int_val(Val)),
    {ok, Prev, Ctx};
ini_set_ctx(<<"html_errors">>, Val, Ctx) ->
    Prev =
        case erlang:get(pinchpi_html_errors) of
            true -> <<"1">>;
            _ -> <<"0">>
        end,
    erlang:put(pinchpi_html_errors, pinchpi_eval:to_php_bool(Val)),
    {ok, Prev, Ctx};
ini_set_ctx(<<"display_errors">>, Val, Ctx) ->
    Prev =
        case erlang:get(pinchpi_display_errors) of
            false -> <<"0">>;
            _ -> <<"1">>
        end,
    erlang:put(pinchpi_display_errors, pinchpi_eval:to_php_bool(Val)),
    {ok, Prev, Ctx};
ini_set_ctx(<<"error_log">>, Val, Ctx) ->
    Prev =
        case erlang:get(pinchpi_error_log) of
            B when is_binary(B) -> B;
            _ -> <<>>
        end,
    erlang:put(pinchpi_error_log, to_str_val(Val)),
    {ok, Prev, Ctx};
ini_set_ctx(<<"open_basedir">>, Val, Ctx) ->
    Prev =
        case erlang:get(pinchpi_open_basedir) of
            B when is_binary(B) -> B;
            _ -> <<>>
        end,
    ValBin = to_str_val(Val),
    case Prev =:= <<>> orelse pinchpi_lib_stream:is_within_open_basedir(ValBin, Prev) of
        true ->
            erlang:put(pinchpi_open_basedir, ValBin),
            {ok, Prev, Ctx};
        false ->
            {ok, false, Ctx}
    end;
ini_set_ctx(Key, Val, Ctx) when
    Key =:= <<"default_charset">> orelse
        Key =:= <<"input_encoding">> orelse
        Key =:= <<"internal_encoding">> orelse
        Key =:= <<"output_encoding">> orelse
        Key =:= <<"include_path">> orelse
        Key =:= <<"arg_separator.input">>
->
    Def =
        case Key of
            <<"default_charset">> -> <<"UTF-8">>;
            <<"include_path">> -> <<".">>;
            <<"arg_separator.input">> -> <<"&">>;
            _ -> <<>>
        end,
    Prev = get_ini_var(Key, Def),
    Map =
        case erlang:get(pinchpi_ini_vars) of
            M when is_map(M) -> M;
            _ -> #{}
        end,
    erlang:put(pinchpi_ini_vars, Map#{Key => to_str_val(Val)}),
    {ok, Prev, Ctx};
ini_set_ctx(_Key, _Val, Ctx) ->
    {ok, <<>>, Ctx}.

-spec ini_restore_ctx(term(), pinchpi_context:ctx()) -> {ok, undefined, pinchpi_context:ctx()}.
ini_restore_ctx(<<"precision">>, Ctx) ->
    erlang:erase(pinchpi_precision),
    {ok, undefined, Ctx};
ini_restore_ctx(<<"serialize_precision">>, Ctx) ->
    erlang:erase(pinchpi_serialize_precision),
    {ok, undefined, Ctx};
ini_restore_ctx(<<"error_reporting">>, Ctx) ->
    erlang:erase(pinchpi_error_reporting),
    {ok, undefined, Ctx};
ini_restore_ctx(Key, Ctx) when is_binary(Key) ->
    case erlang:get(pinchpi_ini_vars) of
        M when is_map(M) -> erlang:put(pinchpi_ini_vars, maps:remove(Key, M));
        _ -> ok
    end,
    {ok, undefined, Ctx};
ini_restore_ctx(_Key, Ctx) ->
    {ok, undefined, Ctx}.

get_ini_var(Key, Default) ->
    case erlang:get(pinchpi_ini_vars) of
        #{Key := Val} -> Val;
        _ -> Default
    end.

clamp_memory_limit(ValBin, ReqBytes, _MaxStr, unlimited, Ctx) ->
    {ValBin, ReqBytes, Ctx};
clamp_memory_limit(_ValBin, unlimited, MaxStr, MaxBytes, Ctx) when
    is_integer(MaxBytes) andalso MaxBytes > 0
->
    {MaxStr, MaxBytes, Ctx};
clamp_memory_limit(_ValBin, ReqBytes, MaxStr, MaxBytes, Ctx) when
    is_integer(ReqBytes) andalso is_integer(MaxBytes) andalso MaxBytes > 0 andalso
        ReqBytes > MaxBytes
->
    Msg = iolist_to_binary(
        io_lib:format(
            "Failed to set memory_limit to ~p bytes. "
            "Setting to max_memory_limit instead (currently: ~p bytes)",
            [ReqBytes, MaxBytes]
        )
    ),
    Ctx1 = pinchpi_eval:emit_php_error(2, Msg, pinchpi_eval:current_line(), Ctx),
    {MaxStr, MaxBytes, Ctx1};
clamp_memory_limit(ValBin, ReqBytes, _MaxStr, _MaxBytes, Ctx) ->
    {ValBin, ReqBytes, Ctx}.

-spec ini_parse_quantity(term(), pinchpi_context:ctx()) ->
    {ok, integer(), pinchpi_context:ctx()}.
ini_parse_quantity(Val, Ctx) ->
    Str = to_str_val(Val),
    Trimmed = string:trim(Str),
    {Sign, AfterSign} = take_qty_sign(Trimmed),
    case parse_qty_num(AfterSign) of
        none ->
            {ok, 0, Ctx};
        {Num, NumStr, Suffix} ->
            {Mult, Ctx1} = parse_qty_suffix(Str, NumStr, Suffix, Ctx),
            {ok, Sign * Num * Mult, Ctx1}
    end.

take_qty_sign(<<"-", Rest/binary>>) -> {-1, Rest};
take_qty_sign(<<"+", Rest/binary>>) -> {1, Rest};
take_qty_sign(Bin) -> {1, Bin}.

parse_qty_num(<<"0x", Rest/binary>>) -> parse_qty_base(Rest, 16, <<"0x">>);
parse_qty_num(<<"0X", Rest/binary>>) -> parse_qty_base(Rest, 16, <<"0X">>);
parse_qty_num(<<"0b", Rest/binary>>) -> parse_qty_base(Rest, 2, <<"0b">>);
parse_qty_num(<<"0B", Rest/binary>>) -> parse_qty_base(Rest, 2, <<"0B">>);
parse_qty_num(<<"0o", Rest/binary>>) -> parse_qty_base(Rest, 8, <<"0o">>);
parse_qty_num(<<"0O", Rest/binary>>) -> parse_qty_base(Rest, 8, <<"0O">>);
parse_qty_num(Bin) -> parse_qty_base(Bin, 10, <<>>).

parse_qty_base(Bin, Base, Prefix) ->
    {Digits, Rest} = take_base_digits(Bin, Base, <<>>),
    case Digits of
        <<>> ->
            none;
        _ ->
            Num = binary_to_integer(Digits, Base),
            {Num, <<Prefix/binary, Digits/binary>>, Rest}
    end.

take_base_digits(<<C, Rest/binary>>, Base, Acc) ->
    case is_base_digit(C, Base) of
        true -> take_base_digits(Rest, Base, <<Acc/binary, C>>);
        false -> {Acc, <<C, Rest/binary>>}
    end;
take_base_digits(<<>>, _Base, Acc) ->
    {Acc, <<>>}.

is_base_digit(C, 10) ->
    C >= $0 andalso C =< $9;
is_base_digit(C, 8) ->
    C >= $0 andalso C =< $7;
is_base_digit(C, 2) ->
    C =:= $0 orelse C =:= $1;
is_base_digit(C, 16) ->
    (C >= $0 andalso C =< $9) orelse (C >= $a andalso C =< $f) orelse (C >= $A andalso C =< $F).

parse_qty_suffix(_Orig, _NumStr, <<>>, Ctx) ->
    {1, Ctx};
parse_qty_suffix(Orig, NumStr, Suffix, Ctx) ->
    Last = binary:at(Suffix, byte_size(Suffix) - 1),
    Mult = qty_mult(Last),
    case {byte_size(Suffix), Mult} of
        {1, M} when M > 1 ->
            {M, Ctx};
        {1, 1} when Last =:= $b orelse Last =:= $B ->
            {1, Ctx};
        {_, 1} ->
            LastStr = <<Last>>,
            Msg =
                <<"Invalid quantity \"", Orig/binary, "\": unknown multiplier \"", LastStr/binary,
                    "\", interpreting as \"", NumStr/binary, "\" for backwards compatibility">>,
            {1, pinchpi_eval:emit_php_error(2, Msg, pinchpi_eval:current_line(), Ctx)};
        {_, M} ->
            LastStr = <<Last>>,
            Msg =
                <<"Invalid quantity \"", Orig/binary, "\", interpreting as \"", NumStr/binary, " ",
                    LastStr/binary, "\" for backwards compatibility">>,
            {M, pinchpi_eval:emit_php_error(2, Msg, pinchpi_eval:current_line(), Ctx)}
    end.

qty_mult(C) when C =:= $k; C =:= $K -> 1024;
qty_mult(C) when C =:= $m; C =:= $M -> 1048576;
qty_mult(C) when C =:= $g; C =:= $G -> 1073741824;
qty_mult(_) -> 1.

eval_mktime(Args) ->
    {{CY, CM, CD}, {CH, CMin, CS}} = calendar:universal_time(),
    IntArgs = [to_int_val(A) || A <- Args],
    Padded = pad_mktime_args(IntArgs, [CH, CMin, CS, CM, CD, CY]),
    {H, Min, S, M, D, Y} = list_to_tuple(Padded),
    calendar:datetime_to_gregorian_seconds({{Y, M, D}, {H, Min, S}}) - 62167219200.

pad_mktime_args([], Defaults) -> Defaults;
pad_mktime_args([H | T], [_ | DT]) -> [H | pad_mktime_args(T, DT)];
pad_mktime_args([H | _], []) -> [H].

parse_memory_limit(<<"-1">>) ->
    unlimited;
parse_memory_limit(Bin) ->
    Trimmed = string:trim(Bin),
    Size = byte_size(Trimmed),
    case Size of
        0 ->
            error;
        _ ->
            Last = binary:at(Trimmed, Size - 1),
            Mult = mem_unit_mult(Last),
            NumBin =
                case Mult of
                    1 -> Trimmed;
                    _ -> binary:part(Trimmed, 0, Size - 1)
                end,
            try binary_to_integer(NumBin) of
                N when N > 0 -> N * Mult;
                _ -> error
            catch
                _:_ -> error
            end
    end.

mem_unit_mult(C) when C =:= $k; C =:= $K -> 1024;
mem_unit_mult(C) when C =:= $m; C =:= $M -> 1024 * 1024;
mem_unit_mult(C) when C =:= $g; C =:= $G -> 1024 * 1024 * 1024;
mem_unit_mult(_) -> 1.

-spec print_r_io(term(), non_neg_integer(), pinchpi_context:ctx() | undefined) -> iodata().
print_r_io(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Indent, Ctx) when
    Ctx =/= undefined
->
    print_r_io(deref_heap(Ctx, Ref), Indent, Ctx);
print_r_io(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr, Indent, Ctx) ->
    print_r_entries(<<"Array\n">>, pinchpi_array:to_list(Arr), Indent, Ctx);
print_r_io(undefined, _Indent, _Ctx) ->
    <<>>;
print_r_io(true, _Indent, _Ctx) ->
    <<"1">>;
print_r_io(false, _Indent, _Ctx) ->
    <<>>;
print_r_io(V, _Indent, _Ctx) when is_integer(V) ->
    integer_to_binary(V);
print_r_io(V, _Indent, _Ctx) when is_float(V) ->
    format_php_float(V);
print_r_io(V, _Indent, _Ctx) when is_binary(V) ->
    V;
print_r_io(
    #{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls, properties := Props},
    Indent,
    Ctx
) ->
    PropMap = read_print_r_props(Props, Ctx),
    VisMap =
        case Ctx of
            undefined -> #{};
            _ -> class_prop_vis(Cls, Ctx)
        end,
    Order =
        case Ctx of
            undefined -> [];
            _ -> class_prop_order(Cls, Ctx)
        end,
    OrderMap = build_order_map(Order),
    RawEntries = [
        {maps:get(K, OrderMap, 1000000), K, V}
     || {K, V} <- maps:to_list(PropMap),
        is_visible_dump_key(K)
    ],
    Sorted = lists:sort(fun({O1, K1, _}, {O2, K2, _}) -> {O1, K1} =< {O2, K2} end, RawEntries),
    Entries = [{print_r_prop_key(K, VisMap), V} || {_, K, V} <- Sorted],
    print_r_entries(<<Cls/binary, " Object\n">>, Entries, Indent, Ctx);
print_r_io(_, _Indent, _Ctx) ->
    <<>>.

is_visible_dump_key(<<"__PHP_Incomplete_Class_Name">>) -> true;
is_visible_dump_key(<<"__priv:", _/binary>>) -> true;
is_visible_dump_key(<<"__", _/binary>>) -> false;
is_visible_dump_key(_) -> true.

print_r_prop_key(<<"__priv:", Rest/binary>>, _VisMap) ->
    case binary:split(Rest, <<":">>) of
        [Owner, Name] -> <<Name/binary, ":", Owner/binary, ":private">>;
        _ -> Rest
    end;
print_r_prop_key(K, VisMap) ->
    case maps:get(K, VisMap, public) of
        protected -> <<K/binary, ":protected">>;
        _ -> K
    end.

print_r_entries(Header, Entries, Indent, Ctx) ->
    Pad = indent_pad(Indent),
    InnerPad = indent_pad(Indent + 4),
    Body = [
        [InnerPad, format_key(K, false), <<" => ">>, print_r_io(V, Indent + 8, Ctx), <<"\n">>]
     || {K, V} <- Entries
    ],
    [Header, Pad, <<"(\n">>, Body, Pad, <<")\n">>].

read_print_r_props(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Ctx) when
    Ctx =/= undefined
->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, M} when is_map(M) -> M;
        _ -> #{}
    end;
read_print_r_props(M, _Ctx) when is_map(M) ->
    M;
read_print_r_props(_, _) ->
    #{}.

-spec php_serialize(term()) -> binary().
php_serialize(undefined) ->
    <<"N;">>;
php_serialize(true) ->
    <<"b:1;">>;
php_serialize(false) ->
    <<"b:0;">>;
php_serialize(I) when is_integer(I) ->
    <<"i:", (integer_to_binary(I))/binary, ";">>;
php_serialize(F) when is_float(F) ->
    <<"d:", (format_php_float_full(F))/binary, ";">>;
php_serialize(B) when is_binary(B) ->
    <<"s:", (integer_to_binary(byte_size(B)))/binary, ":\"", B/binary, "\";">>;
php_serialize(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr) ->
    Pairs = pinchpi_array:to_list(Arr),
    Entries = iolist_to_binary([[php_serialize(K), php_serialize(V)] || {K, V} <- Pairs]),
    <<"a:", (integer_to_binary(length(Pairs)))/binary, ":{", Entries/binary, "}">>;
php_serialize(_) ->
    <<"N;">>.

-spec php_unserialize(binary()) -> term().
php_unserialize(Bin) ->
    try parse_ser(Bin) of
        {Val, _Rest} -> Val
    catch
        _:_ -> false
    end.

-spec parse_ser(binary()) -> {term(), binary()}.
parse_ser(<<"N;", Rest/binary>>) ->
    {undefined, Rest};
parse_ser(<<"b:1;", Rest/binary>>) ->
    {true, Rest};
parse_ser(<<"b:0;", Rest/binary>>) ->
    {false, Rest};
parse_ser(<<"i:", Rest/binary>>) ->
    parse_ser_num(Rest, fun binary_to_integer/1);
parse_ser(<<"d:", Rest/binary>>) ->
    parse_ser_num(Rest, fun binary_to_float/1);
parse_ser(<<"s:", Rest/binary>>) ->
    {Str, After} = parse_ser_len_str(Rest),
    {Str, <<";", After1/binary>>} = {Str, After},
    {Str, After1};
parse_ser(<<"a:", Rest/binary>>) ->
    {Cnt, AfterCnt} = parse_ser_cnt(Rest),
    parse_ser_arr(Cnt, AfterCnt, pinchpi_array:new()).

parse_ser_len_str(Rest) ->
    [LenBin, AfterLen] = binary:split(Rest, <<":\"">>),
    Len = binary_to_integer(LenBin),
    <<Str:Len/binary, "\"", After/binary>> = AfterLen,
    {Str, After}.

-spec parse_ser_arr(non_neg_integer(), binary(), pinchpi_array:php_array()) ->
    {pinchpi_array:php_array(), binary()}.
parse_ser_arr(0, <<"}", Rest/binary>>, Acc) ->
    {Acc, Rest};
parse_ser_arr(N, Bin, Acc) when N > 0 ->
    {K, R1} = parse_ser(Bin),
    {V, R2} = parse_ser(R1),
    parse_ser_arr(N - 1, R2, pinchpi_array:put(Acc, K, V)).

-spec parse_ser_num(binary(), fun((binary()) -> number())) -> {number(), binary()}.
parse_ser_num(Rest, Conv) ->
    [NumBin, After] = binary:split(Rest, <<";">>),
    {Conv(NumBin), After}.

-spec serialize_ctx(term(), pinchpi_context:ctx()) -> {ok, term(), pinchpi_context:ctx()}.
serialize_ctx(Val, Ctx) ->
    case php_serialize_ctx(Val, Ctx) of
        {{throw, _} = Sig, Ctx1} -> {ok, Sig, Ctx1};
        {Bin, Ctx1} -> {ok, Bin, Ctx1}
    end.

php_serialize_ctx(#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls} = Obj, Ctx) ->
    case pinchpi_object:is_subclass_or_impl(Cls, <<"Serializable">>, Ctx) of
        true ->
            serialize_custom_obj(Obj, Cls, Ctx);
        false ->
            {Pairs, Ctx1} = serialize_obj_pairs(Obj, Cls, Ctx),
            case serialize_pairs_ctx(Pairs, Ctx1, <<>>) of
                {{throw, _} = Sig, Ctx2} ->
                    {Sig, Ctx2};
                {Entries, Ctx2} ->
                    ClsLen = integer_to_binary(byte_size(Cls)),
                    Cnt = integer_to_binary(length(Pairs)),
                    {
                        <<"O:", ClsLen/binary, ":\"", Cls/binary, "\":", Cnt/binary, ":{",
                            Entries/binary, "}">>,
                        Ctx2
                    }
            end
    end;
php_serialize_ctx(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr, Ctx) ->
    Pairs = pinchpi_array:to_list(Arr),
    case serialize_pairs_ctx(Pairs, Ctx, <<>>) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {Entries, Ctx1} ->
            {<<"a:", (integer_to_binary(length(Pairs)))/binary, ":{", Entries/binary, "}">>, Ctx1}
    end;
php_serialize_ctx(Val, Ctx) ->
    {php_serialize(Val), Ctx}.

serialize_custom_obj(Obj, Cls, Ctx) ->
    case pinchpi_object:call_method(Obj, <<"serialize">>, [], false, Ctx) of
        {{throw, _} = Sig, Ctx1} ->
            {Sig, Ctx1};
        {undefined, Ctx1} ->
            {<<"N;">>, Ctx1};
        {Bin, Ctx1} when is_binary(Bin) ->
            ClsLen = integer_to_binary(byte_size(Cls)),
            DataLen = integer_to_binary(byte_size(Bin)),
            {
                <<"C:", ClsLen/binary, ":\"", Cls/binary, "\":", DataLen/binary, ":{", Bin/binary,
                    "}">>,
                Ctx1
            };
        {_, Ctx1} ->
            pinchpi_eval:throw_php_error(
                <<"Exception">>,
                <<Cls/binary, "::serialize() must return a string or NULL">>,
                Ctx1
            )
    end.

serialize_pairs_ctx([], Ctx, Acc) ->
    {Acc, Ctx};
serialize_pairs_ctx([{K, V} | Rest], Ctx, Acc) ->
    case php_serialize_ctx(K, Ctx) of
        {{throw, _} = Sig, C1} ->
            {Sig, C1};
        {KB, C1} ->
            case php_serialize_ctx(V, C1) of
                {{throw, _} = Sig, C2} -> {Sig, C2};
                {VB, C2} -> serialize_pairs_ctx(Rest, C2, <<Acc/binary, KB/binary, VB/binary>>)
            end
    end.

serialize_obj_pairs(Obj, Cls, Ctx) ->
    Arr = pinchpi_object:object_to_php_array(Obj, Ctx),
    AllPairs = pinchpi_array:to_list(Arr),
    case pinchpi_object:find_method(Cls, <<"__sleep">>, Ctx) of
        {ok, _} ->
            {SleepRes, Ctx1} = pinchpi_object:call_method(Obj, <<"__sleep">>, [], false, Ctx),
            Keys =
                case SleepRes of
                    #{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} ->
                        pinchpi_array:values(SleepRes);
                    _ ->
                        []
                end,
            filter_sleep_pairs(Keys, AllPairs, Cls, Ctx1, []);
        error ->
            {AllPairs, Ctx}
    end.

filter_sleep_pairs([], _AllPairs, _Cls, Ctx, Acc) ->
    {lists:reverse(Acc), Ctx};
filter_sleep_pairs([K | Rest], AllPairs, Cls, Ctx, Acc) when is_binary(K) ->
    case find_sleep_prop(K, AllPairs, Cls) of
        {ok, Pair} ->
            filter_sleep_pairs(Rest, AllPairs, Cls, Ctx, [Pair | Acc]);
        error ->
            Msg =
                <<"serialize(): \"", K/binary,
                    "\" returned as member variable from __sleep() but does not exist">>,
            Ctx1 = pinchpi_eval:emit_php_error(2, Msg, pinchpi_eval:current_line(), Ctx),
            filter_sleep_pairs(Rest, AllPairs, Cls, Ctx1, Acc)
    end;
filter_sleep_pairs([_ | Rest], AllPairs, Cls, Ctx, Acc) ->
    filter_sleep_pairs(Rest, AllPairs, Cls, Ctx, Acc).

find_sleep_prop(K, AllPairs, Cls) ->
    PrivK = <<0, Cls/binary, 0, K/binary>>,
    ProtK = <<0, "*", 0, K/binary>>,
    case lists:keyfind(K, 1, AllPairs) of
        {_, _} = P ->
            {ok, P};
        false ->
            case lists:keyfind(PrivK, 1, AllPairs) of
                {_, _} = P ->
                    {ok, P};
                false ->
                    case lists:keyfind(ProtK, 1, AllPairs) of
                        {_, _} = P -> {ok, P};
                        false -> error
                    end
            end
    end.

-spec unserialize_ctx(binary(), pinchpi_context:ctx()) -> {ok, term(), pinchpi_context:ctx()}.
unserialize_ctx(Bin, Ctx) when is_binary(Bin) ->
    try parse_ser_ctx(Bin, Ctx) of
        {{throw, _} = Sig, _Rest, Ctx1} -> {ok, Sig, Ctx1};
        {Val, _Rest, Ctx1} -> {ok, Val, Ctx1}
    catch
        _:_ -> {ok, false, Ctx}
    end;
unserialize_ctx(_, Ctx) ->
    {ok, false, Ctx}.

parse_ser_ctx(<<"C:", Rest/binary>>, Ctx) ->
    {Cls, <<":", AfterCls/binary>>} = parse_ser_len_str(Rest),
    {DataLen, AfterLen} = parse_ser_cnt(AfterCls),
    <<Data:DataLen/binary, "}", AfterObj/binary>> = AfterLen,
    {_, Ctx1} = pinchpi_object:try_autoload(Cls, Ctx),
    build_custom_unserialized_obj(Cls, Data, AfterObj, Ctx1);
parse_ser_ctx(<<"a:", Rest/binary>>, Ctx) ->
    {Cnt, AfterCnt} = parse_ser_cnt(Rest),
    parse_ser_kv_ctx(
        Cnt,
        AfterCnt,
        pinchpi_array:new(),
        fun(K, V, Acc) -> pinchpi_array:put(Acc, K, V) end,
        Ctx
    );
parse_ser_ctx(<<"O:", Rest/binary>>, Ctx) ->
    {Cls, <<":", AfterCls/binary>>} = parse_ser_len_str(Rest),
    {Cnt, AfterCnt} = parse_ser_cnt(AfterCls),
    {Props, AfterObj, Ctx1} = parse_ser_kv_ctx(
        Cnt,
        AfterCnt,
        #{},
        fun(K, V, Acc) -> Acc#{(unserialize_prop_key(K)) => V} end,
        Ctx
    ),
    {_, Ctx2} = pinchpi_object:try_autoload(Cls, Ctx1),
    build_unserialized_obj(Cls, Props, AfterObj, Ctx2);
parse_ser_ctx(Bin, Ctx) ->
    {Val, Rest} = parse_ser(Bin),
    {Val, Rest, Ctx}.

parse_ser_cnt(Rest) ->
    [CntBin, AfterCnt] = binary:split(Rest, <<":{">>),
    {binary_to_integer(CntBin), AfterCnt}.

parse_ser_kv_ctx(0, <<"}", Rest/binary>>, Acc, _PutFun, Ctx) ->
    {Acc, Rest, Ctx};
parse_ser_kv_ctx(N, Bin, Acc, PutFun, Ctx) when N > 0 ->
    {K, R1, Ctx1} = parse_ser_ctx(Bin, Ctx),
    {V, R2, Ctx2} = parse_ser_ctx(R1, Ctx1),
    parse_ser_kv_ctx(N - 1, R2, PutFun(K, V, Acc), PutFun, Ctx2).

unserialize_prop_key(<<0, "*", 0, Name/binary>>) ->
    Name;
unserialize_prop_key(<<0, Rest/binary>>) ->
    case binary:split(Rest, <<0>>) of
        [Owner, Name] -> <<"__priv:", Owner/binary, ":", Name/binary>>;
        _ -> Rest
    end;
unserialize_prop_key(K) ->
    K.

build_unserialized_obj(Cls, Props, Rest, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, _} ->
            Ref = pinchpi_context:alloc_heap(Ctx, Props),
            Obj = pinchpi_struct:runtime(object, #{
                class => Cls, properties => Ref, id => maps:get(id, Ref)
            }),
            Ctx1 =
                case pinchpi_object:find_method(Cls, <<"__wakeup">>, Ctx) of
                    {ok, _} ->
                        {_, C} = pinchpi_object:call_method(Obj, <<"__wakeup">>, [], false, Ctx),
                        C;
                    error ->
                        Ctx
                end,
            {Obj, Rest, Ctx1};
        error ->
            incomplete_class_obj(Cls, Props, Rest, Ctx)
    end.

build_custom_unserialized_obj(Cls, Data, Rest, Ctx) ->
    case pinchpi_context:get_class(Ctx, Cls) of
        {ok, ClassDef} ->
            {InitProps, Ctx0} = pinchpi_object:init_hierarchy_props(ClassDef, Ctx),
            Ref = pinchpi_context:alloc_heap(Ctx0, InitProps),
            Obj = pinchpi_struct:runtime(object, #{
                class => Cls, properties => Ref, id => maps:get(id, Ref)
            }),
            DataArg = pinchpi_struct:ast(literal, #{value => Data, kind => string}),
            case pinchpi_object:call_method(Obj, <<"unserialize">>, [DataArg], false, Ctx0) of
                {{throw, _} = Sig, Ctx1} -> {Sig, Rest, Ctx1};
                {_, Ctx1} -> {Obj, Rest, Ctx1}
            end;
        error ->
            incomplete_class_obj(Cls, #{}, Rest, Ctx)
    end.

incomplete_class_obj(Cls, Props, Rest, Ctx) ->
    IncProps = Props#{<<"__PHP_Incomplete_Class_Name">> => Cls},
    Ref = pinchpi_context:alloc_heap(Ctx, IncProps),
    Obj = pinchpi_struct:runtime(object, #{
        class => <<"__PHP_Incomplete_Class">>, properties => Ref, id => maps:get(id, Ref)
    }),
    {Obj, Rest, Ctx}.

-spec is_php_numeric(term()) -> boolean().
is_php_numeric(V) when is_number(V) -> true;
is_php_numeric(B) when is_binary(B) ->
    T = string:trim(B),
    case re:run(T, <<"^[+-]?([0-9]+(\\.[0-9]*)?|\\.[0-9]+)([eE][+-]?[0-9]+)?$">>) of
        {match, _} -> true;
        nomatch -> false
    end;
is_php_numeric(_) ->
    false.

-spec to_int_val(term()) -> integer().
to_int_val(I) when is_integer(I) -> I;
to_int_val(F) when is_float(F) -> trunc(F);
to_int_val(true) ->
    1;
to_int_val(false) ->
    0;
to_int_val(undefined) ->
    0;
to_int_val(B) when is_binary(B) ->
    case string:to_integer(string:trim(B)) of
        {I, _} when is_integer(I) -> I;
        _ -> 0
    end;
to_int_val(_) ->
    0.

-spec to_float_num(term()) -> float().
to_float_num(F) when is_float(F) -> F;
to_float_num(I) when is_integer(I) -> float(I);
to_float_num(true) ->
    1.0;
to_float_num(false) ->
    0.0;
to_float_num(undefined) ->
    0.0;
to_float_num(B) when is_binary(B) ->
    T = string:trim(B),
    case string:to_float(T) of
        {F, _} when is_float(F) -> F;
        _ -> float(to_int_val(T))
    end;
to_float_num(_) ->
    0.0.

-spec to_str_val(term()) -> binary().
to_str_val(B) when is_binary(B) -> B;
to_str_val(I) when is_integer(I) -> integer_to_binary(I);
to_str_val(F) when is_float(F) -> format_php_float(F);
to_str_val(true) -> <<"1">>;
to_str_val(false) -> <<>>;
to_str_val(undefined) -> <<>>;
to_str_val(_) -> <<>>.

-spec format_php_float(float()) -> binary().
format_php_float(F) when F >= 1.7976931348623157e308 ->
    <<"INF">>;
format_php_float(F) when F =< -1.7976931348623157e308 ->
    <<"-INF">>;
format_php_float(F) ->
    ieee754_format(F, get_precision(), echo).

format_float_decimal(F, Decimals) ->
    Short = float_to_binary(F, [short]),
    case binary:match(Short, [<<"e">>, <<"E">>]) of
        nomatch ->
            case binary:split(Short, <<".0">>) of
                [IntPart, <<>>] -> IntPart;
                _ -> Short
            end;
        _ ->
            try
                float_to_binary(F, [compact, {decimals, Decimals}])
            catch
                error:badarg -> format_php_float(F)
            end
    end.

format_php_float_full(F) when F >= 1.7976931348623157e308 ->
    <<"INF">>;
format_php_float_full(F) when F =< -1.7976931348623157e308 ->
    <<"-INF">>;
format_php_float_full(F) ->
    ieee754_format(F, get_serialize_precision(), serialize).

ieee754_format(F, _Prec, _Mode) when F >= 1.7976931348623157e308 ->
    <<"INF">>;
ieee754_format(F, _Prec, _Mode) when F =< -1.7976931348623157e308 ->
    <<"-INF">>;
ieee754_format(F, -1, Mode) ->
    Short = float_to_binary(F, [short]),
    case Mode of
        var_export ->
            case binary:match(Short, [<<".">>, <<"e">>, <<"E">>]) of
                nomatch -> <<Short/binary, ".0">>;
                _ -> format_sci_upper(Short)
            end;
        _ ->
            format_sci_upper(Short)
    end;
ieee754_format(F, Prec0, Mode) ->
    Prec = eff_prec(Prec0),
    case F == 0.0 of
        true ->
            case Mode of
                var_export -> <<"0.0">>;
                serialize when Prec0 =:= 0 -> <<"0.0E+0">>;
                _ -> <<"0">>
            end;
        false ->
            {SignBin, DigitsList, Exp10} = float_exact_digits(F),
            {RoundedDigits, FinalExp} = round_sig_digits(DigitsList, Exp10, Prec),
            Trimmed = lists:reverse(drop_trailing_zeros(lists:reverse(RoundedDigits))),
            ForceSci = (Prec0 =:= 0 andalso Mode =:= serialize),
            format_php_digits(SignBin, Trimmed, FinalExp, Prec0, Mode, ForceSci)
    end.

float_exact_digits(F) ->
    <<Sign:1, ExpBits:11, MantBits:52>> = <<F:64/float>>,
    SignBin =
        case Sign of
            1 -> <<"-">>;
            0 -> <<>>
        end,
    {M, E} =
        case ExpBits of
            0 -> {MantBits, -1074};
            _ -> {(1 bsl 52) bor MantBits, ExpBits - 1075}
        end,
    {IntVal, Scale10} =
        case E >= 0 of
            true -> {M bsl E, 0};
            false -> {M * int_pow(5, -E), -E}
        end,
    Digits = integer_to_list(IntVal),
    Exp10 = length(Digits) - 1 - Scale10,
    {SignBin, Digits, Exp10}.

int_pow(_, 0) ->
    1;
int_pow(Base, Exp) when Exp rem 2 =:= 0 ->
    Half = int_pow(Base, Exp div 2),
    Half * Half;
int_pow(Base, Exp) ->
    Base * int_pow(Base, Exp - 1).

round_sig_digits(Digits, Exp10, Prec) ->
    Len = length(Digits),
    case Len =< Prec of
        true ->
            {Digits, Exp10};
        false ->
            {Keep, [Next | _]} = lists:split(Prec, Digits),
            case Next >= $5 of
                true -> add_one_digit(Keep, Exp10);
                false -> {Keep, Exp10}
            end
    end.

add_one_digit(Digits, Exp10) ->
    case add_one_rev(lists:reverse(Digits)) of
        {carry, Res} -> {[$1 | lists:reverse(Res)], Exp10 + 1};
        {ok, Res} -> {lists:reverse(Res), Exp10}
    end.

add_one_rev([]) ->
    {carry, []};
add_one_rev([$9 | Rest]) ->
    {Status, Tail} = add_one_rev(Rest),
    {Status, [$0 | Tail]};
add_one_rev([D | Rest]) ->
    {ok, [D + 1 | Rest]}.

drop_trailing_zeros([$0 | Rest]) -> drop_trailing_zeros(Rest);
drop_trailing_zeros(List) -> List.

format_php_digits(SignBin, Digits, Exp10, Prec0, Mode, ForceSci) ->
    EffPrec = eff_prec(Prec0),
    UseSci =
        ForceSci orelse
            (Exp10 < -4) orelse
            (Prec0 =:= 0 andalso Exp10 =/= 0) orelse
            (Prec0 > 0 andalso Exp10 >= EffPrec),
    case UseSci of
        true ->
            [First | Rest] = Digits,
            MantBin =
                case Rest of
                    [] when Mode =:= var_export orelse Mode =:= serialize orelse Prec0 =:= 0 ->
                        <<First, ".0">>;
                    [] ->
                        <<First>>;
                    _ ->
                        <<(list_to_binary([First, $. | Rest]))/binary>>
                end,
            ExpSign =
                case Exp10 >= 0 of
                    true -> <<"+">>;
                    false -> <<"-">>
                end,
            ExpBin = integer_to_binary(abs(Exp10)),
            <<SignBin/binary, MantBin/binary, "E", ExpSign/binary, ExpBin/binary>>;
        false ->
            DecStr = format_decimal_digits(Digits, Exp10, Mode),
            <<SignBin/binary, DecStr/binary>>
    end.

format_decimal_digits(Digits, Exp10, _Mode) when Exp10 < 0 ->
    Zeros = lists:duplicate(-Exp10 - 1, $0),
    list_to_binary([$0, $. | Zeros ++ Digits]);
format_decimal_digits(Digits, Exp10, Mode) ->
    IntLen = Exp10 + 1,
    Len = length(Digits),
    case Len =< IntLen of
        true ->
            Pad = lists:duplicate(IntLen - Len, $0),
            IntBin = list_to_binary(Digits ++ Pad),
            case Mode of
                var_export -> <<IntBin/binary, ".0">>;
                _ -> IntBin
            end;
        false ->
            {IntPart, FracPart} = lists:split(IntLen, Digits),
            list_to_binary(IntPart ++ [$. | FracPart])
    end.

eff_prec(0) -> 1;
eff_prec(P) -> P.

get_precision() ->
    case erlang:get(pinchpi_precision) of
        P when is_integer(P) -> P;
        _ -> 14
    end.

get_serialize_precision() ->
    case erlang:get(pinchpi_serialize_precision) of
        P when is_integer(P) -> P;
        _ -> -1
    end.

format_sci_upper(Bin) ->
    case binary:split(Bin, <<"e">>) of
        [Mant, <<"-", _/binary>> = Exp] -> <<Mant/binary, "E", Exp/binary>>;
        [Mant, <<"+", _/binary>> = Exp] -> <<Mant/binary, "E", Exp/binary>>;
        [Mant, Exp] -> <<Mant/binary, "E+", Exp/binary>>;
        _ -> Bin
    end.

-spec php_var_export(term()) -> binary().
php_var_export(undefined) ->
    <<"NULL">>;
php_var_export(true) ->
    <<"true">>;
php_var_export(false) ->
    <<"false">>;
php_var_export(F) when is_float(F) ->
    ieee754_format(F, get_serialize_precision(), var_export);
php_var_export(N) when is_integer(N) ->
    integer_to_binary(N);
php_var_export(B) when is_binary(B) ->
    Esc0 = binary:replace(B, <<"\\">>, <<"\\\\">>, [global]),
    Esc1 = binary:replace(Esc0, <<"'">>, <<"\\'">>, [global]),
    Esc = binary:replace(Esc1, <<0>>, <<"' . \"\\0\" . '">>, [global]),
    <<"'", Esc/binary, "'">>;
php_var_export(#{'__struct__' := 'Elixir.PinchPi.Runtime.Array'} = Arr) ->
    Items = [
        [<<"  ">>, php_var_export(K), <<" => ">>, php_var_export(V), <<",\n">>]
     || {K, V} <- pinchpi_array:to_list(Arr)
    ],
    iolist_to_binary([<<"array (\n">>, Items, <<")">>]);
php_var_export(_) ->
    <<"NULL">>.

-spec trim_float_zeros(binary()) -> binary().
trim_float_zeros(Bin) ->
    case binary:split(Bin, <<"E">>) of
        [Mant, Exp] ->
            <<(trim_mantissa_zeros(Mant, true))/binary, "E", Exp/binary>>;
        [Bin] ->
            case binary:split(Bin, <<"e">>) of
                [Mant, Exp] -> <<(trim_mantissa_zeros(Mant, true))/binary, "e", Exp/binary>>;
                [Mant] -> trim_mantissa_zeros(Mant, false)
            end
    end.

-spec trim_mantissa_zeros(binary(), boolean()) -> binary().
trim_mantissa_zeros(Bin, KeepDotZero) ->
    case binary:match(Bin, [<<".">>]) of
        {_, _} ->
            Trimmed = string:trim(Bin, trailing, "0"),
            case binary:last(Trimmed) of
                $. when KeepDotZero -> <<Trimmed/binary, "0">>;
                $. -> binary:part(Trimmed, 0, byte_size(Trimmed) - 1);
                _ -> Trimmed
            end;
        nomatch ->
            Bin
    end.
