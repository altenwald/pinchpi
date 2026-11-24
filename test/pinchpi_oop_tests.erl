-module(pinchpi_oop_tests).

-include_lib("eunit/include/eunit.hrl").

class_constructor_promotion_and_ref_semantics_test() ->
    Code =
        <<
            "<?php "
            "class User { "
            "  public function __construct(public readonly string $name, public int $age = 18) {} "
            "  public function greet(string $prefix = 'Hi'): string { "
            "    return $prefix . ' ' . $this->name; "
            "  } "
            "} "
            "$u1 = new User('Alice'); "
            "$u2 = $u1; "
            "$u2->name = 'Bob'; "
            "echo $u1->greet('Hello'), '|', $u1->age, '|', $u1->name;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"Hello Bob|18|Bob">>, Out).

inheritance_and_instanceof_test() ->
    Code =
        <<
            "<?php "
            "class Base { "
            "  public function kind() { return 'base'; } "
            "} "
            "class Child extends Base {} "
            "$c = new Child(); "
            "echo $c->kind(), '|', ($c instanceof Base ? 'y' : 'n'), '|', "
            "($c instanceof Other ? 'y' : 'n');"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"base|y|n">>, Out).

nullsafe_operator_test() ->
    Code =
        <<
            "<?php "
            "class Box { public function val() { return 42; } } "
            "$none = null; "
            "$b = new Box(); "
            "echo ($none?->prop ?? 'nil'), '|', ($none?->val() ?? 'nil'), '|', $b?->val();"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"nil|nil|42">>, Out).

enum_and_static_class_test() ->
    Code =
        <<
            "<?php "
            "enum Status: string { "
            "  case Open = 'open'; "
            "  case Closed = 'closed'; "
            "} "
            "class Item {} "
            "$s = Status::Open; "
            "echo $s->name, '=', $s->value, '|', Item::class;"
        >>,
    {ok, Out, _} = pinchpi_eval:run(Code),
    ?assertEqual(<<"Open=open|Item">>, Out).
