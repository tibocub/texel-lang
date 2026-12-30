# Regions: checked, manual memory for texel

Status: **deferred** (2026-12-26): texel stays with counted memory until this approach, and Goose's, have matured. Nothing here is built, and
the rules are not proven. Regions are a third way to hold data, beside counted
values and `unsafe`. The idea and most of the spelling come from Goose (studied from its specification and design notes, and probed with a
compiler built from commit `6a4acbf2`, 2026-12-26). The checking rules are our own and much smaller.

## 1. In one example

```
struct Item
  name: u8[:]          # a view into `text`
  next: Item?          # a link to another item

fn add(items: Item[>..]&, text: u8[>..]&, name: str, head: Item?): Item&
  let copied .= text.append(name)
  return items.push(Item(name: copied, next: head))

fn main()
  var text: u8[>..] = [..4096]          # capacity 4096, released when main ends
  var items: Item[>..] = [..100]
  var head: Item? = NULL
  head .= add(items, text, "sword", head)
  head .= add(items, text, "shield", head)
  while head != NULL
    print(str.from_bytes(head.name))    # `from_bytes`, `append`: placeholder names
    head .= head.next
```

No counts, no collector, no `free`. A push never moves an element, so references stay valid. What the compiler refuses:

```
text.clear()          # error if `items` is used later: it holds views into `text`
return items[0]       # error: `items` is local to this function
registry.push(head)   # error: a counted array cannot keep a region reference
```

## 2. The pieces

| Piece            | Written                   | Notes                                                                        |
|------------------|---------------------------|------------------------------------------------------------------------------|
| region           | `var a: T[>..] = [..cap]` | a local; grows up to `cap`, then aborts; never copied or returned            |
| region parameter | `a: T[>..]&`              | how a function builds results: the caller owns the storage                   |
| reference        | `T&`, `T?`                | points at a region element or a field of one                                 |
| view             | `T[:]`, from `a[i..j]`    | a run of elements                                                            |
| rebind, identity | `r .= x`, `a .== b`       | `=` writes through; it is an error when the right side is itself a reference |
| stack use        | `a.pop()`, `a.clear()`    | allowed where nothing can still see the removed elements (rule 3)            |
| compact link     | `a.index_of(r)`, `a[i]`   | a plain integer: any width, serializable, bounds checked, no checker work    |

References point into regions only. Lending an ordinary local to a function stays `ref p: T` and `var p: T`.

## 3. The rules

A **root** is the region a reference may point into. Every value that holds a reference or view (the value itself, or a struct or enum
containing one) has a set of roots. Nobody writes them.

1. **Outlives.** A value may be bound, stored or returned only where all its roots live at least as long: the same block or an outer one.
   A returned root must come from a parameter.
2. **Links.** For each region the checker records which regions its elements refer to (`items` refers to `items` and `text` above).
   Reading a reference out of a region gives it those roots. `clear` empties the record; `pop` does not.
3. **Shrink.** `pop` or `clear` on `a` is an error if something used later has `a` as a root: a variable, a `for` over it, a `ref` or `var`
   argument, or a region that links to it.
4. **Plain data.** A region element holds numbers, `bool`, enums, structs of these, and references or views. No `class`, `array`, `str`,
   closure or raw pointer.
5. **No way out.** A region reference is never stored in a class, an array, a global or a closure, and never crosses a thread.
6. **Enum payloads.** No reference may point inside one: assigning another variant would change the type under it.
7. **Function values.** A function can be used as a value or an interface method only if it stores no reference, shrinks no region and
   returns none. It may still read through references it is given.

`unsafe` may turn a reference into a `T*`; its lifetime is then yours.

## 4. Checking across functions

Goose re-checks a function for every combination of roots it is called with. We check each function once and keep a **summary**:

| The summary says                                       | The caller then                                                |
|--------------------------------------------------------|----------------------------------------------------------------|
| the result may point into these parameters             | gives the result the roots of those arguments                  |
| what parameter `x` refers to is stored into `y`        | adds it to `y`'s links and applies rule 1                      |
| parameter `p` is shrunk, while these are used after it | checks none of those arguments is rooted in `p`'s, then rule 3 |

A callee cannot know what a region parameter already links to, so "anything reachable from parameter `p`" is one more kind of root, which
the caller replaces with the real regions. Root sets are finite and only grow, so recursive functions are solved by repeating until nothing
changes. Goose's limits on recursion come from its stacks and do not apply: a recursive function may even declare its own region.

The price is precision: a function that returns into `a` or `b` depending on a flag counts as both. Each refusal needs a stable code
(`region-escape`, `region-shrink`, `region-counted`, `region-fn-value`) and names the line holding the reference, so the REPL and editor can
suggest the fix.

This is a pass of its own over the typed program, as `selfhost/nogc.texel` is, not more code inside `check.texel`.

## 5. Storage in ISO C

The checks happen in the compiler and ask nothing of C. A region is a typed array (`Node *data`, length, capacity) from one `malloc`, so no
byte buffer is reinterpreted and no behaviour is undefined. Later, a platform layer (`mmap`, `VirtualAlloc`), as `TX_TLS` is for
thread-local storage, can make `[..cap]` optional: `= []` then means "no set limit". A program written with a capacity keeps working.

## 6. What we leave out, and why

| Goose                                 | Instead                                   | Why                                                                                            |
|---------------------------------------|-------------------------------------------|------------------------------------------------------------------------------------------------|
| variable-size elements, nested growth | nodes linked by references                | its nested-growth note needs recursive types, size walkers and a run-time open-container check |
| relative references `T&<u32 in pool>` | `index_of` and `a[i]`                     | the pool-named form is an index; narrow self-relative links add rules and aborts               |
| grow-shrink `T[>..<]`                 | `pop` on a region, under rule 3           | one region type                                                                                |
| `root struct`                         | several region parameters                 | add it if signatures get long                                                                  |
| `recursive fn`, `return ... from`     | nothing                                   | not needed without data stacks                                                                 |
| stale pool slot reads the new value   | `Pool[T]` with generation-checked handles | a stale handle aborts (`MEMORY_SAFETY.md`, section 3)                                          |

`Pool[T]` is a library type for lifetimes that do not nest, and needs no region rules for its handles. A `T&` taken from a pool and kept
across `free` can still see the slot's next value: a wrong value of the right type, never bad memory.

## 7. Stages

| # | Adds                                                       | Programs it enables         |
|---|------------------------------------------------------------|-----------------------------|
| 1 | regions, references, links within one region; no shrinking | entity lists, trees, graphs |
| 2 | views, links between regions, the summaries for them       | parsers, string tables      |
| 3 | `pop` and `clear`                                          | scratch buffers, stacks     |
| 4 | `Pool[T]` in `std/`                                        | lifetimes that do not nest  |
| 5 | unbounded regions through the platform layer               | inputs of unknown size      |

**Testing comes first.** A rule that is wrong in one case is worse than `unsafe`, because people trust it. Before each rule, write the
programs it must reject, starting from Goose's `test/errors` and `test/lifetimes` (Apache 2.0, keep the notice) and these traps:

- clear a region passed both as a region and, through one of its elements, as a `var` argument;
- clear, inside a callee, a region that another argument links to;
- bind a reference inside a loop to a region declared in the loop body, and use it after;
- hold a reference into an enum payload and assign another variant;
- keep a reference through a function value or an interface method.

Every accepted test also runs under `--safe`. Before stage 1, write a JSON parser and a game entity list by hand in this syntax; if they
read badly, change the design while it is free.

## 8. Choices assumed here

1. Parameters: `ref p: T` and `var p: T` stay; `T&` is for what is stored or returned.
2. `T[:]` (checked at compile time) exists beside `slice[T]` (counted).
3. Lengths are `usize`, as for `array`.
4. A full region aborts; `push` does not return a `Result`.

## 9. Background: what Goose does

No heap, no collector, no `free`. Every dynamic value belongs to a variable and lives on one of a few **data stacks**: large reservations
of address space where growing is a pointer bump and nothing ever moves. Leaving a scope resets the top.

| Idea                              | What it gives                                                                                            | Section  |
|-----------------------------------|----------------------------------------------------------------------------------------------------------|----------|
| One stack per live growable value | a push never moves elements, so a reference taken early stays valid                                      | 1.3      |
| Roots                             | the compiler records which variable each reference points into; no lifetime annotations                  | 9.2      |
| Outlives rule                     | a reference cannot be returned or stored past its root                                                   | 9.1      |
| Shrink rule                       | `pop` and `clear` compile only where nothing live can point into the array                               | 5.1      |
| Grow-shrink arrays                | pop at any time, but references into them may only sit in local variables                                | 5.2      |
| Slot and slice pools              | for lifetimes that do not nest; a stale reference reads another value of the same type, never bad memory | 5.4      |
| Flat inline values                | strings and arrays stored inside their parent, no pointer per element                                    | 3.3, 3.4 |
| Relative references               | links as 1 to 8 byte offsets; a whole structure can be saved or mapped as bytes                          | 3.9      |

Measured with the built compiler:

| Program                                                    | Result                                           |
|------------------------------------------------------------|--------------------------------------------------|
| return a reference to a local                              | rejected                                         |
| store a reference to an inner variable in an outer one     | rejected                                         |
| `clear` while a reference is used later                    | rejected                                         |
| `clear` while another array holds a reference into it      | rejected, and names the line that stored it      |
| `pick(a, b, true)` returns into `a`, then `b.clear()`      | rejected although safe: both arguments are roots |
| free a pool slot, allocate, read through the old reference | accepted, prints the new value                   |
| recursion holding a growable local across the call         | rejected                                         |
| index into an array of strings                             | rejected: variable-size elements are walked      |
| assign a longer string to a stored string field            | rejected: frozen at construction                 |

## 10. Goose's syntax against texel's

Each form was fed to `build/texelc` (2026-12-26).

**Free today (an error now), so it can be taken as it is**

| Form                                                         | Meaning                                                    | Parser work                                            |
|--------------------------------------------------------------|------------------------------------------------------------|--------------------------------------------------------|
| `T[>..]` `T[>..<]` `T[..k]` `T[..]` `T[]` `T[k]` `T[:]`      | the array family (texel has no fixed-array syntax today)   | accept them in the brackets, and repeated: `u8[][>..]` |
| `T&` `T&<u32>` `T&<u32 in pool>`                             | references                                                 | a suffix like `*`, with no space before it             |
| `T?` on a struct or a scalar                                 | optional reference (today: "only classes can be nullable") | none                                                   |
| `r .= x`, `let r .= x`, `a .== b`, `a .!= b`                 | rebind, identity                                           | three operators                                        |
| `a[^1]`, `[v; n]`, `[..cap]`                                 | from the end, fill, empty limited array                    | expression forms                                       |
| `const T&`, `root struct`, `recursive fn`, `return x from f` |                                                            | `root`, `recursive` and `from` stay usable as names    |

**Already taken, so something has to give**

| Goose                           | Texel today                             | Resolution                                                                                                           |
|---------------------------------|-----------------------------------------|----------------------------------------------------------------------------------------------------------------------|
| `T[u8]`: length stored as `u8`  | `Name[u8]` is a generic type's argument | no new syntax: the checker reads it by what `Name` is. A generic type always needs arguments, so there is no overlap |
| `x as T&`                       | `x as u8&3` is `(x as u8) & 3`          | no `&` directly after `as` or `is`                                                                                   |
| `T&=`                           | `&=` is one token                       | split it in a type                                                                                                   |
| `let r = &x` infers a reference | in `unsafe` it is a pointer `T*`        | pointer in `unsafe` unless the declared type is `T&`; reference outside (an error today)                             |
| `X { a: 1 }`                    | `X(a: 1)`; `{` opens a block            | keep texel's: `if a == X {` would be ambiguous                                                                       |
| `fn f<T>()`                     | `fn f[T]()`                             | keep texel's                                                                                                         |
| `-> T`                          | `: T`                                   | keep texel's                                                                                                         |
| `null`, `as!`, `//`             | `NULL`, `as%`, `#`                      | keep texel's                                                                                                         |

Braces and `;` need no change: both already work. `copy(x)` can be a built-in, as `box` is.

**Same characters, different behaviour.** These matter more than the parser.

- `r = v` writes through a reference in Goose. A texel class variable or pointer is re-pointed by `=`. So `h = h.next` would quietly copy a
  node over another. Proposed: when the right side is itself a reference, `=` is an error, and the programmer writes `.=` (re-point) or
  `copy(...)` (write through). This is stricter than Goose.
- `T?` means a nullable counted object for a class and a borrowed reference for anything else. `age: int?` does not hold an optional number.
  `Option[int]` still does.
- `==` on references compares what they point at; on class values it compares identity, as now.

