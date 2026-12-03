-- Transcript I/O only; the independent dice_entropy module owns validation.
local M = {}

function M.read(path, rolls, sides)
	local limit = rolls * 11 + 4096
	if path then
		local input = io.open(path, 'rb')
		if not input then return nil, 'could not open dice source' end
		local text, err = input:read(limit + 1)
		input:close()
		if err then return nil, 'could not read dice source' end
		text = text or ''
		if #text > limit then return nil, 'dice transcript exceeds the byte limit' end
		return text
	end
	local input_path, output_path = '/dev/tty', '/dev/tty'
	if jit.os == 'Windows' then input_path, output_path = 'CONIN$', 'CONOUT$' end
	local input = io.open(input_path, 'rb')
	if not input then return nil, 'dice entry requires a controlling terminal or --dice-source' end
	local output = io.open(output_path, 'wb')
	if not output then input:close(); return nil, 'could not open controlling terminal for dice prompts' end
	local prompted = output:write(('Enter exactly %d rolls of d%d, separated by spaces or lines. Finish with a blank line.\n'):format(rolls, sides),
		'Before rolling, fix a sequential or color/position order and a cocked/off-table reroll rule. Never selectively reroll.\n',
		'Your terminal may echo faces; use an unlogged terminal.\n') and output:flush()
	output:close()
	if not prompted then input:close(); return nil, 'could not write dice prompt' end
	local parts, line, spent = {}, {}, 0
	while spent <= limit do
		local byte = input:read(1)
		if not byte then input:close(); return nil, 'dice entry requires a final blank line' end
		spent = spent + 1
		if byte == '\n' then
			local text = table.concat(line)
			if text:match('^[ \t\r]*$') then input:close(); return table.concat(parts, '\n') end
			parts[#parts + 1], line = text, {}
		else
			line[#line + 1] = byte
		end
	end
	input:close()
	return nil, 'dice transcript exceeds the byte limit'
end

return M
