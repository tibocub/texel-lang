# Types as values: what other languages did, and what texel could take

Written before any code, to decide whether texel gets a Zig-like `type` type and compile-time type information. Facts marked **(run)** were checked by
running the language here (Zig 0.16.0, rustc, Go); the rest come from the pages named, and a page that did not say something is listed as not covered.

## What texel has today (tested)

- `fn f[T](x: T)`, `class Box[T]`: a type *parameter*. The checker makes one copy of the function per type (`generic_call`, `instantiate_type`), so the
  interpreter, the JIT and the C backend never see a generic. `sizeof(T)` works inside (`1`, `8`, `24` for `i8`, `f64`, `str`).
- Missing: naming the type yourself (`zero[i32]()` is "not supported yet"), using `T` as an expression (`if T == int`: "unknown name `T`"), keeping a type in a
  variable (`let t = int`), a function that returns a type, any way to ask a type for its fields. `fn f(T: type)` is reserved: "the type `type` is not supported".
- `@` already means a tag or an attribute (`@linux`, `@nogc`), so Zig's `@typeInfo(T)` cannot be spelled that way: it would be a plain function.

## What each language does

**Zig (run).** `type` is an ordinary value that exists only at compile time: `var t: type = i32` is an error ("types are not available at runtime").
`fn zero(comptime T: type) T` takes one; `fn Pair(comptime A: type, comptime B: type) type { return struct { a: A, b: B }; }` returns one, and that is how
every generic container is written. `@typeInfo(T)` returns a tagged value (`.int`, `.float`, `.@"struct" => |s|`) and `inline for (s.fields) |f|` unrolls a
loop over the fields, with `@field(x, f.name)` to read one: a serializer is 15 lines of ordinary code. Errors name the call chain
("referenced by: main: b.zig:7:12"). **Making a type from a description changed:** Zig 0.16 has no `@Type` any more (`invalid builtin function: '@Type'`); a
struct is built with `@Struct(layout, backing, names, types, attrs)` and the other kinds have their own builders. The one-builtin-for-everything design was
replaced, which is a warning about how hard that corner is.

**Nim** (`~/Code/nim-lang`, manual and `lib/`). `typedesc` is "the special type" of type names: `proc new(T: typedesc): ref T`, `int.maxval`, and
`typedesc[SomeInteger]` as a constraint with overloads. Procs taking `typedesc` are implicitly generic. `static[T]` is a *value* known at compile time
(`Matrix[M, N: static int; T]`). `when T is int` picks code at compile time. Fields: the `fields` and `fieldPairs` iterators ("really transforms the `for`
and unrolls the loop. The current implementation also has a bug that affects symbol binding in the loop body", says `lib/system/iterators.nim`), and
macros get types as syntax trees (`getTypeImpl`). Lesson: typedesc is useful; unrolling a loop by rewriting it is where Nim has an admitted bug.

**Odin** (odin-lang.org/docs/overview, read through a subagent; the last part of the page was not read in full). `typeid` is "a unique identifier for an Odin
type" and is comparable; `typeid_of(T)`, `type_of(x)`, `size_of(T)`. A type is passed as `$T: typeid` (`my_new :: proc($T: typeid) -> ^T`), or inferred
(`$T`). **Not shown: a procedure that returns a type**; generic *data* types are written `Table_Slot :: struct($Key, $Value: typeid)`. Compile-time checking
is `where` clauses, `when`, `#assert` and the `intrinsics` (`type_is_integer(T)`, `type_has_field(T, "name")`, `type_field_bit_offset`). `any` is a pointer plus a
`typeid`, and the page says to avoid it except for printing. Run-time type information exists (`type_info_of(id)` gives `^runtime.Type_Info`, `core:reflect`
walks it, `-no-rtti` removes it); field tags such as `json:"username"` are read by `core:encoding/json`. Not covered by the page: how `core:reflect` walks a struct.

**Jai** (only a community primer, secondhand; the author says Jon Blow disagrees with parts of it). `$T` deduces a type from a value
(`sum :: (a: $T, b: T) -> T`); a type table is kept in the program and walked with `for _type_table`; `Any` takes any value; `#run` runs any function at
compile time in a bytecode interpreter. The primer does not show a first-class `Type` value, `type_info(T)`, `#insert` or a serializer, so nothing is
claimed here about them.

**Rust (run, and the nightly docs).** Generics are traits (`fn zero<T: Zero>() -> T`), the type is named with `zero::<i32>()`; `TypeId::of::<T>()`,
`type_name::<T>()` and `size_of::<T>()` work (run), and `dyn Any` downcasts. There is no field reflection in the language: serializers are `#[derive]` proc
macros that read the source. A nightly-only `std::mem::type_info` (tracking issue #146922, every item "Experimental") is being added: `TypeKind`, `FieldId`,
`VariantId`, `Trait`, ... "for a runtime or const-eval processable way". The page does not say how fields are walked or whether a type can be built.

**Go (run).** `func Zero[T Number]() T`, `Zero[int]()` names the type; constraints are interfaces. Types are not values; `reflect.TypeOf(v)` walks fields **at run
time** (`A int`, `B float64`), which costs speed and loses the compile-time checks.

**Mojo** (docs page for `std.reflection.type_info`). It has `reflect[T].name()` and function-name introspection; the page covers no fields, sizes or type
creation, so nothing more is claimed.

## What this means for the three examples

The point is right: reflection at compile time maps to C *because the result is ordinary code*. Whatever the loop over `fields` produces is expanded before the
backends run, as generics are now, so the C is plain structs and functions and the interpreter and the JIT run the same expanded IR. The price is the one
generics already have: one copy per type (code size), and errors that must say which instantiation failed.

1. `generate_documentation(T)`: plain reflection, a loop over fields. (`texelc doc` already does this from the source, outside the language.)
2. `serialize(T: type, value: T): str`: the main use. A loop over the fields with a read of each field by name, a compile-time branch on each field's kind.
3. `bind_to_c(T: type): type`: needs a function that **returns a type** built from fields. It is the hardest piece (see Zig's `@Type` removal) and the only one
   of the three that needs new type creation; the first two need none.

## Design for texel (proposal)

Staged, each stage useful alone, none needing a second evaluator:

1. **`T: type` parameters and `T` as an expression** inside the function. `fn zero(T: type): T`, `zero(i32)`, `zero(f64)`; `T == int` and `sizeof(T)` allowed. It is the
   generic machinery under another spelling, so it adds no evaluator. A compile-time `if` on a type test checks only the branch that is taken (Odin's `when`).
2. **`type_info(T)`** (a plain function, not `@`): a compile-time value with `kind` (an enum), `name`, `size`, `fields` (`name`, `type`, `offset`), `variants`.
   Walked with a compile-time `for` (unrolled by the checker as a first-class construct, not a rewrite of an ordinary loop) and read with `field(x, "name")`.
   Types imported from C headers would have the real libclang offsets.
3. **Functions that return `type`**, last, and only if real code needs it: start with a small closed set (`slice(T)`, `pointer(T)`, `struct_of(fields)`), the way Zig is moving.

Not proposed: run-time type information (Odin's `typeid`/`any`, Go's `reflect`): it costs speed and size, and C has no equivalent. Not proposed: a general compile-time evaluator
(`comptime` blocks running any code): `docs/SURVEY.md` skipped it and stage 1 and 2 do not need it.

## Same name, different code per type (open question, discussed)

`to_json[T](v: T)` suggests a table of functions keyed by type. That is **specialization** (C++ `template<> f<int>`, Rust `impl Trait for i32`, Julia's dispatch,
Odin's explicit `proc{a, b}` groups, Nim's overloading). Two needs hide in it:

1. **Pick the code by the argument types.** Writing the argument's type already does it, so a bracket key is redundant (`to_ascii[int](n: int)`). texel does not overload ordinary
   functions (`docs/DESIGN.md`, "Function overloading: decided against, for now": literals need a tie-break rule, C has one name per function, messages get longer; revisit if
   real programs keep writing `print_int`-style names). std has a little of that today (`to_lower_char` and `to_lower`, `parse_int`), not much.
2. **Name a type that is not in the arguments:** `parse[i32](text)`, `zero[f64]()`, or a marker that is not an argument's type at all (`to_ascii[Utf8](s)` against
   `to_ascii[Latin1](s)`, both taking a `str`). This is the one place the bracket does work that argument types cannot; it is what stage 1 of the proposal builds.

A chain `if T == i32 ... else if T == f64 ...` is *closed*: the function's author lists every type. Specializations (or a compile-time check for a method of the type, as Zig's
convention `@hasDecl(T, "jsonStringify")` does) are *open*: a user adds `to_json[MyType]` without editing the library. If we want open sets, specialization of a generic is cheaper than
free overloading: it reuses the generic's rule for literals (`add(1, 2)` already gives `T = i32`), so there is no new tie-break, and a specialization is an instance of a generic, so
it already gets its own C name. The rule would be exact match on `T` (no partial ordering), declared in the module of the generic or of the type. Not decided; not built.
