-- Independent vectors derived using upstream b3sum; see event-rng qualification.
local ffi = require("ffi")
ffi.cdef[[
	typedef struct { uint8_t key[32]; uint64_t position; } event_drbg;
	typedef int (*event_fill)(void *, uint8_t *, size_t);
	int randomz_experimental_event_drbg_init(event_drbg *, const uint8_t *,
		const uint8_t *, size_t, const uint8_t *);
	int randomz_drbg_init(event_drbg *, const uint8_t *);
	int randomz_drbg_fill(event_drbg *, uint8_t *, size_t);
	int randomz_drbg_seek(event_drbg *, uint64_t);
	int randomz_range(event_fill, void *, int64_t, int64_t, int64_t *);
]]
local lib = ffi.load(assert(arg[1], "supply the installed randomz shared library"))
local function hex(bytes)
	return (bytes:gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end
local function bytes(state, length)
	local out = ffi.new("uint8_t[?]", length)
	assert(lib.randomz_drbg_fill(state, out, length) == 0)
	return ffi.string(out, length)
end
local seed = string.rep("\0", 31) .. string.char(42)
local id = string.rep("\0", 15) .. "\1"
local little = "\1" .. string.rep("\0", 15)
local namespace = "ab\0c"
local maximum = {}
for index = 0, 254 do maximum[#maximum + 1] = string.char(index) end
maximum = table.concat(maximum)
local init = lib.randomz_experimental_event_drbg_init
local function new_event(ns, event)
	local state = ffi.new("event_drbg[1]")
	assert(init(state, seed, ns, #ns, event) == 0 and state[0].position == 0)
	return state
end

local vector = "c312ce72b30b875049ee9977ef878c716dcecffcdf04abbaf968cba3e8cd848a726" ..
	"b0e7e6ee85b19e4d14a78050b5ac45bdedcbc15445492a201ca2dd2e6064f68ce" ..
	"62e9d0891acf6a6a87a63e3d771ba7d1fd3f0953d0b152ef5d7bbd92d35d"
assert(hex(bytes(new_event(namespace, id), 96)) == vector)
assert(hex(bytes(new_event(namespace, little), 96)) ==
	"14353b36942b31f9cb9b55b878e6af9c99ee41b556dedf0e990a247b8da5c790a2" ..
	"f3df444562677d8b3b74c3960cdf088f9bf147c546fb9e3f778895c277218b283e" ..
	"b6fa86f27ed89a3d453bfdeeb3647126cbe1bddfabe3948d115e5c713091")
assert(hex(bytes(new_event(maximum, id), 96)) ==
	"88821bad8493f08e46d33b5e07d62af9ebe67359f1d9128596560bbab283f7469" ..
	"ffb61b55160c9776739e305219e60cdf83567ebace3fa5bcce82c039ecfa8d118" ..
	"a095da1c56695cd75990ec0fc34c4873c56f3fe859d485803f3f09f8dc159f")
local a = new_event(namespace, id)
assert(hex(bytes(a, 13) .. bytes(a, 83)) == vector)
assert(lib.randomz_drbg_seek(a, 7) == 0 and hex(bytes(a, 89)) == vector:sub(15))
local preserved = ffi.string(a, ffi.sizeof(a))
for _, bad in ipairs({"", maximum .. "x"}) do
	assert(init(a, seed, bad, #bad, id) == 1)
	assert(ffi.string(a, ffi.sizeof(a)) == preserved)
end
assert(init(a, seed, namespace, #namespace, nil) == 1)
assert(ffi.string(a, ffi.sizeof(a)) == preserved)
assert(hex(bytes(new_event("ab", id), 96)) ~= vector)
assert(hex(bytes(new_event("ab\0c\0", id), 96)) ~= vector)
assert(lib.randomz_drbg_init(a, seed) == 0)
assert(hex(bytes(a, 8)) == "69dfe2e9b579cf6d")

local source
local fill = ffi.cast("event_fill", function(_, out, count)
	return lib.randomz_drbg_fill(source, out, count)
end)
local function schedule(ids, extra)
	local values, result = {}, ffi.new("int64_t[1]")
	for _, event in ipairs(ids) do
		source = new_event(namespace, string.rep("\0", 15) .. string.char(event))
		if extra and event == 3 then
			for _ = 1, 17 do
				assert(lib.randomz_range(fill, nil, 0, 2147483648, result) == 0)
			end
		end
		assert(lib.randomz_range(fill, nil, 0, 2147483648, result) == 0)
		values[event] = {tonumber(result[0]), tonumber(source[0].position)}
	end
	return values
end
local first, replayed = schedule({1, 2, 3, 4}), schedule({4, 3, 1}, true)
for _, event in ipairs({1, 4}) do
	assert(first[event][1] == replayed[event][1] and first[event][2] == replayed[event][2])
end
assert(first[3][2] < replayed[3][2])
fill:free()
print("Experimental event RNG passed independent byte vectors, seek/chunk replay, invalid input atomicity, and reordered/skipped/extra draws")
