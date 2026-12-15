--!strict
-- The Claude usage probe uses the CLI's inline terminal renderer. Keep only
-- the current viewport: a percentage erased by a redraw is not a reading.

local WIDTH, HEIGHT = 160, 120
local ESC = "\27"

export type Screen = { rows: { [number]: string }, x: number, y: number, tail: string }
local M = {}

function M.new(): Screen
	return { rows = {}, x = 1, y = 1, tail = "" }
end

local function newline(s: Screen)
	if s.y < HEIGHT then
		s.y += 1
	else
		table.move(s.rows, 2, HEIGHT, 1)
		s.rows[HEIGHT] = nil
	end
end

local function put(s: Screen, text: string)
	if s.x > WIDTH then
		s.x = 1
		newline(s)
	end
	local line = s.rows[s.y] or ""
	local pad = string.rep(" ", math.max(0, s.x - #line - 1))
	s.rows[s.y] = string.sub(line, 1, s.x - 1) .. pad .. text .. string.sub(line, s.x + #text)
	s.x += #text
end

local function control(s: Screen, params: string, cmd: string)
	if params ~= "" and string.match(params, "^[%d;]+$") == nil then
		return
	end
	local a, b = string.match(params, "^(%d*);?(%d*)$")
	local n = tonumber(a) or 0
	local step = math.max(1, n)
	if cmd == "A" or cmd == "B" then
		s.y = math.clamp(s.y + (if cmd == "A" then -step else step), 1, HEIGHT)
	elseif cmd == "C" or cmd == "D" then
		s.x = math.clamp(s.x + (if cmd == "D" then -step else step), 1, WIDTH)
	elseif cmd == "G" then
		s.x = math.min(step, WIDTH)
	elseif cmd == "H" or cmd == "f" then
		s.y = math.min(step, HEIGHT)
		s.x = math.clamp(tonumber(b) or 1, 1, WIDTH)
	elseif cmd == "K" then
		local line = s.rows[s.y] or ""
		if n == 0 then
			s.rows[s.y] = string.sub(line, 1, s.x - 1)
		elseif n == 1 then
			s.rows[s.y] = string.rep(" ", s.x) .. string.sub(line, s.x + 1)
		elseif n == 2 then
			s.rows[s.y] = nil
		end
	elseif cmd == "J" then
		if n == 2 or n == 3 then
			table.clear(s.rows)
		elseif n == 0 then
			s.rows[s.y] = string.sub(s.rows[s.y] or "", 1, s.x - 1)
			for y = s.y + 1, HEIGHT do
				s.rows[y] = nil
			end
		elseif n == 1 then
			for y = 1, s.y - 1 do
				s.rows[y] = nil
			end
			control(s, "1", "K")
		end
	end
end

function M.feed(s: Screen, chunk: string)
	local data = if s.tail == "" then chunk else s.tail .. chunk
	local i, length = 1, #data
	while i <= length do
		local byte = string.byte(data, i)
		if byte == 27 then
			local next_char = string.sub(data, i + 1, i + 1)
			if next_char == "[" then
				local params, cmd, next_pos = string.match(data, "^([0-?]*)([ -/]*[@-~])()", i + 2)
				if params == nil or cmd == nil or next_pos == nil then
					break
				end
				control(s, params, cmd)
				i = next_pos
			elseif next_char == "]" then
				local bell = string.find(data, "\7", i + 2, true) or math.huge
				local end_osc = string.find(data, ESC .. "\\", i + 2, true) or math.huge
				if bell == math.huge and end_osc == math.huge then
					break
				end
				i = math.min(bell + 1, end_osc + 2)
			elseif next_char == "" then
				break
			else
				i += 2
			end
		elseif byte == 13 then
			s.x = 1
			i += 1
		elseif byte == 10 then
			s.x = 1
			newline(s)
			i += 1
		elseif byte == 8 then
			s.x = math.max(1, s.x - 1)
			i += 1
		elseif byte < 32 or byte == 127 then
			i += 1
		elseif byte < 128 then
			local stop = i
			local available = math.min(length, i + math.max(1, WIDTH - s.x + 1) - 1)
			while stop < available do
				local following = string.byte(data, stop + 1)
				if following < 32 or following >= 127 then
					break
				end
				stop += 1
			end
			put(s, string.sub(data, i, stop))
			i = stop + 1
		else
			local bytes = if byte >= 240 then 4 elseif byte >= 224 then 3 elseif byte >= 192 then 2 else 1
			if i + bytes - 1 > length then
				break
			end
			-- The data labels are ASCII; only the prompt/selection marker matters.
			put(s, if string.sub(data, i, i + bytes - 1) == "❯" then ">" else " ")
			i += bytes
		end
	end
	s.tail = if length - i < 8192 then string.sub(data, i) else ""
end

return M
