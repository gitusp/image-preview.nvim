-- The images that the plugin has the GUI load: one per path or URL, with its id, and the buffers
-- that hold it (design.md id と unload, URL の画像).
local api = vim.api
local contract = require("image_preview.contract")
local remote = require("image_preview.remote")

local M = {}

---@class image_preview.Shown An image that the GUI holds, and its natural size in points.
---@field id integer
---@field width number
---@field height number

---@class image_preview.Image
---@field key string The absolute path, or the URL.
---@field url boolean
---@field path string? The file that the GUI reads: the key, or where the URL's image is saved. Nil
---until it is saved.
---@field stamp string? The file's stamp at the last load, nil when there was no file.
---@field shown image_preview.Shown? What the cells use.
---@field pending integer? The id of a load that the GUI has not answered.
---@field error string? The GUI's error for the last load, nil when the GUI read the file.
---@field fetch "deferred"|"running"|"failed"|nil Where the URL's fetch is, before the image is saved.
---@field holders table<integer, true> The buffers that hold the image.

---@type table<string, image_preview.Image>
local images = {}
-- The image of each id that the GUI holds or loads for the plugin.
---@type table<integer, image_preview.Image>
local by_id = {}
local next_id = 0

-- Called after an image's shown or error changed. The cells that used the old shown must be gone
-- when it returns.
---@type fun(img: image_preview.Image)
M.on_change = function() end

-- Tells that the image's cells changed: the hook first, then the users of the API, by User
-- ImagePreviewChanged. Each places its cells of the image again before it returns, so that no flush
-- shows the old id after its unload (design.md API).
local function changed(img)
	M.on_change(img)
	api.nvim_exec_autocmds("User", { pattern = "ImagePreviewChanged", data = { src = img.key }, modeline = false })
end

---@return string?
local function stamp(path)
	local st = vim.uv.fs_stat(path)
	if st and st.type == "file" then
		return ("%d.%d.%d"):format(st.mtime.sec, st.mtime.nsec, st.size)
	end
end

-- The next id in order that is not in use, or nil when all are (design.md id と unload).
---@return integer?
local function take_id(img)
	for _ = 1, contract.LIMIT do
		local id = next_id
		next_id = (next_id + 1) % contract.LIMIT
		if not by_id[id] then
			by_id[id] = img
			return id
		end
	end
end

local function unload(id)
	by_id[id] = nil
	contract.unload(id)
end

-- Has the GUI load the image's file as it is now, with a new id. The cells keep the old id until
-- the reply. Without a file, the cells go, and then the old id.
local function load(img, st)
	if img.pending then
		unload(img.pending)
		img.pending = nil
	end
	if st then
		local id = take_id(img)
		if id then
			img.stamp = st
			img.pending = id
			contract.load(id, img.path)
		end
		return
	end
	img.stamp = nil
	local shown = img.shown
	if shown then
		img.shown = nil
		changed(img)
		unload(shown.id)
	end
end

-- Loads the image again if its file changed since the last load.
---@param img image_preview.Image
function M.check(img)
	if img.path then
		local st = stamp(img.path)
		if st ~= img.stamp then
			load(img, st)
		end
	end
end

-- The images as they are now. A load can add images while the caller goes through them: the layout
-- reads the rows that wait when an image changes.
local function current()
	return vim.tbl_values(images)
end

function M.check_all()
	for _, img in ipairs(current()) do
		if images[img.key] == img then
			M.check(img)
		end
	end
end

local function fetch(img)
	img.fetch = "running"
	remote.fetch(img.key, function(path)
		if path then
			img.fetch, img.path = nil, path
			M.check(img)
		else
			img.fetch = "failed"
		end
	end)
end

-- The image of a key, held by buf. A new image starts to load, or to fetch. In insert mode, a URL
-- waits for M.fetch_deferred: each char of a URL being typed would fetch another URL.
---@param key string
---@param url boolean
---@param buf integer
---@return image_preview.Image
function M.hold(key, url, buf)
	local img = images[key]
	if not img then
		img = { key = key, url = url, path = not url and key or nil, holders = {} }
		images[key] = img
	end
	img.holders[buf] = true
	if img.url and not img.path and not img.fetch then
		if api.nvim_get_mode().mode:find("^[iR]") then
			img.fetch = "deferred"
		else
			fetch(img)
		end
	end
	M.check(img)
	return img
end

function M.fetch_deferred()
	for _, img in ipairs(current()) do
		if images[img.key] == img and img.fetch == "deferred" then
			fetch(img)
		end
	end
end

-- C and R of the widest placement of the image within `width` × `height` cells: at most its natural
-- width, and at least 1 column, even when 1 column is taller than `height` (design.md 置き場所).
-- Nil until the GUI holds the image, and with no width.
---@return integer?, integer?
function M.fit(img, width, height)
	local s = img.shown
	if not s or width < 1 then
		return nil
	end
	local fit = math.floor(height * contract.cell_height * s.width / (s.height * contract.cell_width))
	local cols = math.min(math.ceil(s.width / contract.cell_width), width, math.max(1, fit))
	return cols, contract.rows(s.width, s.height, cols)
end

-- The cell size changed: the cells of every image the GUI holds change.
function M.resized()
	for _, img in ipairs(current()) do
		if images[img.key] == img and img.shown then
			changed(img)
		end
	end
end

-- Whether the GUI holds the image, or loads it.
function M.in_gui(img)
	return img.shown ~= nil or img.pending ~= nil
end

-- buf lets go of the image. With no holder left, the image is dropped: its fetch stops, and the GUI
-- unloads it. The caller has taken buf's cells of it away.
---@param img image_preview.Image
---@param buf integer
function M.release(img, buf)
	img.holders[buf] = nil
	if next(img.holders) or images[img.key] ~= img then
		return
	end
	images[img.key] = nil
	if img.fetch == "running" then
		remote.cancel(img.key)
	end
	if img.pending then
		unload(img.pending)
		img.pending = nil
	end
	if img.shown then
		unload(img.shown.id)
		img.shown = nil
	end
end

-- The GUI's reply to a load: the data of a User NeovimGuiImage autocmd. A reply to an id that the
-- plugin does not wait for is old, and ignored.
function M.reply(data)
	local id = type(data) == "table" and data.id or nil
	local img = type(id) == "number" and by_id[id] or nil
	if not img or img.pending ~= id then
		return
	end
	img.pending = nil
	local old = img.shown
	local width, height = data.width, data.height
	if data.error == nil and type(width) == "number" and type(height) == "number" and width > 0 and height > 0 then
		img.shown = { id = id, width = width, height = height }
		img.error = nil
		changed(img)
	else
		img.shown = nil
		img.error = tostring(data.error or "no size in the reply")
		if data.error ~= nil then
			-- The GUI holds nothing for a load it failed.
			by_id[id] = nil
		else
			unload(id)
		end
		changed(img)
	end
	if old then
		unload(old.id)
	end
end

return M
