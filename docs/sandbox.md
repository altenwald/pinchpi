# Sandbox, Options & Extensions

PinchPi executes PHP code inside an isolated BEAM worker process (`pinchpi_worker`) supervised by `pinchpi_eval_sup`.

## Evaluation Options

Pass an options map as the second argument to `pinchpi:eval/2`, `eval_io/2`, `eval_http/2`, `snapshot/2`, or `eval_snapshot/3`:

| Option | Type | Description |
| --- | --- | --- |
| `timeout` | `timeout()` | Execution timeout in milliseconds (default `5000`). |
| `cwd` | `binary()` | Virtual working directory for PHP (`getcwd()` / relative includes). |
| `filename` | `binary()` | Script path reported in `__FILE__` and stack traces. |
| `include_paths` | `[binary()]` | Allowed paths/globs (e.g. `[<<"/var/www/**">>]`) for file access. |
| `fs_mod` | `module()` | Filesystem backend module implementing `pinchpi_fs` (default `pinchpi_fs_sandbox`). |
| `extensions` | `[module()]` | List of extension modules implementing `pinchpi_extension`. |
| `get` | `map()` | Populates `$_GET`. |
| `post` | `map()` | Populates `$_POST`. |
| `cookie` | `map()` | Populates `$_COOKIE`. |
| `server` | `map()` | Populates `$_SERVER`. |
| `env` | `map()` | Populates `$_ENV`. |
| `argv` | `[binary()]` | Populates `$argv` / `$argc`. |
| `stdin` | `binary()` | Request body / `php://input` content. |
| `cache` | `ets:tid()` | Cache handle created via `pinchpi:new_cache/0`. |
| `capture_stderr` | `boolean()` | Return stderr output separately (enabled by `eval_io/2`). |
| `capture_http` | `boolean()` | Return HTTP status, headers, and stderr (enabled by `eval_http/2`). |

## Filesystem Sandbox (`pinchpi_fs`)

By default, PHP file operations (`include`, `require`, `file_get_contents`, `fopen`, `is_file`, etc.) are restricted by `pinchpi_fs_sandbox` to `include_paths`.

You can supply a custom module via `fs_mod` implementing the `pinchpi_fs` behaviour:

```erlang
-callback is_regular(binary(), map()) -> boolean().
-callback read_file(binary(), map()) -> {ok, binary()} | {error, term()}.
-callback is_dir(binary(), map()) -> boolean().
-callback list_dir(binary(), map()) -> {ok, [binary()]} | {error, term()}.
```

## Native Extensions (`pinchpi_extension`)

External packages (such as `pinchpi_mysqli` or `pinchpi_wp`) extend the runtime by implementing the `pinchpi_extension` behaviour:

```erlang
-callback name() -> binary().
-callback functions() -> [binary()].
-callback dispatch(binary(), [term()], pinchpi_context:ctx()) ->
    {ok, term(), pinchpi_context:ctx()} | error.
-callback register(pinchpi_context:ctx()) -> pinchpi_context:ctx().
-callback overridden() -> [binary()].
```

`overridden/0` allows an extension to provide native BEAM implementations for specific PHP userland functions so `function_exists()` and calls resolve directly to Erlang/Elixir without running the slower PHP definitions.
