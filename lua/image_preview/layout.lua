-- Places the images of buffers in the windows that show them, and keeps them in step with the
-- text, the windows, the cell size, and the GUI's replies (design.md 画像を置く行, 置き場所,
-- 置き直す時機).
local api = vim.api
local contract = require("image_preview.contract")
local images = require("image_preview.images")
local markdown = require("image_preview.markdown")

local M = {}

-- The anchors: one mark on each row that has images, in no window's namespace.
local anchors = api.nvim_create_namespace("image_preview.anchors")
local group = api.nvim_create_augroup("image_preview", { clear = true })

-- Marks that nvim deletes with their row, and does not bring back on undo.
local MARK = { invalidate = true, undo_restore = false }

---@class image_preview.Buffer
---@field file boolean Whether it is an image file's buffer, not a markdown one.
---@field rows table<integer, image_preview.Image[]> By anchor: the images of the anchor's row, in
---the order of the text.
---@field held table<image_preview.Image, true> The images it holds.
---@field dirty integer[]? The rows [first, last) of the text as it is now that changed and are not
---read yet.

---@type table<integer, image_preview.Buffer>
local buffers = {}

---@class image_preview.Placed
---@field id integer The extmark.
---@field sig string The id, C and R of each image it shows.

---@class image_preview.View The marks of one window, in a namespace scoped to the window.
---@field ns integer
---@field buf integer The buffer that its marks are on.
---@field width integer? The text width it was laid out with, nil before.
---@field height integer? The text height it was laid out with, nil before.
---@field placed table<integer, image_preview.Placed> By anchor.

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

-- Places the images of one row in a view, unless they are placed so already.
---@param v image_preview.View
---@param anchor integer
---@param imgs image_preview.Image[]?
local function put(v, anchor, imgs)
	local shown, sig = {}, {}
	for _, img in ipairs(imgs or {}) do
		local s = img.shown
		if s and v.width and v.width > 0 then
			local cols, rows = contract.placement(s.width, s.height, v.width, v.height)
			shown[#shown + 1] = { s.id, cols, rows }
			sig[#sig + 1] = ("%d:%d:%d"):format(s.id, cols, rows)
		end
	end
	sig = table.concat(sig, " ")
	local placed = v.placed[anchor]
	if (placed and placed.sig or "") == sig then
		return
	end
	if sig == "" then
		api.nvim_buf_del_extmark(v.buf, v.ns, placed.id)
		v.placed[anchor] = nil
		return
	end
	local row = api.nvim_buf_get_extmark_by_id(v.buf, anchors, anchor, {})[1]
	if not row then
		return
	end
	local lines = {}
	for _, s in ipairs(shown) do
		contract.lines(s[1], s[2], s[3], lines)
	end
	local opts = vim.tbl_extend("force", MARK, { id = placed and placed.id, virt_lines = lines })
	v.placed[anchor] = { id = api.nvim_buf_set_extmark(v.buf, v.ns, row, 0, opts), sig = sig }
end

---@param v image_preview.View
local function put_all(v)
	local b = buffers[v.buf]
	for anchor in pairs(v.placed) do
		if not (b and b.rows[anchor]) then
			put(v, anchor, nil)
		end
	end
	if b then
		for anchor, imgs in pairs(b.rows) do
			put(v, anchor, imgs)
		end
	end
end

---@param v image_preview.View
local function clear_view(v)
	if api.nvim_buf_is_valid(v.buf) then
		api.nvim_buf_clear_namespace(v.buf, v.ns, 0, -1)
	end
	v.placed, v.width, v.height = {}, nil, nil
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
		v = { ns = ns, buf = buf, placed = {} }
		views[win] = v
	end
	local width, height = text_size(win)
	if width ~= v.width or height ~= v.height then
		v.width, v.height = width, height
		put_all(v)
	end
end

local function sync_all(wins)
	for _, win in ipairs(wins) do
		sync(win)
	end
end

-- Takes a row's images away from the buffer and from every view.
local function drop_row(buf, b, anchor)
	b.rows[anchor] = nil
	pcall(api.nvim_buf_del_extmark, buf, anchors, anchor)
	for _, v in pairs(views) do
		if v.buf == buf and v.placed[anchor] then
			put(v, anchor, nil)
		end
	end
end

-- The buffer lets go of the images that its text no longer refers to and that the GUI does not
-- have. It keeps the others until it closes (design.md D3).
local function release_unreferenced(buf, b)
	local referenced = {}
	for _, imgs in pairs(b.rows) do
		for _, img in ipairs(imgs) do
			referenced[img] = true
		end
	end
	for img in pairs(b.held) do
		if not referenced[img] and not images.in_gui(img) then
			b.held[img] = nil
			images.release(img, buf)
		end
	end
end

local function same(a, b)
	if #a ~= #b then
		return false
	end
	for i = 1, #a do
		if a[i] ~= b[i] then
			return false
		end
	end
	return true
end

-- Reads the rows of a markdown buffer that changed since the last call, and places their images in
-- every view (design.md 置き直す時機).
local function refresh(buf)
	local b = buffers[buf]
	if not b or not b.dirty then
		return
	end
	local first, last, found = markdown.scan(buf, b.dirty[1], b.dirty[2])
	b.dirty = nil
	local name = api.nvim_buf_get_name(buf)
	local dir = name ~= "" and vim.fs.dirname(name) or vim.fn.getcwd()
	---@type table<integer, image_preview.Image[]>
	local want = {}
	for _, f in ipairs(found) do
		local key, url = markdown.resolve(f.dest, dir)
		if key then
			local img = images.hold(key, url --[[@as boolean]], buf)
			b.held[img] = true
			want[f.row] = want[f.row] or {}
			table.insert(want[f.row], img)
		end
	end
	-- The anchors that nvim deleted with their row, and the anchors of the rows read again whose
	-- images changed.
	for anchor, imgs in pairs(b.rows) do
		local row = api.nvim_buf_get_extmark_by_id(buf, anchors, anchor, {})[1]
		if not row then
			drop_row(buf, b, anchor)
		elseif row >= first and row < last then
			if want[row] and same(want[row], imgs) then
				want[row] = nil
			else
				drop_row(buf, b, anchor)
			end
		end
	end
	for row, imgs in pairs(want) do
		local anchor = api.nvim_buf_set_extmark(buf, anchors, row, 0, MARK)
		b.rows[anchor] = imgs
		for _, v in pairs(views) do
			if v.buf == buf then
				put(v, anchor, imgs)
			end
		end
	end
	release_unreferenced(buf, b)
end

-- Stops placing images in buf: its marks go, and then it lets go of its images.
local function detach(buf)
	local b = buffers[buf]
	if not b then
		return
	end
	buffers[buf] = nil
	api.nvim_clear_autocmds({ group = group, buffer = buf })
	for _, v in pairs(views) do
		if v.buf == buf then
			clear_view(v)
		end
	end
	if api.nvim_buf_is_valid(buf) then
		api.nvim_buf_clear_namespace(buf, anchors, 0, -1)
	end
	for img in pairs(b.held) do
		images.release(img, buf)
	end
end

local function attach(buf)
	-- Not the scratch buffers of plugins, as LSP hover and completion docs (design.md markdown
	-- の画像を見つける).
	if buffers[buf] or vim.bo[buf].buftype ~= "" then
		return
	end
	---@type image_preview.Buffer
	local b = { file = false, rows = {}, held = {}, dirty = { 0, api.nvim_buf_line_count(buf) } }
	buffers[buf] = b
	api.nvim_buf_attach(buf, false, {
		-- Reads nothing: nvim calls on_lines in the middle of some changes, and a parse of that text
		-- leaves the tree out of step with the buffer. The rows wait for refresh.
		on_lines = function(_, _, _, first, last_old, last_new)
			-- A detached buffer, or one attached again since, stops this callback.
			if buffers[buf] ~= b then
				return true
			end
			local delta = last_new - last_old
			local dirty = b.dirty or { first, last_old }
			b.dirty = { math.min(dirty[1], first), dirty[2] >= last_old and dirty[2] + delta or last_new }
		end,
		on_reload = function()
			if buffers[buf] == b then
				-- nvim replaced every row, and left the marks of the old rows where they were.
				for anchor in pairs(b.rows) do
					drop_row(buf, b, anchor)
				end
				b.dirty = { 0, api.nvim_buf_line_count(buf) }
				refresh(buf)
			end
		end,
		on_detach = function()
			if buffers[buf] == b then
				detach(buf)
			end
		end,
	})
	api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
		group = group,
		buffer = buf,
		callback = function()
			refresh(buf)
		end,
	})
	refresh(buf)
	sync_all(vim.fn.win_findbuf(buf))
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
	-- nvim_buf_set_lines would delete the row's marks, the anchor among them.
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
	---@type image_preview.Buffer
	local b = { file = true, rows = {}, held = {} }
	buffers[buf] = b
	local img = images.hold(vim.fs.normalize(api.nvim_buf_get_name(buf), { expand_env = false }), false, buf)
	b.held[img] = true
	set_row(buf, img)
	bo.modifiable = false
	b.rows[api.nvim_buf_set_extmark(buf, anchors, 0, 0, MARK)] = { img }
	sync_all(vim.fn.win_findbuf(buf))
end

-- Places again the rows that show an image whose shown or error changed, in every view.
---@param img image_preview.Image
images.on_change = function(img)
	for buf in pairs(img.holders) do
		local b = buffers[buf]
		if b then
			-- The rows read before the change, as nvim sends no TextChanged to a buffer that is not
			-- the current one.
			refresh(buf)
			for anchor, imgs in pairs(b.rows) do
				if vim.list_contains(imgs, img) then
					for _, v in pairs(views) do
						if v.buf == buf then
							put(v, anchor, imgs)
						end
					end
				end
			end
			if b.file then
				set_row(buf, img)
			end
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
				for win, v in pairs(views) do
					if api.nvim_win_is_valid(win) then
						put_all(v)
					end
				end
			end
		end,
	})
	autocmd("BufReadCmd", {
		pattern = IMAGE_FILES,
		callback = function(args)
			open_file(args.buf)
		end,
	})
	autocmd("FileType", {
		callback = function(args)
			local b = buffers[args.buf]
			if args.match == "markdown" then
				if not b and #vim.fn.win_findbuf(args.buf) > 0 then
					attach(args.buf)
				end
			elseif b and not b.file then
				detach(args.buf)
			end
		end,
	})
	autocmd("BufWinEnter", {
		callback = function(args)
			if not buffers[args.buf] and vim.bo[args.buf].filetype == "markdown" then
				attach(args.buf)
			end
			sync(api.nvim_get_current_win())
		end,
	})
	autocmd("WinNew", {
		callback = function()
			sync(api.nvim_get_current_win())
		end,
	})
	-- :saveas and :file move the directory that relative paths start from.
	autocmd("BufFilePost", {
		callback = function(args)
			local b = buffers[args.buf]
			if b and not b.file then
				b.dirty = { 0, api.nvim_buf_line_count(args.buf) }
				refresh(args.buf)
			end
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
	-- InsertLeave comes before TextChanged. The rows typed last are read first, so that a URL typed
	-- halfway is let go of, not fetched.
	autocmd("InsertLeave", {
		callback = function()
			for buf in pairs(buffers) do
				refresh(buf)
			end
			images.fetch_deferred()
		end,
	})
	api.nvim_set_decoration_provider(api.nvim_create_namespace("image_preview.provider"), {
		-- The rows that no TextChanged came for: a buffer other than the current one changed.
		on_start = function()
			for buf in pairs(buffers) do
				refresh(buf)
			end
		end,
		-- The size can change with no event, as when 'signcolumn' is auto and a sign appears.
		-- on_end sees the new size before the flush, and the marks placed here are drawn in it.
		on_end = function()
			sync_all(api.nvim_tabpage_list_wins(0))
		end,
	})
	for _, win in ipairs(api.nvim_list_wins()) do
		local buf = api.nvim_win_get_buf(win)
		if vim.bo[buf].filetype == "markdown" then
			attach(buf)
		end
	end
end

return M
