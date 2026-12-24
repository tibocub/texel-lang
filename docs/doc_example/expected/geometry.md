# Module `geometry`

*Source: [geometry.texel](geometry.texel)*

Plane shapes and their areas.

Every shape is a variant of [`Shape`](#shape). [`area`](#area) and [`perimeter`](#perimeter) work on any of them, and [`Polygon`](#polygon)
keeps a list of corners. All lengths are in one unit, whatever the caller chooses.

#### Examples

```texel
import geometry
fn main()
  print(geometry.area(geometry.Shape.Circle(r: 1.0)))
# expect: 3.14159
```

## Types

### `enum Shape` {#shape}

A plane shape. Lengths are not checked: a negative radius gives a negative area.

| Variant | |
|---|---|
| `Circle(r: f64)` | A circle of radius r. |
| `Rect(w: f64, h: f64)` | A rectangle of w by h. |

[source](geometry.texel#L19)

### `struct Point` {#point}

A point of the plane.

| Field | |
|---|---|
| `x: f64` | Distance to the right of the origin. |
| `y: f64` | Distance above the origin. |

[source](geometry.texel#L26)

### `class Polygon` {#polygon}

A closed shape made of straight sides, given by its corners in order.

| Field | |
|---|---|
| `corners: array[Point]` | The corners, in order. At least three make a polygon. |

| Method | |
|---|---|
| `fn sides(self): int` | The number of sides, which is the number of corners. |

[source](geometry.texel#L63)

## Functions

### `fn area(s: Shape): f64` {#area}

The area of the shape.

#### Params

- `s`: the shape

#### Returns

The area, in the square of the unit of the lengths.

#### Examples

```texel
print(area(Shape.Rect(w: 2.0, h: 3.0)))
# expect: 6
```

[source](geometry.texel#L45)

### `fn perimeter(s: Shape): f64` {#perimeter}

The length of the outline of the shape.

#### Params

- `s`: the shape

#### See also

[`area`](#area)

[source](geometry.texel#L57)

### `fn parse_shape(text: str): Result[Shape, str]` {#parse_shape}

Reads a shape written as `circle R` or `rect W H`, with whole numbers.

#### Params

- `text`: the text to read

#### Errors

An err with a message when the text is not one of those two forms.

#### Examples

```texel
print(parse_shape("rect 2 3").is_ok())
# expect: true
```

[source](geometry.texel#L86)

### `fn surface(s: Shape): f64` {#surface}

> **Deprecated.** Use [`area`](#area). Removed in the next release.

Old name of [`area`](#area).

[source](geometry.texel#L105)

### `fn cache_dir(): str` {#cache_dir}

*Only on: posix.*

The folder where parsed shapes are cached.

[source](geometry.texel#L110)

## Constants

### `const PI: f64` {#pi}

[source](geometry.texel#L16)
