-- runs on Lua 5.4 and LuaJIT, so: no //, no bit operators, numbers kept below 2^53
local calls = 0
local function fib(n) calls = calls + 1; if n < 2 then return n end return fib(n - 1) + fib(n - 2) end
local n = tonumber(arg[1]) or 30
local r = fib(n)
print(string.format("%d %d", r, calls))
