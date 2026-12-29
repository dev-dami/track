# Monomorphized Generics (v0.6.0)

Track uses **compile-time monomorphization**: generic functions are templates that produce specialized concrete functions for each call site. No vtables, no boxing, no runtime cost.

## Defining Generic Functions

```track
fn identity<T>(x: T) -> T {
    return x;
}

fn pair<T, U>(a: T, b: U) -> (T, U) {
    return (a, b);
}
```

`T`, `U` are type parameters. They can appear as `T`, `[]T`, `ptr<T>`, `(T, U)` anywhere a type can.

## How It Works

At the call site the compiler infers `T` from argument types (variables use the type of their `let` binding; literals default to `i32`/`bool`).

```track
let a: i32 = 5;
identity(a)        // T = i32  →  identity__Ti32
let b: i64 = 10;
identity(b)        // T = i64  →  identity__Ti64
pair(1, true)      // T = i32, U = bool  →  pair__Ti32_Ubool
```

Each distinct `(name, concrete types)` pair produces one mangled function (`name__{params}`) emitted as ordinary Cranelift code. Call sites are rewritten to the mangled name before checking and code generation, so the checker sees only concrete bodies.

## Nested Generic Calls

Inferred types flow through generic results:

```track
let z = pair(identity(1), identity(2)); // infers (i32, i32)
```

## Generic Structs

```track
struct Box<T> { val: T }
struct Pair<T, U> { a: T, b: U }

let a: Box<i64> = Box { val: 5 };            // T from the declared type
let b = Box { val: str_concat("a", "b") };   // T = Str
let c = Pair<i64, bool> { a: 1, b: true };   // written out

fn unwrap<T>(b: Box<T>) -> T { return b.val; }
```

`Box<i64>` and `Box<Str>` are different types: passing one for the other is an error.
An instance moves and drops like a hand-written struct with those field types.
Integer types of any width are interchangeable as arguments.

## When Inference Needs Help

If an argument is a bare variable whose type can't be inferred, annotate it:

```track
let x: i64 = 42;
identity(x)   // ok — x's type is known
identity(y)   // error: cannot infer T — annotate y first
```

## Current Limitations (v0.6.0)

- Generic enums, unions and type aliases (`type B<T> = ...`) do not exist.
- A struct declared inside a function takes no type parameters.
- A generic function that owns a `Box<T>` does not free what a `T` field holds (`T` is never dropped inside the template).

## See Also

- `examples/generics.trk` — working demo (`identity`, `pair`, nested calls)
- `src/mono.rs` (deleted with the Rust compiler) — the Rust monomorphization pass; `trackc` emits one C function per template instead (see SPEC.md)
