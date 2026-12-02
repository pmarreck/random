local fx = require("fixed")
local student = require("student_t")
local one, two = {fx.from_int(1)}, {fx.from_int(2)}
local eight, minus_one = {fx.from_int(8)}, {fx.from_int(-1)}
local calls = {}
local function normal()
	calls[#calls + 1] = "normal"
	return fx.from_int(3)
end
local function gamma(shape_m, shape_e)
	calls[#calls + 1] = "gamma"
	local four_m, four_e = fx.from_int(4)
	assert(shape_m == four_m and shape_e == four_e)
	return four_m, four_e
end
local m, e = student.sample(eight[1], eight[2], two[1], two[2],
	minus_one[1], minus_one[2], normal, gamma)
local expected_m, expected_e = fx.from_int(5)
assert(m == expected_m and e == expected_e and table.concat(calls, ",") == "normal,gamma")
calls = {}
assert(not pcall(student.sample, one[1], -1, two[1], two[2],
	minus_one[1], minus_one[2], normal, gamma))
assert(#calls == 0)

local view = require("distribution_view")
local curve, count, low, high = view.curve("cauchy", minus_one, two, 5)
assert(count == 5 and fx.to_int_trunc(unpack(low)) == -25 and fx.to_int_trunc(unpack(high)) == 23)
assert(curve[1] == curve[5] and curve[2] == curve[4] and curve[3] == 65535)
local t_curve = view.curve("student_t", one, two, 5)
assert(table.concat(curve, ",") == table.concat(t_curve, ","))
local lighter = view.curve("student_t", eight, two, 5)
assert(lighter[1] < curve[1] and lighter[2] < curve[2] and lighter[3] == curve[3])
print("Student-t sampler source contracts passed")
