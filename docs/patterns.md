# Pattern Matching

Pattern matching provides exhaustive control flow for enums and unions.

## Basic Syntax

```track
match expression {
    Pattern1 => result1,
    Pattern2 => result2,
    _ => default,
}
```

## Matching Enums

```track
enum Color {
    Red,
    Green,
    Blue,
}

let color = Color::Red;

match color {
    Color::Red => print("red"),
    Color::Green => print("green"),
    Color::Blue => print("blue"),
}
```

## Matching Unions

```track
union Value {
    Int(i32),
    Bool(bool),
}

let val: Value = Value::Int(42);

match val {
    Value::Int(x) => print(x),
    Value::Bool(x) => print(x),
}
```

## Wildcard Pattern

Use `_` to catch unmatched cases:

```track
match color {
    Color::Red => print("red"),
    _ => print("other"),
}
```

## Block Bodies

Use `{}` for multi-statement arms:

```track
match val {
    Value::Int(x) => {
        print("integer:");
        print(x);
    },
    _ => print("other"),
}
```

## Guard Conditions

Add conditions with `if`:

```track
match val {
    Value::Int(x) if (x > 0) => print("positive"),
    Value::Int(x) if (x < 0) => print("negative"),
    Value::Int(x) => print("zero"),
    _ => print("other"),
}
```

A guard runs only when its arm's pattern matches, before the body. If it
spends a resource (passes it by value), that resource is spent on the
paths where the pattern matched, whether the guard holds or not: a later
arm whose pattern may also match (`_`, a binding, the same literal or
variant) must not use it, and as with `if`/`else` the match must leave it
spent on every way out or on none. Arms with a distinct literal or variant
never see the guard's spend.

## Tuple Patterns & Destructuring

Match directly on tuples or destructure in `let` bindings:

```track
// Destructuring Let
let (x, y) = (10, 20);

// Tuple Pattern Matching
let point = (5, 0);
match point {
    (0, 0) => print("origin"),
    (x, 0) => print("on x-axis"),
    (0, y) => print("on y-axis"),
    (x, y) => print("point"),
}
```

## Struct Patterns

Struct patterns match on struct fields. Fields can bind directly by name or
match a nested pattern after `:`:

```track
struct Point {
    x: i32,
    y: i32,
}

let p = Point { x: 0, y: 42 };

match p {
    Point { x: 0, y } => print(y),          // binds y by name
    Point { x, y: 0 } => print(x),
    Point { x, y } => print(x + y),
}
```

## Nested Pattern Matching

Patterns can be nested recursively:

```track
match response {
    Response::Data((val, true)) => print(val),
    Response::Data((_, false)) => print("disabled"),
    Response::Error(code) if code > 500 => print("server error"),
    _ => print("unknown"),
}
```

## Rules

- **Exhaustive**: Compiler errors if a value can reach no unguarded arm: an
  enum or union needs every declared variant with its payloads covered, a bool
  both `true` and `false`, and integers and strings a `_` or binding arm. A
  struct or tuple pattern whose parts all bind or ignore covers its type
- **Complete literals**: A struct literal must name every declared field exactly once
- **No fallthrough**: Each arm is independent
- **No hidden control flow**: Compiles to jump table or branches
- **Linear safety**: Matched union and tuple values are safely bound or moved
