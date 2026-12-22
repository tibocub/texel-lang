local floor = math.floor
local n = tonumber(arg[1]) or 1000
local m, distinct = {}, 0
local x = 12345
for i = 1, n do
  x = (x * 48271) % 2147483647
  local k = floor(x / 8) % n
  local v = m[k]
  if v then m[k] = v + 1 else m[k] = 1; distinct = distinct + 1 end
end
local sum = 0
for _, v in pairs(m) do sum = sum + v * v end
print(string.format("%d %d", sum, distinct))
