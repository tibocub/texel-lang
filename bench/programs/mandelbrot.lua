local n = tonumber(arg[1]) or 200
local inside = 0
for py = 0, n - 1 do
  for px = 0, n - 1 do
    local cr = 2.0 * px / n - 1.5
    local ci = 2.0 * py / n - 1.0
    local zr, zi, i = 0.0, 0.0, 0
    while i < 50 and zr * zr + zi * zi <= 4.0 do
      local t = zr * zr - zi * zi + cr
      zi = 2.0 * zr * zi + ci
      zr = t
      i = i + 1
    end
    if i == 50 then inside = inside + 1 end
  end
end
print(string.format("%d", inside))
