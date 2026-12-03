-- Pure dice transcript framing and ideal-dice min-entropy accounting.
local blake3 = require('blake3')
local M = {max_rolls = 4096, max_sides = 4294967295}
local base = 65536

local function is_uint(value, minimum, maximum)
	return type(value) == 'number' and value >= minimum and value <= maximum and value % 1 == 0
end

function M.shape(text)
	local rolls, sides = text:match('^([0-9]+)d([0-9]+)$')
	if not rolls or #rolls > 4 or #sides > 10 then return nil end
	rolls, sides = tonumber(rolls), tonumber(sides)
	if not is_uint(rolls, 1, M.max_rolls) or not is_uint(sides, 2, M.max_sides) then return nil end
	return rolls, sides
end

function M.parse_transcript(text, rolls, sides)
	if #text > rolls * 11 + 4096 then return nil end
	local values = {}
	for token in text:gmatch('[^ \t\r\n\v\f]+') do
		if #values == rolls or #token > 10 or not token:match('^[0-9]+$') then return nil end
		local value = tonumber(token)
		if not is_uint(value, 1, sides) then return nil end
		values[#values + 1] = value
	end
	if #values ~= rolls then return nil end
	return values
end

-- Base 2^16 limb times u32 plus carry is strictly less than 2^48.
local function multiply(words, multiplier)
	local carry = 0
	for i = 1, #words do
		local product = words[i] * multiplier + carry
		words[i] = product % base
		carry = math.floor(product / base)
	end
	while carry ~= 0 do
		words[#words + 1] = carry % base
		carry = math.floor(carry / base)
	end
end

local function width(words)
	local top, bits = words[#words], 16 * (#words - 1)
	while top > 0 do top = math.floor(top / 2); bits = bits + 1 end
	return bits
end

local function compare_shifted(left, right, shift)
	local digits, bits = math.floor(shift / 16), shift % 16
	local multiplier = 2 ^ bits
	for i = #left, 1, -1 do
		local low = ((right[i - digits] or 0) * multiplier) % base
		local high = math.floor((right[i - digits - 1] or 0) * multiplier / base)
		local target = low + high
		if left[i] ~= target then return left[i] > target end
	end
	return true
end

-- Only an integer lower bound is used to admit dice-only. No floating log or
-- optimistic rounding at the 256-bit boundary.
function M.min_bits(rolls, sides, unordered)
	assert(is_uint(rolls, 1, M.max_rolls) and is_uint(sides, 2, M.max_sides))
	local numerator = {1}
	for _ = 1, rolls do multiply(numerator, sides) end
	if not unordered then return width(numerator) - 1 end
	local denominator = {1}
	local q, r = math.floor(rolls / sides), rolls % sides
	for factor = 2, q do
		for _ = 1, sides do multiply(numerator, factor) end
	end
	if q > 0 then for _ = 1, r do multiply(numerator, q + 1) end end
	for factor = 2, rolls do multiply(denominator, factor) end
	local shift = width(numerator) - width(denominator)
	return compare_shifted(numerator, denominator, shift) and shift or shift - 1
end

local function be32(value)
	return string.char(math.floor(value / 16777216), math.floor(value / 65536) % 256,
		math.floor(value / 256) % 256, value % 256)
end

function M.derive(mode, sides, values, os_bytes)
	if not is_uint(mode, 1, 4) or not is_uint(sides, 2, M.max_sides) or
		not is_uint(#values, 1, M.max_rolls) or type(os_bytes) ~= 'string' or
		#os_bytes ~= (mode <= 2 and 32 or 0) then return nil end
	local rolls, unordered = #values, mode % 2 == 0
	local minimum = M.min_bits(rolls, sides, unordered)
	if mode > 2 and minimum < 256 then return nil end
	local canonical = {}
	for i = 1, rolls do
		local value = values[i]
		if not is_uint(value, 1, sides) then return nil end
		canonical[i] = value
	end
	if unordered then table.sort(canonical) end
	local frame = {string.char(mode), be32(rolls), be32(sides)}
	for i = 1, rolls do frame[#frame + 1] = be32(canonical[i]) end
	frame[#frame + 1] = os_bytes
	local seed = blake3.blake3_derive_key(table.concat(frame), 'random dice entropy 2026-08-06 v1', 32)
	return blake3.hex_to_bin(seed), minimum
end

return M
