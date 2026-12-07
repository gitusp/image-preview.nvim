-- Saves the image of an http or https URL to a file that the GUI can read (design.md URL の画像).
local M = {}

-- The URLs this nvim saved.
---@type table<string, true>
local saved = {}
-- Tells apart the temporary files of one nvim.
local count = 0

---@class image_preview.Fetch
---@field url string
---@field done fun(path: string?)
---@field proc vim.SystemObj? The curl. Nil while the fetch waits for a slot.

-- By URL, the fetch that waits or runs. cancel removes it at once; its curl may live until it exits.
---@type table<string, image_preview.Fetch>
local fetches = {}
-- The fetches that wait for a slot, oldest first. A canceled one stays and is skipped at its turn.
---@type image_preview.Fetch[]
local queue = {}
-- The curls alive, killed ones included until they exit.
local running = 0
local LIMIT = 4

local function dir()
	return vim.fs.joinpath(vim.fn.stdpath("cache"), "image-preview")
end

-- The file where the URL's image is saved.
function M.path(url)
	return vim.fs.joinpath(dir(), vim.fn.sha256(url))
end

local pump

---@param f image_preview.Fetch
local function start(f)
	local path = M.path(f.url)
	vim.fn.mkdir(dir(), "p")
	count = count + 1
	-- The GUI must not read a file that curl is still writing.
	local part = ("%s.%d.%d.part"):format(path, vim.fn.getpid(), count)
	local ok, proc = pcall(vim.system, {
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
		part,
		"--url",
		f.url,
	}, {}, function(result)
		vim.schedule(function()
			-- Before done, which can fetch again.
			running = running - 1
			if fetches[f.url] ~= f then
				-- Canceled.
				os.remove(part)
			else
				fetches[f.url] = nil
				-- vim.system reports a killed curl with code 0 (design.md URL の画像).
				if result.code == 0 and result.signal == 0 and os.rename(part, path) then
					saved[f.url] = true
					f.done(path)
				else
					os.remove(part)
					f.done(nil)
				end
			end
			pump()
		end)
	end)
	if ok then
		running = running + 1
		f.proc = proc
	else
		-- No curl.
		fetches[f.url] = nil
		f.done(nil)
	end
end

-- Starts the fetches that wait, in order, while a slot is free.
function pump()
	while running < LIMIT and #queue > 0 do
		local f = table.remove(queue, 1)
		if fetches[f.url] == f then
			start(f)
		end
	end
end

-- Calls done with the file of the URL's image once it is saved, or with nil when it cannot be.
-- done runs on the main loop, maybe before fetch returns. At most LIMIT curls run at once, and the
-- other URLs wait in the order they came.
---@param url string
---@param done fun(path: string?)
function M.fetch(url, done)
	local path = M.path(url)
	if saved[url] and vim.uv.fs_stat(path) then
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
