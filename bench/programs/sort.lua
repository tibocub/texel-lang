local floor = math.floor
local function quicksort(a, lo, hi)
  local i, j = lo, hi
  local p = a[floor((lo + hi) / 2)]
  while i <= j do
    while a[i] < p do i = i + 1 end
    while a[j] > p do j = j - 1 end
    if i <= j then a[i], a[j] = a[j], a[i]; i = i + 1; j = j - 1 end
  end
  if lo < j then quicksort(a, lo, j) end
  if i < hi then quicksort(a, i, hi) end
end
local n = tonumber(arg[1]) or 1000
local a = {}
local x = 12345
for i = 0, n - 1 do
  x = (x * 48271) % 2147483647
  a[i] = x % 1000000
end
quicksort(a, 0, n - 1)
local sum = 0
for i = 0, n - 1 do sum = sum + a[i] * (i % 10 + 1) end
print(string.format("%d %d %d", sum, a[0], a[n - 1]))
