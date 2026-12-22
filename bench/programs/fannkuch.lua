-- 1-based tables: perm1[i + 1] is the 0-based perm1[i]
local n = tonumber(arg[1]) or 7
local perm1, perm, count = {}, {}, {}
for i = 1, n do perm1[i] = i - 1; perm[i] = 0; count[i] = 0 end
local max_flips, checksum, perm_count, r, done = 0, 0, 0, n, false
while not done do
  while r ~= 1 do count[r] = r; r = r - 1 end
  for i = 1, n do perm[i] = perm1[i] end
  local flips, k = 0, perm[1]
  while k ~= 0 do
    local i, j = 1, k + 1
    while i < j do perm[i], perm[j] = perm[j], perm[i]; i = i + 1; j = j - 1 end
    flips = flips + 1
    k = perm[1]
  end
  if flips > max_flips then max_flips = flips end
  if perm_count % 2 == 0 then checksum = checksum + flips else checksum = checksum - flips end
  local more = true
  while more and not done do
    if r == n then
      done = true
    else
      local p0 = perm1[1]
      for i = 1, r do perm1[i] = perm1[i + 1] end
      perm1[r + 1] = p0
      count[r + 1] = count[r + 1] - 1
      if count[r + 1] > 0 then more = false else r = r + 1 end
    end
  end
  perm_count = perm_count + 1
end
print(string.format("%d %d", checksum, max_flips))
