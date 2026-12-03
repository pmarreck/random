-- Scriptable integer laws for fuzz inputs. No entropy, I/O, or floating-point
-- transcendentals enter the samplers. Lua numbers here hold exact integers.
local fixed = require("fixed")
local ffi = require("ffi")
local M = {}
local LIMIT = 9007199254740992

local function bounds(lo, hi)
	assert(type(lo) == "number" and type(hi) == "number" and lo == math.floor(lo) and hi == math.floor(hi)
		and lo >= -LIMIT and hi <= LIMIT and lo <= hi and hi - lo < LIMIT,
		"fuzz range must have ordered exact endpoints and at most 2^53 values")
end

function M.prepare_edge(lo, hi)
	bounds(lo, hi)
	local anchors, seen = {}, {}
	local function add(x)
		if x >= lo and x <= hi and not seen[x] then
			seen[x] = true
			anchors[#anchors + 1] = x
		end
	end
	add(lo); add(hi); add(0)
	local power = 1
	for _ = 0, 53 do
		add(power); add(-power)
		add(power - 1); add(-power + 1)
		-- Avoid rounding the first unrepresentable integer back onto an
		-- existing anchor. Neither outward neighbor can be inside bounds.
		if power ~= LIMIT then add(power + 1); add(-power - 1) end
		power = power * 2
	end
	table.sort(anchors)
	return {lo = lo, hi = hi, anchors = anchors}
end

function M.edge(plan, draw)
	if plan.lo == plan.hi then return plan.lo end
	if draw(0, 1) == 0 then
		return plan.anchors[draw(1, #plan.anchors)]
	end
	return draw(plan.lo, plan.hi)
end

function M.prepare_log(lo, hi)
	bounds(lo, hi)
	assert(lo >= 1, "log-uniform sizes must be positive")
	local _, first = fixed.from_int(lo)
	local _, last = fixed.from_int(hi)
	return {lo = lo, hi = hi, first = first, last = last}
end

function M.log_uniform(plan, draw)
	local lo, hi = plan.lo, plan.hi
	if lo == hi then return lo end
	if plan.last - plan.first <= 1 then
		-- A narrow range spanning at most two adjacent dyadic blocks has
		-- lo/hi > 1/4. Uniform proposals within the clipped interval are
		-- efficient even when both blocks are mostly outside that interval.
		while true do
			local value = draw(lo, hi)
			if draw(1, value) <= lo then return value end
		end
	end
	while true do
		local base = 2 ^ draw(plan.first, plan.last)
		local offset = draw(0, base - 1)
		if offset >= lo - base and offset <= hi - base then
			local value = base + offset
			if draw(1, value) <= base then return value end
		end
		-- The uniform block proposal contributes 1/base. Its acceptance
		-- contributes base/value, giving the same 1/value weight everywhere.
		-- At most two padded blocks leave at least one full block.
	end
end

local function grid_offset(index, denominator, span)
	local s = ffi.new('int64_t', span)
	local d = ffi.new('int64_t', denominator)
	return tonumber(index * (s / d) + (index * (s % d) + d / 2) / d)
end

local function scaled_height(numerator, denominator)
	local a, ae = fixed.from_int(numerator)
	local b, be = fixed.from_int(denominator)
	local m, e = fixed.div(a, ae, b, be)
	local high, he = fixed.from_int(65535)
	return tonumber(fixed.to_int_trunc(fixed.mul(m, e, high, he)))
end

function M.curve(plan, is_edge, capacity)
	local span = plan.hi - plan.lo
	local count = math.min(capacity, span + 1)
	if count == 1 then return {65535}, count end
	local heights, d = {}, count - 1
	if is_edge then
		local anchors = #plan.anchors
		local baseline = scaled_height(anchors, ffi.new('int64_t', span + 1) + anchors)
		for i = 1, count do heights[i] = baseline end
		local i = 0
		for _, value in ipairs(plan.anchors) do
			local target = value - plan.lo
			while i + 1 < count do
				local left, right = grid_offset(i, d, span), grid_offset(i + 1, d, span)
				if 2 * (target - left) <= right - left then break end
				i = i + 1
			end
			heights[i + 1] = 65535
		end
	else
		for i = 1, count do heights[i] = scaled_height(plan.lo, plan.lo + grid_offset(i - 1, d, span)) end
	end
	return heights, count
end

return M
