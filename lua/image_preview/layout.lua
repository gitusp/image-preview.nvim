-- Places the image of each image file's buffer in the windows that show it, and keeps it in step
-- with the windows, the cell size, and the GUI's replies (design.md 画像のファイルを開く, 置き場所,
-- 置き直す時機).
local api = vim.api
local contract = require("image_preview.contract")
local images = require("image_preview.images")

local M = {}

local group = api.nvim_create_augroup("image_preview", { clear = true })

-- The image of each image file's buffer, placed under its one row.
---@type table<integer, image_preview.Image>
local buffers = {}

---@class image_preview.View The mark of one window, in a namespace scoped to the window.
---@field ns integer
---@field buf integer The buffer that its mark is on.
---@field width integer? The text width it was laid out with, nil before.
---@field height integer? The text height it was laid out with, nil before.
---@field mark integer? The extmark.
---@field sig string? The id, C and R that the mark shows.

---@type table<integer, image_preview.View>
local views = {}

-- The columns and rows of a window's text: no number column, no winbar.
---@return integer width, integer height
local function text_size(win)
	local info = vim.fn.getwininfo(win)[1]
	if not info then
		return 0, 0
	end
	return info.width - info.textoff, info.height
end

-- Places the image of the view's buffer, unless it is placed so already.
---@param v image_preview.View
local function put(v)
	local img = buffers[v.buf]
	-- One text row stays: nvim keeps one in the window (design.md D5).
	local cols, rows = nil, nil
	if img then
		cols, rows = images.fit(img, v.width or 0, (v.height or 0) - 1)
	end
	local sig = cols and ("%d:%d:%d"):format(img.shown.id, cols, rows) or nil
	if sig == v.sig then
		return
	end
	v.sig = sig
	if not sig then
		api.nvim_buf_del_extmark(v.buf, v.ns, v.mark)
		v.mark = nil
		return
	end
	local lines = {}
	contract.lines(img.shown.id, cols, rows, lines)
	v.mark = api.nvim_buf_set_extmark(v.buf, v.ns, 0, 0, { id = v.mark, virt_lines = lines })
end

---@param v image_preview.View
local function clear_view(v)
	if api.nvim_buf_is_valid(v.buf) then
		api.nvim_buf_clear_namespace(v.buf, v.ns, 0, -1)
	end
	v.mark, v.sig, v.width, v.height = nil, nil, nil, nil
end

-- Brings the view of a window in step with the buffer it shows and its text size.
local function sync(win)
	if not api.nvim_win_is_valid(win) then
		return
	end
	local buf = api.nvim_win_get_buf(win)
	local v = views[win]
	if v and v.buf ~= buf then
		clear_view(v)
		v.buf = buf
	end
	if not buffers[buf] then
		return
	end
	if not v then
		local ns = api.nvim_create_namespace("image_preview.win" .. win)
		api.nvim__ns_set(ns, { wins = { win } })
		v = { ns = ns, buf = buf }
		views[win] = v
	end
	local width, height = text_size(win)
	if width ~= v.width or height ~= v.height then
		v.width, v.height = width, height
		put(v)
	end
end

local function sync_all(wins)
	for _, win in ipairs(wins) do
		sync(win)
	end
end

-- Stops placing the image in buf: its marks go, and then it lets go of the image.
local function detach(buf)
	local img = buffers[buf]
	if not img then
		return
	end
	buffers[buf] = nil
	for _, v in pairs(views) do
		if v.buf == buf then
			clear_view(v)
		end
	end
	images.release(img, buf)
end

-- Sets the one row of an image file's buffer: why the GUI could not read the file, or nothing.
---@param img image_preview.Image
local function set_row(buf, img)
	local text = img.error and img.error:gsub("\n", " ") or ""
	local old = api.nvim_buf_get_lines(buf, 0, -1, false)
	if #old == 1 and old[1] == text then
		return
	end
	local bo = vim.bo[buf]
	bo.modifiable = true
	-- nvim_buf_set_lines would move the row's marks below it, past the last row.
	api.nvim_buf_set_text(buf, 0, 0, #old - 1, #old[#old], { text })
	bo.modifiable = false
	bo.modified = false
end

-- The BufReadCmd of an image file: one blank row, and the file's image under it (design.md
-- 画像のファイルを開く).
local function open_file(buf)
	detach(buf)
	local bo = vim.bo[buf]
	bo.buftype = "nowrite"
	bo.swapfile = false
	bo.undolevels = -1
	local img = images.hold(vim.fs.normalize(api.nvim_buf_get_name(buf), { expand_env = false }), false, buf)
	buffers[buf] = img
	set_row(buf, img)
	bo.modifiable = false
	sync_all(vim.fn.win_findbuf(buf))
end

-- Places again the image of the image files' buffers whose image's cells changed: its shown, its
-- error, or the cell size.
---@param img image_preview.Image
images.on_change = function(img)
	for buf in pairs(img.holders) do
		if buffers[buf] == img then
			for _, v in pairs(views) do
				if v.buf == buf then
					put(v)
				end
			end
			set_row(buf, img)
		end
	end
end

local WIDTH_OPTIONS = { "number", "relativenumber", "numberwidth", "signcolumn", "foldcolumn", "statuscolumn" }
local IMAGE_FILES = { "*.png", "*.jpg", "*.jpeg", "*.gif", "*.heic", "*.heif", "*.webp", "*.tif", "*.tiff", "*.avif" }

function M.start()
	contract.define()
	local function autocmd(event, opts)
		opts.group = group
		api.nvim_create_autocmd(event, opts)
	end
	autocmd("ColorScheme", { callback = contract.define })
	autocmd("User", {
		pattern = "NeovimGuiImage",
		callback = function(args)
			images.reply(args.data)
		end,
	})
	autocmd("ChanInfo", {
		callback = function()
			local info = vim.v.event.info
			if info and info.id == contract.chan and contract.update(info.client and info.client.attributes) then
				images.resized()
			end
		end,
	})
	autocmd("BufReadCmd", {
		pattern = IMAGE_FILES,
		callback = function(args)
			open_file(args.buf)
		end,
	})
	autocmd({ "BufWinEnter", "WinNew" }, {
		callback = function()
			sync(api.nvim_get_current_win())
		end,
	})
	autocmd("BufUnload", {
		callback = function(args)
			detach(args.buf)
		end,
	})
	autocmd("WinClosed", {
		callback = function(args)
			local win = tonumber(args.match)
			local v = win and views[win]
			if v then
				clear_view(v)
				views[win] = nil
			end
		end,
	})
	autocmd("WinResized", {
		callback = function()
			sync_all(vim.v.event.windows)
		end,
	})
	-- nvim draws and flushes the resized screen right after VimResized, before WinResized.
	autocmd("VimResized", {
		callback = function()
			sync_all(api.nvim_list_wins())
		end,
	})
	autocmd("OptionSet", {
		pattern = WIDTH_OPTIONS,
		callback = function()
			sync_all(vim.v.option_type == "local" and { api.nvim_get_current_win() } or api.nvim_list_wins())
		end,
	})
	autocmd("FocusGained", { callback = images.check_all })
	-- The size can change with no event, as when 'signcolumn' is auto and a sign appears. on_end
	-- sees the new size before the flush, and the marks placed here are drawn in it.
	api.nvim_set_decoration_provider(api.nvim_create_namespace("image_preview.provider"), {
		on_end = function()
			sync_all(api.nvim_tabpage_list_wins(0))
		end,
	})
end

return M
