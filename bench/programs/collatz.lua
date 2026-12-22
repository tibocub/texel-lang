local floor = math.floor
local n = tonumber(arg[1]) or 100000
local best, best_steps = 0, 0
local start = 1
while start < n do
  local x, steps = start, 0
  while x ~= 1 do
    if x % 2 == 0 then x = floor(x / 2) else x = 3 * x + 1 end
    steps = steps + 1
  end
  if steps > best_steps then best_steps = steps; best = start end
  start = start + 1
end
print(string.format("%d %d", best, best_steps))
