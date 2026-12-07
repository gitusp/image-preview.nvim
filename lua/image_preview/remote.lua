-- Saves the image of an http or https URL to a file that the GUI can read (design.md URL の画像).
local M = {}

-- The URLs this nvim saved.
---@type table<string, true>
local saved = {}
-- Tells apart the temporary files of one nvim.
local count = 0

local function dir()
	return vim.fs.joinpath(vim.fn.stdpath("cache"), "image-preview")
end

-- The file where the URL's image is saved.
function M.path(url)
	return vim.fs.joinpath(dir(), vim.fn.sha256(url))
end

-- Calls done with the file of the URL's image once it is saved, or with nil when it cannot be.
-- done runs on the main loop, maybe before fetch returns.
---@param url string
---@param done fun(path: string?)
function M.fetch(url, done)
	local path = M.path(url)
	if saved[url] and vim.uv.fs_stat(path) then
		done(path)
		return
	end
	vim.fn.mkdir(dir(), "p")
	count = count + 1
	-- The GUI must not read a file that curl is still writing.
	local part = ("%s.%d.%d.part"):format(path, vim.fn.getpid(), count)
	local ok = pcall(vim.system, {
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
		url,
	}, {}, function(result)
		vim.schedule(function()
			if result.code == 0 and os.rename(part, path) then
				saved[url] = true
				done(path)
			else
				os.remove(part)
				done(nil)
			end
		end)
	end)
	if not ok then
		-- No curl.
		done(nil)
	end
end

return M
