--!strict
-- SourceResult constructor: every result carries a `data` table.

local types = require("./types")

type SourceResult = types.SourceResult

local result = {}

function result.make(state: string, reason: string?, http_status: number?, data: { [string]: any }?): SourceResult
	return { state = state, reason = reason, http_status = http_status, data = data or {} }
end

return result
