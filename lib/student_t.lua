-- Student-t from independent standard-normal and unit-rate Gamma draws.
-- The same construction with one degree of freedom is the Cauchy law.
local fx = require("fixed")
local M = {}
local ONE_M = fx.from_int(1)

function M.sample(dm, de, sm, se, lm, le, normal, gamma)
	assert(dm >= ONE_M and de >= 0 and de <= 20 and sm >= ONE_M and se >= -20 and se <= 20 and
		(lm == 0 and le == 0 or (lm >= ONE_M or lm <= -ONE_M) and le >= -1000000 and le <= 20),
		"Student-t parameters are outside the supported domain")
	local zm, ze = normal()
	-- Division by two is exact in the binary exponent. G / (degrees/2)
	-- is chi-square / degrees, and shares no bits with the normal draw.
	local gm, ge = gamma(dm, de - 1)
	assert(gm > 0, "Student-t gamma denominator must be positive")
	local rm, re = fx.div(gm, ge, dm, de - 1)
	local qm, qe = fx.sqrt(rm, re)
	local tm, te = fx.div(zm, ze, qm, qe)
	local vm, ve = fx.mul(sm, se, tm, te)
	return fx.add(lm, le, vm, ve)
end

return M
