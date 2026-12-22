local n = tonumber(arg[1]) or 1000
local parts = {}
for i = 0, n - 1 do parts[#parts + 1] = i; parts[#parts + 1] = " " end
local s = table.concat(parts)
local words, digits = 0, 0
local byte = string.byte
for i = 1, #s do
  local c = byte(s, i)
  if c >= 48 and c <= 57 then digits = digits + (c - 48) elseif c == 32 then words = words + 1 end
end
print(string.format("%d %d %d", #s, words, digits))
