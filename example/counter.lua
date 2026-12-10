-- A module of the example game: a debugger client reloads it (`example.reload_modules`) and the example keeps the
-- same table with new functions
local M = {}

M.taps = 0

function M.tap()
	M.taps = M.taps + 1
	return M.taps
end

function M.label()
	return "taps: " .. M.taps
end

return M
