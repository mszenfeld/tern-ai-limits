--!strict
-- Pure helpers shared by every module: numbers, JSON shapes, UTC dates,
-- strings and paths. No `tern` global; dates never go through os.time(table).

local util = {}

-- Rounds like Python's round(x, digits) on binary floats (correctly rounded,
-- half-even on exact ties) and normalizes -0 to 0.
function util.round(x: number, digits: number): number
	local n = tonumber(string.format("%." .. digits .. "f", x))
	if n == nil or n == 0 then
		return 0
	end
	return n
end

-- The value when it is a finite number, else nil (NaN and ±inf excluded).
function util.finite(v: any): number?
	if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then
		return nil
	end
	return v
end

-- A table whose keys are exactly 1..n (n >= 0). An empty table counts as a
-- list: Tern and Lune decode `[]` and `{}` alike.
function util.is_list(v: any): boolean
	if type(v) ~= "table" then
		return false
	end
	local n = 0
	for key in v do
		if type(key) ~= "number" then
			return false
		end
		n += 1
	end
	for i = 1, n do
		if v[i] == nil then
			return false
		end
	end
	return true
end

-- A table usable as a JSON object: anything but a non-empty list.
function util.is_object(v: any): boolean
	if type(v) ~= "table" then
		return false
	end
	return next(v) == nil or not util.is_list(v)
end

-- A copy of a list of finite numbers, or nil for anything else. Copied
-- element by element: a list from tern.kv carries a protected metatable.
function util.numbers(v: any): { number }?
	if not util.is_list(v) then
		return nil
	end
	local out: { number } = table.create(#v)
	for index = 1, #v do
		local number = util.finite(v[index])
		if number == nil then
			return nil
		end
		out[index] = number
	end
	return out
end

-- Python truthiness for decoded JSON values.
function util.truthy(v: any): boolean
	if v == nil or v == false or v == 0 or v == "" then
		return false
	end
	if type(v) == "table" then
		return next(v) ~= nil
	end
	return true
end

-- Calendar arithmetic (proleptic Gregorian, days since 1970-01-01).

function util.days_from_civil(y: number, m: number, d: number): number
	local year = if m <= 2 then y - 1 else y
	local era = year // 400
	local yoe = year - era * 400
	local mp = (m + 9) % 12
	local doy = (153 * mp + 2) // 5 + d - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	return era * 146097 + doe - 719468
end

function util.civil_from_days(days: number): (number, number, number)
	local z = days + 719468
	local era = z // 146097
	local doe = z - era * 146097
	local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
	local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
	local mp = (5 * doy + 2) // 153
	local d = doy - (153 * mp + 2) // 5 + 1
	local m = if mp < 10 then mp + 3 else mp - 9
	local y = yoe + era * 400
	return (if m <= 2 then y + 1 else y), m, d
end

local MONTH_DAYS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

function util.days_in_month(y: number, m: number): number
	if m == 2 and ((y % 4 == 0 and y % 100 ~= 0) or y % 400 == 0) then
		return 29
	end
	return MONTH_DAYS[m]
end

-- The length of a subscription month of which only its end, `reset`, is
-- known. Some renew every 30 days, others on the same day of each month: the
-- longer of the two, as a window taken to open later than it did has no
-- place for its first readings, and so no chart.
function util.month_seconds(reset: number?): number
	local days = 30
	if reset ~= nil then
		local year, month, day = util.civil_from_days(reset // 86400)
		local before = if month == 1 then 31 else util.days_in_month(year, month - 1)
		-- A day the month before lacks, such as Feb 31, stands for its last.
		days = math.max(days, before, day)
	end
	return days * 86400
end

-- Python datetime's range: 0001-01-01 up to the end of 9999-12-31.
local MIN_TIME = -62135596800
local MAX_TIME = 253402300800

-- Whether `t` (epoch seconds) is a representable datetime.
function util.in_time_range(t: number): boolean
	return t >= MIN_TIME and t < MAX_TIME
end

-- Parses YYYY-MM-DD with an optional `T`/space time HH:MM[:SS[.fraction]] and
-- an optional zone Z, z, ±HH:MM or ±HHMM (none means UTC). Returns UTC epoch
-- seconds, or nil for anything else or out-of-range fields.
function util.parse_iso(s: any): number?
	if type(s) ~= "string" then
		return nil
	end
	local ys, mos, ds, rest = string.match(s, "^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$")
	if ys == nil or mos == nil or ds == nil or rest == nil then
		return nil
	end
	local year, month, day = tonumber(ys) :: number, tonumber(mos) :: number, tonumber(ds) :: number
	if year < 1 or month < 1 or month > 12 or day < 1 or day > util.days_in_month(year, month) then
		return nil
	end
	local seconds = 0
	if rest ~= "" then
		local sep = string.sub(rest, 1, 1)
		if sep ~= "T" and sep ~= "t" and sep ~= " " then
			return nil
		end
		local hs, ms, tail = string.match(rest, "^.(%d%d):(%d%d)(.*)$")
		if hs == nil or ms == nil or tail == nil then
			return nil
		end
		local hour, minute = tonumber(hs) :: number, tonumber(ms) :: number
		local second = 0
		local fraction = 0
		local ss, after = string.match(tail, "^:(%d%d)(.*)$")
		if ss ~= nil and after ~= nil then
			second = tonumber(ss) :: number
			tail = after
			local fs, after_fraction = string.match(tail, "^[%.,](%d+)(.*)$")
			if fs ~= nil and after_fraction ~= nil then
				fraction = tonumber("0." .. fs) :: number
				tail = after_fraction
			end
		end
		if hour > 23 or minute > 59 or second > 59 then
			return nil
		end
		local offset = 0
		if tail ~= "" and tail ~= "Z" and tail ~= "z" then
			local sign, oh, om = string.match(tail, "^([+-])(%d%d):?(%d%d)$")
			if sign == nil or oh == nil or om == nil then
				return nil
			end
			local offset_hours, offset_minutes = tonumber(oh) :: number, tonumber(om) :: number
			if offset_hours > 23 or offset_minutes > 59 then
				return nil
			end
			offset = (offset_hours * 3600 + offset_minutes * 60) * (if sign == "-" then -1 else 1)
		end
		seconds = hour * 3600 + minute * 60 + second + fraction - offset
	end
	return util.days_from_civil(year, month, day) * 86400 + seconds
end

-- A reading with no known deadline stays usable until its next poll.
function util.has_elapsed(value: any, now: number): boolean
	local deadline = util.parse_iso(value)
	return deadline ~= nil and deadline <= now
end

-- Only a SHA-256 digest, never the configuration it was derived from.
function util.is_binding(value: any): boolean
	return type(value) == "string" and #value == 64 and string.match(value, "^[0-9a-f]+$") ~= nil
end

-- YYYY-MM-DDTHH:MM:SSZ, flooring to whole seconds.
function util.iso_utc(t: number): string
	local whole = math.floor(t)
	local days = whole // 86400
	local secs = whole - days * 86400
	local y, m, d = util.civil_from_days(days)
	return string.format("%04d-%02d-%02dT%02d:%02d:%02dZ", y, m, d, secs // 3600, (secs % 3600) // 60, secs % 60)
end

-- Python str.title() for ASCII words; bytes of multibyte UTF-8 characters
-- count as word characters and stay unchanged.
function util.title_case(s: string): string
	local in_word = false
	local out = string.gsub(s, ".", function(c: string): string
		local byte = string.byte(c)
		if byte >= 0x80 then
			in_word = true
			return c
		end
		if string.match(c, "%a") then
			local cased = if in_word then string.lower(c) else string.upper(c)
			in_word = true
			return cased
		end
		in_word = false
		return c
	end)
	return out
end

function util.trim(s: string): string
	return (string.match(s, "^%s*(.-)%s*$")) :: string
end

-- A provider's name for a model or limit when it is safe to show: short and
-- plain, never a path or an address.
function util.display_label(raw: any): string?
	if type(raw) ~= "string" or #raw > 64 then
		return nil
	end
	local label = util.trim(raw)
	return if string.match(label, "^[%w][%w ._+%-]*$") ~= nil then label else nil
end

-- At most `max_chars` UTF-8 characters; a cut string ends with "…".
function util.truncate(s: string, max_chars: number): string
	local length = utf8.len(s)
	if length == nil then
		if #s <= max_chars then
			return s
		end
		return string.sub(s, 1, math.max(0, max_chars - 1)) .. "…"
	end
	if length <= max_chars then
		return s
	end
	if max_chars <= 1 then
		return "…"
	end
	local stop = utf8.offset(s, max_chars) :: number
	return string.sub(s, 1, stop - 1) .. "…"
end

-- Lexical os.path.abspath for absolute paths: collapses `//`, `.` and `..`
-- and strips a trailing `/`. Symlinks are not resolved.
function util.normalize_path(p: string): string
	local absolute = string.sub(p, 1, 1) == "/"
	local parts: { string } = {}
	for part in string.gmatch(p, "[^/]+") do
		if part == "." then
			continue
		elseif part == ".." then
			if #parts > 0 and parts[#parts] ~= ".." then
				table.remove(parts)
			elseif not absolute then
				table.insert(parts, part)
			end
		else
			table.insert(parts, part)
		end
	end
	local joined = table.concat(parts, "/")
	if absolute then
		return "/" .. joined
	end
	return if joined == "" then "." else joined
end

-- `~` → home, `~/x` → home/x; any other string must already be absolute.
-- Returns the normalized absolute path, or nil.
function util.expand_home(value: any, home: string): string?
	if type(value) ~= "string" then
		return nil
	end
	local path: string
	if value == "~" or string.sub(value, 1, 2) == "~/" then
		if string.sub(home, 1, 1) ~= "/" then
			return nil
		end
		path = home .. "/" .. string.sub(value, 3)
	elseif string.sub(value, 1, 1) == "/" then
		path = value
	else
		return nil
	end
	return util.normalize_path(path)
end

-- Percent-encodes every byte outside [A-Za-z0-9-._~].
function util.pct_encode(s: string): string
	local out = string.gsub(s, "[^%w%-%._~]", function(c: string): string
		return string.format("%%%02X", string.byte(c))
	end)
	return out
end

return util
