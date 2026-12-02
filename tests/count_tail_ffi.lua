local ffi = require("ffi")
local fixed = require("fixed")
local drbg = require("drbg")
local seed = string.rep("\0", 31) .. string.char(42)
local function probability(p) return fixed.parse(p) end
local library_source = drbg.new(seed)
assert(library_source:binomial(625, probability("0.27")) == 181)
library_source = drbg.new(seed)
local one, zero = {fixed.from_int(1)}, {fixed.from_int(0)}
local first_m, first_e = library_source:cauchy(zero[1], zero[2], one[1], one[2])
assert(first_m == -8730349353474573952LL and first_e == -2 and library_source:position() == 24)

for index = 1, #arg, 2 do
	local name, library = arg[index], arg[index + 1]
	assert(name == "randomz" or name == "randomroc" or name == "randomb")
	ffi.cdef((([[
		typedef struct { int64_t m; int32_t e; } ABI_fixed;
		typedef int (*ABI_fill)(void *, uint8_t *, size_t);
		int ABI_binomial(ABI_fill, void *, uint32_t, ABI_fixed, int64_t *);
		int ABI_student_t(ABI_fill, void *, ABI_fixed, ABI_fixed, ABI_fixed, ABI_fixed *);
		int ABI_cauchy(ABI_fill, void *, ABI_fixed, ABI_fixed, ABI_fixed *);
	]]):gsub("ABI", name)))
	local lib = ffi.load(library)
	local function param(text)
		local m, e = fixed.parse(text)
		return ffi.new(name .. "_fixed", {m, e})
	end
	local p0, p1 = param("0"), param("1")
	local integer, numeric = ffi.new("int64_t[1]", -17), ffi.new(name .. "_fixed[1]")
	local source = drbg.new(seed)
	local calls, scripted = 0, nil
	local callback = ffi.cast(name .. "_fill", function(_, out, length)
		calls = calls + 1
		local size = tonumber(length)
		if scripted then
			local item = scripted[calls]
			if not item or #item ~= size then return 2 end
			ffi.copy(out, item, size)
		else
			local bytes = source:bytes(size)
			ffi.copy(out, bytes, size)
		end
		return 0
	end)
	local binomial, student, cauchy = lib[name .. "_binomial"], lib[name .. "_student_t"], lib[name .. "_cauchy"]
	assert(binomial(callback, nil, 2097153, p1, integer) == 1 and integer[0] == -17 and calls == 0)
	assert(binomial(callback, nil, 625, p0, integer) == 0 and integer[0] == 0 and calls == 0)
	assert(binomial(callback, nil, 625, p1, integer) == 0 and integer[0] == 625 and calls == 0)
	assert(student(callback, nil, param("0.5"), p1, p0, numeric) == 5 and calls == 0)

	-- A draw at the equal prefix is followed by one more four-byte word;
	-- use exact parts so the fixture is independent of decimal conversion.
	local extra = ffi.new(name .. "_fixed", {4611686019501129728LL, -1}) -- 1/2 + 2^-33
	scripted = {"\128\0\0\0", "\127\255\255\255"}
	assert(binomial(callback, nil, 1, extra, integer) == 0 and integer[0] == 1 and calls == 2)
	scripted, calls = nil, 0
	for _, value in ipairs({181, 157, 205, 161, 158}) do
		assert(binomial(callback, nil, 625, param("0.27"), integer) == 0 and integer[0] == value)
	end
	assert(source:position() == 992)

	local expected = {
		{-8730349353474573952LL, -2, 24}, {-5111059147624100448LL, 1, 48},
		{5614463709842974382LL, 3, 72}, {7527983761491278914LL, 0, 112},
		{-7127474000161482280LL, -2, 136},
	}
	for _, method in ipairs({"Student-t(1)", "Cauchy"}) do
		source = drbg.new(seed)
		for _, sample in ipairs(expected) do
			local status
			if method == "Student-t(1)" then status = student(callback, nil, p1, p1, p0, numeric)
			else status = cauchy(callback, nil, p0, p1, numeric) end
			assert(status == 0 and numeric[0].m == sample[1] and numeric[0].e == sample[2]
				and source:position() == sample[3], name .. " " .. method)
		end
	end
	callback:free()
	print(name .. " installed binomial/Cauchy/Student-t C ABI passed exact output, cursor, and no-read/refusal controls")
end
