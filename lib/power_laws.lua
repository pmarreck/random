-- Integer-only Pareto and finite Zipf. The caller supplies exact byte-source
-- adapters; preparing an envelope, drawing, and formatting remain separate.
local fx = require("fixed")
local M = {}
local ONE_M, ONE_E = fx.from_int(1)
local MAX_RANKS = 1048576
local GRID_POWER = 48

function M.pareto(shape_m, shape_e, scale_m, scale_e, uniform)
	assert(shape_m > 0 and shape_e >= 0 and shape_e <= 20 and
		scale_m > 0 and scale_e >= -20 and scale_e <= 20,
		"pareto parameters are outside the supported domain")
	local um, ue = uniform()
	if um == 0 then um, ue = ONE_M, -32 end
	if shape_m == ONE_M and shape_e == ONE_E then
		return fx.div(scale_m, scale_e, um, ue)
	end
	local lm, le = fx.neg(fx.ln(um, ue))
	local tm, te = fx.div(lm, le, shape_m, shape_e)
	local fm, fe = fx.exp(tm, te)
	return fx.mul(scale_m, scale_e, fm, fe)
end

function M.zipf_prepare(shape_m, shape_e, n)
	assert(type(n) == "number" and n >= 1 and n <= MAX_RANKS and n == math.floor(n),
		"zipf ranks must be a whole number in [1, 1048576]")
	assert(shape_m > 0 and shape_e >= -3 and
		(shape_e < 1 or (shape_e == 1 and shape_m == ONE_M)),
		"zipf exponent must be in [1/8, 2]")
	local last, edge, starts = 0, 1, {1}
	while edge + edge <= n do
		last, edge = last + 1, edge + edge
		starts[last + 1] = edge
	end

	-- An aligned block [2^b,2^(b+1)-1] has constant envelope (2^b)^-s.
	-- Its total mass is proportional to 2^(b(1-s)). Normalize using the
	-- heaviest block to keep all masses in [2^-20,1], then quantize on a
	-- 48-bit grid. All <=21 positive weights sum below 2^53.
	local slope_m, slope_e = fx.sub(ONE_M, ONE_E, shape_m, shape_e)
	local base = slope_m > 0 and last or 0
	local log_m, log_e = fx.mul(slope_m, slope_e, fx.LN2_M, fx.LN2_E)
	local ends, total = {}, 0
	for b = 0, last do
		local em, ee = fx.mul(log_m, log_e, fx.from_int(b - base))
		local mass_m, mass_e = fx.exp(em, ee)
		total = total + tonumber(fx.to_int_trunc(mass_m, mass_e + GRID_POWER))
		ends[b + 1] = total
	end
	return {n = n, shape_m = shape_m, shape_e = shape_e, starts = starts, ends = ends, total = total}
end

function M.zipf(plan, range, uniform)
	if plan.n == 1 then return 1 end
	while true do
		local ticket = range(0, plan.total - 1)
		local lower, upper = 1, #plan.ends
		while lower < upper do
			local middle = math.floor((lower + upper) / 2)
			if ticket < plan.ends[middle] then upper = middle else lower = middle + 1 end
		end
		local start = plan.starts[lower]
		local rank = start == 1 and 1 or range(start, start + start - 1)
		-- A rank outside N is padding: reject without drawing acceptance bits.
		if rank <= plan.n then
			if rank == start then return rank end
			local rm, re = fx.from_int(rank)
			local sm, se = fx.from_int(start)
			local pm, pe = fx.div(sm, se, rm, re)
			if plan.shape_m ~= ONE_M or plan.shape_e ~= ONE_E then
				pm, pe = fx.pow(pm, pe, plan.shape_m, plan.shape_e)
			end
			local um, ue = uniform()
			if fx.cmp(um, ue, pm, pe) < 0 then return rank end
		end
	end
end

return M
