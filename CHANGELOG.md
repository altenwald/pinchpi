# Changelog

## 1.0.0

First stable release of PinchPi, a pure Erlang/OTP 28+ PHP 8 interpreter for the BEAM.

### Highlights

- **PHP 8 Language & Runtime**: lexer + `yecc` parser, typed properties, union/intersection types, `match`, nullsafe `?->`, named arguments, first-class callables, arrow functions, closures with `scope_class` binding, generators, attributes, enums, traits, anonymous classes, `Throwable` hierarchy, and cycle-safe destructor reference tracking.
- **Standard Library**: strings, arrays (including `array_pop` index handling, `array_walk_recursive`, `array_filter` flags, `parse_str`, `str_replace` count), PCRE (`preg_match`/`preg_match_all` with `PREG_OFFSET_CAPTURE`, `PREG_UNMATCHED_AS_NULL`, and `$offset`, `preg_replace` `&` escaping), JSON, math, crypto, `DateTime`/`DateTimeImmutable`/`DateTimeZone` (including `createFromFormat`), and SPL file/directory iterators.
- **Execution & Integration**: `pinchpi:eval/1,2`, `eval_io/2`, `eval_http/2`, `snapshot/1,2`, `eval_snapshot/2,3`, `eval_snapshot_http/3`, AST caching (`new_cache/0`), filesystem sandbox (`pinchpi_fs`), and native extension behaviour (`pinchpi_extension` with `overridden/0`).
