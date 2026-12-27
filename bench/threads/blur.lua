-- the same blur in LuaJIT with FFI arrays, one thread
local ffi, bit = require("ffi"), require("bit")
local W, H, PASSES = 3840, 2160, 20
local src, dst = ffi.new("uint8_t[?]", W * H), ffi.new("uint8_t[?]", W * H)
for i = 0, W * H - 1 do
  local v = bit.arshift(bit.tobit(tonumber(ffi.cast("uint32_t", ffi.cast("uint64_t", i) * 2654435761ULL))), 8)
  src[i] = bit.band(v, 255); dst[i] = src[i]
end
local t0 = os.clock()
for _ = 1, PASSES do
  for y = 1, H - 2 do
    for i = y * W + 1, y * W + W - 2 do
      local s = src[i-W-1] + src[i-W] + src[i-W+1] + src[i-1] + src[i] + src[i+1] + src[i+W-1] + src[i+W] + src[i+W+1]
      dst[i] = s / 9
    end
  end
  src, dst = dst, src
end
local took = (os.clock() - t0) * 1000
local sum = 0
for i = 0, W * H - 1 do sum = sum + src[i] end
print(string.format("LuaJIT one %d ms sum=%d", took, sum))
