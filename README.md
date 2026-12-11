<p align="center">
  <img src="https://raw.githubusercontent.com/altenwald/pinchpi/main/assets/logo.png" alt="PinchPi Logo" width="160">
</p>

# PinchPi

A **PHP 8** interpreter written in pure **Erlang/OTP** for the **BEAM** virtual machine, with no external runtime dependencies.

## Requirements

- **Erlang/OTP 28** or later
- **`rebar3`** (or **Mix** for Elixir projects)

## Installation

### Erlang (`rebar.config`)

```erlang
{deps, [
    {pinchpi, "1.0.0"}
]}.
```

### Elixir (`mix.exs`)

```elixir
def deps do
  [
    {:pinchpi, "~> 1.0"}
  ]
end
```

## Quick Start

### Erlang

```erlang
{ok, Output, ReturnVal} = pinchpi:eval(<<"<?php echo 'Hello, ' . (1 + 2); return 42;">>).
%% Output = <<"Hello, 3">>, ReturnVal = 42
```

### Elixir

```elixir
{:ok, output, return_val} = :pinchpi.eval("<?php echo 'Hello, ' . (1 + 2); return 42;")
# output = "Hello, 3", return_val = 42
```

### Passing HTTP / Request Context

```erlang
{ok, Body, Meta, _Res} = pinchpi:eval_http(Code, #{
    cwd => <<"/var/www/app">>,
    filename => <<"/var/www/app/index.php">>,
    include_paths => [<<"/var/www/app/**">>],
    get => #{<<"page">> => <<"1">>},
    server => #{<<"REQUEST_URI">> => <<"/?page=1">>}
}).
%% Meta = #{status => 200, headers => [...], stderr => <<...>>}
```

## Core API

| Function | Purpose |
| --- | --- |
| `pinchpi:eval/1,2` | Evaluate PHP source synchronously; returns `{ok, Output, ReturnVal}` or `{error, Reason}`. |
| `pinchpi:eval_io/2` | Like `eval/2`, also capturing stderr: `{ok, Output, Stderr, ReturnVal}`. |
| `pinchpi:eval_http/2` | Evaluate PHP and return HTTP metadata: `{ok, Output, #{status, headers, stderr}, ReturnVal}`. |
| `pinchpi:snapshot/1,2` | Execute bootstrap PHP code and capture a reusable VM snapshot. |
| `pinchpi:eval_snapshot/2,3` | Run entry PHP code against a previously captured snapshot. |
| `pinchpi:eval_snapshot_http/3` | Run entry PHP code against a snapshot with HTTP metadata capture. |
| `pinchpi:start/1,2`, `await/1,2`, `stop/1` | Run an evaluation asynchronously under `pinchpi_eval_sup`. |

## Documentation

- [Architecture & Design](docs/architecture.md) — Lexer/parser pipeline, Elixir-compatible runtime structs, AST caching, and snapshots.
- [Memory Model](docs/memory.md) — Heap allocation, copy-on-write arrays, references, and destructors.
- [Sandbox, Options & Extensions](docs/sandbox.md) — Evaluation options, filesystem sandbox (`pinchpi_fs`), and native Erlang extensions (`pinchpi_extension`).

## Development

```sh
rebar3 compile
rebar3 eunit
rebar3 check   # erlfmt, elvis, xref, prisma, eunit, cover, hex outdated
rebar3 fmt     # format with erlfmt
```

## License

MIT License — see [LICENSE](LICENSE).
