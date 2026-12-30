# AOT pipeline

`trackc` compiles ahead of time to static executables. This page records the
pipeline as it is, the one it is moving to, and how each step lands.

## Today

| Stage | File | Output |
|---|---|---|
| Lex | `lexer.trk` | token records |
| Parse | `parser.trk`, `loader.trk` | AST node pool (`ast.trk`), one list of items per program |
| Symbols | `symbols.trk` | per-name facts: functions, constants, types, variants |
| Check | `checker.trk` | ownership and type verdicts |
| Life | `life.trk` (`life_program`) | per-function lifecycle summaries, hard errors |
| Runtime | `runtime_trk.trk` | `compiler/rt/*.trk` parsed into the same pool, after checking |
| Placement | `life.trk` (`life_place_program`) | per allocation site: stack, ret slot, heap, autofree, temporary |
| Codegen | `ngen.trk` | x86-64 bytes straight from the AST, two passes per function |
| AArch64 | `ngen_a64.trk` | A64 bytes, lifted from the x86-64 bytes |
| Writers | `elf.trk`, `pe.trk`, `macho.trk` | the executable |

`ngen.trk` walks the AST many times: ranges, inlining, hoisting, stack bars,
register choice. Each walker must re-derive scoping and evaluation order, and
four miscompiles came from shadowed names and nested assignments.

## Target

lex, parse, check, life, placement, **lower to IR, verify, passes (`-O`),
emit**, writers.

The AST stays the front end's form. Everything after placement reads the IR.
`ngen.trk` keeps emitting from the AST until the IR emitter matches it.

## The IR (`ir.trk`)

One function at a time, in flat word vectors.

| Part | Shape |
|---|---|
| Instruction | 5 words: op, dst, a, b, c. dst is -1 when nothing is defined |
| Argument pool | call arguments and cell words, referenced as (offset, count) |
| Block | (start, end) instruction range; ends in exactly one terminator |
| Register | `v0`, `v1`, ...; parameters first; unlimited |

Every parameter, `let`, pattern binding and temporary gets its own register,
so there is no shadowing. The IR is not SSA: assignment writes the local's
register again, and a loop counter is updated in place. A `with` lens is the
target's register under a second name.

Operands are read left to right, each into its own register. A binary operator
or index whose left side is a plain local is not simply read after the right
side: when the right side can assign a local, the earlier value is copied
first (`ir_operands`, `ir.trk:252-267`), so with `x = 1`,
`x - if true { x = 10; 0 } else { 0 }` subtracts from 1 and leaves `x` at 10.
The emitter keeps the same protection (`ng_clobbers`, `ng_gen2`;
`ngen.trk:4607-4724`). An assignment's value is computed and kept before its
target (`ng_assign_place`), and call arguments and literal elements are taken
left to right.

One case is read late instead, and separately: an owned heap local, whose cell
the assignment frees, so a copy of it would point at freed memory. It is read
after the right side in both pipelines (`ir_is_auto` in `ir.trk`,
`ng_auto_entry` in `ngen.trk`), so the copy above never applies to it.

| Op | Meaning |
|---|---|
| `const`, `str`, `copy` | literals and moves |
| `add` ... `shr`, `neg`, `not`, `deref` | `&&`, `\|\|` and `!` in conditions become branches |
| `field`, `setfield` | by field name; the emitter picks the offset or tag dispatch |
| `index`, `setindex` | bounds-checked array element |
| `load`, `store` | fixed word offset: tuple element, tag, payload |
| `alloc` | the cell's words (tag or length first) and its placement |
| `call` | by name: user, runtime, builtin or extern |
| `free` | `cell`, `deep`, `str`, `vec`, `collection`, `builder` |
| `jmp`, `br`, `ret` | terminators |

`ir_verify` checks that each block ends in one terminator, that every edge
names a real block, and that every register is defined before use on every
path from the entry. Unreachable blocks pass the last check vacuously.

`trackc ir <file.trk>` lowers every function, runtime included, verifies all
of them and prints the user's own, one instruction per line. Output is
deterministic. A verify failure goes to stderr and exits 1.

## What the IR does not carry yet

| Missing | Why it matters | Needed by |
|---|---|---|
| Value types | field offsets depend on them | emitter |
| Lens extents | exclusivity lets a field live in a register | SROA |
| `ngen`'s stack refusals | a `stack` site handed to a tail call must be heap (`ng_stack_bars`) | emitter |
| Tail calls, ret-slot entry points | calling convention, not semantics | emitter |
| Source positions | diagnostics and symbol tables | emitter |
| Free of drop-glue children and `Str` fields | `deep` names the walk, not its steps | emitter |

## Passes, in priority order

| # | Pass | Level | Replaces in `ngen` |
|---|---|---|---|
| 1 | Copy propagation and dead code | O1 | peephole operand forms |
| 2 | Constant folding and value ranges (bounds-check removal) | O1 | `ng_fold`, `ng_range`, `ng_ml_*` |
| 3 | Inlining | O2 | `ng_inline_*` |
| 4 | Loop-invariant code motion | O2 | string-length and handle hoists |
| 5 | Scalar replacement of local cells, lens registers | O2 | none |
| 6 | Register allocation by live range | O2 | two-pass use counting |

## Landing order

The rule for each step: `stage2` = `stage3`, the selfhost chain is fixed, and
`build` output is byte-identical unless the step says it changes codegen.

| Step | Change | Check |
|---|---|---|
| A1 (done) | IR, verifier, `trackc ir` | every compiler function verifies; `build` bytes unchanged |
| A2 | `-O0`/`-O1`/`-O2` flags and a pass mask; default equals today | default output byte-identical |
| A3 | Passes 1 and 2 on the IR, shown by `trackc ir -O1` | verify after every pass; `build` bytes unchanged |
| A4 | IR emitter for x86-64 behind `--ir`, unsupported functions fall back to `ngen` per function | every test golden with and without `--ir`; a fixed point built with `--ir` |
| A5 | IR emitter covers all functions and matches `ngen` speed; make it the default | bench rows no worse; reseed |
| A6 | Passes 3 to 6 | one pass per change, each measured |
| A7 | A64 emitter from the IR; drop the byte lifter | `tests/sh/arm64.sh` |

`build` runs the verifier only when a pass is under test, so compile time does
not pay for it by default.
