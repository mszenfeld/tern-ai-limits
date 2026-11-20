--!strict
-- Exact decimal sums for API cost amounts, replacing Hermes' Decimal.
-- A value is sign × digits × 10^exp, with `digits` a string of decimal digits.

local decimal = {}

export type Dec = { sign: number, digits: string, exp: number }

-- Bounds that keep aligned digit strings small; real cost amounts are far
-- inside them.
local MAX_DIGITS = 400
local MAX_EXP = 400

local function strip(digits: string): string
	local stripped = string.match(digits, "^0*(%d-)$") :: string
	return if stripped == "" then "0" else stripped
end

local function make(sign: number, digits: string, exp: number): Dec
	local d = strip(digits)
	return { sign = if d == "0" then 1 else sign, digits = d, exp = exp }
end

function decimal.zero(): Dec
	return { sign = 1, digits = "0", exp = 0 }
end

-- Parses a string or number (numbers through tostring, the shortest
-- round-trip form): optional sign, digits with an optional fraction and an
-- optional exponent. Surrounding whitespace is ignored. Anything else is nil.
function decimal.parse(value: any): Dec?
	local text: string
	if type(value) == "string" then
		text = value
	elseif type(value) == "number" then
		text = tostring(value)
	else
		return nil
	end
	text = string.match(text, "^%s*(.-)%s*$") :: string
	local sign_text, mantissa, exponent_text = string.match(text, "^([+-]?)([%d%.]+)(.*)$")
	if sign_text == nil or mantissa == nil or exponent_text == nil then
		return nil
	end
	local int_part, frac_part = string.match(mantissa, "^(%d*)%.?(%d*)$")
	if int_part == nil or frac_part == nil or (int_part == "" and frac_part == "") then
		return nil
	end
	local exp = 0
	if exponent_text ~= "" then
		local e = string.match(exponent_text, "^[eE]([+-]?%d+)$")
		if e == nil then
			return nil
		end
		exp = tonumber(e) :: number
	end
	local digits = strip(int_part .. frac_part)
	exp -= #frac_part
	if #digits > MAX_DIGITS or math.abs(exp) > MAX_EXP then
		return nil
	end
	return make(if sign_text == "-" then -1 else 1, digits, exp)
end

-- Compares two unsigned digit strings of equal length.
local function compare_equal_length(a: string, b: string): number
	if a == b then
		return 0
	end
	return if a < b then -1 else 1
end

local function pad_left(digits: string, length: number): string
	return string.rep("0", length - #digits) .. digits
end

local function add_digits(a: string, b: string): string
	local length = math.max(#a, #b)
	a, b = pad_left(a, length), pad_left(b, length)
	local out = table.create(length + 1)
	local carry = 0
	for i = length, 1, -1 do
		local sum = string.byte(a, i) + string.byte(b, i) - 96 + carry
		carry = sum // 10
		out[i + 1] = string.char(48 + sum % 10)
	end
	out[1] = if carry > 0 then string.char(48 + carry) else ""
	return table.concat(out)
end

-- a - b for unsigned digit strings with a >= b.
local function sub_digits(a: string, b: string): string
	local length = #a
	b = pad_left(b, length)
	local out = table.create(length)
	local borrow = 0
	for i = length, 1, -1 do
		local diff = string.byte(a, i) - string.byte(b, i) - borrow
		if diff < 0 then
			diff += 10
			borrow = 1
		else
			borrow = 0
		end
		out[i] = string.char(48 + diff)
	end
	return table.concat(out)
end

function decimal.add(a: Dec, b: Dec): Dec
	local exp = math.min(a.exp, b.exp)
	local ad = a.digits .. string.rep("0", a.exp - exp)
	local bd = b.digits .. string.rep("0", b.exp - exp)
	if a.sign == b.sign then
		return make(a.sign, add_digits(ad, bd), exp)
	end
	local length = math.max(#ad, #bd)
	ad, bd = pad_left(ad, length), pad_left(bd, length)
	local order = compare_equal_length(ad, bd)
	if order == 0 then
		return make(1, "0", exp)
	elseif order > 0 then
		return make(a.sign, sub_digits(ad, bd), exp)
	end
	return make(b.sign, sub_digits(bd, ad), exp)
end

-- Multiplies by 10^n.
function decimal.shift(d: Dec, n: number): Dec
	return { sign = d.sign, digits = d.digits, exp = d.exp + n }
end

-- Rounds half-even to two decimals once, as Python's round(Decimal, 2), and
-- returns the nearest double of that decimal string.
function decimal.to_cents(d: Dec): number
	local k = d.exp + 2
	local cents: string
	if k >= 0 then
		cents = d.digits .. string.rep("0", k)
	else
		local cut = -k
		local digits = pad_left(d.digits, math.max(#d.digits, cut + 1))
		local keep = string.sub(digits, 1, #digits - cut)
		local rest = string.sub(digits, #digits - cut + 1)
		local half = "5" .. string.rep("0", cut - 1)
		local order = compare_equal_length(rest, half)
		local last = string.byte(keep, #keep) - 48
		if order > 0 or (order == 0 and last % 2 == 1) then
			keep = add_digits(keep, "1")
		end
		cents = keep
	end
	cents = pad_left(strip(cents), 3)
	local text = string.sub(cents, 1, #cents - 2) .. "." .. string.sub(cents, -2)
	local value = tonumber(text) :: number
	if value == 0 then
		return 0
	end
	return if d.sign < 0 then -value else value
end

return decimal
