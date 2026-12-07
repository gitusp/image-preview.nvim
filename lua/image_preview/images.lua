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
---@field fetch "running"|"failed"|nil Where the URL's fetch is, before the image is saved.
---@field holders table<integer, true> The buffers that hold the image.

---@type table<string, image_preview.Image>
local images = {}
-- The image of each id that the GUI holds or loads for the plugin.
---@type table<integer, image_preview.Image>
local by_id = {}
local next_id = 0

local function changed(img)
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
local function check(img)
	if img.path then
		local st = stamp(img.path)
		if st ~= img.stamp then
			load(img, st)
		end
	end
end

-- The images as they are now. A load can add images while the caller goes through them: a user of
-- User ImagePreviewChanged may read its text and hold what it names.
local function current()
	return vim.tbl_values(images)
end

local function check_all()
	for _, img in ipairs(current()) do
		if images[img.key] == img then
			check(img)
		end
	end
end

local function fetch(img)
	img.fetch = "running"
	remote.fetch(img.key, function(path)
		if path then
			img.fetch, img.path = nil, path
			check(img)
		else
			img.fetch = "failed"
		end
	end)
end

-- The image of a key, held by buf. A new image starts to load, or to fetch.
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
		fetch(img)
	end
	check(img)
	return img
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
local function resized()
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
local function reply(data)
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

-- Has the GUI's replies, its cell size, and the focus reach the images, and defines the marker's
-- group. The API needs them with no image file's buffer too.
function M.start()
	local group = api.nvim_create_augroup("image_preview", { clear = true })
	contract.define()
	api.nvim_create_autocmd("ColorScheme", { group = group, callback = contract.define })
	api.nvim_create_autocmd("User", {
		group = group,
		pattern = "NeovimGuiImage",
		callback = function(args)
			reply(args.data)
		end,
	})
	api.nvim_create_autocmd("ChanInfo", {
		group = group,
		callback = function()
			local info = vim.v.event.info
			if info and info.id == contract.chan and contract.update(info.client and info.client.attributes) then
				resized()
			end
		end,
	})
	api.nvim_create_autocmd("FocusGained", { group = group, callback = check_all })
end

return M
