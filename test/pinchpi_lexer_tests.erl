-module(pinchpi_lexer_tests).

-include_lib("eunit/include/eunit.hrl").

inline_html_and_open_close_tags_test() ->
    Code = <<"<h1>Hi</h1><?php echo 1; ?>\n<p><?= $x ?></p>">>,
    {ok, Tokens} = pinchpi_lexer:tokenize(Code),
    ?assertEqual(
        [
            {t_inline_html, 1, <<"<h1>Hi</h1>">>},
            {t_open_tag, 1},
            {t_echo, 1},
            {t_lnumber, 1, 1},
            {';', 1},
            {t_close_tag, 1},
            {t_inline_html, 2, <<"<p>">>},
            {t_open_tag_with_echo, 2},
            {t_variable, 2, <<"x">>},
            {t_close_tag, 2},
            {t_inline_html, 2, <<"</p>">>}
        ],
        Tokens
    ).

comments_and_php8_attribute_test() ->
    Code =
        <<"<?php\n// line comment\n# hash comment\n/* multi\nline */\n#[Route('/api')]\n$a = 1;">>,
    {ok, Tokens} = pinchpi_lexer:tokenize(Code),
    ?assertEqual(
        [
            {t_open_tag, 1},
            {t_attribute, 6},
            {t_string, 6, <<"Route">>},
            {'(', 6},
            {t_constant_encapsed_string, 6, <<"/api">>},
            {')', 6},
            {']', 6},
            {t_variable, 7, <<"a">>},
            {'=', 7},
            {t_lnumber, 7, 1},
            {';', 7}
        ],
        Tokens
    ).

numbers_test() ->
    Code = <<"<?php 42 1_000 0xFF 0b1010 0o755 3.14 1.5e2 .5;">>,
    {ok, Tokens} = pinchpi_lexer:tokenize(Code),
    ?assertEqual(
        [
            {t_open_tag, 1},
            {t_lnumber, 1, 42},
            {t_lnumber, 1, 1000},
            {t_lnumber, 1, 255},
            {t_lnumber, 1, 10},
            {t_lnumber, 1, 493},
            {t_dnumber, 1, 3.14},
            {t_dnumber, 1, 150.0},
            {t_dnumber, 1, 0.5},
            {';', 1}
        ],
        Tokens
    ).

single_quoted_string_test() ->
    Code = <<"<?php 'hello\\n\\'world\\\\';">>,
    {ok, Tokens} = pinchpi_lexer:tokenize(Code),
    ?assertEqual(
        [
            {t_open_tag, 1},
            {t_constant_encapsed_string, 1, <<"hello\\n'world\\">>},
            {';', 1}
        ],
        Tokens
    ).

double_quoted_plain_and_escapes_test() ->
    Code = <<"<?php \"hi\\n\\t\\\"\\$x\\\\\";">>,
    {ok, Tokens} = pinchpi_lexer:tokenize(Code),
    ?assertEqual(
        [
            {t_open_tag, 1},
            {t_constant_encapsed_string, 1, <<"hi\n\t\"$x\\">>},
            {';', 1}
        ],
        Tokens
    ).

double_quoted_interpolation_test() ->
    Code = <<"<?php \"hello $name, {$user?->id}!\";">>,
    {ok, Tokens} = pinchpi_lexer:tokenize(Code),
    ?assertEqual(
        [
            {t_open_tag, 1},
            {'"', 1},
            {t_encapsed_and_whitespace, 1, <<"hello ">>},
            {t_variable, 1, <<"name">>},
            {t_encapsed_and_whitespace, 1, <<", ">>},
            {t_curly_open, 1},
            {t_variable, 1, <<"user">>},
            {t_nullsafe_object_operator, 1},
            {t_string, 1, <<"id">>},
            {'}', 1},
            {t_encapsed_and_whitespace, 1, <<"!">>},
            {'"', 1},
            {';', 1}
        ],
        Tokens
    ).

heredoc_and_nowdoc_test() ->
    Heredoc = <<"<?php\n$s = <<<EOF\nHello $name!\nEOF;\n">>,
    {ok, HTokens} = pinchpi_lexer:tokenize(Heredoc),
    ?assertEqual(
        [
            {t_open_tag, 1},
            {t_variable, 2, <<"s">>},
            {'=', 2},
            {t_start_heredoc, 2},
            {t_encapsed_and_whitespace, 3, <<"Hello ">>},
            {t_variable, 3, <<"name">>},
            {t_encapsed_and_whitespace, 3, <<"!\n">>},
            {t_end_heredoc, 4},
            {';', 4}
        ],
        HTokens
    ),

    Nowdoc = <<"<?php\n$s = <<<'NOW'\nHello $name!\nNOW;\n">>,
    {ok, NTokens} = pinchpi_lexer:tokenize(Nowdoc),
    ?assertEqual(
        [
            {t_open_tag, 1},
            {t_variable, 2, <<"s">>},
            {'=', 2},
            {t_start_heredoc, 2},
            {t_encapsed_and_whitespace, 3, <<"Hello $name!\n">>},
            {t_end_heredoc, 4},
            {';', 4}
        ],
        NTokens
    ).

php8_keywords_and_operators_test() ->
    Code = <<"<?php MATCH ($x) { 1 => fn($y) => $y ??= $z <=> 0 }; enum E {}">>,
    {ok, Tokens} = pinchpi_lexer:tokenize(Code),
    ?assertEqual(
        [
            {t_open_tag, 1},
            {t_match, 1},
            {'(', 1},
            {t_variable, 1, <<"x">>},
            {')', 1},
            {'{', 1},
            {t_lnumber, 1, 1},
            {t_double_arrow, 1},
            {t_fn, 1},
            {'(', 1},
            {t_variable, 1, <<"y">>},
            {')', 1},
            {t_double_arrow, 1},
            {t_variable, 1, <<"y">>},
            {t_coalesce_equal, 1},
            {t_variable, 1, <<"z">>},
            {t_spaceship, 1},
            {t_lnumber, 1, 0},
            {'}', 1},
            {';', 1},
            {t_enum, 1},
            {t_string, 1, <<"E">>},
            {'{', 1},
            {'}', 1}
        ],
        Tokens
    ).

lexer_errors_test() ->
    ?assertEqual({error, {unterminated_comment, 1}}, pinchpi_lexer:tokenize(<<"<?php /* abc">>)),
    ?assertEqual({error, {unterminated_string, 1}}, pinchpi_lexer:tokenize(<<"<?php 'abc">>)),
    ?assertEqual({error, {unterminated_string, 1}}, pinchpi_lexer:tokenize(<<"<?php \"abc">>)),
    ?assertMatch(
        {error, {unterminated_heredoc, <<"EOF">>, 1}},
        pinchpi_lexer:tokenize(<<"<?php <<<EOF\nhello">>)
    ),
    ?assertEqual(
        {error, {unexpected_char, $`, 1}},
        pinchpi_lexer:tokenize(<<"<?php `">>)
    ).

all_operators_and_ns_test() ->
    Code =
        <<
            "<?php === !== ... <<= >>= **= == != <> <= >= && || ?? -> :: ++ -- += -= *= /= %= "
            ".= &= |= ^= << >> ** \\ + - * / % = < > ! & | ^ ~ . , ; : ? ( ) [ ] { } @"
        >>,
    {ok, Tokens} = pinchpi_lexer:tokenize(Code),
    Ops = [element(1, T) || T <- tl(Tokens)],
    ?assertEqual(
        [
            t_is_identical,
            t_is_not_identical,
            t_ellipsis,
            t_sl_equal,
            t_sr_equal,
            t_pow_equal,
            t_is_equal,
            t_is_not_equal,
            t_is_not_equal,
            t_is_smaller_or_equal,
            t_is_greater_or_equal,
            t_boolean_and,
            t_boolean_or,
            t_coalesce,
            t_object_operator,
            t_paamayim_nekudotayim,
            t_inc,
            t_dec,
            t_plus_equal,
            t_minus_equal,
            t_mul_equal,
            t_div_equal,
            t_mod_equal,
            t_concat_equal,
            t_and_equal,
            t_or_equal,
            t_xor_equal,
            t_sl,
            t_sr,
            t_pow,
            t_ns_separator,
            '+',
            '-',
            '*',
            '/',
            '%',
            '=',
            '<',
            '>',
            '!',
            '&',
            '|',
            '^',
            '~',
            '.',
            ',',
            ';',
            ':',
            '?',
            '(',
            ')',
            '[',
            ']',
            '{',
            '}',
            '@'
        ],
        Ops
    ).

extra_escapes_numbers_and_heredoc_test() ->
    {ok, _} = pinchpi_lexer:tokenize(<<"<?php \"\\r\\v\\f\\e\";">>),
    {ok, _} = pinchpi_lexer:tokenize(<<"<?php 1e+2 2e-3 1_2.3_4e5;">>),
    {ok, _} = pinchpi_lexer:tokenize(<<"<?php\r\n  // eof comment">>),
    {ok, _} = pinchpi_lexer:tokenize(<<"<?php">>),
    {ok, _} = pinchpi_lexer:tokenize(<<"<?php\n$a = <<<\"EOF\"\nline1\n  {$x['a']}\n  EOF;">>),
    {ok, _} = pinchpi_lexer:tokenize(<<"<?php \"{$a['k']}\"; \"a $b {$c + {1}}\";">>),
    ?assert(pinchpi_lexer_tokens:is_ws($\s)),
    ?assertNot(pinchpi_lexer_tokens:is_ws($a)),
    ?assertEqual({error, {unexpected_char, $$, 1}}, pinchpi_lexer:tokenize(<<"<?php $1">>)),
    ?assertEqual({error, {unterminated_string, 1}}, pinchpi_lexer:tokenize(<<"<?php \"hi $a">>)),
    ?assertEqual(
        {error, {unterminated_string, 1}},
        pinchpi_lexer:tokenize(<<"<?php \"hi {$a">>)
    ),
    ?assertEqual(
        {error, {unterminated_heredoc, <<"EOF">>, 1}},
        pinchpi_lexer:tokenize(<<"<?php <<<EOF\nhi {$a">>)
    ).
