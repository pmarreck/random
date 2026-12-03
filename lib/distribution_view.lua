-- Runtime distribution-curve rasterizer for `random --view`.
--
-- Curve math uses the same integer-only soft-float kernel as the samplers.
-- The Zig core independently implements this contract for the C CLI; exact
-- CLI differential tests make either implementation an oracle for the other.

local fx = require("fixed")

local M = {}

local WIDTH, HEIGHT = 336, 144
local LEFT, RIGHT, TOP, BOTTOM = 18, WIDTH - 9, 8, HEIGHT - 18
local BRAILLE_WIDTH, BRAILLE_HEIGHT = 96, 32
local MAX_HEIGHT = 65535

M.width, M.height = WIDTH, HEIGHT

local function fixed(value)
	local m, e = fx.from_int(value)
	return { m, e }
end

local ZERO, ONE, TWO = fixed(0), fixed(1), fixed(2)
local FOUR, SIX, EIGHT = fixed(4), fixed(6), fixed(8)
local THIRTEEN, TWENTY, NEGATIVE_SIXTY_FOUR =
	fixed(13), fixed(20), fixed(-64)
local MAX_HEIGHT_FIXED = fixed(MAX_HEIGHT)

local function mul(left, right)
	local m, e = fx.mul(left[1], left[2], right[1], right[2])
	return { m, e }
end

local function div(left, right)
	local m, e = fx.div(left[1], left[2], right[1], right[2])
	return { m, e }
end

local function add(left, right)
	local m, e = fx.add(left[1], left[2], right[1], right[2])
	return { m, e }
end

local function sub(left, right)
	local m, e = fx.sub(left[1], left[2], right[1], right[2])
	return { m, e }
end

local function neg(value)
	local m, e = fx.neg(value[1], value[2])
	return { m, e }
end

local function exp(value)
	local m, e = fx.exp(value[1], value[2])
	return { m, e }
end

local function ln(value)
	local m, e = fx.ln(value[1], value[2])
	return { m, e }
end

local function sqrt(value)
	local m, e = fx.sqrt(value[1], value[2])
	return { m, e }
end

local function cmp(left, right)
	return fx.cmp(left[1], left[2], right[1], right[2])
end

local function fraction(index, denominator)
	return div(fixed(index), fixed(denominator))
end

local function height(relative)
	if relative[1] <= 0 then return 0 end
	if cmp(relative, ONE) >= 0 then return MAX_HEIGHT end
	local value = fx.to_int_trunc(unpack(mul(relative, MAX_HEIGHT_FIXED)))
	if value <= 0 then return 0 end
	if value >= MAX_HEIGHT then return MAX_HEIGHT end
	return value
end

local function relative(score, maximum)
	local difference = sub(score, maximum)
	if difference[1] >= 0 then return ONE end
	if cmp(difference, NEGATIVE_SIXTY_FOUR) < 0 then return ZERO end
	return exp(difference)
end

local function normal_curve(mean, stddev, capacity)
	local heights = {}
	local spread = mul(FOUR, stddev)
	for i = 0, capacity - 1 do
		local z = sub(mul(EIGHT, fraction(i, capacity - 1)), FOUR)
		local score = neg(div(mul(z, z), TWO))
		heights[i + 1] = height(exp(score))
	end
	return heights, capacity, sub(mean, spread), add(mean, spread), false
end

local function exponential_curve(rate, capacity)
	local heights = {}
	for i = 0, capacity - 1 do
		local score = neg(mul(SIX, fraction(i, capacity - 1)))
		heights[i + 1] = height(exp(score))
	end
	return heights, capacity, ZERO, div(SIX, rate), false
end

local function poisson_curve(lambda, capacity)
	local mode = fx.to_int_trunc(lambda[1], lambda[2])
	local radius = fx.to_int_trunc(unpack(mul(SIX, sqrt(lambda)))) + 1
	local minimum = math.max(0, mode - radius)
	local maximum = mode + radius
	local integer_count = maximum - minimum + 1
	local count = math.min(integer_count, capacity)
	local probability = ONE
	local current = mode
	while current > minimum do
		probability = mul(probability, div(fixed(current), lambda))
		current = current - 1
	end
	local heights = {}
	local x_span = maximum - minimum
	local denominator = count - 1
	for i = 0, count - 1 do
		local target = minimum + math.floor((i * x_span + math.floor(denominator / 2)) /
			denominator)
		while current < target do
			current = current + 1
			probability = mul(probability, div(lambda, fixed(current)))
		end
		heights[i + 1] = height(probability)
	end
	return heights, count, fixed(minimum), fixed(maximum), integer_count <= capacity
end

local function geometric_curve(p, capacity)
	require("geometric").prepare(unpack(p))
	local maximum = div(SIX, p)
	local certain = cmp(p, ONE) == 0
	local log_survival
	if certain then log_survival = ZERO
	elseif p[2] < -4 then
		-- log(1-p) loses relative accuracy when 1-p nearly rounds to one.
		-- Eight terms avoid cancellation. For p<1/16 and x<=6/p, the
		-- omitted exponent is <6*p^8/(9*(1-p)) <1.66e-10.
		local power, sum = p, p
		for n = 2, 8 do power = mul(power, p); sum = add(sum, div(power, fixed(n))) end
		log_survival = neg(sum)
	else log_survival = ln(sub(ONE, p)) end
	local heights = {}
	for i = 0, capacity - 1 do
		local x = mul(maximum, fraction(i, capacity - 1))
		local k = x
		if x[2] < 0 then k = ZERO
		elseif x[2] < 62 then
			local divisor = 1LL
			for _ = 1, 62 - x[2] do divisor = divisor * 2LL end
			k = fixed(x[1] / divisor)
		end
		heights[i + 1] = certain and (k[1] == 0 and MAX_HEIGHT or 0) or
			height(exp(mul(log_survival, k)))
	end
	return heights, capacity, ZERO, maximum, false
end

local function log_normal_score(sigma_squared, x_max_scaled, index, denominator)
	local x = mul(x_max_scaled, fraction(index, denominator))
	local shifted = add(ln(x), sigma_squared)
	return neg(div(mul(shifted, shifted), mul(TWO, sigma_squared)))
end

local function log_normal_curve(mean, stddev, capacity)
	local span = div(mul(stddev, THIRTEEN), EIGHT)
	if cmp(span, TWENTY) > 0 then span = TWENTY end
	local x_max_scaled = exp(span)
	local sigma_squared = mul(stddev, stddev)
	local maximum = log_normal_score(sigma_squared, x_max_scaled, 1, capacity - 1)
	for i = 2, capacity - 1 do
		local score = log_normal_score(sigma_squared, x_max_scaled, i, capacity - 1)
		if cmp(score, maximum) > 0 then maximum = score end
	end
	local heights = { 0 }
	for i = 1, capacity - 1 do
		heights[i + 1] = height(relative(
			log_normal_score(sigma_squared, x_max_scaled, i, capacity - 1), maximum))
	end
	return heights, capacity, ZERO, exp(add(mean, span)), false
end

local function beta_score(alpha_minus_one, beta_minus_one, index, count)
	local x = div(fixed(index * 2 + 1), fixed(count * 2))
	local one_minus_x = sub(ONE, x)
	return add(mul(alpha_minus_one, ln(x)), mul(beta_minus_one, ln(one_minus_x)))
end

local function beta_curve(alpha, beta_parameter, capacity)
	local alpha_minus_one = sub(alpha, ONE)
	local beta_minus_one = sub(beta_parameter, ONE)
	local maximum = beta_score(alpha_minus_one, beta_minus_one, 0, capacity)
	for i = 1, capacity - 1 do
		local score = beta_score(alpha_minus_one, beta_minus_one, i, capacity)
		if cmp(score, maximum) > 0 then maximum = score end
	end
	local heights = {}
	for i = 0, capacity - 1 do
		heights[i + 1] = height(relative(
			beta_score(alpha_minus_one, beta_minus_one, i, capacity), maximum))
	end
	return heights, capacity, ZERO, ONE, false
end

local function gamma_curve(shape, rate, capacity)
	assert(shape[1] > 0 and rate[1] > 0 and shape[2] >= -20 and shape[2] <= 20 and
		rate[2] >= -20 and rate[2] <= 20, "gamma parameters are outside the supported domain")
	local spread = mul(SIX, sqrt(shape))
	local minimum = sub(shape, spread)
	if minimum[1] < 0 then minimum = ZERO end
	local maximum = add(shape, spread)
	local span = sub(maximum, minimum)
	local power = sub(shape, ONE)
	local scores, peak = {}, nil
	for i = 0, capacity - 1 do
		local t = add(minimum, mul(span, fraction(2 * i + 1, 2 * capacity)))
		local score = sub(mul(power, ln(t)), t)
		scores[i + 1] = score
		if not peak or cmp(score, peak) > 0 then peak = score end
	end
	local heights = {}
	for i = 1, capacity do heights[i] = height(relative(scores[i], peak)) end
	return heights, capacity, div(minimum, rate), div(maximum, rate), false
end

local function weibull_curve(shape, scale, capacity)
	assert(shape[1] > 0 and scale[1] > 0 and shape[2] >= -3 and shape[2] <= 20 and
		scale[2] >= -20 and scale[2] <= 20, "weibull parameters are outside the supported domain")
	local minimum, maximum = ZERO, FOUR
	if cmp(shape, ONE) >= 0 then
		local spread = div(SIX, shape)
		minimum, maximum = sub(ONE, spread), add(ONE, spread)
		if minimum[1] < 0 then minimum = ZERO end
	end
	local span, power = sub(maximum, minimum), sub(shape, ONE)
	local scores, peak = {}, nil
	for i = 0, capacity - 1 do
		local t = add(minimum, mul(span, fraction(2 * i + 1, 2 * capacity)))
		local logarithm = ln(t)
		local score = sub(mul(power, logarithm), exp(mul(shape, logarithm)))
		scores[i + 1] = score
		if not peak or cmp(score, peak) > 0 then peak = score end
	end
	local heights = {}
	for i = 1, capacity do heights[i] = height(relative(scores[i], peak)) end
	return heights, capacity, mul(minimum, scale), mul(maximum, scale), false
end

local function pareto_curve(shape, scale, capacity)
	assert(shape[1] > 0 and shape[2] >= 0 and shape[2] <= 20 and
		scale[1] > 0 and scale[2] >= -20 and scale[2] <= 20,
		"pareto parameters are outside the supported domain")
	local end_ratio = exp(div(ln(fixed(100)), shape))
	local spread, power = sub(end_ratio, ONE), add(shape, ONE)
	local heights = {}
	for i = 0, capacity - 1 do
		local ratio = add(ONE, mul(spread, fraction(i, capacity - 1)))
		heights[i + 1] = height(exp(neg(mul(power, ln(ratio)))))
	end
	return heights, capacity, scale, mul(scale, end_ratio), false
end

local function zipf_curve(shape, ranks, capacity)
	local n = tonumber(fx.to_int_trunc(unpack(ranks)))
	assert(n >= 1 and n <= 1048576 and cmp(ranks, fixed(n)) == 0 and
		shape[1] > 0 and shape[2] >= -3 and cmp(shape, TWO) <= 0,
		"zipf parameters are outside the supported domain")
	if n == 1 then return {MAX_HEIGHT}, 1, ONE, ONE, true end
	local count, heights = math.min(n, capacity), {}
	local denominator = count - 1
	for i = 0, count - 1 do
		local rank = 1 + math.floor((i * (n - 1) + math.floor(denominator / 2)) / denominator)
		heights[i + 1] = height(exp(neg(mul(shape, ln(fixed(rank))))))
	end
	return heights, count, ONE, ranks, n <= capacity
end

local function binomial_curve(trials, p, capacity)
	local n = tonumber(fx.to_int_trunc(unpack(trials)))
	assert(n >= 0 and n <= require("binomial").max_trials and cmp(trials, fixed(n)) == 0 and
		p[1] >= 0 and p[2] >= -1000000 and cmp(p, ONE) <= 0,
		"binomial parameters are outside the supported domain")
	if n == 0 or p[1] == 0 then return {MAX_HEIGHT}, 1, ZERO, ZERO, true end
	if cmp(p, ONE) == 0 then return {MAX_HEIGHT}, 1, trials, trials, true end
	local q = sub(ONE, p)
	local mode = math.min(n, tonumber(fx.to_int_trunc(unpack(mul(fixed(n + 1), p)))))
	local radius = tonumber(fx.to_int_trunc(unpack(mul(SIX, sqrt(mul(mul(trials, p), q)))))) + 1
	local minimum, maximum = math.max(0, mode - radius), math.min(n, mode + radius)
	local count, heights = math.min(maximum - minimum + 1, capacity), {}
	local probability, current = ONE, mode
	local odds = div(p, q)
	while current > minimum do
		probability = mul(probability, div(fixed(current), mul(fixed(n - current + 1), odds)))
		current = current - 1
	end
	local denominator = count - 1
	for i = 0, count - 1 do
		local target = minimum + math.floor((i * (maximum - minimum) + math.floor(denominator / 2)) / denominator)
		while current < target do
			current = current + 1
			if current == mode then probability = ONE
			else probability = mul(probability, div(mul(fixed(n - current + 1), odds), fixed(current))) end
		end
		heights[i + 1] = height(probability)
	end
	return heights, count, fixed(minimum), fixed(maximum), maximum - minimum + 1 <= capacity
end

local function student_t_curve(degrees, scale, location, capacity)
	assert(degrees[1] > 0 and degrees[2] >= 0 and degrees[2] <= 20 and
		scale[1] > 0 and scale[2] >= -20 and scale[2] <= 20 and
		location[2] >= -1000000 and location[2] <= 20,
		"Student-t parameters are outside the supported domain")
	local radius = add(SIX, div(SIX, degrees))
	local power = neg(div(add(degrees, ONE), TWO))
	local heights = {}
	for i = 0, capacity - 1 do
		local t = mul(radius, fraction(2 * i - (capacity - 1), capacity - 1))
		local score = mul(power, ln(add(ONE, div(mul(t, t), degrees))))
		heights[i + 1] = height(exp(score))
	end
	local spread = mul(radius, scale)
	return heights, capacity, sub(location, spread), add(location, spread), false
end

function M.curve(key, first, second, capacity)
	assert(capacity >= 2 and capacity <= 4096, "distribution view capacity out of range")
	if key == "normal" then return normal_curve(first, second, capacity) end
	if key == "exponential" then return exponential_curve(first, capacity) end
	if key == "poisson" then return poisson_curve(first, capacity) end
	if key == "geometric" then return geometric_curve(first, capacity) end
	if key == "log_normal" then return log_normal_curve(first, second, capacity) end
	if key == "beta" then return beta_curve(first, second, capacity) end
	if key == "gamma" then return gamma_curve(first, second, capacity) end
	if key == "weibull" then return weibull_curve(first, second, capacity) end
	if key == "pareto" then return pareto_curve(first, second, capacity) end
	if key == "zipf" then return zipf_curve(first, second, capacity) end
	if key == "binomial" then return binomial_curve(first, second, capacity) end
	if key == "cauchy" then return student_t_curve(ONE, second, first, capacity) end
	if key == "student_t" then return student_t_curve(first, second, ZERO, capacity) end
	if key == "edge_biased" or key == "log_uniform" then
		local ranges = require('fuzz_ranges')
		local lo, hi = tonumber(fx.to_int_trunc(unpack(first))), tonumber(fx.to_int_trunc(unpack(second)))
		assert(cmp(first, fixed(lo)) == 0 and cmp(second, fixed(hi)) == 0, 'fuzz chart bounds must be exact integers')
		local edge = key == "edge_biased"
		local plan = (edge and ranges.prepare_edge or ranges.prepare_log)(lo, hi)
		local heights, count = ranges.curve(plan, edge, capacity)
		return heights, count, first, second, count == hi - lo + 1
	end
	error("unknown distribution view: " .. tostring(key))
end

local function new_canvas(width, canvas_height)
	local canvas = {}
	for y = 1, canvas_height do
		local row = {}
		for x = 1, width do row[x] = 0 end
		canvas[y] = row
	end
	return canvas
end

local function line(canvas, x0, y0, x1, y1, color)
	local dx, sx = math.abs(x1 - x0), x0 < x1 and 1 or -1
	local dy, sy = -math.abs(y1 - y0), y0 < y1 and 1 or -1
	local err = dx + dy
	while true do
		if canvas[y0] and canvas[y0][x0] then canvas[y0][x0] = color end
		if x0 == x1 and y0 == y1 then break end
		local twice = 2 * err
		if twice >= dy then err = err + dy; x0 = x0 + sx end
		if twice <= dx then err = err + dx; y0 = y0 + sy end
	end
end

local function map_x(index, count, left, right)
	if count <= 1 then return left end
	return left + math.floor((index * (right - left) + math.floor((count - 1) / 2)) /
		(count - 1))
end

local function map_y(value, top, bottom)
	return bottom - math.floor((value * (bottom - top) + math.floor(MAX_HEIGHT / 2)) /
		MAX_HEIGHT)
end

local function axis_units(value, scale)
	local exponent = value[2] - scale
	if value[1] == 0 or exponent < -24 then return 0 end
	return tonumber((fx.tostring(value[1], exponent, 7):gsub("%.", "")))
end

local function tick_label(weighted)
	-- Weighted ten-millionths stay within the exact integer range.
	local units = math.floor((math.abs(weighted) + 20) / 40)
	local sign = weighted < 0 and units ~= 0 and "-" or ""
	local label = ("%s%d.%06d"):format(sign, math.floor(units / 1000000), units % 1000000)
	return (label:gsub("0+$", ""):gsub("%.$", ""))
end

local function axis_legend(key, low, high)
	local scale = low[1] == 0 and high[2] or
		(high[1] == 0 and low[2] or math.max(low[2], high[2]))
	if scale >= -12 and scale <= 26 then scale = 0 end
	local a, b = axis_units(low, scale), axis_units(high, scale)
	local x = {}
	for i = 0, 4 do x[i] = tick_label((4 - i) * a + i * b) end
	local factor = scale == 0 and "" or ("; multiply x labels by 2^%d"):format(scale)
	local kind = (key == "poisson" or key == "geometric" or key == "zipf" or key == "binomial" or
		key == "edge_biased" or key == "log_uniform") and "mass" or "density"
	return ("Horizontal axis: %s to %s (ticks: %s, %s, %s)%s.\n" ..
		"Vertical axis: relative probability %s, 0 to 1 (ticks: 0.25, 0.5, 0.75).")
		:format(x[0], x[4], x[1], x[2], x[3], factor, kind)
end

local function make_canvas(key, first, second)
	local canvas = new_canvas(WIDTH, HEIGHT)
	for division = 1, 3 do
		local y = TOP + math.floor(((BOTTOM - TOP) * division + 2) / 4)
		line(canvas, LEFT, y, RIGHT, y, 1)
	end
	for division = 1, 3 do
		local x = map_x(division, 5, LEFT, RIGHT)
		local y = map_x(division, 5, TOP, BOTTOM)
		line(canvas, x, TOP, x, BOTTOM, 1)
		line(canvas, x, BOTTOM, x, BOTTOM + 4, 3)
		line(canvas, LEFT - 4, y, LEFT, y, 3)
	end
	line(canvas, LEFT, TOP, LEFT, BOTTOM, 3)
	line(canvas, LEFT, BOTTOM, RIGHT, BOTTOM, 3)

	local heights, count, low, high, discrete = M.curve(key, first, second, RIGHT - LEFT + 1)
	if discrete then
		for i = 0, count - 1 do
			local x = map_x(i, count, LEFT, RIGHT)
			local y = map_y(heights[i + 1], TOP, BOTTOM)
			line(canvas, x, BOTTOM - 1, x, y, 3)
			for oy = -2, 2 do
				for ox = -2, 2 do
					if ox * ox + oy * oy <= 4 and canvas[y + oy] and canvas[y + oy][x + ox] then
						canvas[y + oy][x + ox] = 3
					end
				end
			end
		end
	else
		local previous_x, previous_y
		for i = 0, count - 1 do
			local x = map_x(i, count, LEFT, RIGHT)
			local y = map_y(heights[i + 1], TOP, BOTTOM)
			for fill_y = y + 1, BOTTOM - 1 do canvas[fill_y][x] = 2 end
			if previous_x then line(canvas, previous_x, previous_y, x, y, 3) end
			previous_x, previous_y = x, y
		end
	end
	return canvas, low, high
end

local base64_alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64(data)
	local out = {}
	for i = 1, #data, 3 do
		local a, b, c = data:byte(i, i + 2)
		b, c = b or 0, c or 0
		local value = a * 65536 + b * 256 + c
		out[#out + 1] = base64_alphabet:sub(math.floor(value / 262144) % 64 + 1,
			math.floor(value / 262144) % 64 + 1)
		out[#out + 1] = base64_alphabet:sub(math.floor(value / 4096) % 64 + 1,
			math.floor(value / 4096) % 64 + 1)
		out[#out + 1] = i + 1 <= #data and base64_alphabet:sub(math.floor(value / 64) % 64 + 1,
			math.floor(value / 64) % 64 + 1) or "="
		out[#out + 1] = i + 2 <= #data and base64_alphabet:sub(value % 64 + 1,
			value % 64 + 1) or "="
	end
	return table.concat(out)
end

local palette = {
	{ 12, 16, 24 },
	{ 37, 50, 71 },
	{ 28, 93, 103 },
	{ 100, 213, 210 },
}

local function raw_rgb_base64(canvas)
	local rows = {}
	for y = 1, HEIGHT do
		local row = {}
		for x = 1, WIDTH do
			local rgb = palette[canvas[y][x] + 1]
			row[x] = string.char(rgb[1], rgb[2], rgb[3])
		end
		rows[y] = table.concat(row)
	end
	return base64(table.concat(rows))
end

local function sixel_run(mask, count)
	local pixel = string.char(63 + mask)
	if count >= 4 then return "!" .. count .. pixel end
	return pixel:rep(count)
end

local function make_sixel(canvas)
	local out = { ('"1;1;%d;%d'):format(WIDTH, HEIGHT) }
	for index, rgb in ipairs(palette) do
		local function percent(value) return math.floor(value * 100 / 255 + 0.5) end
		out[#out + 1] = ("#%d;2;%d;%d;%d"):format(index - 1,
			percent(rgb[1]), percent(rgb[2]), percent(rgb[3]))
	end
	for band_y = 1, HEIGHT, 6 do
		for color = 0, #palette - 1 do
			out[#out + 1] = "#" .. color
			local previous, run_length
			for x = 1, WIDTH do
				local mask = 0
				for bit_index = 0, 5 do
					local row = canvas[band_y + bit_index]
					if row and row[x] == color then mask = mask + 2 ^ bit_index end
				end
				if previous == nil then
					previous, run_length = mask, 1
				elseif mask == previous then
					run_length = run_length + 1
				else
					out[#out + 1] = sixel_run(previous, run_length)
					previous, run_length = mask, 1
				end
			end
			out[#out + 1] = sixel_run(previous, run_length)
			out[#out + 1] = color == #palette - 1 and
				(band_y + 5 < HEIGHT and "-" or "") or "$"
		end
	end
	return table.concat(out)
end

local function utf8_char(codepoint)
	if codepoint < 0x80 then return string.char(codepoint) end
	if codepoint < 0x800 then
		return string.char(0xc0 + math.floor(codepoint / 64), 0x80 + codepoint % 64)
	end
	return string.char(0xe0 + math.floor(codepoint / 4096),
		0x80 + math.floor(codepoint / 64) % 64, 0x80 + codepoint % 64)
end

local function make_braille(key, first, second)
	local dots = new_canvas(BRAILLE_WIDTH, BRAILLE_HEIGHT)
	line(dots, 1, 1, 1, BRAILLE_HEIGHT, 1)
	line(dots, 1, BRAILLE_HEIGHT, BRAILLE_WIDTH, BRAILLE_HEIGHT, 1)
	for division = 1, 3 do
		local x = map_x(division, 5, 1, BRAILLE_WIDTH)
		local y = map_x(division, 5, 1, BRAILLE_HEIGHT)
		line(dots, x, BRAILLE_HEIGHT - 2, x, BRAILLE_HEIGHT, 1)
		line(dots, 1, y, 3, y, 1)
	end
	local heights, count, low, high, discrete = M.curve(key, first, second, BRAILLE_WIDTH)
	if discrete then
		for i = 0, count - 1 do
			local x = map_x(i, count, 1, BRAILLE_WIDTH)
			local y = map_y(heights[i + 1], 1, BRAILLE_HEIGHT)
			line(dots, x, BRAILLE_HEIGHT - 1, x, y, 1)
		end
	else
		local previous_x, previous_y
		for i = 0, count - 1 do
			local x = map_x(i, count, 1, BRAILLE_WIDTH)
			local y = map_y(heights[i + 1], 1, BRAILLE_HEIGHT)
			if previous_x then line(dots, previous_x, previous_y, x, y, 1) end
			previous_x, previous_y = x, y
		end
	end

	local dot_masks = {
		{ 1, 2, 4, 64 },
		{ 8, 16, 32, 128 },
	}
	local rows = {}
	for cell_y = 0, BRAILLE_HEIGHT / 4 - 1 do
		local row = {}
		for cell_x = 0, BRAILLE_WIDTH / 2 - 1 do
			local mask = 0
			for dx = 0, 1 do
				for dy = 0, 3 do
					if dots[cell_y * 4 + dy + 1][cell_x * 2 + dx + 1] ~= 0 then
						mask = mask + dot_masks[dx + 1][dy + 1]
					end
				end
			end
			row[#row + 1] = utf8_char(0x2800 + mask)
		end
		rows[#rows + 1] = table.concat(row)
	end
	return table.concat(rows, "\n") .. "\n", low, high
end

function M.render(key, first, second, renderer, with_axes)
	local payload, low, high
	if renderer == "utf8" then
		payload, low, high = make_braille(key, first, second)
	else
		local canvas
		canvas, low, high = make_canvas(key, first, second)
		if renderer == "kitty" then payload = raw_rgb_base64(canvas)
		elseif renderer == "sixel" then payload = make_sixel(canvas)
		else error("unknown chart renderer: " .. tostring(renderer)) end
	end
	if with_axes then return payload, axis_legend(key, low, high) end
	return payload
end

return M
