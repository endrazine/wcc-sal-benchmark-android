# WCC SAL Benchmark — Android (Bionic)

<!-- After the first release, add this repo's OWN concept DOI badge:
[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.XXXXXXX.svg)](https://doi.org/10.5281/zenodo.XXXXXXX) -->

Android/AArch64 (**Bionic** libc) reproduction of the [Witchcraft Compiler
Collection](https://github.com/endrazine/wcc) `wsh testfunc()` **SAL (Source
Annotation Language) discovery** experiment: a fault-injection oracle infers
each libc function's pointer-access annotations (`_In_`, `_Out_`, `_Inout_`) by
poisoning arguments, calling the reflected function, catching the resulting
`SIGSEGV`, and classifying the access via the AArch64 exception-syndrome (ESR)
channel.

This is the **Bionic** member of the SAL benchmark family — it closes the C
library axis that the Compile-Farm boxes (glibc, musl, Solaris/SysV, BSD) left
open. Collected on a **Samsung Galaxy S9** against the on-device Bionic C library
(`/apex/com.android.runtime/lib64/bionic/libc.so`). Companion to the
[multi-architecture benchmark](https://github.com/endrazine/wcc-sal-benchmark-multiarch)
(DOI [10.5281/zenodo.25539976](https://doi.org/10.5281/zenodo.25539976)) and the
per-board [aarch64](https://github.com/endrazine/wcc-sal-benchmark-aarch64) /
[riscv64](https://github.com/endrazine/wcc-sal-benchmark-riscv64) /
[mips](https://github.com/endrazine/wcc-sal-benchmark-mips) benchmarks.

## Result

| Device | OS | Arch | libc | Fns | TP / FP / FN | Recall | Precision | Mode |
|--------|----|------|------|-----|--------------|--------|-----------|------|
| Galaxy S9 | Android | aarch64 | bionic | 28/32 | 46 / 1 / 0 | 100% | 98% | 93% (43/46) |

The AArch64 ESR fault channel classifies read vs write on Android exactly as on
the Compile-Farm arm64 boxes: every write function is correctly tagged
`_output_ptr` across the full campaign (`memcpy`/`memset`/`strcpy`/`strncpy`/
`strxfrm` arg 1, `strtod`/`strtol`/`strtoul` arg 2). Recall over the exercised
functions is complete (no false negatives).

## Bionic-specific notes

These are documented so the numbers are read correctly — none is a defect in SAL
discovery:

- **`index`, `rindex`, `bcmp` are not exported by Bionic** (Android dropped the
  BSD-era aliases; `bcmp` routes to `memcmp`). They show as not-exercised and
  fall out of the recall denominator, exactly as absent functions do on the
  Compile-Farm boxes.
- **`memmove` folds onto the `memcpy` implementation** on Bionic
  (`alibimpl == memmove`), so it did not tag under its own name. Conservatively
  scored under the public name only, never credited by inference.
- **`strcat`/`strncat`/`strtok` arg 1 tag `_input_ptr`, not `_Inout_`** — the
  three entries behind the 93% mode figure. Bionic's `strcat`/`strncat` fault on
  the destination *scan* (the read) before the write-back is reached within the
  trial budget, so the oracle captures the read and not the write component. The
  pointer and its read access are correctly discovered; only the Inout
  refinement is partial. (`strtok` arg 1 reads as `In` on most libcs too.)
- **One false positive:** `memcpy` arg 3 (`size_t n`) was dereferenced on a path
  and tagged — the same non-pointer length-argument FP seen across the family.
  This is the entire precision gap (98% = 46/47).

For the oracle internals (fault capture, per-architecture classification
channels, scoring conventions for aliases / IFUNC names / precision / mode), see
[`METHODOLOGY.md` in the multi-architecture benchmark](https://github.com/endrazine/wcc-sal-benchmark-multiarch/blob/main/METHODOLOGY.md).

## Reproducing

```sh
# 1. Deploy the prebuilt wsh + scripts to the device (no build needed):
git clone https://github.com/endrazine/wcc-install-android-bin
cd wcc-install-android-bin && ./deploy.sh           # auto-detects ABI, pushes to /data/local/tmp/wsh-test

# 2. Run the corpus on the device over adb, scored here:
BOARD=galaxy-s9 ./mk_sal_bench_android.sh           # ~1h budget; keep the phone plugged in and cool
python3 aggregate.py                                # scores results/galaxy-s9/ → MATRIX.md + matrix.csv
```

`mk_sal_bench_android.sh` runs each function's `testfunc()` inside wsh on the
device (cwd `/data/local/tmp/wsh-test`, where `learnwitch.log` accumulates),
then pulls the logs into `results/galaxy-s9/` and writes `arch_metadata.json`
(`os=Android`, `libc_type=bionic`). `loadbin` is off by default — the process
Bionic is directly reflected and callable; set `LOADBIN=1` to retry with it if a
run comes back with thin recall.

## Repository layout

```
.
├── mk_sal_bench_android.sh   # adb-driven campaign runner (host side)
├── aggregate.py              # scores results/*/ → MATRIX.md + matrix.csv
├── error_analysis.py         # per-box recall/precision reconciliation
├── expected_sal.tsv          # golden ground-truth SAL per pointer parameter
├── MATRIX.md / matrix.csv    # aggregated results (generated)
└── results/
    └── galaxy-s9/            # arch_metadata.json, learnwitch.log, prototypes.log,
                              # sal_bench_summary.log, stdout_*/stderr_* per function
```

## License

Benchmark data: [CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/).
Harness code (`mk_sal_bench_android.sh`, `aggregate.py`): MIT.
WCC/wsh: [MIT](https://github.com/endrazine/wcc/blob/master/LICENSE).
