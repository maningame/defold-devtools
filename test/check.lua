-- A tiny check helper for the plain Lua tests: eq(name, got, want), done(title)
local M = { count = 0 }

function M.eq(name, got, want)
	M.count = M.count + 1

	if got ~= want then
		error(string.format("%s: got %q, want %q", name, tostring(got), tostring(want)), 2)
	end
end

function M.done(title)
	print(string.format("%s: %d checks", title, M.count))
end

return M
