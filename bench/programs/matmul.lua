local n = tonumber(arg[1]) or 100
local a, b, c = {}, {}, {}
for i = 0, n - 1 do
  for j = 0, n - 1 do
    a[i * n + j] = ((i + j) % 10 + 1) * 0.25
    b[i * n + j] = ((i * 2 + j) % 7 + 1) * 0.5
    c[i * n + j] = 0.0
  end
end
for i = 0, n - 1 do
  for j = 0, n - 1 do
    local s = 0.0
    for k = 0, n - 1 do s = s + a[i * n + k] * b[k * n + j] end
    c[i * n + j] = s
  end
end
local trace = 0.0
for i = 0, n - 1 do trace = trace + c[i * n + i] end
print(string.format("%.3f %.3f", trace, c[n * n - 1]))
