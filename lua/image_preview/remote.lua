-- Saves the image of an http or https URL to a file that the GUI can read (design.md URL の画像).
local M = {}

---@type table<string, string>
local saved_path = {}

---@class image_preview.Fetch
---@field url string
---@field done fun(path: string?)
---@field proc vim.SystemObj?

---@type table<string, image_preview.Fetch>
local fetches = {}
---@type image_preview.Fetch[]
local queue = {}
local running = 0
local LIMIT = 4

local pump

---@param f image_preview.Fetch
local function start(f)
	local path = vim.fn.tempname()
	f.proc = vim.system({
		"curl",
		"--disable",
		"--globoff",
		"--silent",
		"--show-error",
		"--fail",
		"--location",
		"--max-redirs",
		"5",
		"--proto",
		"=http,https",
		"--proto-redir",
		"=http,https",
		"--connect-timeout",
		"10",
		"--max-time",
		"60",
		"--max-filesize",
		"67108864",
		"--output",
		path,
		"--url",
		f.url,
	}, {}, function(result)
		vim.schedule(function()
			running = running - 1
			local canceled = fetches[f.url] ~= f
			if canceled then
				os.remove(path)
			else
				fetches[f.url] = nil
				-- vim.system reports a curl that another process killed with code 0 (design.md URL の画像).
				if result.code == 0 and result.signal == 0 then
					saved_path[f.url] = path
					f.done(path)
				else
					os.remove(path)
					f.done(nil)
				end
			end
			pump()
		end)
	end)
	running = running + 1
end

function pump()
	while running < LIMIT and #queue > 0 do
		local f = table.remove(queue, 1)
		if fetches[f.url] == f then
			start(f)
		end
	end
end

-- Calls done with the file of the URL's image once it is saved, or with nil when it cannot be.
-- done runs on the main loop, maybe before fetch returns.
---@param url string
---@param done fun(path: string?)
function M.fetch(url, done)
	local path = saved_path[url]
	if path and vim.uv.fs_stat(path) then
		done(path)
		return
	end
	local f = { url = url, done = done }
	fetches[url] = f
	table.insert(queue, f)
	pump()
end

-- Stops the URL's fetch: a running curl is killed, and a waiting one never starts. Nothing is saved,
-- and done is not called.
---@param url string
function M.cancel(url)
	local f = fetches[url]
	fetches[url] = nil
	if f and f.proc then
		f.proc:kill("sigterm")
	end
end

return M
