# Architecture & Design

**PinchPi** is a clean-slate PHP 8 interpreter for the BEAM, redesigned from the ground up for **Erlang/OTP 28+** and **Elixir** interoperability.

## PHP 8 Target

PinchPi targets modern PHP 8 syntax and semantics, including:

- Typed properties, union/intersection types, and `mixed`/`never`/`void`
- `match` expressions, nullsafe `?->`, named arguments, and first-class callables
- Arrow functions (`fn($x) => ...`), closures, and generators (`yield`)
- Attributes (`#[...]`), enums, traits, anonymous classes, and the `Throwable` hierarchy

## Lexer & Parser

- **Stateful Binary Lexer** (`pinchpi_lexer`, `pinchpi_lexer_tokens`): handles HTML/PHP mode switching, heredocs, nowdocs, and string interpolation without regex backtracking.
- **`yecc` Grammar** (`pinchpi_parser`, `pinchpi_parser_decl`, `pinchpi_parser_expr`, `pinchpi_parser_rd`): produces structured AST nodes for evaluation or optional bytecode/compiled execution.

## Elixir-Friendly Runtime Representation

Internal AST nodes and runtime values use Erlang maps with `'__struct__'` keys (`pinchpi_struct`) instead of `#record{}` tuples:

- `Elixir.PinchPi.Runtime.Array`
- `Elixir.PinchPi.Runtime.Object`
- `Elixir.PinchPi.Runtime.Closure`
- `Elixir.PinchPi.Runtime.MemRef`
- `Elixir.PinchPi.Runtime.Resource`
- `Elixir.PinchPi.Runtime.PhpEnum`

This lets Elixir callers inspect or pattern-match returned PHP values directly as structs.

## OTP 28+ Native Core

The core `pinchpi` application has zero external runtime dependencies (`deps = []`) and uses OTP 28+ primitives directly, including the built-in `json` module.

## Caching & Snapshots

### AST / Parse Cache

Use `pinchpi:new_cache/0` (or `pinchpi:default_cache/0`) and `pinchpi:clear_cache/1` to reuse parsed ASTs across evaluations, avoiding repeated lexing and parsing of unchanged PHP files.

### VM Snapshots

For applications with heavy bootstrap phases (such as frameworks or CMSs), PinchPi can snapshot the post-bootstrap VM state and evaluate per-request entry scripts on top of it:

```erlang
{ok, _BootOut, Snap} = pinchpi:snapshot(BootstrapCode, Opts),
{ok, Body, Meta, _Res} = pinchpi:eval_snapshot_http(Snap, EntryCode, RequestOpts).
```
