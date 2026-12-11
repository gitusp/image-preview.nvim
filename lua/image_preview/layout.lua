-- Places the image of each image file's buffer in the windows that show it, and keeps it in step
-- with the windows and with User ImagePreviewChanged. It uses only the public API, as another plugin
-- would (design.md 画像のファイルを開く, 置き場所, 置き直す時機).
local api = vim.api
local ip = require("image_preview")

local M = {}

local group = api.nvim_create_augroup("image_preview.layout", { clear = true })

---@class image_preview.File
---@field src string
---@field img image_preview.Image

---@type table<integer, image_preview.File>
local buffers = {}

---@class image_preview.View The mark of a window that shows an image file's buffer, in a namespace
---scoped to the window.
---@field ns integer
---@field buf integer
---@field width integer The text width it was placed with.
---@field height integer The text height it was placed with.

---@type table<integer, image_preview.View>
local views = {}

local MARK = 1

-- Places the image of the view's buffer, or takes it away while the API has no lines for it.
---@param v image_preview.View
local function put(v)
	-- One text row stays: nvim keeps one in the window (design.md D5).
	local lines = ip.lines(buffers[v.buf].img, v.width, v.height - 1)
	if lines then
		api.nvim_buf_set_extmark(v.buf, v.ns, 0, 0, { id = MARK, virt_lines = lines })
	else
		api.nvim_buf_del_extmark(v.buf, v.ns, MARK)
	end
end

local function drop(win)
	local v = views[win]
	views[win] = nil
	if v then
		api.nvim_buf_clear_namespace(v.buf, v.ns, 0, -1)
	end
end

-- Brings the view of a window in step with the buffer it shows and its text size: no number
-- column, no winbar.
local function sync(win)
	if not api.nvim_win_is_valid(win) then
		return
	end
	local buf = api.nvim_win_get_buf(win)
	local v = views[win] ---@type image_preview.View?
	if v and v.buf ~= buf then
		drop(win)
		v = nil
	end
	if not buffers[buf] then
		return
	end
	local info = vim.fn.getwininfo(win)[1]
	local width, height = info.width - info.textoff, info.height
	if v and v.width == width and v.height == height then
		return
	end
	if v then
		v.width, v.height = width, height
	else
		local ns = api.nvim_create_namespace("image_preview.win" .. win)
		api.nvim__ns_set(ns, { wins = { win } })
		v = { ns = ns, buf = buf, width = width, height = height }
		views[win] = v
	end
	put(v)
end

local function sync_all(wins)
	for _, win in ipairs(wins) do
		sync(win)
	end
end

-- Stops placing the image in buf: its marks go, and then it lets go of the image.
local function detach(buf)
	local f = buffers[buf]
	if not f then
		return
	end
	for win, v in pairs(views) do
		if v.buf == buf then
			drop(win)
		end
	end
	buffers[buf] = nil
	ip.release(f.img, buf)
end

-- Sets the one row of an image file's buffer: why the GUI could not read the file, or nothing.
---@param img image_preview.Image
local function set_row(buf, img)
	local err = ip.error(img)
	local text = err and err:gsub("\n", " ") or ""
	local old = api.nvim_buf_get_lines(buf, 0, 1, false)[1]
	if old == text then
		return
	end
	local bo = vim.bo[buf]
	bo.modifiable = true
	-- nvim_buf_set_lines would move the row's marks below it, past the last row.
	api.nvim_buf_set_text(buf, 0, 0, 0, #old, { text })
	bo.modifiable = false
	bo.modified = false
end

-- The BufReadCmd of an image file: one blank row, and the file's image under it (design.md
-- 画像のファイルを開く).
local function open_file(buf)
	local bo = vim.bo[buf]
	bo.buftype = "nowrite"
	bo.swapfile = false
	bo.undolevels = -1
	local src = vim.fs.normalize(api.nvim_buf_get_name(buf), { expand_env = false })
	local img = ip.hold(src, buf)
	buffers[buf] = { src = src, img = img }
	-- nvim detaches even where it skips BufUnload: in an autocmd that is not nested (design.md D15).
	api.nvim_buf_attach(buf, false, {
		on_detach = function()
			detach(buf)
		end,
	})
	set_row(buf, img)
	bo.modifiable = false
	sync_all(vim.fn.win_findbuf(buf))
end

local WIDTH_OPTIONS = { "number", "relativenumber", "numberwidth", "signcolumn", "foldcolumn", "statuscolumn" }
-- No leading /: oil.nvim matches these with glob2regpat against a name relative to the cwd.
local IMAGE_FILES = {
	"*.png", "*.jpg", "*.jpeg", "*.gif", "*.heic", "*.heif", "*.webp", "*.tif", "*.tiff", "*.avif",
}

function M.start()
	local function autocmd(event, opts)
		opts.group = group
		api.nvim_create_autocmd(event, opts)
	end
	autocmd("BufReadCmd", {
		pattern = IMAGE_FILES,
		callback = function(args)
			-- nvim's zip plugin reads a zip:// name, which *.png also matches.
			if args.match:sub(1, 1) == "/" then
				open_file(args.buf)
			end
		end,
	})
	autocmd("User", {
		pattern = "ImagePreviewChanged",
		callback = function(args)
			for buf, f in pairs(buffers) do
				if f.src == args.data.src then
					for _, v in pairs(views) do
						if v.buf == buf then
							put(v)
						end
					end
					set_row(buf, f.img)
				end
			end
		end,
	})
	-- The events place the marks before nvim draws the windows. on_end alone places the same cells,
	-- but nvim sends the GUI more bytes (design.md D12).
	autocmd({ "BufWinEnter", "WinNew" }, {
		callback = function()
			sync(api.nvim_get_current_win())
		end,
	})
	autocmd("WinClosed", {
		callback = function(args)
			drop(tonumber(args.match))
		end,
	})
	autocmd("WinResized", {
		callback = function()
			sync_all(vim.v.event.windows)
		end,
	})
	local function sync_every()
		sync_all(api.nvim_list_wins())
	end
	-- nvim draws and flushes the resized screen right after VimResized, before WinResized.
	autocmd("VimResized", { callback = sync_every })
	autocmd("OptionSet", { pattern = WIDTH_OPTIONS, callback = sync_every })
	-- The size can change with no event, as when 'signcolumn' is auto and a sign appears. on_end
	-- sees the new size before the flush, and the marks placed here are drawn in it.
	api.nvim_set_decoration_provider(api.nvim_create_namespace("image_preview.provider"), {
		on_end = function()
			sync_all(api.nvim_tabpage_list_wins(0))
		end,
	})
end

return M
