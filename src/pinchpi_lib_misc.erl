-module(pinchpi_lib_misc).

-export([dispatch/2]).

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
dispatch(<<"gettype">>, [V]) ->
    {ok, php_type(V)};
dispatch(<<"preg_match">>, [Pattern, Subject]) when is_binary(Pattern), is_binary(Subject) ->
    {ok, preg_match(Pattern, Subject)};
dispatch(_, _) ->
    error.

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
