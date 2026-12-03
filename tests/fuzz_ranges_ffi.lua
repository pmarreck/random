-- External LuaJIT consumers of the installed C ABIs. Use separate seeded
-- sources for oracle and implementation, and check every post-draw cursor.
local ffi = require('ffi')
local ranges, drbg = require('fuzz_ranges'), require('drbg')
jit.off()
ffi.cdef[[
	typedef struct { int64_t lo, hi, anchors[320]; size_t count; } fuzz_edge_plan;
	typedef int (*fuzz_fill)(void *, uint8_t *, size_t);
]]
local seed = string.rep('\0', 31)..string.char(42)
local scenarios = {
	{false, -255, 512}, {false, -2^53, -2^53+10000}, {false, 2^53, 2^53},
	{true, 1023, 1025}, {true, 3, 999}, {true, 1, 2^53}, {true, 2^53, 2^53},
}
for i = 1, #arg, 2 do
	local prefix, library = arg[i], ffi.load(arg[i+1])
	ffi.cdef(([[
		int %s_edge_prepare(int64_t, int64_t, fuzz_edge_plan *);
		int %s_edge_biased(fuzz_fill, void *, const fuzz_edge_plan *, int64_t *);
		int %s_log_uniform(fuzz_fill, void *, int64_t, int64_t, int64_t *);
	]]):format(prefix, prefix, prefix))
	local init, edge, log = library[prefix..'_edge_prepare'], library[prefix..'_edge_biased'], library[prefix..'_log_uniform']
	local result, plan = ffi.new('int64_t[1]'), ffi.new('fuzz_edge_plan[1]')
	for _, example in ipairs(scenarios) do
		local is_log, lo, hi = unpack(example)
		local expected = (is_log and ranges.prepare_log or ranges.prepare_edge)(lo, hi)
		local oracle, actual = drbg.new(seed), drbg.new(seed)
		local random = function(a,b) return oracle:range(a,b) end
		local sample = is_log and ranges.log_uniform or ranges.edge
		if not is_log then
			assert(init(lo, hi, plan) == 0 and tonumber(plan[0].count) == #expected.anchors)
			for k, x in ipairs(expected.anchors) do assert(tonumber(plan[0].anchors[k-1]) == x) end
		end
		local fill = ffi.cast('fuzz_fill', function(_, dst, n)
			ffi.copy(dst, actual:bytes(tonumber(n)), n)
			return 0
		end)
		for _ = 1, 37 do
			local status
			if is_log then status = log(fill, nil, lo, hi, result) else status = edge(fill, nil, plan, result) end
			assert(status == 0 and tonumber(result[0]) == sample(expected, random))
			assert(oracle:position() == actual:position())
		end
		fill:free()
	end
	local saved, calls = ffi.string(plan, ffi.sizeof(plan)), 0
	assert(init(-2^53, 1, plan) == 1 and ffi.string(plan, ffi.sizeof(plan)) == saved)
	local refused = ffi.cast('fuzz_fill', function() calls = calls + 1; return 2 end)
	result[0] = 99
	assert(log(refused, nil, 0, 20, result) == 1 and result[0] == 99 and calls == 0)
	assert(log(refused, nil, 1, 20, result) == 2 and result[0] == 99 and calls == 1)
	assert(init(1, 20, plan) == 0)
	assert(edge(refused, nil, plan, result) == 2 and result[0] == 99 and calls == 2)
	refused:free()
	print(prefix .. ' fuzz ABI: exact preparation, samples/cursors, signed and maximum boundaries, and refusals passed')
end
