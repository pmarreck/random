-- Reference for the versioned consumer constructions. All source errors
-- propagate; no candidate is clamped into the range.
local fixed = require('fixed')
local M = {}
local limit = 9007199254740992
local half_m, half_e = fixed.parse('0.5')

function M.bounded(lo, hi, next_candidate)
	assert(lo >= -limit and hi <= limit and lo <= hi)
	if lo == hi then return lo end
	local lower_m, lower_e = fixed.from_int(lo)
	local upper_m, upper_e = fixed.from_int(hi)
	lower_m, lower_e = fixed.sub(lower_m, lower_e, half_m, half_e)
	upper_m, upper_e = fixed.add(upper_m, upper_e, half_m, half_e)
	for _ = 1, 1024 do
		local m, e = next_candidate()
		local lower = fixed.cmp(m, e, lower_m, lower_e)
		local upper = fixed.cmp(m, e, upper_m, upper_e)
		if (lower > 0 or lower == 0 and lo > 0) and (upper < 0 or upper == 0 and hi < 0) then
			local move = m < 0 and fixed.sub or fixed.add
			return fixed.to_int_trunc(move(m, e, half_m, half_e))
		end
	end
	return nil, 'sampling exhausted'
end

function M.distinct(n, k, draw)
	assert(n >= 0 and n <= limit and k >= 0 and k <= n)
	local values, swaps = {}, {}
	for i = 1, k do
		local last = n - i
		local index = draw(0, last)
		values[i] = swaps[index] or index
		local tail = swaps[last] or last
		swaps[last] = nil
		if index ~= last then swaps[index] = tail end
	end
	return values
end

function M.weighted(weights, draw)
	local total = 0
	for _, weight in ipairs(weights) do
		assert(weight >= 0 and weight <= limit - total)
		total = total + weight
	end
	assert(total > 0)
	local remaining = draw(1, total)
	for index, weight in ipairs(weights) do
		if remaining <= weight then return index - 1 end
		remaining = remaining - weight
	end
	error('source returned an out-of-range selection')
end

return M
