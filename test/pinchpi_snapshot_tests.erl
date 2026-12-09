-module(pinchpi_snapshot_tests).

-include_lib("eunit/include/eunit.hrl").

snapshot_basic_isolation_test() ->
    Boot = <<
        "<?php\n"
        "define('APP_VERSION', '1.2.3');\n"
        "$counter = 10;\n"
        "$ref_target = 'boot';\n"
        "$ref_alias = &$ref_target;\n"
        "function greet($name) {\n"
        "    static $calls = 0;\n"
        "    $calls++;\n"
        "    return APP_VERSION . ':' . $name . ':' . $calls;\n"
        "}\n"
        "class Box {\n"
        "    public $val;\n"
        "    public function __construct($v) { $this->val = $v; }\n"
        "    public function get() { return $this->val; }\n"
        "}\n"
        "$shared_box = new Box('initial');\n"
    >>,
    {ok, <<>>, Snap} = pinchpi:snapshot(Boot),

    EntryA = <<
        "<?php\n"
        "$counter += 5;\n"
        "$ref_alias = 'mutated_A';\n"
        "$shared_box->val = 'box_A';\n"
        "echo greet('Alice') . '|' . greet('Alice') . '|' . $counter . '|'\n"
        "    . $ref_target . '|' . $shared_box->get();\n"
    >>,
    EntryB = <<
        "<?php\n"
        "$counter += 1;\n"
        "echo greet('Bob') . '|' . $counter . '|' . $ref_target . '|'\n"
        "    . $shared_box->get() . '|' . ($_GET['q'] ?? 'none')\n"
        "    . '|' . ($custom ?? 'no');\n"
    >>,
    {ok, OutA, _} = pinchpi:eval_snapshot(Snap, EntryA),
    ?assertEqual(<<"1.2.3:Alice:1|1.2.3:Alice:2|15|mutated_A|box_A">>, OutA),

    {ok, OutB, _} = pinchpi:eval_snapshot(Snap, EntryB, #{
        get => #{<<"q">> => <<"hello">>},
        globals => #{<<"custom">> => <<"yes">>}
    }),
    ?assertEqual(<<"1.2.3:Bob:1|11|boot|initial|hello|yes">>, OutB).

snapshot_concurrent_evals_test() ->
    Boot = <<
        "<?php\n"
        "$items = ['a', 'b'];\n"
        "function add_item($x) { global $items; $items[] = $x; return count($items); }\n"
    >>,
    {ok, <<>>, Snap} = pinchpi:snapshot(Boot),
    Parent = self(),
    Pids = [
        spawn_link(fun() ->
            BinI = integer_to_binary(I),
            Code = <<"<?php echo '", BinI/binary, ":', add_item('", BinI/binary, "');">>,
            {ok, Out, _} = pinchpi:eval_snapshot(Snap, Code),
            Parent ! {res, I, Out}
        end)
     || I <- lists:seq(1, 5)
    ],
    Results = [
        receive
            {res, I, Out} -> {I, Out}
        after 5000 -> error(timeout)
        end
     || I <- lists:seq(1, length(Pids))
    ],
    ?assertEqual(
        [{1, <<"1:3">>}, {2, <<"2:3">>}, {3, <<"3:3">>}, {4, <<"4:3">>}, {5, <<"5:3">>}],
        Results
    ).
