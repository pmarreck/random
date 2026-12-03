local dice = require('dice_entropy')
local function hex(text)
	return (text:gsub('.', function(byte) return ('%02x'):format(byte:byte()) end))
end
local zeros = string.rep('\0', 32)
local rolls = {5, 1, 20, 20, 3}
local reversed = {3, 20, 20, 1, 5}
local ordered, ordered_bits = dice.derive(1, 20, rolls, zeros)
local sorted, sorted_bits = dice.derive(2, 20, rolls, zeros)
assert(hex(ordered) == '40a80148cee98fc31bf977a3ca62b01a83d619b214ea434a6ff5ca069521b42e')
assert(hex(sorted) == 'f2674b389117d61aeb0a680a82c684ac4459e8a7cd0c0961d59530be57daff36')
assert(ordered_bits == 21 and sorted_bits == 14)
assert(dice.derive(1, 20, reversed, zeros) ~= ordered)
assert(dice.derive(2, 20, reversed, zeros) == sorted)
assert(dice.derive(1, 21, rolls, zeros) ~= ordered)
assert(dice.derive(1, 20, {5, 1, 20, 20}, zeros) ~= ordered)
for i = 1, 5 do
	local old = rolls[i]
	rolls[i] = old == 1 and 2 or old - 1
	assert(dice.derive(1, 20, rolls, zeros) ~= ordered)
	rolls[i] = old
end
for i = 1, 32 do
	assert(dice.derive(1, 20, rolls, zeros:sub(1, i-1)..'\1'..zeros:sub(i+1)) ~= ordered)
end
assert(not dice.derive(1, 20, rolls, zeros:sub(2)))
assert(not dice.derive(3, 20, rolls, ''))
assert(not dice.derive(4, 20, rolls, ''))
local boundary = {}
for i = 1, 255 do boundary[i] = 1 end
assert(not dice.derive(3, 2, boundary, ''))
boundary[256] = 1
local exact, bits = dice.derive(3, 2, boundary, '')
assert(hex(exact) == 'bf3307ab19b210f60eaa19fc27b0f17ce7909f0a48368b1bc8e47f6c9759dd57' and bits == 256)
assert(not dice.derive(4, 2, boundary, ''))
assert(dice.min_bits(60, 20, false) == 259 and dice.min_bits(60, 20, true) == 38)
assert(dice.min_bits(4096, 4294967295, true) == 87821)
assert(dice.shape('5d20') == 5)
for _, invalid in ipairs{'0d20', '4097d20', '5d1', '5d4294967296', '+5d20', '5D20', '5d 20', '5d20\n'} do
	assert(not dice.shape(invalid), invalid)
end
assert(table.concat(dice.parse_transcript('5\t1 20\r\n20 3\v', 5, 20), ',') == '5,1,20,20,3')
for _, invalid in ipairs{'1', '1 2 3', '1 +2', '1 0', '1 21', '1 2\0', '1 2 '..string.rep(' ', 4200)} do
	assert(not dice.parse_transcript(invalid, 2, 20), 'unexpected accepted roll transcript')
end
print('Physical dice contract passed independent KDF vectors, per-input mutations and exact admission bounds')
