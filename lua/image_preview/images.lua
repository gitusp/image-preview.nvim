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
---@field path string? The file that the GUI reads: the key, or where the URL's image is saved. Nil
---until it is saved.
---@field stamp string? The file's stamp at the last load, nil when there was no file.
---@field shown image_preview.Shown? What the cells use.
---@field pending integer? The id of a load that the GUI has not answered.
---@field error string? The GUI's error for the last load, nil when the GUI read the file.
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

-- The next id in order that is not in use (design.md id と unload).
---@return integer
local function take_id(img)
	for _ = 1, contract.LIMIT do
		local id = next_id
		next_id = (next_id + 1) % contract.LIMIT
		if not by_id[id] then
			by_id[id] = img
			return id
		end
	end
	error("image_preview: every id is in use")
end

local function unload(id)
	by_id[id] = nil
	contract.unload(id)
end

-- The cells of the image change to `shown`: its users place them again, and then the GUI unloads
-- the old id (design.md D7).
---@param shown image_preview.Shown?
local function show(img, shown)
	local old = img.shown
	img.shown = shown
	changed(img)
	if old then
		unload(old.id)
	end
end

-- Has the GUI load the image's file as it is now, with a new id. The cells keep the old id until
-- the reply. Without a file, the cells go, and then the old id.
local function load(img, st)
	if img.pending then
		unload(img.pending)
		img.pending = nil
	end
	if st then
		img.pending = take_id(img)
		img.stamp = st
		contract.load(img.pending, img.path)
		return
	end
	img.stamp = nil
	if img.shown then
		show(img, nil)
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

local function check_all()
	for _, img in pairs(images) do
		check(img)
	end
end

-- The image of a key, held by buf. A new image starts to load, or to fetch.
---@param key string
---@param url boolean
---@param buf integer
---@return image_preview.Image
function M.hold(key, url, buf)
	local img = images[key]
	if not img then
		img = { key = key, path = not url and key or nil, holders = {} }
		images[key] = img
		if url then
			remote.fetch(key, function(path)
				img.path = path
				check(img)
			end)
		end
	end
	img.holders[buf] = true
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
	for _, img in pairs(images) do
		if img.shown then
			changed(img)
		end
	end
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
	if not img.path then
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
	local id = data.id
	local img = by_id[id]
	if not img or img.pending ~= id then
		return
	end
	img.pending = nil
	img.error = data.error
	if data.error then
		-- The GUI holds nothing for a load it failed.
		by_id[id] = nil
		show(img, nil)
	else
		show(img, { id = id, width = data.width, height = data.height })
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
			if info.id == contract.chan and contract.update(info.client.attributes) then
				resized()
			end
		end,
	})
	api.nvim_create_autocmd("FocusGained", { group = group, callback = check_all })
end

return M
