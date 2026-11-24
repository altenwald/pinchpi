--TEST--
Basic echo, interpolation, heredoc, nowdoc, and gettype (PHP 8)
--FILE--
<?php
$lang = 'PHP';
$ver = 8;
echo "Hello $lang {$ver}!\n";
$h = <<<TXT
line $ver
TXT;
$n = <<<'RAW'
literal $ver
RAW;
echo trim($h), "|", trim($n), "|", gettype($ver);
--EXPECT--
Hello PHP 8!
line 8|literal $ver|integer
