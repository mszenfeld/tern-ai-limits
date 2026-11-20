-- Runs every tests/*_test.luau under Lune, from the repository root:
--   lune run tests/run
local fs = require("@lune/fs")
local process = require("@lune/process")
local t = require("./support/t")

local names: { string } = {}
for _, name in fs.readDir("tests") do
	if string.match(name, "_test%.luau$") then
		table.insert(names, name)
	end
end
table.sort(names)
for _, name in names do
	require("./" .. string.gsub(name, "%.luau$", ""))
end

process.exit(if t.run() > 0 then 1 else 0)
