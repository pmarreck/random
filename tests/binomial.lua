-- Frozen source contracts for Bernoulli digits and beta splitting. This does
-- not depend on the CLI or derive its expected counts from the sampler.
local fx = require("fixed")
local binomial = require("binomial")
local function never() error("source must not be read", 0) end
local one = {fx.from_int(1)}
local zero = {fx.from_int(0)}
local half = {fx.parse("0.5")}
assert(binomial.sample(9, zero[1], zero[2], never, never) == 0)
assert(binomial.sample(9, one[1], one[2], never, never) == 9)
assert(binomial.sample(0, half[1], half[2], never, never) == 0)
assert(not pcall(binomial.sample, 1.5, half[1], half[2], never, never))

local calls = 0
assert(binomial.sample(1, half[1], half[2], function()
	calls = calls + 1
	return 2147483648
end, never) == 0)
assert(calls == 1)

-- One past the 32-bit grid: exactly the equal prefix needs a second word.
local pm, pe = fx.add(half[1], half[2], one[1], -33)
calls = 0
assert(binomial.sample(1, pm, pe, function()
	calls = calls + 1
	return calls == 1 and 2147483648 or 2147483647
end, never) == 1)
assert(calls == 2)

-- At n=25, a=b=13. Choosing the exact p pivot leaves no uncertainty
-- in the right subproblem; every scripted draw is accounted for.
local beta_calls = 0
assert(binomial.sample(25, half[1], half[2], never, function(am, ae, bm, be)
	local m, e = fx.from_int(13)
	assert(am == m and bm == m and ae == e and be == e)
	beta_calls = beta_calls + 1
	return half[1], half[2]
end) == 13)
assert(beta_calls == 1)

local view = require("distribution_view")
local bar, count, low, high, bars = view.curve("binomial", {fx.from_int(2)}, half, 64)
assert(count == 3 and bars and low[1] == 0 and fx.to_int_trunc(unpack(high)) == 2)
assert(bar[1] == 32767 and bar[2] == 65535 and bar[3] == 32767)
bar, count, low, high, bars = view.curve("binomial", {fx.from_int(8)}, one, 64)
assert(count == 1 and bars and bar[1] == 65535)
assert(fx.to_int_trunc(unpack(low)) == 8 and fx.to_int_trunc(unpack(high)) == 8)

-- Direct ideal binomial PMF recurrence, not the beta splitter or Bernoulli
-- digit procedure. The non-power-of-two trial count exercises both halves.
local n, p, samples = 259, 0.27, 20000
pm, pe = fx.parse("0.27")
local rng = require("drbg").new(string.rep("\0", 31) .. string.char(42))
local histogram = {}
local function word() return rng:u32() end
local function beta(am, ae, bm, be) return rng:beta(am, ae, bm, be) end
for _ = 1, samples do
	local value = binomial.sample(n, pm, pe, word, beta)
	assert(value >= 0 and value <= n and value == math.floor(value))
	histogram[value] = (histogram[value] or 0) + 1
end
local mass, cdf, observed, worst = (1 - p)^n, 0, 0, 0
for k = 0, n do
	cdf, observed = cdf + mass, observed + (histogram[k] or 0)
	if samples * math.min(cdf, 1 - cdf) >= 20 then
		worst = math.max(worst, math.abs(observed - samples*cdf) / math.sqrt(samples*cdf*(1-cdf)))
	end
	mass = mass * (n - k) * p / ((k + 1) * (1 - p))
end
assert(worst < 6)
print(string.format("Binomial(%d,%g) analytic CDF: n=%d, max |z|=%.3f", n, p, samples, worst))
print("Binomial sampler source contracts passed")
