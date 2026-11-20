--!strict
-- A minimal test harness for Lune. Absent fields equal JSON null, so a
-- table missing a key compares equal to one holding nil there.

local t = {}

type Case = { name: string, fn: () -> () }

local cases: { Case } = {}
local current: string? = nil

local function describe(value: any): string
	if type(value) == "string" then
		return string.format("%q", value)
	end
	return tostring(value)
end

-- The first path where `a` and `b` differ, or nil when they are equal.
local function diff(a: any, b: any, path: string): string?
	if type(a) ~= "table" or type(b) ~= "table" then
		if a == b then
			return nil
		end
		if type(a) == "number" and type(b) == "number" and a ~= a and b ~= b then
			return nil
		end
		return path .. ": got " .. describe(a) .. ", expected " .. describe(b)
	end
	local keys: { [any]: boolean } = {}
	for k in a do
		keys[k] = true
	end
	for k in b do
		keys[k] = true
	end
	local sorted: { any } = {}
	for k in keys do
		table.insert(sorted, k)
	end
	table.sort(sorted, function(x, y)
		return tostring(x) < tostring(y)
	end)
	for _, k in sorted do
		local found = diff(a[k], b[k], path .. "." .. tostring(k))
		if found then
			return found
		end
	end
	return nil
end

function t.test(name: string, fn: () -> ())
	table.insert(cases, { name = name, fn = fn })
end

function t.eq(actual: any, expected: any, label: string?)
	local found = diff(actual, expected, label or "value")
	if found then
		error(found, 2)
	end
end

function t.truthy(value: any, label: string?)
	if not value then
		error((label or "value") .. " is not truthy: " .. describe(value), 2)
	end
end

function t.falsy(value: any, label: string?)
	if value then
		error((label or "value") .. " is truthy: " .. describe(value), 2)
	end
end

-- Runs every registered case, prints a summary and returns the failure count.
function t.run(): number
	local passed, failed = 0, 0
	local failures: { string } = {}
	for _, case in cases do
		current = case.name
		local ok, err = pcall(case.fn)
		if ok then
			passed += 1
		else
			failed += 1
			table.insert(failures, case.name .. "\n    " .. tostring(err))
		end
	end
	current = nil
	for _, line in failures do
		print("FAIL " .. line)
	end
	print(string.format("%d passed, %d failed", passed, failed))
	return failed
end

function t.current(): string?
	return current
end

return t
