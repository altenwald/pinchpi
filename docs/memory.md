# Memory Architecture

PHP's execution model relies on **mutable memory** (in-place array/property updates, pass-by-reference `&`, object handles, and superglobals), whereas the BEAM VM is built around **immutable data** and per-process garbage collection.

To choose the right foundation for `pinchpi_mem` and `pinchpi_context`, we benchmarked four storage strategies on **Erlang/OTP 29** using [bench/mem_bench.erl](../bench/mem_bench.erl):

1. **`pdict`** — Process dictionary (`erlang:put/2`, `erlang:get/1`).
2. **`ets`** — Private ETS table (`ets:new(..., [set, private])`).
3. **`map`** — Purely functional Erlang map threaded through the evaluator state (Luerl style).
4. **`hybrid`** — Local scope `map` for small flat frames (`=< 500` keys) paired with a `private` ETS heap for arrays, deep structures, and large state.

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

| Count | Depth / Value | `pdict` (W / R / M ms) | `ets` (W / R / M ms) | `map` (W / R / M ms) | `hybrid` (W / R / M ms) |
| :--- | :--- | ---: | ---: | ---: | ---: |
| **500** | `flat` / `100B` | 0.08 / 0.02 / 0.01 | 0.10 / 0.03 / 0.04 | 0.14 / 0.01 / 0.08 | 0.12 / 0.02 / 0.18 |
| **500** | `deep` / `1MB` (cap) | 134.75 / 0.01 / 0.04 | 38.21 / 0.36 / 9.99 | 30.54 / 0.04 / 4.48 | 31.92 / 1.03 / 4.88 |
| **50k** | `flat` / `100B` | 9.89 / 0.19 / 0.67 | 14.04 / 3.64 / 6.69 | 44.30 / 1.55 / 33.95 | 12.35 / 3.96 / 6.55 |
| **50k** | `deep` / `100B` | 21.56 / 9.36 / 19.95 | 17.32 / 6.64 / 10.18 | 40.05 / 17.05 / 59.81 | 19.25 / 8.40 / 10.60 |
| **50k** | `deep` / `1MB` (cap) | 72.24 / 13.19 / 20.71 | 56.86 / 8.03 / 19.57 | 75.99 / 16.70 / 63.26 | **49.09 / 8.72 / 16.45** |
| **5M** | `flat` / `100B` | 4025.0 / **0.20 / 13.23** | 4143.3 / 286.76 / 181.75 | 50713.7 / 6.30 / 30.92 | **4050.0** / 30.47 / 29.89 |
| **5M** | `arrays` / `100B` | 19437.2 / **0.51 / 26.38** | **4075.4** / 208.18 / 78.82 | 44469.8 / 16.12 / 44.88 | 4341.9 / 38.02 / 27.27 |
| **5M** | `deep` / `100B` | 19455.7 / **0.44 / 30.49** | 5260.6 / 149.78 / 72.74 | 42010.8 / 38.89 / 40.35 | **4994.2** / 43.29 / 35.44 |
| **5M** | `flat` / `1KB` | 12389.6 / **0.52 / 28.14** | 6898.3 / 164.56 / 74.13 | 63423.7 / 9.51 / 34.61 | **6337.4** / 170.53 / 72.86 |
| **5M** | `deep` / `1MB` (cap) | 20835.7 / **0.87 / 35.68** | 5106.2 / 350.34 / 181.52 | 38773.3 / 43.36 / 46.16 | **4412.8** / 46.23 / **32.96** |

---

## Key Observations

- **Small scopes (< 500 keys):** All four strategies complete in under 0.3 ms. A plain Erlang `map` is effortless to pass, snapshot, and discard on function return.
- **Large / deep writes (50k–5M keys):**
  - `map` degrades sharply (`38–63 s` at 5M) because every insertion allocates new HAMT nodes and triggers repeated full-heap GC sweeps.
  - `pdict` avoids term-copying on reads (`0.20–0.87 ms` for 50k reads at 5M), but pays heavy GC overhead on bulk composite-key writes (`19–21 s`) and couples state to the calling process.
  - `ets` (`private`) and `hybrid` maintain steady write throughput (`4.0–5.0 s` at 5M for 100B/1MB) with **zero process GC pressure**, and free all memory deterministically via `ets:delete/1`.

---

## Hybrid Design Decision

PinchPi combines the strengths of both `map` and `ets`:

1. **Local Call Frames (`map`):** Function/method local variables (typically a handful of bindings) live in a lightweight Erlang `map` inside the execution context. Creating and unwinding stack frames is O(1) with no cleanup needed.
2. **Mutable Heap (`private` ETS):** References (`MemRef`), object instances (`Object`), global/static storage, and large arrays live in a per-context `private` ETS table. This gives PHP-style in-place mutability without GC pauses or process-dictionary leaks, and tears down cleanly when the context finishes.
