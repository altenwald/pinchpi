--TEST--
OOP constructor promotion, inheritance, instanceof, and backed enums
--FILE--
<?php
enum Role: string {
    case Admin = 'admin';
    case Guest = 'guest';
}
class Person {
    public function __construct(public readonly string $name) {}
}
class Member extends Person {
    public function badge(Role $r): string {
        return $this->name . ':' . $r->value;
    }
}
$m = new Member('Ada');
echo $m->badge(Role::Admin), '|', ($m instanceof Person ? 'yes' : 'no');
--EXPECT--
Ada:admin|yes
