# Changelog

All notable changes to the Track programming language and toolchain will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- **Generic structs**: `struct Box<T>`, type arguments in types
  (`Box<i64>`, `Box<Box<Str>>`), struct literals with inferred or
  written arguments, generic functions over `Box<T>`, and arity /
  argument-mismatch errors.
- **Constant array sizes and repeat literals.** An array type size is
  any constant expression folded by `const_eval`, so
  `const N = 4 + 4; let a: [i64; N] = ...;` and nested sizes such as
  `[u8; N * 2]` hold, and a size may use hex, xor or a constant declared
  later. It must fold to an integer from 0 to 65536; otherwise E0200
  names the expression (not constant, negative, or too large).
  `[value; n]` is a repeat literal with the same rules for `n` and the
  type `[T; n]`; the value is evaluated once and must be Copy, since a
  linear value cannot be duplicated. A known size feeds the array-length
  fact the backend already uses to drop bounds checks.
- **`break` and `continue`** in `while` and `for` loops (innermost loop,
  no labels). Ownership after a loop joins the normal exit with every
  `break`; a jump may not leave a `with` block or stand inside a value.
  Both are now keywords.
- **Hex, binary and char literals, and `^`.** `0x` and `0b` integers
  take `_` separators, a char literal is its byte value, and `^` is
  exclusive or, also in constants. A literal with a glued tail or a raw
  newline in a char literal is a lexer error.
- **`trackc ir` and a lowered IR** (`ir.trk`,
  [docs/aot.md](docs/aot.md)): groundwork for ahead-of-time compilation.
  The command prints a verified per-function IR; `trackc build` does not
  use it yet, so emitted bytes are unchanged.
- **`trackc check --all-defined`** verifies that every call resolves as
  a native build would, without generating code or writing files. It
  agrees with `build` on all 374 sources.
- **Runtime written in Track** (`compiler/rt/*.trk`): every function of
  `runtime/track_runtime.c` on raw syscalls, no libc.
  `trackc build --rt=track` links it through the C backend. See
  [docs/native.md](docs/native.md).
- **Native backend** (`ngen.trk`, `x64.trk`, `elf.trk`):
  `trackc build --native` writes a static x86-64 Linux ELF with no C
  compiler, assembler or linker; `-g` / `--symbols` adds `.symtab`.
  `scripts/selfhost.sh` rebuilds trackc natively under
  `env -i PATH=/nonexistent` and checks n2 = n3 = n4 and that n4 starts
  no processes. `scripts/native_parity.sh` and `bench/native.sh` compare
  native, C and Rust builds.
- **Inferred lifecycles** (`life.trk`,
  [docs/lifecycles.md](docs/lifecycles.md)): `trackc life` and
  `trackc life --place`; errors E0211-E0214, warnings W0301-W0305 and
  `--deny-warnings`; every allocation is placed on the stack, in a
  caller return slot, freed where its life ends (`heap-autofree`,
  `temp-autofree`, with drop glue and owned Str fields), or left on the
  heap, in both trackc backends.
- **`TRACK_LSP_VERIFY=1`** (`compiler/src/lsp.trk`): the server repeats
  each incremental analysis as a full check and prints
  `LSP_VERIFY_DIFF <uri>` on stderr when the two diagnostics differ. CI
  runs the recorded sessions under it and fails on any such line.
- **`tests/lsp/sweep.sh`**: opens every `.trk` under `tests/` and
  `compiler/src/`, edits each at the end and in the middle under
  `TRACK_LSP_VERIFY=1`, and fails on an `LSP_VERIFY_DIFF` or a session
  that does not publish three times. CI runs it as its own step.
- **`scripts/only_track.sh`**: fails, listing them, on any tracked file
  outside its allowlist — Track code, shell scripts, the PowerShell
  bootstrap, editor plugins, test data, docs and CI. It is CI's first
  job, and `tests/run.sh` runs it before the suite.

### Changed
- **Operator precedence follows Rust.** `&` binds tighter than `^`,
  which binds tighter than `|`; before, `&` and `|` shared one level, so
  `a | b & c` was `(a | b) & c`.
- **`match` must be exhaustive and struct literals complete.** A match
  that misses an enum or union variant or a `bool` value, with no
  unguarded wildcard, is now an error, and a struct literal must name
  every field once.
- **Lexical lenses are enforced.** The target of a `with` block cannot
  be reassigned inside it, bindings made in the block end with it,
  leaving a lens releases only its own lock, and a lens writes only
  through a `let mut` target, a `&T` or a writable lens. A local may now
  shadow the lensed target inside the block.
- **Borrows are joined over every path.** A reference reassigned in one
  branch of an `if` or `match`, or in a loop body, may point at either
  value afterwards: neither can be moved or written while it may. A loop
  body is checked again while a borrow carries into the next iteration,
  and borrows that still change after 8 passes are an error. Bool
  patterns cover only a `bool` value.
- **Faster editing feedback.** `trackc lsp` checks each edit in a fork
  of a process that already holds the parsed imports and re-checks only
  the open file, falling back to a full check when that could change a
  result. Edit to diagnostics: `main.trk` 140 -> 16 ms, `ngen.trk` 110
  -> 30 ms. Each check has a deadline, and helper processes do not
  outlive the server.
- **Faster `trackc check`.** The lexer reads source bytes directly and
  the checker and lifecycle passes take shortcuts: on
  `compiler/src/main.trk` the lexer changes took a check from 407M to
  363M user instructions, and checker and lifecycle fast paths save a
  further 4.7%. Verdicts are unchanged.
- **`yard check` and `yard lint` no longer build a throwaway image**;
  `yard lint` on `tools/yard` went from 207M to 96M user instructions.
- **Faster generated code.** Small structs that do not escape live in
  registers or slots (structs benchmark 600M -> 372M user instructions,
  -38%), additions of constants and constant multiplies fold into
  `lea`/`imul` (array_mix 1201M -> 901M, -25%), simple call arguments
  load straight into their registers (self-compile -2.5%), registers are
  shared by live range (fib -12.3%, sieve -8.0%), and fields of a lensed
  local struct stay in registers inside `with` (a lens-heavy loop 400M
  -> 255M).
- Native accumulator loops (`return x + f(args)`) carry argument
  temporaries the plan frees after the call: each is parked in a slot,
  freed by the back edge that replaces it and at every loop exit, and a
  pass-through keeps it (F3, F3b). Such returns had been left as calls
  after F2.
- Native calls of collection forwarders (`vget`, `vset`, `cx`, ...) are
  emitted as the collection primitive on the call's own arguments; a get
  by a constant index compares with the length directly, and a get whose
  handle is another get computes its index first, with no push and pop
  (R10a).
- **Faster trackc and faster native code.** Builtin names are tag-tested
  on the name id, lifecycle tables cached per program, output files
  written with no per-byte `memset`, discarded analysis walks skipped:
  self-compile runs 5% fewer user instructions. Loop range facts give an
  unsigned constant remainder (loop_arith -23%), two-sided constant
  range checks fold into one unsigned compare, `str_char_at` gets a cold
  out-of-range stub, `str_len` is reused in loops (tokenize -10%,
  strings -6%), a discarded collection set skips its dead result move
  (sieve -11%).

### Fixed
- **Miscompile on main: `match` ignored payload patterns.** Only the
  variant tag was compared, so `Flip(false)` ran the `Flip(true)` arm
  and `N(3)` the `N(0)` arm. A struct built through a type alias also
  carried the alias's tag. A struct pattern on a subject known not to be
  a struct is now E0200.
- **Miscompile on main: negative enum discriminants.** Every negative
  value, and each auto-numbered variant after it, compiled as 0;
  `A = -3, B` now gives -3 and -2.
- **Miscompile on main: evaluation order.** Operands and call arguments
  now evaluate left to right; before, inlining could change a program's
  output. A function naming a top-level `let` is now E0200: on main it
  could read 0 and lose its writes. Constants stay visible everywhere.
- **Editor and command parity.** `trackc lsp` reports the same first
  error as `trackc check` for generic arity and array-size errors. An
  error in an import is no longer hidden after an edit, whether the root
  uses an alias or an export list, has a plain std import
  (`import "std/fs"`), or names a std import before a file import. A `fn`
  or const in the buffer named like the last segment of an import's
  qualified call (`fn dot` against `vec::dot`) no longer takes that call,
  and a name only the buffer has gets its runtime summary, so `exit(s)`
  no longer raises a W0303 that `check` does not. `trackc ir` prints `^`
  and handles a repeat literal used as a statement, and
  `check --all-defined` accepts a call of a variant with a negative
  discriminant.
- A range used as a value (`let r = 0..3;`) is E0200 in trackc; it used
  to compile and segfault on both backends (F3).
- A `return` hidden inside an `if` or `match` expression (a `let` value,
  condition, call argument, operand or field) was missed by the
  lifecycle walkers, so the plan could free a static Str (C abort,
  native memory corruption). One visitor now finds every return (F1).
- Native `return x + f(args)` leaked an argument temporary the C backend
  frees; a union-constructor temporary was registered twice (F2).
- A constant `INT64_MIN / -1` or `% -1` crashed trackc with SIGFPE; it
  is now E0200 in both checkers, like a constant zero divisor, including
  in explicit enum discriminants and through named comparison constants
  and enum variants (F2).
- Stage 0 folds comparisons, `!`, `&&` and `||` in constants, and unit
  variants are constants to later constants. `const ONE = 1 < 2;`
  printed 0 and the variants after it were off by one; trackc already
  folded them.
- Stage 0 dropped the run-time divide trap when a parameter or local
  shadowed a constant of the same name (`fn d(TWO: i64)` called with 0
  died with SIGILL without flushing stdout); the divisor is now checked
  at run time.
- **Miscompiles in the native backend's loop hoists and bounds facts.**
  An assignment inside an expression, a lens body or a `while` condition
  escaped `ng_scan_node`, so the `str_len` and collection hoists kept
  stale values and an array bounds check could be dropped (an
  out-of-bounds read returned a value instead of aborting). A `let`
  inside a `while` condition that shadowed a hoisted name made the hoist
  dereference the outer value and segfault. Goldens cover each case.

### Removed
- **All C code and the C backend.** `compiler/src/cgen.trk`,
  `runtime_c.trk`, `runtime/track_runtime.c`, the C seed
  (`bootstrap/seed/trackc.c`, `trackc.rt.c`), `trackc emit-c`,
  `scripts/native_parity.sh`, `bench/race.sh` and the C/Rust benchmark
  suite in `scratch/` are deleted. `trackc build` and `run` write native
  executables themselves: a static x86-64 Linux ELF by default on Linux,
  and `--target` still cross-builds the other five (README); `--native`
  and `--rt=track` are accepted no-ops. Track bootstraps from
  `bootstrap/seed/trackc`, a committed native seed binary:
  `scripts/bootstrap.sh` runs seed -> stage1 -> stage2 -> stage3 with no
  C compiler and requires stage2 = stage3. `scripts/embed_rt.sh` is now
  `scripts/embed_runtime.sh`. Tests that compared C with native or
  needed cc/ASan are converted to goldens (`tests/cases/native_runs/`)
  or dropped.
- **All Rust code.** The Rust stage 0 compiler, the Rust yard and the
  Rust LSP (`src/`), `Cargo.toml`, `Cargo.lock` and the cargo test
  suites (`tests/*.rs`) are deleted. Track bootstraps from the committed
  native seed with `scripts/bootstrap.sh` (seed -> stage1 -> stage2 =
  stage3) and tests with `tests/run.sh`, `tests/yard/run.sh` and
  `tests/lsp/run.sh`; yard is `tools/yard/*.trk` and the language server
  is `trackc lsp`. `scripts/bootstrap.sh --from-rust` is gone, and
  `bench/` holds `native.sh`, which builds the programs in
  `bench/progs/` natively, checks their output against the goldens and
  reports cycles, wall ms and page faults.
- **The website and the Python test helpers.** `page/`, the TypeScript
  site and its committed `node_modules`, is deleted.
  `tests/tools/macho_check.py` is now `tests/tools/macho_check.trk`,
  `tests/lsp/signals.py` is now `tests/lsp/signals.sh`, and the inline
  Python in `tests/sh/winarm.sh` is now `awk`.
- **Last C and Rust leftovers:** `.cargo/config.toml`,
  `tests/PORTING.md` and `docs/v080a-foundations.md` are deleted (its
  one live fact is in `docs/bootstrap.md`), and docs, scripts and
  comments no longer mention the old toolchain.

## [1.0.0] — 2026-10-30

Track is self-hosting. `trackc`, the compiler in `compiler/`, is written
entirely in Track and reaches a bootstrap fixed point: the Rust-built and
Track-built compilers emit byte-identical C, and the stage 2 and stage 3
executables are byte-identical (`scripts/bootstrap.sh`, gated in CI).

### Added
- **Self-hosted compiler** (`compiler/src/`): lexer, full-grammar parser,
  whole-program module loader, ownership checker, and a portable C99 backend.
  CLI: `trackc build | run | check | emit-c | tokens | --version`. Lexer,
  parser, and checker errors print `error[Exxxx]` diagnostics with a source
  frame. See [docs/bootstrap.md](docs/bootstrap.md).
- **Shared runtime** `runtime/track_runtime.c`: one word-ABI implementation
  linked by both compilers (embedded into `trackc` by
  `scripts/embed_runtime.sh`). New: string builder, whole-file read/write,
  unformatted output, collection pop/truncate, `track_str_bytes`.
- `scripts/bootstrap.sh` (stage 0 → 3 with the fixed-point gate) and
  `tests/selfhost_tests.rs`: fixed point, behavioural parity on every
  example, identical accept/reject verdicts from both checkers, and the
  native suite run under `trackc`.
- `tests/codegen_semantics_tests.rs`: run-and-compare regressions for the
  backend fixes below.

- **Structs and arrays at run time** (both compilers): struct literals,
  `value.field` reads, `p.x = v` / `t.0 = v` / `a[i] = v` updates (root must
  be `let mut` or a lens alias), struct patterns that match by field,
  bounds-checked array indexing, `a[s..e]` / `a[s..]` slices, and
  `array_len`. Previously these parsed but evaluated to `0`. Unknown struct
  fields are compile errors. `examples/structs_arrays.trk` demonstrates them.

### Fixed (Rust bootstrap compiler)
- **Word ABI in the Cranelift backend.** Values mixed I8/I32/I64 and calls to
  functions in other modules were declared with guessed signatures, so a
  `bool` returned across modules could carry garbage in its upper bits and
  C `int` results lost their sign (`file_remove` returning `-1` read as
  `4294967295`). Every value is now a 64-bit word.
- `os_args_count()`/`os_arg()` never saw the program arguments.
- `&&`/`||` were bitwise (`1 && 2` was false) and did not short-circuit.
- `return` inside a `match` arm, directly in a `while` body, or in nested
  `if`s panicked the backend ("block already filled").
- `if`/`match` used as expressions read values from non-dominating blocks.
- Returning a local bound to a tuple literal returned a dangling stack slot.
- String literal patterns compared pointers instead of contents.
- Union payloads were lost (`Value::Int(42)` never matched `Value::Int(x)`);
  payload unions are now `[tag, payload]` cells. Explicit enum
  discriminants (`A = 5`) were ignored, and variant lookup used bare names,
  so two enums sharing a variant name collided.
- Constants compiled to `0` when used from another module, and a constant
  declared after the function using it was reported as undeclared.
- Variables declared inside `if`/`while`/`for`/`match`/`with` blocks leaked
  into the enclosing scope, so shadowing changed the outer variable.
- `let mut x` made every later `x` mutable, in any function. Mutability is now
  lexically scoped; parameters and loop variables are immutable.
- Assigning to an undeclared variable was silently accepted.
- `Vec` (a 16-byte struct return truncated to its data pointer) and `math_*`
  (declared with `double` parameters, called with integers) returned garbage.
- `str_substr`/`str_char_at` scanned the whole string on every call.
- Open-ended slices (`a[2..]`) failed to parse.
- Generic calls inside index expressions and slice bounds were not
  monomorphized.
- Yard reused cached objects after the compiler changed or after an imported
  module's constants changed; the cache key now covers both.
- Yard preserves source-relative paths under `target/objects/`, preventing
  nested modules with the same basename from overwriting each other or the
  runtime object; build failures, check diagnostics, dependency resolution,
  and build-cache serialization use stable ordering.

### Changed
- Version `1.0.0` for `track`, `yard`, `trackc`, and `compiler/Track.toml`.
- `compiler/src/token.trk` and the v0.8.0a subset parser/AST were replaced by
  the full implementation; their tests were rewritten.

## [0.7.0] — 2026-08-23

### Added
- **Self-hosted lexer** (`compiler/src/token.trk` + `compiler/src/lexer.trk`): native `union Token` (50+ variants), `lex_next`/`lex_string`/`lex_number`/`lex_ident`/`skip_ws_and_comments` via `str_char_at`/`str_len`/`str_substr`/`char_is_*`. `compiler/` is a `yard` package (`compiler/Track.toml` → `compiler/target/trackc`), split from monolithic `compiler/lexer.trk` into `token` (types) + `lexer` (scanning) + `main` (demo). `compiler/src/lexer_test.trk` with 10 native tests (`count_tokens` for let/import/fn/if-else/ops/cmp/logic/shift/string+comment).
- **`yard test`**: discovers `src/*_test.trk` + `tests/**/*.trk`, builds each as temp package (links `token`+`lexer`+test `main`), runs and reports. `compiler: yard test` ✓ `All 1 Track test(s) passed`.
- Local `import "lexer"` / `import "token"` fallback in `src/checker/mod.rs:1090` (resolves `src/*.trk`, `compiler/src/*.trk`).

### Fixed
- **Variant constructors used as values were linear**: `is_copy_var` now treats `::` qualified names as copy (`src/checker/mod.rs:78`), fixing `enum`/`union` reuse and `if/else` merge `Spent/Active` for `Color::Red` etc.
- **Missing runtime symbols**: added `str_len`/`str_eq` in `src/lib.rs:462` (were declared in checker but not defined, caused `ld: undefined reference`).
- **Match with early `return` inside arms miscompiled as `block already filled`**: rewrote `token_kind_name` to `out` variable + wildcard `_` patterns.

### Changed
- `src/yard/builder.rs:65` — `yard build` excludes `*_test.trk` / `tests/` from main package link (tests built separately via `yard test`).
- `Cargo.toml` version `0.6.0` → `0.7.0`.

## [0.6.0] — 2026-08-22

### Added
- **Monomorphized generics — generic functions** (`fn name<T, U>(x: T, ys: []U) -> ...`): type parameters parsed as `<T, U>` on `fn` headers, inferred from call-site argument types (with `let`/`param` scope tracking), monomorphized into per-site mangled concrete functions (`identity__Ti32`). Nested generic calls (e.g., `pair(identity(1), identity(2))`) specialize recursively. New pass `src/mono.rs` (template table → substituted instances) runs between parser and checker; codegen templates are skipped and only instances are emitted.
- `docs/generics.md` guide and `examples/generics.trk` demo (`identity`, `pair`, nested calls).
- Generic function header syntax now parsed; non-generic programs unchanged.

### Notes
- Generic structs (`struct Stack<T>`) header-parsing lands in this release; full field/type-argument monomorphization for `Stack<T>` types is tracked as a v0.6.x follow-on.

## [0.5.0] — 2026-08-22

### Added
- **Explicit stack-based error handling** adopted as the official error model: no `Option`/`Result` types, no `?` operator, no hidden control flow, no unwinding. Error codes as copy primitives, `(value, err)` tuple returns via v0.4 destructuring, out-params via `&T`. Documented in `docs/errors.md`; demo in `examples/error_handling.trk`.
- **`abort(msg)` builtin**: print message to stderr and exit with status 134. No unwinding — frames are discarded by design. Exported via `std/sys`.
- **`str_is_int(s)`**: predicate companion for `str_to_int`, distinguishing a genuine `0` from a parse failure.
- **`env_exists(key)`**: predicate companion for `env_get`.

### Fixed
- **Unary `!` miscompiled as bitwise NOT (`bnot`)**: `if (!flag)` with `flag == 1` evaluated `-2` (truthy) and took the wrong branch. Now compiles to a proper logical NOT (`val == 0`).
- **Top-level `const`s silently resolved to 0 at codegen** when referenced from non-main functions. Constants are now collected in a first pass (including arithmetic over other constants) and emitted as immediate values everywhere.
- `track --version` hardcoded the version string; now derived from `CARGO_PKG_VERSION`.

## [0.4.0] — 2026-07-30

### Added
- **First-Class Anonymous Tuples**: Tuple types `(T1, T2)`, literals `(a, b)`, and element indexing notation `tuple.0`, `tuple.1`.
- **Tuple Destructuring**: Support for `let (a, b) = expr;` statements with variable pattern matching.
- **Nested Pattern Matching**: Extended pattern matching support for tuple patterns `(p1, p2)`, multi-binding variant patterns `Variant(p1, p2)`, literal patterns (`0`, `true`), and struct patterns.
- **Match Arm Guards**: Expression guards on match arms (`match x { n if n > 10 => ..., _ => ... }`).
- **Demo Program**: Added `examples/v040_features_demo.trk` demonstrating all v0.4.0 features.

---

## [0.3.0] — 2026-07-27

### Performance & Correctness
- **Self-hosting readiness**: `CodeGen::create_default_isa()` extracted; shared `Arc<dyn TargetIsa>` across all parallel worker threads — eliminates per-file ISA re-initialization.
- **Eliminated redundant allocations**: `sig_params` in codegen borrows signature params (`&`) instead of cloning per function call.
- **Scope map optimization**: `FnDef` and `MacroDef` scope exit now uses `std::mem::take` (zero-allocation pointer swap) instead of cloning 6–7 `HashMap`s per scope.
- **IfElse scope map optimization**: Reduced from 6 `HashMap` clones to 1 clone + `std::mem::replace`/`std::mem::take` for else branch.
- **Eliminated double-pass FnDef signature registration**: `check_program` consolidated to two passes (declarations in pass 1, expression checking in pass 2).
- **LSP document revision counter**: Stale diagnostic results returned by `analyze_document_async` are discarded if a newer edit has arrived — prevents publishing diagnostics for superseded keystrokes.
- **LSP AST caching**: `analyze_source_static` returns the AST alongside diagnostics; completion handler reuses cached AST instead of re-tokenizing/re-parsing the full document.
- **`find_lens_alias` fast-path**: Returns `None` immediately when `lens_aliases` is empty (true for 99%+ of code).
- **`update_borrow_states` fast-path**: Early-return with a linear scan to reset `Locked → Active` when no borrows or lens locks exist.
- **Levenshtein candidate filter**: Skips `levenshtein_distance` for function candidates whose name length differs from the target by more than 2.
- **Provenance sort/dedup guard**: Skipped entirely when provenance vector has 0 or 1 elements.

### Added
- `track lint` command to `yard` CLI (lint without build).
- `yard clean` command (`yard clean` removes `target/` directory).
- New standard library functions: `os_args_count`, `os_arg`, `dir_exists`, `file_copy`, `process_spawn`, `sys_exec`, `sys_set_memory_limit`, `sys_get_memory_used`, `env_get`, `str_starts_with`, `str_ends_with`, `str_contains`.
- `Track.toml` serialization for lock files.
- `track-lsp` binary now ships with the release build.

### Fixed
- Various N+1 and O(N²) bottleneck eliminations across checker, LSP, and build cache (see commit `04c91a3`).
- LSP missing closing brace in completion handler (commit `4a3ddd`).

---

## [0.2.0] — 2026-06-21

### Added
- Struct literal disambiguation inside conditionals.
- CFG state merging for branches (`if`/`else`) and loops (`while`).
- Primitive copy semantics via static type inference.
- Array indexing, address-of (`&`), and pointer arithmetic.
- Uniform Function Call Syntax (UFCS).
- Lexical lens blocks (`with ->` expression blocks).

---

## [0.1.0] — 2026-06-14

### Added
- Lexer using `logos` with token span tracking.
- Recursive descent parser with operator precedence.
- Typed AST.
- Custom Linear Checker for `Active`/`Spent`/`Locked` resource states.
- Compile-time use-after-free and double-free checks.
