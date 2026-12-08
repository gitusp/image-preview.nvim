-- The images that the plugin has the GUI load: one per path or URL, with its id, and the buffers
-- that hold it (design.md id と unload, URL の画像).
local api = vim.api
local contract = require("image_preview.contract")
local remote = require("image_preview.remote")

local M = {}

---@class image_preview.Shown The id that the cells use, and the image's natural size in points.
---@field id integer
---@field width number
---@field height number
---@field unloaded true? The GUI let go of the id while no window showed a buffer that holds the
---image. The id stays taken: the cells keep it until the next reply (design.md id と unload).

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
-- The image of each id in use: one that the GUI holds or loads, or that the cells keep after the
-- GUI let go of it.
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

-- Frees the id of the cells. The GUI unloads it, unless it did when no window showed the image.
---@param shown image_preview.Shown
local function drop(shown)
	by_id[shown.id] = nil
	if not shown.unloaded then
		contract.unload(shown.id)
	end
end

-- The cells of the image change to `shown`: its users place them again, and then the old id goes
-- (design.md D7).
---@param shown image_preview.Shown?
local function show(img, shown)
	local old = img.shown
	img.shown = shown
	changed(img)
	if old then
		drop(old)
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

-- Whether a window in any tab page shows a buffer that holds the image.
local function in_view(img)
	for buf in pairs(img.holders) do
		if vim.fn.win_findbuf(buf)[1] then
			return true
		end
	end
	return false
end

-- The GUI lets go of the image, and of its load. The cells keep the id and the size, so the text
-- does not move when a window shows the image again (design.md id と unload).
local function park(img)
	if img.pending then
		unload(img.pending)
		img.pending = nil
		img.stamp = nil
	end
	local s = img.shown
	if s and not s.unloaded then
		contract.unload(s.id)
		s.unloaded = true
	end
end

-- While a window shows the image, loads it again if its file changed since the last load, or if
-- the GUI let go of it.
---@param img image_preview.Image
local function check(img)
	if not img.path or not in_view(img) then
		return
	end
	local st = stamp(img.path)
	if st ~= img.stamp or (img.shown and img.shown.unloaded and not img.pending) then
		load(img, st)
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

-- The cell size changed: the cells of every image change.
local function resized()
	for _, img in pairs(images) do
		if img.shown then
			changed(img)
		end
	end
end

-- buf lets go of the image. With no holder left, the image is dropped: its fetch stops, and its ids
-- go. The caller has taken buf's cells of it away.
---@param img image_preview.Image
---@param buf integer
function M.release(img, buf)
	img.holders[buf] = nil
	if next(img.holders) then
		if not in_view(img) then
			park(img)
		end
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
		drop(img.shown)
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

-- Whether a buffer in bufs holds the image.
---@param bufs table<integer, true>
local function held_in(img, bufs)
	for buf in pairs(img.holders) do
		if bufs[buf] then
			return true
		end
	end
	return false
end

-- The windows show other buffers. After the redraw, the GUI lets go of the images that no window
-- shows, and loads again those of the buffers in came, which were in no window. Not in on_end: a
-- check can fire ImagePreviewChanged, whose users may change text and windows (design.md D15).
---@param came table<integer, true>
local function sync(came)
	vim.schedule(function()
		for _, img in pairs(images) do
			if not in_view(img) then
				park(img)
			elseif held_in(img, came) then
				check(img)
			end
		end
	end)
end

-- Has the GUI's replies, its cell size, the focus, and the windows reach the images, and defines
-- the marker's group. The API needs them with no image file's buffer too.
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
	-- The buffers that the windows of every tab page showed at the last redraw.
	---@type table<integer, true>
	local in_windows = {}
	-- The GUI keeps only the images that a window shows (design.md 置き直す時機). nvim calls on_end
	-- on each redraw, even where it skips BufWinEnter and BufHidden: in an autocmd that is not nested
	-- (design.md D15). By sync, the buffer that took a window's place held its images, which
	-- markdown-style.nvim does in its provider's on_start: an image it shares stays.
	api.nvim_set_decoration_provider(api.nvim_create_namespace("image_preview.images"), {
		on_end = function()
			local now, came, moved = {}, {}, false
			for _, win in ipairs(api.nvim_list_wins()) do
				local buf = api.nvim_win_get_buf(win)
				now[buf] = true
				if not in_windows[buf] then
					came[buf] = true
					moved = true
				end
			end
			for buf in pairs(in_windows) do
				moved = moved or not now[buf]
			end
			in_windows = now
			if moved then
				sync(came)
			end
		end,
	})
end

return M
