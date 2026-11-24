--TEST--
Functions, recursion, closures, arrow functions, and array callbacks
--FILE--
<?php
function fib(int $n): int {
    if ($n <= 1) { return $n; }
    return fib($n - 1) + fib($n - 2);
}
$k = 10;
$addK = fn($x) => $x + $k;
$res = array_map($addK, array_filter([1, 2, 3, 4], fn($n) => $n % 2 === 0));
echo fib(7), '|', implode(',', $res);
--EXPECT--
13|12,14
