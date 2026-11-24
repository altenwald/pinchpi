--TEST--
PHP 8 string helpers, math, and PCRE
--FILE--
<?php
$s = 'PinchPi';
echo (str_starts_with($s, 'Pinch') && str_ends_with($s, 'Pi') && str_contains($s, 'ch') ? '1' : '0'),
     '|', intdiv(17, 5),
     '|', preg_match('/^pinchpi$/i', $s);
--EXPECT--
1|3|1
