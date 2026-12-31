# Benchmarks

`just bench` runs the testingx suite in `src/bench_impl.zig`. The suite builds
in fast mode against a fast copy of the library. Pin it to one core so the
numbers settle:

```sh
taskset -c 3 just bench -- --benchtime=200ms --count=3 --no-env
```

The dictionary is 1,000 generated words of 4 to 10 lowercase letters. `Dense`
is 64 KiB of those words separated by spaces; it exercises the failure links
and the outputs. `Miss` is 64 KiB of digits and punctuation, so every byte
takes the no-class path. `ByteSum` is the floor, a plain loop over the miss
text. `NextState` calls the transition function without the iterator, which
separates the automaton from the search loop.

`just bench-smoke` runs every row once in CI. It proves the suite builds and
runs; it does not measure.

## Recorded results

These are medians of three 200 ms runs on a Neoverse-V3, aarch64 Linux, Zig
0.17.1, fast mode, pinned to CPU 3. `bc39623` is the parent; `b2a77a3` is the
original SIMD-prefilter change. Both worktrees used the same generated
haystacks and registration harness as the current change. Times are local
measurements, not portable claims. The speedup column is parent time divided
by current time, so values above 1 are faster.

| Row                     | `bc39623` | `b2a77a3` | Current   | Speedup |
| ----------------------- | --------- | --------- | --------- | ------- |
| `ByteSum`               | 10.05 µs  | 10.07 µs  | 10.06 µs  | 1.00×   |
| `NextStateMiss`         | 26.13 µs  | 26.39 µs  | 26.39 µs  | 0.99×   |
| `ComptimeFindMiss`      | 76.63 µs  | 121.13 µs | 80.62 µs  | 0.95×   |
| `ComptimeIsMatchMiss`   | 80.22 µs  | 121.00 µs | 80.72 µs  | 0.99×   |
| `ComptimeFindIterDense` | 316.19 µs | 342.70 µs | 333.92 µs | 0.95×   |
| `LeftmostFindIterDense` | 279.36 µs | 321.86 µs | 261.99 µs | 1.07×   |
| `RuntimeFindIterDense`  | 541.65 µs | 555.88 µs | 429.26 µs | 1.26×   |
| `RuntimeFindMiss`       | 77.33 µs  | 121.03 µs | 73.63 µs  | 1.05×   |
| `AutomatonBuild`        | 442.29 µs | 507.31 µs | 480.40 µs | 0.92×   |
| `DfaBuild`              | 1.81 ms   | 1.83 ms   | 1.82 ms   | 0.99×   |
| `DfaFindIterDense`      | 188.39 µs | 224.58 µs | 97.94 µs  | 1.92×   |
| `DfaFindMiss`           | 75.39 µs  | 120.98 µs | 40.25 µs  | 1.87×   |
| `OverlappingSmall`      | 77.62 µs  | 177.53 µs | 79.35 µs  | 0.98×   |

The runtime automaton is slower than the comptime one on dense input because
its state ids and masks are wider: `u32` states and a fixed 256-bit mask against
the comptime narrow state and 26-bit mask. The dense DFA adds
`state_count * alphabet_len` transition entries, 728 KB at four bytes each in
this dictionary.

SIMD does not vectorize the state machine itself; each byte depends on the
previous state. Small sets therefore use a prefilter at the start state. One
to three distinct initial bytes use memchr-style comparisons. Other sets of
up to 64 patterns use Slim Teddy nibble tables with a one-, two-, or
three-byte fingerprint on NEON or SSSE3 targets. Teddy is disabled on targets
without a hardware byte shuffle. The automaton verifies every candidate, so
all match kinds and overlapping iteration keep their exact semantics. A
per-search effectiveness counter backs off to the original scalar loop when
short skips or dense memchr candidates make the prefilter ineffective.

## Prefilter ON versus OFF

No-match rows use comptime `Matcher`s. Adverse rows use runtime `Automaton`s
built outside the timed loop; frequent-hit rows exhaust `findIter`. `Near3`
repeats a three-byte prefix (or the whole pattern minus one byte for shorter
patterns), and `Near1` repeats only the first byte. `Prose` is SQL-like text
with frequent Kiba start bytes but no matches. Each pair below represents two
explicit testingx rows. Legacy no-match ON names have no suffix and OFF names
end in `Off`; adverse names end in `On` and `Off`. The last column is current
OFF time divided by current ON time, so 1.00× is parity.

Run only this matrix with:

```sh
taskset -c 3 just bench -- --filter=Prefilter --benchtime=200ms --count=3 --no-env
```

### No match

| Set / size     | `bc39623` | `b2a77a3` ON | Current OFF | Current ON | OFF / ON |
| -------------- | --------- | ------------ | ----------- | ---------- | -------- |
| `One 50`       | 47 ns     | 13 ns        | 50 ns       | 14 ns      | 3.57×    |
| `One 1K`       | 945 ns    | 34 ns        | 940 ns      | 38 ns      | 24.74×   |
| `One 100K`     | 93.02 µs  | 3.48 µs      | 93.27 µs    | 4.03 µs    | 23.12×   |
| `OneCi 50`     | 52 ns     | 13 ns        | 53 ns       | 14 ns      | 3.79×    |
| `OneCi 1K`     | 965 ns    | 37 ns        | 962 ns      | 37 ns      | 26.00×   |
| `OneCi 100K`   | 95.36 µs  | 3.33 µs      | 96.05 µs    | 3.33 µs    | 28.82×   |
| `Three 50`     | 59 ns     | 14 ns        | 63 ns       | 14 ns      | 4.50×    |
| `Three 1K`     | 2.47 µs   | 54 ns        | 1.21 µs     | 54 ns      | 22.39×   |
| `Three 100K`   | 337.06 µs | 6.19 µs      | 121.36 µs   | 5.84 µs    | 20.77×   |
| `ThreeCi 50`   | 58 ns     | 14 ns        | 61 ns       | 14 ns      | 4.36×    |
| `ThreeCi 1K`   | 1.18 µs   | 58 ns        | 1.16 µs     | 58 ns      | 20.05×   |
| `ThreeCi 100K` | 125.25 µs | 5.32 µs      | 116.56 µs   | 5.32 µs    | 21.92×   |
| `Five 50`      | 47 ns     | 8 ns         | 51 ns       | 8 ns       | 6.38×    |
| `Five 1K`      | 945 ns    | 338 ns       | 939 ns      | 145 ns     | 6.48×    |
| `Five 100K`    | 93.19 µs  | 12.76 µs     | 93.28 µs    | 13.17 µs   | 7.08×    |
| `FiveCi 50`    | 51 ns     | 8 ns         | 50 ns       | 8 ns       | 6.25×    |
| `FiveCi 1K`    | 1.83 µs   | 338 ns       | 961 ns      | 145 ns     | 6.63×    |
| `FiveCi 100K`  | 206.36 µs | 12.75 µs     | 95.94 µs    | 13.14 µs   | 7.30×    |
| `Eight 50`     | 97 ns     | 8 ns         | 52 ns       | 8 ns       | 6.50×    |
| `Eight 1K`     | 1.19 µs   | 337 ns       | 967 ns      | 149 ns     | 6.49×    |
| `Eight 100K`   | 193.18 µs | 12.76 µs     | 95.33 µs    | 13.10 µs   | 7.28×    |
| `EightCi 50`   | 46 ns     | 8 ns         | 50 ns       | 8 ns       | 6.25×    |
| `EightCi 1K`   | 926 ns    | 337 ns       | 935 ns      | 145 ns     | 6.45×    |
| `EightCi 100K` | 92.76 µs  | 12.76 µs     | 92.93 µs    | 12.99 µs   | 7.15×    |
| `Kiba 50`      | 57 ns     | 14 ns        | 51 ns       | 13 ns      | 3.92×    |
| `Kiba 1K`      | 1.15 µs   | 58 ns        | 948 ns      | 58 ns      | 16.34×   |
| `Kiba 100K`    | 116.15 µs | 5.32 µs      | 94.45 µs    | 5.32 µs    | 17.77×   |

### Frequent hits

| Set / size   | `bc39623` | `b2a77a3` ON | Current OFF | Current ON | OFF / ON |
| ------------ | --------- | ------------ | ----------- | ---------- | -------- |
| `One 50`     | 332 ns    | 566 ns       | 246 ns      | 264 ns     | 0.93×    |
| `One 1K`     | 6.49 µs   | 11.32 µs     | 4.96 µs     | 4.97 µs    | 1.00×    |
| `One 100K`   | 647.17 µs | 1.14 ms      | 495.05 µs   | 495.20 µs  | 1.00×    |
| `Three 50`   | 430 ns    | 552 ns       | 351 ns      | 393 ns     | 0.89×    |
| `Three 1K`   | 19.07 µs  | 11.21 µs     | 7.20 µs     | 7.24 µs    | 0.99×    |
| `Three 100K` | 2.09 ms   | 1.12 ms      | 719.26 µs   | 720.52 µs  | 1.00×    |
| `Five 50`    | 351 ns    | 616 ns       | 270 ns      | 300 ns     | 0.90×    |
| `Five 1K`    | 7.08 µs   | 11.31 µs     | 5.58 µs     | 5.61 µs    | 0.99×    |
| `Five 100K`  | 706.08 µs | 1.12 ms      | 557.86 µs   | 557.63 µs  | 1.00×    |
| `Eight 50`   | 709 ns    | 650 ns       | 271 ns      | 301 ns     | 0.90×    |
| `Eight 1K`   | 7.06 µs   | 11.33 µs     | 5.38 µs     | 5.40 µs    | 1.00×    |
| `Eight 100K` | 781.31 µs | 1.12 ms      | 537.52 µs   | 537.66 µs  | 1.00×    |
| `Kiba 50`    | 409 ns    | 498 ns       | 330 ns      | 347 ns     | 0.95×    |
| `Kiba 1K`    | 8.47 µs   | 10.34 µs     | 6.79 µs     | 6.81 µs    | 1.00×    |
| `Kiba 100K`  | 845.15 µs | 1.03 ms      | 677.69 µs   | 677.32 µs  | 1.00×    |

### Three-byte-prefix near misses

| Set / size   | `bc39623` | `b2a77a3` ON | Current OFF | Current ON | OFF / ON |
| ------------ | --------- | ------------ | ----------- | ---------- | -------- |
| `One 50`     | 179 ns    | 388 ns       | 180 ns      | 186 ns     | 0.97×    |
| `One 1K`     | 3.60 µs   | 7.72 µs      | 3.60 µs     | 3.59 µs    | 1.00×    |
| `One 100K`   | 359.21 µs | 771.03 µs    | 354.91 µs   | 355.57 µs  | 1.00×    |
| `Three 50`   | 182 ns    | 393 ns       | 181 ns      | 187 ns     | 0.97×    |
| `Three 1K`   | 7.88 µs   | 7.76 µs      | 3.60 µs     | 3.59 µs    | 1.00×    |
| `Three 100K` | 376.48 µs | 774.84 µs    | 359.24 µs   | 359.93 µs  | 1.00×    |
| `Five 50`    | 180 ns    | 467 ns       | 184 ns      | 197 ns     | 0.93×    |
| `Five 1K`    | 3.61 µs   | 7.85 µs      | 3.61 µs     | 3.60 µs    | 1.00×    |
| `Five 100K`  | 360.21 µs | 776.55 µs    | 359.92 µs   | 356.09 µs  | 1.01×    |
| `Eight 50`   | 353 ns    | 402 ns       | 173 ns      | 189 ns     | 0.92×    |
| `Eight 1K`   | 3.78 µs   | 7.03 µs      | 3.47 µs     | 3.46 µs    | 1.00×    |
| `Eight 100K` | 348.02 µs | 694.29 µs    | 344.19 µs   | 344.79 µs  | 1.00×    |
| `Kiba 50`    | 180 ns    | 392 ns       | 181 ns      | 187 ns     | 0.97×    |
| `Kiba 1K`    | 3.58 µs   | 7.74 µs      | 3.60 µs     | 3.58 µs    | 1.01×    |
| `Kiba 100K`  | 357.71 µs | 768.30 µs    | 356.06 µs   | 359.11 µs  | 0.99×    |

### One-byte-prefix near misses

| Set / size   | `bc39623` | `b2a77a3` ON | Current OFF | Current ON | OFF / ON |
| ------------ | --------- | ------------ | ----------- | ---------- | -------- |
| `One 50`     | 67 ns     | 265 ns       | 68 ns       | 73 ns      | 0.93×    |
| `One 1K`     | 1.29 µs   | 5.65 µs      | 1.30 µs     | 1.30 µs    | 1.00×    |
| `One 100K`   | 129.21 µs | 567.18 µs    | 129.39 µs   | 129.56 µs  | 1.00×    |
| `Three 50`   | 134 ns    | 286 ns       | 69 ns       | 75 ns      | 0.92×    |
| `Three 1K`   | 3.98 µs   | 6.19 µs      | 1.32 µs     | 1.33 µs    | 1.00×    |
| `Three 100K` | 132.06 µs | 619.98 µs    | 131.82 µs   | 131.85 µs  | 1.00×    |
| `Five 50`    | 68 ns     | 8 ns         | 69 ns       | 8 ns       | 8.62×    |
| `Five 1K`    | 1.31 µs   | 322 ns       | 1.31 µs     | 149 ns     | 8.79×    |
| `Five 100K`  | 130.69 µs | 12.75 µs     | 130.66 µs   | 13.49 µs   | 9.68×    |
| `Eight 50`   | 79 ns     | 9 ns         | 68 ns       | 8 ns       | 8.50×    |
| `Eight 1K`   | 2.35 µs   | 323 ns       | 1.30 µs     | 148 ns     | 8.76×    |
| `Eight 100K` | 129.32 µs | 12.75 µs     | 129.40 µs   | 13.47 µs   | 9.60×    |
| `Kiba 50`    | 67 ns     | 291 ns       | 72 ns       | 73 ns      | 0.99×    |
| `Kiba 1K`    | 1.29 µs   | 6.40 µs      | 1.29 µs     | 1.30 µs    | 1.00×    |
| `Kiba 100K`  | 129.72 µs | 641.41 µs    | 129.35 µs   | 129.37 µs  | 1.00×    |

### Kiba SQL-like prose

| Set / size  | `bc39623` | `b2a77a3` ON | Current OFF | Current ON | OFF / ON |
| ----------- | --------- | ------------ | ----------- | ---------- | -------- |
| `Kiba 50`   | 275 ns    | 404 ns       | 276 ns      | 295 ns     | 0.94×    |
| `Kiba 1K`   | 5.31 µs   | 7.48 µs      | 5.32 µs     | 5.33 µs    | 1.00×    |
| `Kiba 100K` | 530.49 µs | 744.04 µs    | 529.24 µs   | 529.14 µs  | 1.00×    |
