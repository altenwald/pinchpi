-module(pinchpi_lexer_tokens).

-export([
    keyword_or_string/1,
    match_operator/1,
    is_ident_start/1,
    is_ident_char/1,
    is_ws/1,
    count_newlines/1,
    unescape_double/1,
    unescape_double_checked/1,
    parse_number/1
]).

-spec keyword_or_string(binary()) -> {atom(), binary()} | atom().
keyword_or_string(Ident) ->
    Lower = string:lowercase(Ident),
    case maps:find(Lower, keywords()) of
        {ok, Kw} -> Kw;
        error -> {t_string, Ident}
    end.

-spec match_operator(binary()) -> {atom(), binary()} | none.
match_operator(<<"===", Rest/binary>>) ->
    {t_is_identical, Rest};
match_operator(<<"!==", Rest/binary>>) ->
    {t_is_not_identical, Rest};
match_operator(<<"<=>", Rest/binary>>) ->
    {t_spaceship, Rest};
match_operator(<<"...", Rest/binary>>) ->
    {t_ellipsis, Rest};
match_operator(<<"<<=", Rest/binary>>) ->
    {t_sl_equal, Rest};
match_operator(<<">>=", Rest/binary>>) ->
    {t_sr_equal, Rest};
match_operator(<<"**=", Rest/binary>>) ->
    {t_pow_equal, Rest};
match_operator(<<"??=", Rest/binary>>) ->
    {t_coalesce_equal, Rest};
match_operator(<<"?->", Rest/binary>>) ->
    {t_nullsafe_object_operator, Rest};
match_operator(<<"==", Rest/binary>>) ->
    {t_is_equal, Rest};
match_operator(<<"!=", Rest/binary>>) ->
    {t_is_not_equal, Rest};
match_operator(<<"<>", Rest/binary>>) ->
    {t_is_not_equal, Rest};
match_operator(<<"<=", Rest/binary>>) ->
    {t_is_smaller_or_equal, Rest};
match_operator(<<">=", Rest/binary>>) ->
    {t_is_greater_or_equal, Rest};
match_operator(<<"&&", Rest/binary>>) ->
    {t_boolean_and, Rest};
match_operator(<<"||", Rest/binary>>) ->
    {t_boolean_or, Rest};
match_operator(<<"??", Rest/binary>>) ->
    {t_coalesce, Rest};
match_operator(<<"->", Rest/binary>>) ->
    {t_object_operator, Rest};
match_operator(<<"::", Rest/binary>>) ->
    {t_paamayim_nekudotayim, Rest};
match_operator(<<"=>", Rest/binary>>) ->
    {t_double_arrow, Rest};
match_operator(<<"++", Rest/binary>>) ->
    {t_inc, Rest};
match_operator(<<"--", Rest/binary>>) ->
    {t_dec, Rest};
match_operator(<<"+=", Rest/binary>>) ->
    {t_plus_equal, Rest};
match_operator(<<"-=", Rest/binary>>) ->
    {t_minus_equal, Rest};
match_operator(<<"*=", Rest/binary>>) ->
    {t_mul_equal, Rest};
match_operator(<<"/=", Rest/binary>>) ->
    {t_div_equal, Rest};
match_operator(<<"%=", Rest/binary>>) ->
    {t_mod_equal, Rest};
match_operator(<<".=", Rest/binary>>) ->
    {t_concat_equal, Rest};
match_operator(<<"&=", Rest/binary>>) ->
    {t_and_equal, Rest};
match_operator(<<"|=", Rest/binary>>) ->
    {t_or_equal, Rest};
match_operator(<<"^=", Rest/binary>>) ->
    {t_xor_equal, Rest};
match_operator(<<"<<", Rest/binary>>) ->
    {t_sl, Rest};
match_operator(<<">>", Rest/binary>>) ->
    {t_sr, Rest};
match_operator(<<"**", Rest/binary>>) ->
    {t_pow, Rest};
match_operator(<<"#[", Rest/binary>>) ->
    {t_attribute, Rest};
match_operator(<<$\\, Rest/binary>>) ->
    {t_ns_separator, Rest};
match_operator(<<C, Rest/binary>>) ->
    case is_single_punct(C) of
        true -> {list_to_atom([C]), Rest};
        false -> none
    end;
match_operator(<<>>) ->
    none.

-spec is_single_punct(byte()) -> boolean().
is_single_punct(C) ->
    lists:member(C, "+-*/%=<>!&|^~.,;:?()[]{}@").

-spec is_ident_start(byte()) -> boolean().
is_ident_start(C) ->
    (C >= $a andalso C =< $z) orelse
        (C >= $A andalso C =< $Z) orelse
        C =:= $_ orelse
        C >= 16#80.

-spec is_ident_char(byte()) -> boolean().
is_ident_char(C) ->
    is_ident_start(C) orelse (C >= $0 andalso C =< $9).

-spec is_ws(byte()) -> boolean().
is_ws(C) ->
    C =:= $\s orelse C =:= $\t orelse C =:= $\r orelse C =:= $\n.

-spec count_newlines(binary()) -> non_neg_integer().
count_newlines(Bin) ->
    count_newlines(Bin, 0).

-spec count_newlines(binary(), non_neg_integer()) -> non_neg_integer().
count_newlines(<<$\n, Rest/binary>>, N) ->
    count_newlines(Rest, N + 1);
count_newlines(<<_, Rest/binary>>, N) ->
    count_newlines(Rest, N);
count_newlines(<<>>, N) ->
    N.

-spec unescape_double(binary()) -> binary().
unescape_double(Bin) ->
    case unescape_double_checked(Bin) of
        {ok, Res} -> Res;
        {error, _} -> Bin
    end.

-spec unescape_double_checked(binary()) -> {ok, binary()} | {error, binary()}.
unescape_double_checked(Bin) ->
    unescape_double(Bin, <<>>).

-spec unescape_double(binary(), binary()) -> {ok, binary()} | {error, binary()}.
unescape_double(<<$\\, $n, Rest/binary>>, Acc) ->
    unescape_double(Rest, <<Acc/binary, $\n>>);
unescape_double(<<$\\, $r, Rest/binary>>, Acc) ->
    unescape_double(Rest, <<Acc/binary, $\r>>);
unescape_double(<<$\\, $t, Rest/binary>>, Acc) ->
    unescape_double(Rest, <<Acc/binary, $\t>>);
unescape_double(<<$\\, $v, Rest/binary>>, Acc) ->
    unescape_double(Rest, <<Acc/binary, $\v>>);
unescape_double(<<$\\, $f, Rest/binary>>, Acc) ->
    unescape_double(Rest, <<Acc/binary, $\f>>);
unescape_double(<<$\\, $e, Rest/binary>>, Acc) ->
    unescape_double(Rest, <<Acc/binary, 27>>);
unescape_double(<<$\\, $\\, Rest/binary>>, Acc) ->
    unescape_double(Rest, <<Acc/binary, $\\>>);
unescape_double(<<$\\, $", Rest/binary>>, Acc) ->
    unescape_double(Rest, <<Acc/binary, $">>);
unescape_double(<<$\\, $$, Rest/binary>>, Acc) ->
    unescape_double(Rest, <<Acc/binary, $$>>);
unescape_double(<<$\\, $u, ${, Rest/binary>>, Acc) ->
    case parse_unicode_escape(Rest) of
        {ok, Utf8, Rem} -> unescape_double(Rem, <<Acc/binary, Utf8/binary>>);
        {error, _} = Err -> Err
    end;
unescape_double(<<$\\, $x, H1, H2, Rest/binary>>, Acc) ->
    case is_hex(H1) andalso is_hex(H2) of
        true ->
            Byte = list_to_integer([H1, H2], 16),
            unescape_double(Rest, <<Acc/binary, Byte>>);
        false ->
            unescape_double_x1(H1, <<H2, Rest/binary>>, Acc)
    end;
unescape_double(<<$\\, $x, H1, Rest/binary>>, Acc) ->
    unescape_double_x1(H1, Rest, Acc);
unescape_double(<<$\\, D1, D2, D3, Rest/binary>>, Acc) when
    D1 >= $0 andalso D1 =< $7 andalso D2 >= $0 andalso D2 =< $7 andalso D3 >= $0 andalso D3 =< $7
->
    Byte = ((D1 - $0) bsl 6) bor ((D2 - $0) bsl 3) bor (D3 - $0),
    unescape_double(Rest, <<Acc/binary, (Byte band 255)>>);
unescape_double(<<$\\, D1, D2, Rest/binary>>, Acc) when
    D1 >= $0 andalso D1 =< $7 andalso D2 >= $0 andalso D2 =< $7
->
    Byte = ((D1 - $0) bsl 3) bor (D2 - $0),
    unescape_double(Rest, <<Acc/binary, Byte>>);
unescape_double(<<$\\, D1, Rest/binary>>, Acc) when D1 >= $0 andalso D1 =< $7 ->
    unescape_double(Rest, <<Acc/binary, (D1 - $0)>>);
unescape_double(<<C, Rest/binary>>, Acc) ->
    unescape_double(Rest, <<Acc/binary, C>>);
unescape_double(<<>>, Acc) ->
    {ok, Acc}.

parse_unicode_escape(Bin) ->
    case binary:split(Bin, <<"}">>) of
        [<<>>, _] ->
            {error, <<"Invalid UTF-8 codepoint escape sequence">>};
        [Hex, Rem] ->
            case is_all_hex(Hex) of
                true ->
                    CP = binary_to_integer(Hex, 16),
                    encode_php_utf8(CP, Rem);
                false ->
                    {error, <<"Invalid UTF-8 codepoint escape sequence">>}
            end;
        [_] ->
            {error, <<"Invalid UTF-8 codepoint escape sequence">>}
    end.

is_all_hex(<<>>) -> true;
is_all_hex(<<C, Rest/binary>>) -> is_hex(C) andalso is_all_hex(Rest).

encode_php_utf8(CP, _Rem) when CP > 16#10FFFF ->
    {error, <<"Invalid UTF-8 codepoint escape sequence: Codepoint too large">>};
encode_php_utf8(CP, Rem) when CP =< 16#7F ->
    {ok, <<CP>>, Rem};
encode_php_utf8(CP, Rem) when CP =< 16#7FF ->
    {ok, <<(16#C0 bor (CP bsr 6)), (16#80 bor (CP band 16#3F))>>, Rem};
encode_php_utf8(CP, Rem) when CP =< 16#FFFF ->
    B1 = 16#E0 bor (CP bsr 12),
    B2 = 16#80 bor ((CP bsr 6) band 16#3F),
    B3 = 16#80 bor (CP band 16#3F),
    {ok, <<B1, B2, B3>>, Rem};
encode_php_utf8(CP, Rem) ->
    B1 = 16#F0 bor (CP bsr 18),
    B2 = 16#80 bor ((CP bsr 12) band 16#3F),
    B3 = 16#80 bor ((CP bsr 6) band 16#3F),
    B4 = 16#80 bor (CP band 16#3F),
    {ok, <<B1, B2, B3, B4>>, Rem}.

unescape_double_x1(H1, Rest, Acc) ->
    case is_hex(H1) of
        true ->
            Byte = list_to_integer([H1], 16),
            unescape_double(Rest, <<Acc/binary, Byte>>);
        false ->
            unescape_double(Rest, <<Acc/binary, $\\, $x, H1>>)
    end.

-spec parse_number(binary()) ->
    {{t_lnumber, integer()} | {t_dnumber, float()} | {lex_error, binary()}, binary()}.
parse_number(<<"0", Prefix, Rest/binary>>) when Prefix =:= $x; Prefix =:= $X ->
    {Digits, Rem} = take_digits(Rest, fun is_hex/1),
    safe_base_int(Digits, 16, Rem);
parse_number(<<"0", Prefix, Rest/binary>>) when Prefix =:= $b; Prefix =:= $B ->
    {Digits, Rem} = take_digits(Rest, fun is_bin/1),
    safe_base_int(Digits, 2, Rem);
parse_number(<<"0", Prefix, Rest/binary>>) when Prefix =:= $o; Prefix =:= $O ->
    {Digits, Rem} = take_digits(Rest, fun is_oct/1),
    safe_base_int(Digits, 8, Rem);
parse_number(<<".", Rest/binary>>) ->
    {Frac, Rem1} = take_digits(Rest, fun is_dec/1),
    {Exp, Rem2} = take_exponent(Rem1),
    NumStr = <<"0.", (strip_underscores(Frac))/binary, Exp/binary>>,
    {{t_dnumber, safe_binary_to_float(NumStr)}, Rem2};
parse_number(Bin) ->
    {IntPart, Rem1} = take_digits(Bin, fun is_dec/1),
    parse_dec_or_float(strip_underscores(IntPart), Rem1).

-spec safe_base_int(binary(), pos_integer(), binary()) -> {{t_lnumber, integer()}, binary()}.
safe_base_int(<<>>, _Base, Rem) ->
    {{t_lnumber, 0}, Rem};
safe_base_int(Digits, Base, Rem) ->
    {{t_lnumber, binary_to_integer(strip_underscores(Digits), Base)}, Rem}.

-spec safe_binary_to_float(binary()) -> float().
safe_binary_to_float(Bin) ->
    try
        binary_to_float(Bin)
    catch
        error:badarg ->
            case binary:match(Bin, [<<"e-">>, <<"E-">>]) of
                nomatch -> 1.7976931348623157e308;
                _ -> 0.0
            end
    end.

-spec parse_dec_or_float(binary(), binary()) ->
    {{t_lnumber, integer()} | {t_dnumber, float()} | {lex_error, binary()}, binary()}.
parse_dec_or_float(IntPart, <<".", D, Rest/binary>>) when D >= $0, D =< $9 ->
    {Frac, Rem1} = take_digits(<<D, Rest/binary>>, fun is_dec/1),
    {Exp, Rem2} = take_exponent(Rem1),
    NumStr = <<IntPart/binary, ".", (strip_underscores(Frac))/binary, Exp/binary>>,
    {{t_dnumber, safe_binary_to_float(NumStr)}, Rem2};
parse_dec_or_float(IntPart, <<E, _/binary>> = Rem1) when E =:= $e; E =:= $E ->
    {Exp, Rem2} = take_exponent(Rem1),
    NumStr = <<IntPart/binary, ".0", Exp/binary>>,
    {{t_dnumber, safe_binary_to_float(NumStr)}, Rem2};
parse_dec_or_float(<<"0", Rest/binary>>, Rem1) when byte_size(Rest) > 0 ->
    case is_all_octal(Rest) of
        true -> {{t_lnumber, binary_to_integer(Rest, 8)}, Rem1};
        false -> {{lex_error, <<"Invalid numeric literal">>}, Rem1}
    end;
parse_dec_or_float(IntPart, Rem1) ->
    {{t_lnumber, binary_to_integer(IntPart)}, Rem1}.

is_all_octal(<<>>) -> true;
is_all_octal(<<C, R/binary>>) -> is_oct(C) andalso is_all_octal(R).

-spec take_exponent(binary()) -> {binary(), binary()}.
take_exponent(<<E, Sign, D, Rest/binary>>) when
    (E =:= $e orelse E =:= $E) andalso
        (Sign =:= $+ orelse Sign =:= $-) andalso
        D >= $0 andalso D =< $9
->
    {Digits, Rem} = take_digits(<<D, Rest/binary>>, fun is_dec/1),
    {<<E, Sign, (strip_underscores(Digits))/binary>>, Rem};
take_exponent(<<E, D, Rest/binary>>) when
    (E =:= $e orelse E =:= $E) andalso D >= $0 andalso D =< $9
->
    {Digits, Rem} = take_digits(<<D, Rest/binary>>, fun is_dec/1),
    {<<E, (strip_underscores(Digits))/binary>>, Rem};
take_exponent(Rest) ->
    {<<>>, Rest}.

-spec take_digits(binary(), fun((byte()) -> boolean())) -> {binary(), binary()}.
take_digits(Bin, Pred) ->
    take_digits(Bin, Pred, <<>>).

-spec take_digits(binary(), fun((byte()) -> boolean()), binary()) -> {binary(), binary()}.
take_digits(<<$_, C, Rest/binary>>, Pred, Acc) ->
    case Pred(C) of
        true -> take_digits(Rest, Pred, <<Acc/binary, $_, C>>);
        false -> {Acc, <<$_, C, Rest/binary>>}
    end;
take_digits(<<C, Rest/binary>>, Pred, Acc) ->
    case Pred(C) of
        true -> take_digits(Rest, Pred, <<Acc/binary, C>>);
        false -> {Acc, <<C, Rest/binary>>}
    end;
take_digits(<<>>, _Pred, Acc) ->
    {Acc, <<>>}.

-spec strip_underscores(binary()) -> binary().
strip_underscores(Bin) ->
    binary:replace(Bin, <<"_">>, <<>>, [global]).

-spec is_dec(byte()) -> boolean().
is_dec(C) -> C >= $0 andalso C =< $9.

-spec is_hex(byte()) -> boolean().
is_hex(C) -> is_dec(C) orelse (C >= $a andalso C =< $f) orelse (C >= $A andalso C =< $F).

-spec is_bin(byte()) -> boolean().
is_bin(C) -> C =:= $0 orelse C =:= $1.

-spec is_oct(byte()) -> boolean().
is_oct(C) -> C >= $0 andalso C =< $7.

-spec keywords() -> #{binary() => atom()}.
keywords() ->
    #{
        <<"abstract">> => t_abstract,
        <<"and">> => t_logical_and,
        <<"array">> => t_array,
        <<"as">> => t_as,
        <<"break">> => t_break,
        <<"callable">> => t_callable,
        <<"case">> => t_case,
        <<"catch">> => t_catch,
        <<"class">> => t_class,
        <<"clone">> => t_clone,
        <<"const">> => t_const,
        <<"continue">> => t_continue,
        <<"declare">> => t_declare,
        <<"default">> => t_default,
        <<"do">> => t_do,
        <<"echo">> => t_echo,
        <<"else">> => t_else,
        <<"elseif">> => t_elseif,
        <<"empty">> => t_empty,
        <<"enddeclare">> => t_enddeclare,
        <<"endfor">> => t_endfor,
        <<"endforeach">> => t_endforeach,
        <<"endif">> => t_endif,
        <<"endswitch">> => t_endswitch,
        <<"endwhile">> => t_endwhile,
        <<"enum">> => t_enum,
        <<"extends">> => t_extends,
        <<"final">> => t_final,
        <<"finally">> => t_finally,
        <<"fn">> => t_fn,
        <<"for">> => t_for,
        <<"foreach">> => t_foreach,
        <<"function">> => t_function,
        <<"global">> => t_global,
        <<"goto">> => t_goto,
        <<"if">> => t_if,
        <<"implements">> => t_implements,
        <<"include">> => t_include,
        <<"include_once">> => t_include_once,
        <<"instanceof">> => t_instanceof,
        <<"insteadof">> => t_insteadof,
        <<"interface">> => t_interface,
        <<"isset">> => t_isset,
        <<"list">> => t_list,
        <<"match">> => t_match,
        <<"namespace">> => t_namespace,
        <<"new">> => t_new,
        <<"or">> => t_logical_or,
        <<"print">> => t_print,
        <<"private">> => t_private,
        <<"protected">> => t_protected,
        <<"public">> => t_public,
        <<"readonly">> => t_readonly,
        <<"require">> => t_require,
        <<"require_once">> => t_require_once,
        <<"return">> => t_return,
        <<"static">> => t_static,
        <<"switch">> => t_switch,
        <<"throw">> => t_throw,
        <<"trait">> => t_trait,
        <<"try">> => t_try,
        <<"unset">> => t_unset,
        <<"use">> => t_use,
        <<"var">> => t_var,
        <<"while">> => t_while,
        <<"xor">> => t_logical_xor,
        <<"yield">> => t_yield,
        <<"__class__">> => t_class_c,
        <<"__dir__">> => t_dir,
        <<"__file__">> => t_file,
        <<"__function__">> => t_func_c,
        <<"__line__">> => t_line,
        <<"__method__">> => t_method_c,
        <<"__namespace__">> => t_ns_c,
        <<"__trait__">> => t_trait_c
    }.
