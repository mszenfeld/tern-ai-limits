-- A small JSON encoder for the fake deps (R3). Tables tagged with
-- json.array() and tables with keys exactly 1..n (n >= 1) are arrays; every
-- other table is an object with sorted keys. `pretty` indents by two spaces.

local json = {}

local arrays: { [any]: boolean } = setmetatable({}, { __mode = "k" }) :: any

function json.array(t: { any }?): { any }
	local value = t or {}
	arrays[value] = true
	return value
end

local function is_array(t: { [any]: any }): boolean
	if arrays[t] then
		return true
	end
	local n = 0
	for key in t do
		if type(key) ~= "number" then
			return false
		end
		n += 1
	end
	if n == 0 then
		return false
	end
	for i = 1, n do
		if t[i] == nil then
			return false
		end
	end
	return true
end

local ESCAPES = {
	['"'] = '\\"',
	["\\"] = "\\\\",
	["\b"] = "\\b",
	["\f"] = "\\f",
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
}

local function encode_string(s: string): string
	local escaped = string.gsub(s, '[%c"\\]', function(c: string): string
		return ESCAPES[c] or string.format("\\u%04x", string.byte(c))
	end)
	return '"' .. escaped .. '"'
end

local function encode_number(n: number): string
	if n ~= n or n == math.huge or n == -math.huge then
		error("json: cannot encode a non-finite number")
	end
	if n == math.floor(n) and math.abs(n) < 1e15 then
		return string.format("%d", n)
	end
	return tostring(n)
end

local function encode(value: any, pretty: boolean, depth: number): string
	local kind = type(value)
	if value == nil then
		return "null"
	elseif kind == "boolean" then
		return if value then "true" else "false"
	elseif kind == "number" then
		return encode_number(value)
	elseif kind == "string" then
		return encode_string(value)
	elseif kind ~= "table" then
		error("json: cannot encode a " .. kind)
	end
	local newline = if pretty then "\n" else ""
	local pad = if pretty then string.rep("  ", depth + 1) else ""
	local close = if pretty then string.rep("  ", depth) else ""
	local parts: { string } = {}
	if is_array(value) then
		for i = 1, #value do
			table.insert(parts, pad .. encode(value[i], pretty, depth + 1))
		end
		if #parts == 0 then
			return "[]"
		end
		return "[" .. newline .. table.concat(parts, "," .. newline) .. newline .. close .. "]"
	end
	local keys: { string } = {}
	for key in value do
		table.insert(keys, tostring(key))
	end
	table.sort(keys)
	local separator = if pretty then ": " else ":"
	for _, key in keys do
		local item = value[key]
		if item == nil then
			item = value[tonumber(key)]
		end
		table.insert(parts, pad .. encode_string(key) .. separator .. encode(item, pretty, depth + 1))
	end
	if #parts == 0 then
		return "{}"
	end
	return "{" .. newline .. table.concat(parts, "," .. newline) .. newline .. close .. "}"
end

function json.encode(value: any, pretty: boolean?): string
	return encode(value, pretty == true, 0)
end

return json
