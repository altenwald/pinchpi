--TEST--
PHP 8 match expression, nullsafe operator, named arguments, and null coalesce
--FILE--
<?php
class Profile {
    public function __construct(public string $city) {}
}
class User {
    public function __construct(public ?Profile $profile = null) {}
}
function label(int $code, string $prefix = 'status'): string {
    return $prefix . ':' . match ($code) {
        200, 201 => 'ok',
        404 => 'missing',
        default => 'other',
    };
}
$u1 = new User(new Profile('Madrid'));
$u2 = new User();
echo $u1?->profile?->city ?? 'none', '|',
     $u2?->profile?->city ?? 'none', '|',
     label(prefix: 'http', code: 201), '|',
     label(500);
--EXPECT--
Madrid|none|http:ok|status:other
