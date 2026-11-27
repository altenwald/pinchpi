# bench/

Corpus de investigación y bancos de pruebas reales para **PinchPi** (inspirado en `prisma/bench`).

- `corpus.config.json`: definición de repositorios externos (`php-src`, `wordpress`, etc.).
- `fetch_corpus.sh`: descarga o actualiza los checkouts locales (`--depth 1`) en `bench/corpus/`.
- `smoke_parse.escript`: ejecuta el lexer/parser (y opcionalmente el validador) de `pinchpi` sobre todos los ficheros `.php` de un corpus y reporta estadísticas y errores.
- `corpus/` y `results/`: checkouts locales y salidas de pruebas, ignorados por git.

## Uso rápido

```bash
# Descargar corpus (php-src + WordPress última versión)
./bench/fetch_corpus.sh

# Comprobar parsing de WordPress completo
rebar3 compile
escript bench/smoke_parse.escript bench/corpus/wordpress
```
