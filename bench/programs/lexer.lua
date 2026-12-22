local byte, rep = string.byte, string.rep
local function is_alpha(c) return (c >= 97 and c <= 122) or (c >= 65 and c <= 90) end
local function is_digit(c) return c >= 48 and c <= 57 end
local n = tonumber(arg[1]) or 100
local snippet = "fn compute_total(items, rate) { let x1 = items[i] * 3.14 + rate; if (x1 >= 100) return x1 - 42; }\n"
local s = rep(snippet, n)
local len = #s
local i = 1
local idents, numbers, puncts, h = 0, 0, 0, 0
while i <= len do
  local c = byte(s, i)
  if c == 32 or c == 9 or c == 10 or c == 13 then
    i = i + 1
  elseif is_alpha(c) or c == 95 then
    while i <= len do
      local d = byte(s, i)
      if is_alpha(d) or is_digit(d) or d == 95 then h = (h * 31 + d) % 1000003; i = i + 1 else break end
    end
    idents = idents + 1
  elseif is_digit(c) then
    while i <= len do
      local d = byte(s, i)
      if is_digit(d) or d == 46 then i = i + 1 else break end
    end
    numbers = numbers + 1
  else
    puncts = puncts + 1
    i = i + 1
  end
end
print(string.format("%d %d %d %d", idents, numbers, puncts, h))
