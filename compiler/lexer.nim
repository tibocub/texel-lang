## Lexer. It makes no INDENT/DEDENT tokens: every token just records whether it
## starts a line and the column of that line's first token. The parser applies the
## offside rule itself, which is what lets a multi-line closure sit inside parentheses.
import std/strutils
import diag

type
  TokKind* = enum tkEof, tkIdent, tkKw, tkInt, tkFloat, tkStr, tkCStr, tkChar, tkOp

  StrPart* = object
    isExpr*: bool
    text*: string      ## decoded literal text, or the raw source of an #{...} hole
    lo*: int           ## absolute byte offset of that text

  Token* = object
    kind*: TokKind
    text*: string
    lo*, hi*: int
    col*: int          ## 1-based column of this token
    indent*: int       ## column of the first token on this token's line
    firstOnLine*: bool
    spaceBefore*: bool ## whitespace (or line start) right before the token
    spaceAfter*: bool
    parts*: seq[StrPart]
    wide*: bool        ## U'x'

const
  keywords* = ["let", "var", "const", "fn", "if", "else", "while", "for", "in", "match",
               "return", "break", "continue", "defer", "do", "unsafe", "comp", "quote", "macro",
               "struct", "class", "interface", "enum", "import", "as", "is", "true", "false", "NULL"]
  ops3 = ["...", "..=", "<<=", ">>=", "+%=", "-%=", "*%=", "+|=", "-|=", "*|="]
  ops2 = ["|>", "=>", "->", "??", "?:", "==", "!=", "<=", ">=", "&&", "||", "<<", ">>",
          "+%", "-%", "*%", "+|", "-|", "*|", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", ".."]
  ops1 = "+-*/%&|^~!<>=?:.,()[]{}@$;"

proc isIdentStart(c: char): bool = c in {'a'..'z', 'A'..'Z', '_'}
proc isIdentChar(c: char): bool = c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

proc utf8(code: int): string =
  if code < 0x80: result = $char(code)
  elif code < 0x800:
    result = $char(0xC0 or (code shr 6)) & $char(0x80 or (code and 0x3F))
  elif code < 0x10000:
    result = $char(0xE0 or (code shr 12)) & $char(0x80 or ((code shr 6) and 0x3F)) &
             $char(0x80 or (code and 0x3F))
  else:
    result = $char(0xF0 or (code shr 18)) & $char(0x80 or ((code shr 12) and 0x3F)) &
             $char(0x80 or ((code shr 6) and 0x3F)) & $char(0x80 or (code and 0x3F))

proc skipString(s: string, i: var int) =
  ## `i` is on an opening quote; move past the matching closing quote,
  ## stepping over escapes and nested #{...} holes.
  inc i
  while i < s.len and s[i] != '"':
    if s[i] == '\\': i += 2
    elif s[i] == '#' and i + 1 < s.len and s[i + 1] == '{':
      i += 2
      var depth = 1
      while i < s.len and depth > 0:
        case s[i]
        of '{': inc depth
        of '}': dec depth
        of '"': skipString(s, i)
        else: discard
        inc i
    else: inc i
  inc i

proc lex*(text: string, base = 0, sub = false): seq[Token] =
  ## Tokenize `text`. Offsets in tokens are `base + position`. With `sub` (an
  ## interpolation hole) no token is "first on line" and newlines are plain space.
  var i = 0
  var lineStart = 0
  var atLineStart = not sub
  var lineIndent = 1
  var first = not sub
  var spaceBefore = true
  var toks: seq[Token]

  proc err(msg: string, lo, hi: int, hint = "") {.noreturn.} =
    raise newErr(msg, base + lo, base + hi, hint)

  proc add(kind: TokKind, s: string, lo, hi: int, parts: seq[StrPart] = @[], wide = false) =
    let col = lo - lineStart + 1
    if first:
      lineIndent = col
    toks.add Token(kind: kind, text: s, lo: base + lo, hi: base + hi, col: col,
                     indent: lineIndent, firstOnLine: first, spaceBefore: spaceBefore,
                     parts: parts, wide: wide)
    first = false
    spaceBefore = false

  proc readEscape(i: var int, quoteLo: int): string =
    ## `i` is on the char after a backslash.
    if i >= text.len: err("unterminated escape", quoteLo, i)
    let c = text[i]
    inc i
    case c
    of 'n': result = "\n"
    of 't': result = "\t"
    of 'r': result = "\r"
    of '0': result = "\0"
    of '\\': result = "\\"
    of '"': result = "\""
    of '\'': result = "'"
    of '#': result = "#"
    of 'x':
      if i + 1 >= text.len or not (text[i] in HexDigits and text[i + 1] in HexDigits):
        err("`\\x` needs two hex digits", i - 2, i)
      result = $char(parseHexInt(text[i .. i + 1]))
      i += 2
    of 'u':
      if i >= text.len or text[i] != '{': err("expected `\\u{...}`", i - 2, i)
      let close = text.find('}', i)
      if close < 0: err("unterminated `\\u{`", i - 2, i)
      result = utf8(parseHexInt(text[i + 1 ..< close]))
      i = close + 1
    else: err("unknown escape `\\" & c & "`", i - 2, i)

  while i < text.len:
    let c = text[i]
    if c == '\n':
      inc i
      lineStart = i
      if not sub:
        atLineStart = true
        first = true
      spaceBefore = true
      continue
    if c in {' ', '\r'}:
      inc i
      spaceBefore = true
      continue
    if c == '\t': err("tabs are not allowed; indent with spaces", i, i + 1)
    if c == '#' and i + 1 < text.len and text[i + 1] == '[':
      # a block comment `#[ ... ]#`; they nest, so a block of code can be commented out whatever it holds
      let cstart = i
      var depth = 0
      while i < text.len:
        if text[i] == '#' and i + 1 < text.len and text[i + 1] == '[':
          inc depth
          i += 2
        elif text[i] == ']' and i + 1 < text.len and text[i + 1] == '#':
          dec depth
          i += 2
          if depth == 0: break
        else:
          if text[i] == '\n':
            lineStart = i + 1
            if not sub:
              atLineStart = true
              first = true
          inc i
      if depth != 0: err("unterminated `#[` comment", cstart, cstart + 2)
      spaceBefore = true
      continue
    if c == '#':
      while i < text.len and text[i] != '\n': inc i
      continue
    let start = i
    # string-like prefixes: c"..." and U'x'
    if c == 'c' and i + 1 < text.len and text[i + 1] == '"':
      inc i
      var s = ""
      inc i
      while i < text.len and text[i] != '"':
        if text[i] == '\n': err("unterminated string", start, i)
        if text[i] == '\\':
          inc i
          s.add readEscape(i, start)
        else:
          s.add text[i]
          inc i
      if i >= text.len: err("unterminated string", start, i)
      inc i
      add tkCStr, s, start, i
    elif c == '"':
      var parts: seq[StrPart]
      var s = ""
      inc i
      while true:
        if i >= text.len or text[i] == '\n': err("unterminated string", start, min(i, text.len))
        if text[i] == '"': break
        if text[i] == '\\':
          inc i
          s.add readEscape(i, start)
        elif text[i] == '#' and i + 1 < text.len and text[i + 1] == '{':
          if s.len > 0: parts.add StrPart(isExpr: false, text: s, lo: base + i - s.len)
          s = ""
          let exprStart = i + 2
          i = exprStart
          var depth = 1
          while i < text.len and depth > 0:
            case text[i]
            of '{': inc depth
            of '}': dec depth
            of '"': skipString(text, i); continue
            of '\n': err("interpolation `#{` is not closed", start, i)
            else: discard
            inc i
          if depth > 0: err("interpolation `#{` is not closed", start, i)
          parts.add StrPart(isExpr: true, text: text[exprStart ..< i - 1], lo: base + exprStart)
        else:
          s.add text[i]
          inc i
      inc i
      if parts.len > 0 and s.len > 0: parts.add StrPart(isExpr: false, text: s, lo: base + i)
      add tkStr, (if parts.len == 0: s else: ""), start, i, parts
    elif c == '\'' or (c == 'U' and i + 1 < text.len and text[i + 1] == '\''):
      let wide = c == 'U'
      if wide: inc i
      inc i
      var s = ""
      if i < text.len and text[i] == '\\':
        inc i
        s = readEscape(i, start)
      else:
        while i < text.len and text[i] != '\'' and text[i] != '\n':
          s.add text[i]
          inc i
      if i >= text.len or text[i] != '\'': err("unterminated character literal", start, i)
      inc i
      if s.len == 0: err("empty character literal", start, i)
      add tkChar, s, start, i, @[], wide
    elif isIdentStart(c):
      while i < text.len and isIdentChar(text[i]): inc i
      let word = text[start ..< i]
      add (if word in keywords: tkKw else: tkIdent), word, start, i
    elif c in Digits:
      var isFloat = false
      if c == '0' and i + 1 < text.len and text[i + 1] in {'x', 'X'}:
        i += 2
        while i < text.len and text[i] in HexDigits: inc i
      elif c == '0' and i + 1 < text.len and text[i + 1] in {'b', 'B'}:
        i += 2
        while i < text.len and text[i] in {'0', '1'}: inc i
      else:
        while i < text.len and text[i] in Digits: inc i
        if i + 1 < text.len and text[i] == '.' and text[i + 1] in Digits:
          isFloat = true
          inc i
          while i < text.len and text[i] in Digits: inc i
        if i < text.len and text[i] in {'e', 'E'} and
           (i + 1 < text.len and (text[i + 1] in Digits or
            (text[i + 1] in {'+', '-'} and i + 2 < text.len and text[i + 2] in Digits))):
          isFloat = true
          i += 2
          while i < text.len and text[i] in Digits: inc i
        if not isFloat and text[start] == '0' and i - start > 1:
          for d in text[start + 1 ..< i]:
            if d > '7': err("invalid octal literal (a leading 0 means octal, as in C)",
                            start, i, "write the number without the leading 0")
      let digitsEnd = i
      while i < text.len and isIdentChar(text[i]): inc i   # suffix: u, ll, ull, f ...
      let suffix = text[digitsEnd ..< i]
      if suffix == "f" or suffix == "F": isFloat = true
      add (if isFloat: tkFloat else: tkInt), text[start ..< i], start, i
    else:
      var matched = ""
      for o in ops3:
        if text.continuesWith(o, i): matched = o
      if matched == "":
        for o in ops2:
          if text.continuesWith(o, i): matched = o; break
      if matched == "" and c in ops1: matched = $c
      if matched == "": err("unexpected character `" & $c & "`", i, i + 1)
      i += matched.len
      add tkOp, matched, start, i
    # whether whitespace follows the token just added
    if toks.len > 0:
      toks[^1].spaceAfter = i >= text.len or text[i] in {' ', '\n', '\r', '\t'}
  discard atLineStart
  toks.add Token(kind: tkEof, lo: base + text.len, hi: base + text.len, col: 1,
                   indent: 1, firstOnLine: true, spaceBefore: true, spaceAfter: true)
  result = toks
