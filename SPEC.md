# Track Core Language Specification (v1.0)

Track is a low-level systems programming language designed for deterministic memory safety without a garbage collector or complex lifetime annotations.

---

## 1. Value Categories

Every value in Track belongs to one of four value categories:

| Category | Semantics | Copyable? | Movable? | Scope Bound |
| :--- | :--- | :--- | :--- | :--- |
| **Owned Linear** | Unique ownership of heap/stack resource | No | Yes | Dynamic / Move |
| **Lexical Lens** | Exclusive, non-escaping mutable view | No | No | `with` Block |
| **Reference (`&T`)** | Read-only borrow | Yes | Yes | Borrowed Scope |
| **Copy Primitive** | Primitive values (`i32`, `i64`, `bool`) | Yes | Yes | Value |

---

## 2. Ownership State Machine & Transitions

The ownership checker tracks variables using four explicit states:

- **`Active`**: Value is initialized and owned.
- **`Borrowed`**: A read-only reference (`&T`) exists. Track permits active shared borrows per value.
- **`Locked`**: An exclusive lexical lens (`with`) is currently active.
- **`Spent`**: Ownership has been moved or transferred.

### Transition Table

| Operation | Pre-State | Post-State | Validated Constraint |
| :--- | :--- | :--- | :--- |
| **Move Value** (`let y = x;`) | `Active` | `Spent` | `x` cannot be used after move |
| **Create Lens** (`with u -> user`) | `Active` | `Locked` | `u` frozen from moves/borrows |
| **Exit Lens Block** | `Locked` | `Active` | Restores `u` ownership |
| **Shared Borrow** (`let r = &x;`) | `Active` | `Borrowed` | `x` frozen from moves |
| **End Borrow Scope** | `Borrowed` | `Active` | Restores full ownership |

---

## 3. Move Semantics & Spend Points

An **Owned Linear** value has exactly one owner at any point during execution.

### Spend Points
A linear resource is consumed (spent) by:
1. **Move Assignment**: `let y = x;` transfers ownership from `x` to `y`. `x` transitions to state `Spent`.
2. **Function Call Transfer**: Passing an owned value into a function parameter transfers ownership to the callee.
3. **Scope Exit**: Manual frees (`free`, `str_free`, `vec_free`, `file_close`) are rejected, so a resource can never be freed twice or used after a free. The compiler inserts the frees instead: the self-hosted `trackc` infers each allocation's lifecycle and places it on the stack or frees it where its life ends ([docs/lifecycles.md](docs/lifecycles.md)); what it cannot prove dead is reclaimed when the process exits. The Rust bootstrap compiler inserts no frees.

### Struct Ownership & Field Move Policy
Structs in Track are moved as **atomic units**. Moving any field or the struct itself consumes the entire struct instance, preventing use-after-free or partial double-destruction.

---

## 4. Lexical Lenses & Non-Escaping Guarantee

A **Lexical Lens** provides temporary, exclusive mutable access to a target resource via the `with` construct:

```track
let mut u = User { age: 30 };
with u -> user {
    user.set_age(31);
}
```

### Core Research Hypothesis:
> *Can deterministic memory safety be made substantially easier to reason about by restricting mutable access to non-escaping lexical lenses rather than general lifetime-based borrows?*

### Invariants:
1. **Lexical Exclusivity**: While a lens is active, the underlying target resource (`u`) is in state `Locked`. It cannot be moved, borrowed, or accessed.
2. **Non-Escaping Guarantee**: A lens reference (`user`) is valid **only** within the lexical boundaries of the `with` block. It cannot be assigned to an outer variable, returned, or stored in a heap structure.
3. **Zero Lifetime Annotations**: Lens exclusivity is enforced purely by block scope boundaries without lifetime parameter syntax (`'a`).

What the checker enforces: while the lens is active the target cannot be
moved, borrowed, read or assigned. The `with` body is a block: bindings made in
it end with it, borrow states update after each statement, and leaving an inner
lens releases only that lens's target. A lens writes (`user.age = 1`) only if
its target is a `let mut` binding, a reference (`&T`) or a writable lens;
otherwise it is read-only. A lens alias itself is never reassigned (§10).

---

## 5. Control-Flow Merge Rules & Loop Back-Edge Propagation

### Conditional Merge Rule (`if / else`)
At a CFG merge point, a variable must have the identical state across all incoming execution paths:

```track
let v = vec_init(16);
if cond {
    consume(v); // v state -> Spent
} else {
    // v state -> Active
}
// ERROR: Resource 'v' has inconsistent state after if/else (Then: Spent, Else: Active)
```

### Loop Back-Edge Rule (`while`)
The ownership state after a loop is the merge of:

1. the state on the path where the loop is skipped, and
2. the fixed-point state reached through the loop body and back-edge.

A variable is usable after the loop only if the merged state is consistent across all possible iteration counts, including zero iterations. If a variable can be `Active` when the loop is skipped but `Spent` after one or more iterations, the post-loop state is rejected unless the loop body restores the variable on every back-edge path.

A `break` is a second way out of the loop: the state after the loop is the
join of the normal exit and the state at every `break`, so a value moved on a
path that breaks is moved after the loop. A `continue` is a back edge: a
value from outside the loop may not be moved on the way to it.

---

## 6. Structs, Arrays, Anonymous Tuples & Destructuring

- **Structs**: `struct Point { x: i64, y: i64 }` declares a linear record.
  `Point { x: 1, y: 2 }` constructs one (unknown fields are rejected),
  `p.x` reads a field, and `p.x = v` updates it when `p` is `let mut` or a
  lens alias. Struct patterns `Point { x: 0, y }` match by field.
- **Arrays**: `[a, b, c]` creates a linear, fixed-length array. `a[i]` and
  `a[i] = v` are bounds checked at run time (out-of-range access aborts),
  `a[s..e]` and `a[s..]` copy a slice, and `array_len(&a)` gives the length.
- Tuple elements can be updated in place with `t.0 = v`.


Tuples are heterogeneous value containers specified with `(T1, T2, ...)`.

- **Element Access**: Zero-based numerical dot notation (`pair.0`, `pair.1`).
- **Destructuring**: Unpack tuple elements into fresh variables using `let (a, b) = expr;`.
- **Ownership**: Moving a linear component out of a tuple moves the component according to linear ownership rules.

---

## 7. Advanced Pattern Matching & Arm Guards

Pattern matching expressions (`match`) evaluate patterns sequentially against a target value.

- **Arm Guards**: Arms may contain conditional expressions (`pattern if guard => body`).
- **Nested Patterns**: Patterns recursively match tuple structures `(p1, p2)`, union variants `Variant(p1, p2)`, literals (`0`, `true`), and struct fields.

---

## 8. Explicit Error Handling Convention

Track rejects wrapper-based error handling. There are no `Option`/`Result`
types, no `?` operator, no exceptions, and no stack unwinding. Errors are
ordinary stack values passed around explicitly.

1. **Status Codes**: Failing functions return copy-type status values (`i32`, `bool`). `0` = success.
2. **Tuple Returns**: `(T, i32)` pairs a payload with an error code; destructured at the call site via `let (val, err) = ...`.
3. **Out-Params**: `&T` parameters for explicit outputs on hot paths.
4. **Predicates**: Ambiguous sentinels (`str_to_int`, `env_get`) are paired with boolean predicates (`str_is_int`, `env_exists`) that must be checked first.
5. **Fatal Abort**: `abort(msg)` prints to stderr and exits with status 134. Frames are discarded without linear cleanup — abort is not an error channel.
6. **Explicit Propagation**: Every error path is visible in the source; there is no implicit propagation.

---

## 9. Monomorphized Generics

Generic functions are **templates** monomorphized at call sites.

- **Syntax**: `fn name<T, U>(x: T, y: U) -> T { ... }`.
- **Inference**: Type parameters are inferred from argument types (variable bindings, literals). Annotate `let x: i64 = ...` when inference is ambiguous.
- **Monomorphization**: Each distinct instantiation (`identity<i32>`, `identity<i64>`) produces a mangled concrete function (`identity__Ti32`). Call sites are rewritten; only instances are checked and emitted. No boxing, no runtime cost.
- **Self-hosted backend**: because every value is a machine word (§11), `trackc` emits one C function per generic template; it behaves exactly like the per-instance functions the former Rust compiler emitted.
- **Generic structs**: `struct Box<T> { val: T }`, `struct Pair<T, U> { a: T, b: U }`. A type takes all its arguments: `Box<i64>`, `Box<Box<Str>>`; `Box` alone or a wrong count is an error. A literal infers them from its fields (`Box { val: 5 }`) or states them (`Box<i64> { val: 5 }`). Each `Box<X>` is an ordinary struct with `X` for `T`, so moves and drop glue follow `X`: the `Str` in a `Box<Str>` is freed with it. Patterns name the struct without arguments (`Box { val: v }`). Generic functions may take and return `Box<T>`.

---

## 10. Mutability

Bindings are immutable unless declared `let mut` (or bound by a `let mut`
destructuring pattern). Mutability belongs to the binding: a later
`let x = ...` shadows a mutable `x` with an immutable one, and a binding goes
out of scope at the end of its block. Parameters, `for` loop variables, and
lens aliases are immutable. Assigning to an undeclared name is an error.

A top-level `let` binds a local visible only to subsequent top-level
statements. These statements run before the body of `fn main`. Functions,
including `main` and generic functions, cannot access those locals. Pass a
value as an argument or declare a top-level `const`, which is visible in
functions too.

`for x in a..b { ... }` binds `x` to `a`, `a + 1`, ..., `b - 1`.
`for x in arr { ... }` binds `x` to each element of the array (or slice)
`arr` in order; `arr` moves into the loop, so iterate `&arr` to keep using
it. trackc rejects a scalar iterable (count with `for i in 0..n`).

`break` leaves the innermost `while` or `for`; `continue` starts its next
iteration (in a `for`, with the next element). There are no labels and no
`break` with a value. Both must stand as statements of the loop body, or of an
`if` branch or `match` arm that is itself such a statement, not inside a value
(`let x = if c { break; } ..`). Neither may leave a `with` block: a loop
inside a `with` block may jump, a `with` block inside a loop may not be
jumped out of. The values owned by the scopes a jump leaves are freed there.

## 11. Runtime Value Model

Every value is one 64-bit word: integers and booleans directly (comparisons
and `&&`/`||` yield `0` or `1`; `&&`/`||` short-circuit), strings as
NUL-terminated byte pointers, references as the referenced value, tuples as
pointers to word arrays, enums as their discriminant, values of unions
with payload variants as heap cells `[tag, payload...]`, structs as
`[name hash, fields...]`, and arrays as `[length, elements...]`. Arithmetic wraps,
shift amounts are taken modulo 64, `>>` is logical, and `/` or `%` by zero, or of
`INT64_MIN` by `-1` (the one quotient that does not fit), traps: stdout is flushed,
then `SIGFPE` (shell status 136; on Windows exit code `0xC0000094`, STATUS_INTEGER_DIVIDE_BY_ZERO). trackc lowers to static x86-64 Linux executables and links
the runtime written in Track (`compiler/rt/`); see [docs/bootstrap.md](docs/bootstrap.md).

### Operator Precedence

From tightest to loosest. Binary operators on one row are left associative.

| Level | Operators |
|---|---|
| 1 | postfix: `.0`, `.method(..)`, `[..]`, call |
| 2 | unary `-` `!` `*` `&` `&mut` |
| 3 | `*` `/` `%` |
| 4 | `+` `-` |
| 5 | `<<` `>>` |
| 6 | `&` |
| 7 | `^` |
| 8 | `\|` |
| 9 | `==` `!=` `<` `>` `<=` `>=` |
| 10 | `&&` |
| 11 | `\|\|` |
| 12 | `..` (does not chain) |

The bitwise levels follow Rust, C and Go: `1 | 2 & 4` is `1 | (2 & 4)`.
Comparisons are looser than all of them, as in Rust and unlike C, so
`x & 1 == 1` is `(x & 1) == 1`.

### Evaluation order

Operands, indexes, call arguments, and the elements of array, tuple and struct
literals (in the order written) are evaluated left to right. A variable or
field is read at its place in that order, so in
`x - if c { x = 10; 0 } else { 0 }` the left side is the value `x` had before
the `if` ran. `&&` and `||` evaluate the right side only when needed. An
assignment evaluates its right side first, then the target. No optimization,
inlining included, changes this order. One gap: an owned heap local that a
later operand reassigns is not kept (the assignment frees it), so do not rely
on the result of such an expression.

## 12. Diagnostics & Error Reporting

Track compiler diagnostics report span location, root cause, and ownership state transitions:

```
error[TK201]: use of moved/spent variable `v`
  --> examples/move_error.trk:5:13
   |
 2 | let v = vec_init(16);
 3 | let x = v;
   |         - value moved here
 4 |
 5 | vec_push(&mut v, 42);
   |             ^ value used after move
```
