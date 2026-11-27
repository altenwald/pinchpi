-module(pinchpi_zend_sprint_tests).

-include_lib("eunit/include/eunit.hrl").

var_dump_scalars_and_array_test() ->
    Code =
        <<
            "<?php "
            "var_dump(null, true, false, 42, 1.5, 'hi', [1, 'a' => 'b']);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    Expected =
        <<
            "NULL\n"
            "bool(true)\n"
            "bool(false)\n"
            "int(42)\n"
            "float(1.5)\n"
            "string(2) \"hi\"\n"
            "array(2) {\n"
            "  [0]=>\n"
            "  int(1)\n"
            "  [\"a\"]=>\n"
            "  string(1) \"b\"\n"
            "}\n"
        >>,
    ?assertEqual(Expected, Out).

builtin_stdclass_exception_and_str_repeat_test() ->
    Code =
        <<
            "<?php "
            "$o = new stdClass(); "
            "$o->x = 10; "
            "try { throw new Exception('oops', 7); } catch (Exception $e) { "
            "  echo $o->x, '|', $e->getMessage(), ':', $e->getCode(), '|', str_repeat('ab', 3); "
            "}"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"10|oops:7|ababab">>, Out).

casts_isset_empty_unset_print_const_test() ->
    Code =
        <<
            "<?php "
            "declare(strict_types=1); "
            "const PI_INT = 3; "
            "$a = (int) '42'; "
            "$b = (string) 99; "
            "$c = (bool) 0; "
            "$x = 1; "
            "$is1 = isset($x); "
            "unset($x); "
            "$is2 = isset($x); "
            "$emp = empty($x); "
            "print PI_INT . '|' . $a . '|' . $b . '|' . ($c ? '1' : '0') . '|' . "
            "($is1 ? '1' : '0') . ($is2 ? '1' : '0') . ($emp ? '1' : '0');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"3|42|99|0|101">>, Out).

global_and_class_props_static_test() ->
    Code =
        <<
            "<?php "
            "$g = 10; "
            "function bump() { global $g; $g += 5; } "
            "bump(); "
            "class Counter { "
            "  public int $val = 7; "
            "  public static function double(int $n): int { return $n * 2; } "
            "} "
            "$c = new Counter(); "
            "echo $g, '|', $c->val, '|', Counter::double(6);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"15|7|12">>, Out).

by_ref_switch_loops_and_traits_test() ->
    Code =
        <<
            "<?php "
            "namespace App; "
            "$a = 1; $b =& $a; $b = 42; "
            "$i = 0; $acc = ''; "
            "do { $i++; if ($i == 2) { continue; } "
            "if ($i == 4) { break; } $acc .= $i; } while ($i < 5); "
            "switch ($a) { case 1: $sw = 'one'; break; "
            "case 42: $sw = 'forty-two'; break; default: $sw = 'other'; } "
            "interface Greeter { public function hi(): string; } "
            "trait SayHi { public function hi(): string { return 'hi!'; } } "
            "abstract class Base {} "
            "class Bot extends Base implements Greeter { use SayHi; } "
            "$bot = new Bot(); "
            "echo $a, '|', $acc, '|', $sw, '|', $bot->hi(), '|', "
            "($bot instanceof Greeter ? '1' : '0');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"42|13|forty-two|hi!|1">>, Out).

batch4_self_static_union_magic_str_offset_test() ->
    Code =
        <<
            "<?php "
            "define('GREET', 'yo'); "
            "error_reporting(0); "
            "assert(defined('GREET')); "
            "function take(array|callable $x, ?int $n = null): int|string { return $n ?? 0; } "
            "class Base { public static function who(): string { return 'Base'; } } "
            "class Sub extends Base { "
            "  public static function callParent(): string { "
            "return parent::who() . ':' . self::me(); } "
            "  public static function me(): string { return 'Sub'; } "
            "} "
            "$s = 'abc'; "
            "echo GREET, '|', Sub::callParent(), '|', $s[1], '|', "
            "take([], 9), '|', (__LINE__ > 0 ? '1' : '0');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"yo|Base:Sub|b|9|1">>, Out).

batch5_variadic_destructure_clone_sprintf_test() ->
    Code =
        <<
            "<?php "
            "function sum(int ...$nums): int { "
            "  $t = 0; foreach ($nums as $n) { $t += $n; } return $t; "
            "} "
            "[$a, $b] = [10, 20]; "
            "list($x, $y) = [1, 2]; "
            "class Box { public int $v = 1; public static function tag(): string { return 'B'; } } "
            "$b1 = new Box(); "
            "$b2 = clone $b1; "
            "$b2->v = 99; "
            "echo sum(1, 2, 3), '|', $a + $b, '|', $x + $y, '|', $b1->v, ':', $b2->v, '|', "
            "$b1::tag(), '|', sprintf('%s-%d', get_class($b1), 5), '|', "
            "(class_exists('Box') && function_exists('sum') ? '1' : '0');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"6|30|3|1:99|B|Box-5|1">>, Out).

batch6_obj_class_byref_ns_assignref_builtins_test() ->
    Code =
        <<
            "<?php "
            "namespace Foo\\Bar { "
            "  class Item { public function &getSelf() { return $this; } } "
            "} "
            "namespace { "
            "  function &idRef($v) { return $v; } "
            "  $it = new \\Foo\\Bar\\Item(); "
            "  $arr = [10, 20]; "
            "  $x = &$arr[1]; "
            "  ini_set('display_errors', '1'); "
            "  $s = print_r([1, 2], true); "
            "  echo $it::class, '|', $x, '|', idRef(7), '|', "
            "  (str_contains($s, 'Array') ? '1' : '0');"
            "}"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"Foo\\Bar\\Item|20|7|1">>, Out).

batch7_nullable_types_call_user_func_range_eval_test() ->
    Code =
        <<
            "<?php "
            "interface Marker {} "
            "class ParentC implements Marker {} "
            "class ChildC extends ParentC {} "
            "function maybeInt(?int $v): ?int { return $v; } "
            "function add2(int $a, int $b): int { return $a + $b; } "
            "$c = new ChildC(); "
            "$r = range(1, 4); "
            "eval('$ev = 42;'); "
            "echo (maybeInt(null) === null ? 'N' : 'X'), '|', "
            "call_user_func('add2', 3, 4), '|', "
            "call_user_func_array('add2', [10, 5]), '|', "
            "count($r), ':', $r[3], '|', "
            "chr(65), ord('B'), '|', "
            "get_parent_class($c), '|', "
            "(interface_exists('Marker') ? '1' : '0'), '|', "
            "gc_collect_cycles(), '|', $ev;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"N|7|15|4:4|A66|ParentC|1|0|42">>, Out).

batch8_foreach_ref_static_typed_prop_func_args_ptr_test() ->
    Code =
        <<
            "<?php "
            "class Holder { public static ?int $count = 3; } "
            "function collect() { "
            "  return func_num_args() . ':' . func_get_arg(1) . ':' . count(func_get_args()); "
            "} "
            "$a = [1, 2, 3]; "
            "foreach ($a as &$v) { $v *= 10; } "
            "echo $a[0], ':', $a[2], '|', collect('x', 'y', 'z'), '|', "
            "current($a), ':', end($a), ':', reset($a), '|', "
            "(Holder::$count ?? 0);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"10:30|3:y:3|10:30:10|3">>, Out).

batch9_exceptions_target_inc_array_str_test() ->
    Code =
        <<
            "<?php "
            "try { throw new ValueError('bad val', 7); } "
            "catch (ValueError $e) { echo $e->getMessage(), ':', $e->getCode(), '|'; } "
            "$arr = [10, 20, 20, 30]; "
            "$arr[0]++; "
            "$u = array_values(array_unique($arr)); "
            "$sl = array_slice($u, 1, 2); "
            "$idx = array_search(30, $u); "
            "$s = str_replace(['a', 'b'], ['X', 'Y'], 'abca'); "
            "echo $arr[0], '|', count($u), '|', $sl[0], ':', $sl[1], '|', $idx, '|', $s;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"bad val:7|11|3|20:30|2|XYcX">>, Out).

batch10_anon_class_first_class_callable_const_attr_test() ->
    Code =
        <<
            "<?php "
            "#[Attribute] class Tag { public const VER = 2; } "
            "class BaseA { public function mul(int $x): int { return $x * 2; } } "
            "$obj = new class(5) extends BaseA { "
            "  #[Tag] public const FACTOR = 3; "
            "  public function __construct(public int $n) {} "
            "  public function calc(): int { return $this->n * self::FACTOR; } "
            "}; "
            "$fn = strtoupper(...); "
            "$m = $obj->mul(...); "
            "$mapped = array_map($fn, ['a', 'b']); "
            "$comb = array_combine(['x', 'y'], [1, 2]); "
            "echo $obj->calc(), '|', $m(4), '|', $mapped[0], $mapped[1], '|', $comb['y'];"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"15|8|AB|2">>, Out).

batch11_use_alias_iface_multi_const_group_invoke_serialize_test() ->
    Code =
        <<
            "<?php "
            "use Foo\\Bar as Baz; "
            "interface IA {} "
            "interface IB {} "
            "interface IC extends IA, IB {} "
            "class Cfg { "
            "  public const A = 10, B = 20; "
            "  public function __invoke($x) { return $x + 1; } "
            "} "
            "$c = new Cfg(); "
            "echo Cfg::A + Cfg::B, '|', $c(9), '|', serialize([1, 'a']);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"30|10|a:2:{i:0;i:1;i:1;s:1:\"a\";}">>, Out).

batch12_generators_array_callable_unserialize_splice_test() ->
    Code =
        <<
            "<?php "
            "function gen() { "
            "  yield 'a' => 10; "
            "  yield 20; "
            "} "
            "$sum = 0; $keys = ''; "
            "foreach (gen() as $k => $v) { $keys .= $k; $sum += $v; } "
            "class Calc { public function dbl(int $x): int { return $x * 2; } } "
            "$c = new Calc(); "
            "$u = unserialize(serialize(['k' => 7, 'ok' => true])); "
            "$arr = [1, 2, 3, 4]; "
            "$rem = array_splice($arr, 1, 2, [99]); "
            "echo $keys, ':', $sum, '|', call_user_func([$c, 'dbl'], 6), '|', "
            "$u['k'], ':', ($u['ok'] ? '1' : '0'), '|', count($rem), ':', count($arr);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"a0:30|12|7:1|2:3">>, Out).

batch13_math_env_pad_divzero_test() ->
    Code =
        <<
            "<?php "
            "$p = array_pad([1, 2], 4, 9); "
            "$b = base_convert('ff', 16, 10); "
            "$t = time(); "
            "$divErr = 0; "
            "try { $z = 1 / 0; } catch (DivisionByZeroError $e) { $divErr = 1; } "
            "echo count($p), ':', $p[3], '|', $b, '|', ($t > 0 ? '1' : '0'), '|', "
            "(int)sin(0), ':', (int)cos(0), '|', $divErr;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"4:9|255|1|0:1|1">>, Out).

sandboxed_getenv_test() ->
    Code =
        <<
            "<?php "
            "$hostPath = getenv('PATH'); "
            "$app = getenv('APP_ENV'); "
            "$all = getenv(); "
            "echo ($hostPath === false ? 'isolated' : 'leaked'), '|', "
            "$app, '|', count($all), ':', $all['APP_ENV'];"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code, #{env => #{<<"APP_ENV">> => <<"sandbox">>}}),
    ?assertEqual(<<"isolated|sandbox|1:sandbox">>, Out).

sandboxed_superglobals_test() ->
    Code =
        <<
            "<?php "
            "function readSuper(): string { "
            "  return $_GET['id'] . ':' . $_POST['name'] . ':' . $_REQUEST['id'] . ':' . "
            "         $_SERVER['HTTP_HOST'] . ':' . $_ENV['MODE']; "
            "} "
            "echo count($_COOKIE), '|', count($_FILES), '|', "
            "$_SERVER['REQUEST_METHOD'], '|', readSuper();"
        >>,
    DefaultCode =
        <<
            "<?php echo count($_GET), '|', count($_POST), '|', "
            "$_SERVER['REQUEST_METHOD'], '|', $_SERVER['PHP_SELF'];"
        >>,
    {ok, OutDefault, _} = pinchpi_eval:run(DefaultCode),
    ?assertEqual(<<"0|0|GET|/eval">>, OutDefault),
    Opts = #{
        get => #{<<"id">> => <<"42">>},
        post => #{<<"name">> => <<"Ada">>},
        server => #{<<"HTTP_HOST">> => <<"example.test">>},
        env => #{<<"MODE">> => <<"prod">>}
    },
    {ok, OutCustom, _} = pinchpi_eval:run(Code, Opts),
    ?assertEqual(<<"0|0|GET|42:Ada:42:example.test:prod">>, OutCustom).

batch14_static_var_type_builtins_test() ->
    Code =
        <<
            "<?php "
            "function counter(): int { "
            "  static $n = 0; "
            "  $n++; "
            "  return $n; "
            "} "
            "$fn = function() { return 1; }; "
            "echo counter(), ':', counter(), '|', "
            "intval('42px'), ':', floatval('3.5'), ':', strval(99), ':', "
            "(boolval(1) ? '1' : '0'), '|', "
            "(is_numeric('12.5') && is_scalar('x') && is_callable($fn) ? '1' : '0'), '|', "
            "var_export(true, true);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"1:2|42:3.5:99:1|1|true">>, Out).

batch15_string_array_mut_ob_test() ->
    Code =
        <<
            "<?php "
            "$a = [3, 1, 2]; "
            "sort($a); "
            "array_push($a, 4); "
            "$last = array_pop($a); "
            "$first = array_shift($a); "
            "$rev = array_reverse($a); "
            "$filt = array_values(array_filter([0, 1, '', 2, false])); "
            "echo $last, ':', $first, ':', $rev[0], '|', "
            "count($filt), ':', $filt[1], '|', "
            "strpos('hello world', 'world'), ':', strrpos('ababa', 'a'), ':', "
            "ucfirst('hi'), ':', strstr('a=1', '=');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"4:1:3|2:2|6:4:Hi:=1">>, Out).

batch16_array_union_consts_merge_keys_test() ->
    Code =
        <<
            "<?php "
            "$u = ['a' => 1, 0 => 'x'] + ['a' => 9, 'b' => 2]; "
            "$m = array_merge([1], [2], [3]); "
            "echo $u['a'], ':', $u['b'], '|', count($m), ':', $m[2], '|', "
            "array_key_first($u), ':', array_key_last($u), '|', "
            "implode(['h', 'i']), '|', PHP_INT_SIZE, ':', (PHP_INT_MAX > 0 ? '1' : '0');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"1:2|3:3|a:b|hi|8:1">>, Out).

batch17_ob_array_sort_sum_diff_vardump_float_test() ->
    Code =
        <<
            "<?php "
            "ob_start(); "
            "echo 'buf'; "
            "$cap = ob_get_clean(); "
            "$m = ['b' => 2, 'a' => 1]; "
            "ksort($m); "
            "$d = array_values(array_diff([1, 2, 3], [2])); "
            "$chars = str_split('ab'); "
            "echo $cap, '|', array_key_first($m), '|', array_sum($d), ':', $d[1], '|', "
            "$chars[1], '|', count(array_count_values(['x', 'x', 'y']));"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"buf|a|4:3|b|2">>, Out).

batch18_catch_hierarchy_magic_call_tostring_test() ->
    Code =
        <<
            "<?php "
            "try { throw new InvalidArgumentException('bad'); } "
            "catch (TypeError $e) { echo 'T'; } "
            "catch (Throwable $e) { echo 'E:', $e->getMessage(); } "
            "class Magic { "
            "  public function __toString(): string { return 'M'; } "
            "  public function __call($name, $args) { return $name . ':' . count($args); } "
            "} "
            "$m = new Magic(); "
            "echo '|', $m, '|', $m->foo(1, 2);"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"E:bad|M|foo:2">>, Out).

batch19_magic_get_set_usort_reduce_reflection_test() ->
    Code =
        <<
            "<?php "
            "class Bag { "
            "  private array $d = []; "
            "  public function __set($k, $v) { $this->d[$k] = $v; } "
            "  public function __get($k) { return $this->d[$k] ?? null; } "
            "  public function ping() { return 1; } "
            "} "
            "$b = new Bag(); "
            "$b->x = 42; "
            "$nums = [3, 1, 2]; "
            "usort($nums, fn($a, $b) => $b <=> $a); "
            "$sum = array_reduce($nums, fn($acc, $n) => $acc + $n, 10); "
            "echo $b->x, '|', $nums[0], ':', $nums[2], '|', $sum, '|', "
            "(method_exists($b, 'ping') && is_a($b, 'Bag') ? '1' : '0'), '|', "
            "strrev('abc'), ':', strcmp('a', 'b');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"42|3:1|16|1|cba:-1">>, Out).

batch20_reflection_alias_uncaught_vardump_include_test() ->
    Code =
        <<
            "<?php "
            "if (false) { require_once 'nope.php'; } "
            "class Greeter { public const V = 7; public function hi(): string { return 'ok'; } } "
            "class_alias('Greeter', 'Hi'); "
            "$rc = new ReflectionClass('Greeter'); "
            "$inst = $rc->newInstance(); "
            "$fn = fn($x) => $x; "
            "ob_start(); var_dump($fn); $d = ob_get_clean(); "
            "echo $rc->getName(), ':', $rc->getConstant('V'), ':', "
            "($rc->hasMethod('hi') ? '1' : '0'), '|', "
            "(new Hi())->hi(), ':', $inst->hi(), '|', "
            "(str_contains($d, 'Closure') ? '1' : '0');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"Greeter:7:1|ok:ok|1">>, Out).

sandboxed_include_require_test() ->
    Base = list_to_binary(
        "/tmp/pinchpi_inc_" ++ integer_to_list(erlang:unique_integer([positive]))
    ),
    AllowedDir = <<Base/binary, "/allowed">>,
    AllowedFile = <<AllowedDir/binary, "/lib.php">>,
    SecretFile = <<Base/binary, "/secret.php">>,
    TraversalFile = <<AllowedDir/binary, "/../secret.php">>,
    ok = filelib:ensure_dir(binary_to_list(AllowedFile)),
    ok = file:write_file(AllowedFile, <<"<?php $cnt++; return 99;">>),
    ok = file:write_file(SecretFile, <<"<?php echo 'LEAKED';">>),
    try
        Code =
            <<
                "<?php "
                "$cnt = 0; "
                "$r1 = include '",
                AllowedFile/binary,
                "'; "
                "$r2 = include_once '",
                AllowedFile/binary,
                "'; "
                "$r3 = @include '",
                TraversalFile/binary,
                "'; "
                "$r4 = @include 'relative.php'; "
                "echo $cnt, '|', $r1, '|', ($r2 === true ? '1' : '0'), '|', "
                "($r3 === false ? 'blk' : 'bad'), '|', ($r4 === false ? 'rel' : 'bad');"
            >>,
        {ok, Out1, _} = pinchpi_eval:run(Code, #{
            include_paths => [<<AllowedDir/binary, "/*.php">>]
        }),
        ?assertEqual(<<"1|99|1|blk|rel">>, Out1),
        ReqCode =
            <<
                "<?php "
                "try { @require '",
                AllowedFile/binary,
                "'; echo 'NO'; } "
                "catch (Error $e) { echo 'DENIED'; }"
            >>,
        {ok, Out2, _} = pinchpi_eval:run(ReqCode),
        ?assertEqual(<<"DENIED">>, Out2)
    after
        _ = file:delete(AllowedFile),
        _ = file:delete(SecretFile),
        _ = file:del_dir(AllowedDir),
        _ = file:del_dir(Base)
    end.

batch21_fs_behaviour_fiber_typeerror_abstract_test() ->
    %% 1. Default fs_sandbox rejects overly broad root wildcards like <<"/**">>
    {ok, BroadOut, _} = pinchpi_eval:run(
        <<"<?php echo (@include '/etc/passwd') === false ? 'blk' : 'bad';">>,
        #{include_paths => [<<"/**">>, <<"/*">>]}
    ),
    ?assertEqual(<<"blk">>, BroadOut),
    %% 2. Fiber suspend/resume + TypeError on array + int
    Code =
        <<
            "<?php "
            "$f = new Fiber(function(int $x): string { "
            "  $y = Fiber::suspend($x + 1); "
            "  return 'done:' . $y; "
            "}); "
            "$v1 = $f->start(10); "
            "$v2 = $f->resume('go'); "
            "$terr = 0; "
            "try { $z = [1] + 5; } catch (TypeError $e) { $terr = 1; } "
            "echo $v1, '|', ($f->isTerminated() ? '1' : '0'), '|', "
            "$f->getReturn(), '|', ($v2 === null ? 'N' : 'X'), '|', $terr;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"11|1|done:go|N|1">>, Out).

batch22_fiber_syntax_exception_test() ->
    Code1 =
        <<
            "<?php "
            "$f = new Fiber(function() { "
            "  $cur = Fiber::getCurrent(); "
            "  try { \\Fiber::suspend($cur !== null ? 'in' : 'no'); } "
            "  catch (Exception $e) { \\Fiber::suspend('caught:' . $e->getMessage()); } "
            "  return 'end'; "
            "}); "
            "$a = $f->start(); "
            "$b = $f->throw(new Exception('boom')); "
            "$f->resume(); "
            "$fe = 0; "
            "try { Fiber::suspend(1); } catch (FiberError $e) { $fe = 1; } "
            "echo $a, '|', $b, '|', $f->getReturn(), '|', $fe;"
        >>,
    {ok, Out1, _} = pinchpi_eval:run(Code1),
    ?assertEqual(<<"in|caught:boom|end|1">>, Out1),
    Code2 =
        <<
            "<?php "
            "namespace Foo; "
            "class Bar { public static ?int $x = null; } "
            "$a = new class {}; "
            "$spv = new \\SensitiveParameterValue('sec'); "
            "$x = 1; $arr = [&$x]; "
            "$fn = fn&(&$v) => $v; "
            "$e1 = new \\Exception('root'); "
            "$e2 = new \\Exception('top', 1, $e1); "
            "echo (str_starts_with(get_class($a), 'class@anonymous_') ? '1' : '0'), '|', "
            "$spv->getValue(), '|', fdiv(10, 4), '|', $e2->getPrevious()->getMessage();"
        >>,
    {ok, Out2, _} = pinchpi_eval:run(Code2),
    ?assertEqual(<<"1|sec|2.5|root">>, Out2).

batch23_exception_prop_type_names_weakmap_test() ->
    Code =
        <<
            "<?php "
            "$m1 = ''; $m2 = ''; "
            "try { var_dump([1] + 5); } catch (TypeError $e) { $m1 = $e->getMessage(); } "
            "try { var_dump((new stdClass()) + [1]); } "
            "catch (TypeError $e) { $m2 = $e->getMessage(); } "
            "$wm = new WeakMap(); "
            "$o = new stdClass(); "
            "$wm->offsetSet($o, 42); "
            "class C { const X = 'ok'; } "
            "$k = 'X'; "
            "echo $m1, '|', $m2, '|', $wm->offsetGet($o), '|', "
            "($wm->offsetExists($o) ? '1' : '0'), '|', $wm->count(), '|', C::{$k};"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    Expected =
        <<
            "Unsupported operand types: array + int|",
            "Unsupported operand types: stdClass + array|42|1|1|ok"
        >>,
    ?assertEqual(Expected, Out).

batch24_type_checks_argcount_undef_const_test() ->
    Code =
        <<
            "<?php "
            "function addInt(int $a, int $b = 1): int { return $a + $b; } "
            "$e1 = 0; $e2 = 0; $e3 = 0; "
            "try { addInt(); } catch (ArgumentCountError $e) { $e1 = 1; } "
            "try { addInt([]); } catch (TypeError $e) { $e2 = 1; } "
            "try { echo UNDEF_CONST_XYZ; } catch (Error $e) { $e3 = 1; } "
            "echo addInt(2, '3'), '|', $e1, '|', $e2, '|', $e3;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"5|1|1|1">>, Out).

batch25_warnings_and_handlers_test() ->
    Code =
        <<
            "<?php "
            "$errs = []; "
            "set_error_handler(function($lvl, $msg) use (&$errs) { "
            "  return true; "
            "}); "
            "$x = $undef_var ?? 'fallback'; "
            "$a = ['k' => 1]; "
            "$y = $a['missing'] ?? 'miss'; "
            "echo $undef2, '|', $a['nope'], '|', $x, '|', $y; "
            "restore_error_handler(); "
            "set_exception_handler(function($e) { echo 'H:' . $e->getMessage(); }); "
            "throw new Exception('boom');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"||fallback|missH:boom">>, Out),
    %% Without error handler, undefined variable emits Warning
    {ok, WarnOut, _} = pinchpi_eval:run(<<"<?php echo $no_such_var;">>),
    ?assertNotEqual(nomatch, binary:match(WarnOut, <<"Warning: Undefined variable $no_such_var">>)).

batch26_streams_visibility_abstract_final_test() ->
    Code =
        <<
            "<?php "
            "$fp = fopen('php://memory', 'r+'); "
            "fwrite($fp, \"hello\\nworld\"); "
            "rewind($fp); "
            "$l1 = fgets($fp); "
            "$rest = stream_get_contents($fp); "
            "$eof = feof($fp) ? '1' : '0'; "
            "fclose($fp); "
            "abstract class Abs { public function ok() { return 'ok'; } } "
            "final class Fin {} "
            "class Sec { "
            "  private function priv() { return 'p'; } "
            "  public function pub() { return $this->priv(); } "
            "} "
            "$s = new Sec(); "
            "$eAbs = 0; $ePriv = 0; "
            "try { new Abs(); } catch (Error $e) { $eAbs = 1; } "
            "try { $s->priv(); } catch (Error $e) { $ePriv = 1; } "
            "echo trim($l1), '|', $rest, '|', $eof, '|', $s->pub(), '|', $eAbs, '|', $ePriv;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"hello|world|1|p|1|1">>, Out).

batch27_grammar_and_fs_stream_test() ->
    Code =
        <<
            "<?php "
            "#[A1] const C1 = 10, C2 = 20; "
            "class K { public const X = 30; } "
            "$fn = #[A2] function(#[A3] int $a): int { return $a + 1; }; "
            "$out = fopen('php://output', 'w'); "
            "fwrite($out, 'hi:'); "
            "fclose($out); "
            "echo C1 + C2, '|', K::X, '|', $fn(4), '|', "
            "(file_exists('/etc/passwd') ? 'Y' : 'N');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"hi:30|30|5|N">>, Out).

batch28_io_behaviour_stdin_stdout_stderr_test() ->
    Code =
        <<
            "<?php "
            "$in = fopen('php://stdin', 'r'); "
            "$l1 = fgets($in); "
            "$rest = stream_get_contents($in); "
            "$out = fopen('php://stdout', 'w'); "
            "fwrite($out, 'OUT:'); "
            "$err = fopen('php://stderr', 'w'); "
            "fwrite($err, 'ERR_MSG'); "
            "echo trim($l1), '|', $rest;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code, #{stdin => <<"line1\nrest">>}),
    ?assertEqual(<<"OUT:line1|rest">>, Out),
    {ok, InputOut, _} = pinchpi_eval:run(
        <<"<?php echo file_get_contents('php://input');">>,
        #{stdin => <<"raw_body">>}
    ),
    ?assertEqual(<<"raw_body">>, InputOut).

batch29_reflection_and_goto_test() ->
    Code =
        <<
            "<?php "
            "#[Attribute] class MyAttr { public function __construct(public string $v) {} } "
            "#[MyAttr('hi')] class Target { private int $p = 7; } "
            "function sum2(int $a, int $b = 1) { return $a + $b; } "
            "$rc = new ReflectionClass('Target'); "
            "$attrs = $rc->getAttributes(); "
            "$inst = $attrs[0]->newInstance(); "
            "$rf = new ReflectionFunction('sum2'); "
            "$rp = new ReflectionProperty('Target', 'p'); "
            "goto skip; "
            "echo 'BAD'; "
            "skip: "
            "echo $attrs[0]->getName(), '|', $inst->v, '|', "
            "$rf->getNumberOfParameters(), '|', $rf->getNumberOfRequiredParameters(), '|', "
            "$rf->invoke(3, 4), '|', ($rp->isPrivate() ? '1' : '0');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"MyAttr|hi|2|1|7|1">>, Out).

batch30_reflection_method_param_weakref_test() ->
    Code =
        <<
            "<?php "
            "class Calc { public function add(int $a, int $b = 5): int { return $a + $b; } } "
            "$c = new Calc(); "
            "$rm = new ReflectionMethod('Calc', 'add'); "
            "$ps = $rm->getParameters(); "
            "$wr = WeakReference::create($c); "
            "echo $rm->getName(), '|', ($rm->isPublic() ? '1' : '0'), '|', "
            "$rm->invoke($c, 3), '|', $ps[1]->getName(), '|', "
            "$ps[1]->getDefaultValue(), '|', ($wr->get() === $c ? '1' : '0');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"add|1|8|b|5|1">>, Out).

batch31_property_hooks_and_readonly_test() ->
    Code =
        <<
            "<?php "
            "class User { "
            "  public readonly int $id; "
            "  public function __construct(int $id) { $this->id = $id; } "
            "} "
            "$u = new User(42); "
            "$roErr = 0; "
            "try { $u->id = 99; } catch (Error $e) { $roErr = 1; } "
            "echo $u->id, '|', $roErr;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"42|1">>, Out).
