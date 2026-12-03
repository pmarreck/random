-- Scripted draws isolate the samplers' byte-source decision order.
local ranges = require("fuzz_ranges")
local function no_read() error("source must not be read", 0) end
local function replay(steps)
	local i = 0
	return function(lo, hi)
		i = i + 1
		local step = assert(steps[i], "unexpected source draw")
		assert(lo == step[1] and hi == step[2], "incorrect draw range")
		return step[3]
	end, function() assert(i == #steps, "unused scripted draw") end
end

local edge = ranges.prepare_edge(-3, 10)
assert(table.concat(edge.anchors, ",") == "-3,-2,-1,0,1,2,3,4,5,7,8,9,10")
local draw, done = replay({{0,1,0},{1,13,11},{0,1,1},{-3,10,6}})
assert(ranges.edge(edge, draw) == 8)
assert(ranges.edge(edge, draw) == 6)
done()
assert(ranges.edge(ranges.prepare_edge(-6, -6), no_read) == -6)
assert(not pcall(ranges.prepare_edge, -2^53, 1))
assert(not pcall(ranges.prepare_edge, 10, 9))

assert(ranges.log_uniform(ranges.prepare_log(2^53, 2^53), no_read) == 2^53)
assert(not pcall(ranges.prepare_log, 0, 999))
assert(not pcall(ranges.prepare_log, -1, 999))

-- A narrow interval crossing a power of two must not visit entire blocks.
draw, done = replay({{1023,1025,1025},{1,1025,1024},{1023,1025,1024},{1,1024,1023}})
assert(ranges.log_uniform(ranges.prepare_log(1023, 1025), draw) == 1024)
done()

-- Reject padded cells before adding their offset or drawing an acceptance
-- word. Even the maximum exact size remains reachable without overflow.
draw, done = replay({{0,53,53},{0,2^53-1,1},{0,53,53},{0,2^53-1,0},{1,2^53,2^53}})
assert(ranges.log_uniform(ranges.prepare_log(1, 2^53), draw) == 2^53)
done()

local rng = require("drbg").new(string.rep("\0", 31) .. string.char(42))
local function random(lo, hi) return rng:range(lo, hi) end
local plan = ranges.prepare_log(3, 999)
local n, hist, total = 30000, {}, 0
for k = 3, 999 do total = total + 1/k end
for _ = 1, n do
	local k = ranges.log_uniform(plan, random)
	assert(k >= 3 and k <= 999 and math.floor(k) == k)
	hist[k] = (hist[k] or 0) + 1
end
local cdf, observed, max_z = 0, 0, 0
for k = 3, 998 do
	cdf, observed = cdf + 1/(k*total), observed + (hist[k] or 0)
	if n * math.min(cdf, 1 - cdf) >= 20 then
		max_z = math.max(max_z, math.abs(observed-n*cdf)/math.sqrt(n*cdf*(1-cdf)))
	end
end
assert(max_z < 6)
print(("Log-uniform exact reciprocal CDF sanity: n=%d, max |z|=%.3f"):format(n, max_z))
print("Fuzz range source contracts passed")
