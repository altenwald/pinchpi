# Memory Architecture

PHP's execution model relies on **mutable memory** (in-place array/property updates, pass-by-reference `&`, object handles, and superglobals), whereas the BEAM VM is built around **immutable data** and per-process garbage collection.

To choose the right foundation for `pinchpi_mem` and `pinchpi_context`, we benchmarked three storage strategies on **Erlang/OTP 29** using [bench/mem_bench.erl](../bench/mem_bench.erl):

1. **`pdict`** — Process dictionary (`erlang:put/2`, `erlang:get/1`).
2. **`ets`** — Private ETS table (`ets:new(..., [set, private])`).
3. **`luerl_map`** — Purely functional Erlang map threaded through the evaluator state (Luerl style).

---

## Benchmark Methodology

Each strategy was executed in an isolated spawned process across combinations of:

- **Key count:** `500` (small), `50,000` (medium), `5,000,000` (high)
- **Key depth:**
  - `flat`: integer/variable key (`I`)
  - `arrays`: 2-level tuple key (`{arr, Bucket, Slot}`)
  - `deep`: 6-level tuple key (`{root, A, <<"mid">>, B, <<"leaf">>, C}`)
- **Value size:** `100 B`, `1 KB`, and `1 MB` (capped at 300 large entries to stay within ~2 GB RAM)
- **Operations:** bulk population (`Write`), 50k-sample random reads (`Read`), and 50k-sample in-place updates (`Mut`)

---

## Results Summary (OTP 29)

| Count | Depth / Value | `pdict` (W / R / M ms) | `ets` (W / R / M ms) | `luerl_map` (W / R / M ms) |
| :--- | :--- | ---: | ---: | ---: |
| **500** | `flat` / `100B` | 0.17 / 0.01 / 0.01 | 0.23 / 0.08 / 0.11 | 0.18 / 0.02 / 0.14 |
| **500** | `deep` / `1MB` (cap) | 88.58 / 0.01 / 16.88 | 28.97 / 0.36 / 4.24 | 25.24 / 0.05 / 5.28 |
| **50k** | `flat` / `100B` | 10.32 / 0.21 / 0.66 | 14.10 / 3.15 / 4.16 | 39.08 / 1.31 / 27.66 |
| **50k** | `deep` / `100B` | 36.60 / 13.10 / 20.31 | **16.23 / 8.78 / 8.52** | 72.55 / 15.56 / 49.01 |
| **50k** | `deep` / `1MB` (cap) | 71.09 / 7.05 / 18.56 | **50.48 / 8.90 / 19.33** | 63.87 / 13.68 / 50.07 |
| **5M** | `flat` / `100B` | 3991.8 / **0.19 / 9.74** | **3627.8** / 141.19 / 52.27 | 45489.5 / 6.16 / 33.76 |
| **5M** | `arrays` / `100B` | 17596.1 / **0.36 / 19.02** | **3868.1** / 43.42 / 29.88 | 39395.0 / 16.04 / 35.85 |
| **5M** | `deep` / `100B` | 18987.6 / **0.54 / 28.60** | **4610.6** / 243.62 / 154.63 | 44938.8 / 28.88 / 37.28 |
| **5M** | `flat` / `1KB` | 9283.9 / **0.18 / 11.73** | **5189.7** / 168.31 / 97.31 | 67991.7 / 12.16 / 36.08 |
| **5M** | `deep` / `1MB` (cap) | 18664.4 / **0.72 / 33.30** | **4371.6** / 204.73 / 66.16 | 35930.0 / 29.26 / 36.77 |

---

## Key Observations

- **Small scopes (< 500 keys):** All three strategies complete in under 0.3 ms. A plain Erlang map is effortless to pass, snapshot, and discard on function return.
- **Large / deep writes (50k–5M keys):**
  - `luerl_map` degrades sharply (`36–68 s` at 5M) because every insertion allocates new HAMT nodes and triggers repeated full-heap GC sweeps.
  - `pdict` avoids term-copying on reads (`0.18–0.72 ms` for 50k reads at 5M), but still pays significant GC overhead on bulk composite-key writes (`17–19 s`) and couples state to the calling process.
  - `ets` (`private`) maintains steady write throughput (`3.6–5.2 s` at 5M) with **zero process GC pressure**, and frees all memory deterministically via `ets:delete/1`. Its trade-off is term copying on `ets:lookup/2`.

---

## Hybrid Design Decision

PinchPi combines the strengths of both `luerl_map` and `ets`:

1. **Local Call Frames (`map`):** Function/method local variables (typically a handful of bindings) live in a lightweight Erlang map inside the execution context. Creating and unwinding stack frames is O(1) with no cleanup needed.
2. **Mutable Heap (`private` ETS):** References (`MemRef`), object instances (`Object`), global/static storage, and large arrays live in a per-context `private` ETS table. This gives PHP-style in-place mutability without GC pauses or process-dictionary leaks, and tears down cleanly when the context finishes.
