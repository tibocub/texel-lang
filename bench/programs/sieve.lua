local n = tonumber(arg[1]) or 1000000
local flags = {}
for i = 0, n do flags[i] = true end
local count = 0
for i = 2, n do
  if flags[i] then
    count = count + 1
    for j = i * 2, n, i do flags[j] = false end
  end
end
print(string.format("%d", count))
