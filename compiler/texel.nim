## texel command line (bootstrap compiler). So far: parsing tools.
import std/[os, strutils]
import ast, diag, parser, printer

proc load(path: string): string =
  try: readFile(path)
  except IOError:
    stderr.writeLine "texel: cannot read " & path
    quit 2

proc parseFile(path: string): tuple[src: string, tree: Node] =
  let src = load(path)
  try: (src, parseModule(src))
  except TexelError as e:
    stderr.writeLine render(path, src, e)
    quit 1

when isMainModule:
  let args = commandLineParams()
  if args.len < 2:
    echo "usage: texel dump|print FILE"
    quit 2
  let (_, tree) = parseFile(args[1])
  case args[0]
  of "dump":
    for s in tree.kids: echo dump(s)
  of "print": stdout.write printNode(tree)   # canonical text; comments are not kept yet
  else:
    echo "unknown command: " & args[0]
    quit 2
