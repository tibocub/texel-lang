local function build(d)
  if d == 0 then return {} end
  return {build(d - 1), build(d - 1)}
end
local function check(n, d)
  if d == 0 then return 1 end
  return 1 + check(n[1], d - 1) + check(n[2], d - 1)
end
local max_depth = tonumber(arg[1]) or 10
local total = 0
local d = 4
while d <= max_depth do
  local iters = 2 ^ (max_depth - d + 4)
  for i = 1, iters do total = total + check(build(d), d) end
  d = d + 4
end
local long_lived = build(max_depth)
print(string.format("%d %d", total, check(long_lived, max_depth)))
