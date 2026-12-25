" Vim syntax for texel. Copy editors/vim/* into ~/.vim (or ~/.config/nvim).
if exists("b:current_syntax") | finish | endif
syn keyword texelKeyword let var const fn struct class interface enum macro import as is unsafe comp quote async gen
syn keyword texelControl if else elif while for in match return break continue defer yield await do
syn keyword texelConst true false NULL none
syn keyword texelType int int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t size_t bool double float void str char rune array weak own ref Option Result Map Set fnptr
syn match texelTypeName "\<[A-Z][A-Za-z0-9_]*\>"
syn match texelCall "\<[a-z_][A-Za-z0-9_]*\ze("
syn match texelAttr "@[A-Za-z_][A-Za-z0-9_]*"
syn match texelNumber "\<\(0[xX][0-9A-Fa-f_]\+\|0[bB][01_]\+\|[0-9][0-9_]*\(\.[0-9][0-9_]*\)\?\([eE][+-]\?[0-9]\+\)\?\)\(u\|u\?\(8\|16\|32\|64\)\|i\(8\|16\|32\|64\)\|f\(32\|64\)\)\?\>"
syn match texelChar "U\?'\(\\.\|[^'\\]\)'"
syn match texelOp "??\|?:\||>\|\.\.\.\?\|=>\|[-+*]%\|[-+*]|\|<<\|>>\|<=\|>=\|==\|!=\|&&\|||"
syn region texelInterp matchgroup=texelDelim start="#{" end="}" contained contains=TOP
syn region texelString start=+c\?"+ skip=+\\"+ end=+"+ contains=texelEscape,texelInterp
syn match texelEscape "\\\(x\x\x\|u\x\x\x\x\|.\)" contained
syn region texelBlockComment start="#\[" end="\]#" contains=texelBlockComment
syn match texelComment "#\(\[\)\@!.*$"
hi def link texelKeyword Keyword
hi def link texelControl Conditional
hi def link texelConst Constant
hi def link texelType Type
hi def link texelTypeName Type
hi def link texelCall Function
hi def link texelAttr PreProc
hi def link texelNumber Number
hi def link texelChar Character
hi def link texelOp Operator
hi def link texelString String
hi def link texelEscape SpecialChar
hi def link texelDelim Delimiter
hi def link texelComment Comment
hi def link texelBlockComment Comment
let b:current_syntax = "texel"
