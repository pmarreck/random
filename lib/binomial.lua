-- Fixed-point binomial sampling. Read functions belong to the caller; the
-- same split and suffix are used regardless of seed or entropy backend.
local fx = require("fixed")
local M = {max_trials = 2097152, direct_trials = 24}
local one_m, one_e = fx.from_int(1)

local function bernoulli(pm, pe, word)
	-- Compare the exact dyadic probability to uniform base-2^32 digits.
	-- Only an equal prefix with a nonzero residual requires another word.
	while true do
		local scaled_e = pe + 32
		local integral = tonumber(fx.to_int_trunc(pm, scaled_e))
		local next_word = word()
		if next_word ~= integral then return next_word < integral end
		local im, ie = fx.from_int(integral)
		pm, pe = fx.sub(pm, scaled_e, im, ie)
		if pm == 0 then return false end
	end
end

function M.sample(n, pm, pe, word, beta)
	assert(n >= 0 and n <= M.max_trials and n == math.floor(n), "binomial trial count is outside its domain")
	assert(((pm == 0 and pe == 0) or (pm >= one_m and pe >= -1000000)) and
		fx.cmp(pm, pe, one_m, one_e) <= 0,
		"binomial probability is outside its domain")
	local offset = 0
	while true do
		if n == 0 or pm == 0 then return offset end
		if fx.cmp(pm, pe, one_m, one_e) == 0 then return offset + n end
		if n <= M.direct_trials then
			for _ = 1, n do if bernoulli(pm, pe, word) then offset = offset + 1 end end
			return offset
		end

		-- The a-th of n ideal uniforms has Beta(a,n+1-a) law. Given
		-- that pivot, the remaining relevant points are uniform on one
		-- side of it, leaving a binomial subproblem no more than half as big.
		local a = math.floor(n / 2) + 1
		local b = n + 1 - a
		local am, ae = fx.from_int(a)
		local bm, be = fx.from_int(b)
		local xm, xe = beta(am, ae, bm, be)
		if fx.cmp(pm, pe, xm, xe) < 0 then
			n = a - 1
			pm, pe = fx.div(pm, pe, xm, xe)
		else
			n, offset = b - 1, offset + a
			local rm, re = fx.sub(pm, pe, xm, xe)
			local qm, qe = fx.sub(one_m, one_e, xm, xe)
			pm, pe = fx.div(rm, re, qm, qe)
		end
	end
end

return M
