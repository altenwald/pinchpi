--TEST--
Native OTP 28+ JSON encode, decode, and validate
--FILE--
<?php
$data = ['ok' => true, 'items' => [1, 2, 3]];
$raw = json_encode($data);
$back = json_decode($raw, true);
echo $raw, '|', (json_validate($raw) ? 'valid' : 'bad'), '|', count($back['items']);
--EXPECT--
{"ok":true,"items":[1,2,3]}|valid|3
