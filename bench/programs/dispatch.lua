local Sq, Rect, Tri = {}, {}, {}
Sq.__index, Rect.__index, Tri.__index = Sq, Rect, Tri
function Sq.area(self) return self.s * self.s end
function Rect.area(self) return self.w * self.h end
function Tri.area(self) return 0.5 * self.b * self.h end
local sweeps = tonumber(arg[1]) or 10
local shapes = {}
for i = 0, 999 do
  local k = i % 3
  if k == 0 then shapes[#shapes + 1] = setmetatable({s = (i % 10 + 1)}, Sq)
  elseif k == 1 then shapes[#shapes + 1] = setmetatable({w = (i % 7 + 1), h = (i % 5 + 1)}, Rect)
  else shapes[#shapes + 1] = setmetatable({b = (i % 9 + 1), h = (i % 4 + 1)}, Tri) end
end
local total = 0.0
for r = 1, sweeps do
  for i = 1, #shapes do total = total + shapes[i]:area() end
end
print(string.format("%.1f", total))
