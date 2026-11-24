--TEST--
Ordered arrays, key coercion, spread operator, and foreach
--FILE--
<?php
$base = ['a' => 1, 2 => 'two'];
$merged = ['0' => 'zero', ...$base, 'a' => 99];
foreach ($merged as $k => $v) {
    echo $k, '=', $v, ';';
}
--EXPECT--
0=zero;a=99;1=two;
