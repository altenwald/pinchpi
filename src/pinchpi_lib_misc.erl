-module(pinchpi_lib_misc).

-export([dispatch/2, var_dump/2]).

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
    {ok, pinchpi_struct:is_struct(V, 'Elixir.PinchPi.Runtime.Object')};
dispatch(<<"get_class">>, [#{'__struct__' := 'Elixir.PinchPi.Runtime.Object', class := Cls}]) ->
    {ok, Cls};
dispatch(<<"gettype">>, [V]) ->
    {ok, php_type(V)};
dispatch(<<"preg_match">>, [Pattern, Subject]) when is_binary(Pattern), is_binary(Subject) ->
    {ok, preg_match(Pattern, Subject)};
dispatch(<<"error_reporting">>, _) ->
    {ok, 32767};
dispatch(<<"assert">>, [Cond | _]) ->
    {ok, is_truthy(Cond)};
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
format_dump(F, Indent, _Ctx) when is_float(F) ->
    [indent_pad(Indent), <<"float(">>, float_to_binary(F, [compact, {decimals, 12}]), <<")\n">>];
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
    PropMap = read_props(Props, Ctx),
    Header = [
        <<"object(">>,
        Cls,
        <<")#">>,
        integer_to_binary(Id),
        <<" (">>,
        integer_to_binary(maps:size(PropMap)),
        <<") {\n">>
    ],
    format_entries(Header, lists:sort(maps:to_list(PropMap)), Indent, Ctx).

-spec format_entries(
    iodata(),
    [{pinchpi_array:array_key(), term()}],
    non_neg_integer(),
    pinchpi_context:ctx()
) -> iodata().
format_entries(Header, Pairs, Indent, Ctx) ->
    Pad = indent_pad(Indent),
    Body = [
        [indent_pad(Indent + 2), format_key(K), <<"=>\n">>, format_dump(V, Indent + 2, Ctx)]
     || {K, V} <- Pairs
    ],
    [Pad, Header, Body, Pad, <<"}\n">>].

-spec indent_pad(non_neg_integer()) -> binary().
indent_pad(N) ->
    binary:copy(<<" ">>, N).

-spec format_key(pinchpi_array:array_key()) -> iodata().
format_key(K) when is_integer(K) ->
    [<<"[">>, integer_to_binary(K), <<"]">>];
format_key(K) when is_binary(K) ->
    [<<"[\"">>, K, <<"\"]">>].

-spec read_props(pinchpi_struct:struct_map() | map(), pinchpi_context:ctx()) -> map().
read_props(#{'__struct__' := 'Elixir.PinchPi.Runtime.MemRef'} = Ref, Ctx) ->
    case pinchpi_context:read_heap(Ctx, Ref) of
        {ok, M} -> M;
        error -> #{}
    end;
read_props(M, _Ctx) when is_map(M) ->
    M.
