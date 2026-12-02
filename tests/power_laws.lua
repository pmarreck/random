-- Focused source-contract checks independent of CLI formatting.
local fixed = require("fixed")
local laws = require("power_laws")
local one, zero = {fixed.from_int(1)}, {fixed.from_int(0)}
local half, three, two = {fixed.parse("0.5")}, {fixed.from_int(3)}, {fixed.from_int(2)}
local function unused() error("must not read the source", 0) end

local draws = 0
local m, e = laws.pareto(two[1], two[2], three[1], three[2], function()
	draws = draws + 1
	return fixed.parse("0.25")
end)
-- For U=1/4, k=2 and scale=3, the ideal answer is 6.
assert(draws == 1 and math.abs(tonumber(fixed.tostring(m, e, 18)) - 6) < 1e-15)
assert(not pcall(laws.pareto, half[1], half[2], one[1], one[2], unused))
assert(not pcall(laws.pareto, two[1], two[2], zero[1], zero[2], unused))

local single = laws.zipf_prepare(one[1], one[2], 1)
assert(laws.zipf(single, unused, unused) == 1)
assert(not pcall(laws.zipf_prepare, one[1], one[2], 0))
assert(not pcall(laws.zipf_prepare, one[1], one[2], 1048577))
assert(not pcall(laws.zipf_prepare, three[1], three[2], 16))

local plan = laws.zipf_prepare(one[1], one[2], 4)
local grid = 281474976710656 -- 2^48
-- Equal bucket mass at s=1. First choose bucket [4,7] and reject its
-- padded rank 7 without spending an acceptance word. Then choose [2,3]
-- twice: reject rank 3 at U=3/4, accept the same rank at U=1/2.
local script = {{0, 3*grid-1, 2*grid}, {4, 7, 7}, {0, 3*grid-1, grid}, {2, 3, 3},
	{0, 3*grid-1, grid}, {2, 3, 3}}
local ticket, flips = 0, 0
local rank = laws.zipf(plan, function(lo, hi)
	ticket = ticket + 1
	local next_call = assert(script[ticket])
	assert(lo == next_call[1] and hi == next_call[2])
	return next_call[3]
end, function()
	flips = flips + 1
	assert(flips <= 2)
	return fixed.parse(flips == 1 and "0.75" or "0.5")
end)
assert(rank == 3 and ticket == #script and flips == 2)

local seed = string.rep(string.char(0), 31) .. string.char(42)
local rng = require("drbg").new(seed)
local shape = {fixed.parse("0.875")}
local wide = laws.zipf_prepare(shape[1], shape[2], 1048576)
for _, pair in ipairs({{225713, 16}, {352, 44}, {157948, 60}, {250, 108}, {70857, 140}}) do
	local v = laws.zipf(wide, function(lo, hi) return rng:range(lo, hi) end,
		function() return rng:uniform() end)
	assert(v == pair[1] and rng:position() == pair[2])
end

-- Direct ideal harmonic CDF, independent of the envelope weights.
local n, count = 59, 50000
local harmonic = {0}
for i = 1, n do harmonic[i + 1] = harmonic[i] + 1/i end
local narrow = laws.zipf_prepare(one[1], one[2], n)
local counts = {}
for _ = 1, count do
	local v = laws.zipf(narrow, function(lo, hi) return rng:range(lo, hi) end,
		function() return rng:uniform() end)
	assert(v >= 1 and v <= n)
	counts[v] = (counts[v] or 0) + 1
end
local running, worst = 0, 0
for i = 1, n - 1 do
	running = running + (counts[i] or 0)
	local p = harmonic[i + 1] / harmonic[n + 1]
	worst = math.max(worst, math.abs(running - count*p)/math.sqrt(count*p*(1-p)))
end
assert(worst < 6, "Zipf harmonic CDF outside the sanity bound")
print(string.format("Zipf(%d,1) analytical CDF: n=%d, max |z|=%.3f", n, count, worst))
print("Power-law source contracts passed")

-- Test the same frozen cursor and no-read fixtures through each installed C
-- adapter. Inputs are owned by LuaJIT and the callback is the LuaJIT DRBG.
local ffi = require("ffi")
for index = 1, #arg, 2 do
	local prefix, library = arg[index], arg[index + 1]
	assert(prefix == "randomz" or prefix == "randomroc" or prefix == "randomb")
	ffi.cdef((([[
		typedef struct { int64_t m; int32_t e; } ABI_fixed;
		typedef struct { ABI_fixed shape; uint32_t ranks, count; int64_t ends[21]; } ABI_zipf_plan;
		typedef int (*ABI_fill)(void *, uint8_t *, size_t);
		int ABI_pareto(ABI_fill, void *, ABI_fixed, ABI_fixed, ABI_fixed *);
		int ABI_zipf_prepare(ABI_fixed, uint32_t, ABI_zipf_plan *);
		int ABI_zipf(ABI_fill, void *, const ABI_zipf_plan *, int64_t *);
	]]):gsub("ABI", prefix)))
	local lib = ffi.load(library)
	local function parameter(text)
		local m, e = fixed.parse(text)
		return ffi.new(prefix .. "_fixed", {m, e})
	end
	local plan = ffi.new(prefix .. "_zipf_plan[1]")
	local numeric = ffi.new(prefix .. "_fixed[1]")
	local integer = ffi.new("int64_t[1]")
	local before, source, calls = 0, require("drbg").new(seed), 0
	local callback = ffi.cast(prefix .. "_fill", function(_, out, length)
		calls = calls + 1
		local bytes = source:bytes(tonumber(length))
		ffi.copy(out, bytes, #bytes)
		return 0
	end)
	assert(lib[prefix .. "_pareto"](callback, nil, parameter("0.5"), parameter("3"), numeric) ~= 0)
	assert(calls == before)
	assert(lib[prefix .. "_pareto"](callback, nil, parameter("1.5"), parameter("3"), numeric) == 0)
	assert(numeric[0].m == 6230935223618359923LL and numeric[0].e == 2 and source:position() == 4)
	assert(lib[prefix .. "_zipf_prepare"](parameter("2.125"), 16, plan) ~= 0)
	assert(lib[prefix .. "_zipf_prepare"](parameter("1"), 1, plan) == 0)
	before = calls
	assert(lib[prefix .. "_zipf"](callback, nil, plan, integer) == 0 and integer[0] == 1)
	assert(calls == before)
	plan[0].count = 22
	assert(lib[prefix .. "_zipf"](callback, nil, plan, integer) ~= 0 and calls == before)
	assert(lib[prefix .. "_zipf_prepare"](parameter("0.875"), 1048576, plan) == 0)
	source = require("drbg").new(seed)
	for _, pair in ipairs({{225713, 16}, {352, 44}, {157948, 60}, {250, 108}, {70857, 140}}) do
		assert(lib[prefix .. "_zipf"](callback, nil, plan, integer) == 0)
		assert(integer[0] == pair[1] and source:position() == pair[2], prefix .. " rank or cursor mismatch")
	end
	callback:free()
	print(prefix .. " installed Pareto/Zipf C ABI contracts passed")
end
