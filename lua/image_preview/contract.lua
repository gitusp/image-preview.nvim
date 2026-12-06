-- The plugin's side of neovim-gui's image contract: the GUI's channel and cell size, the cells'
-- strings, and the load and unload notifications (design.md GUI の約束のあらまし, 約束を確かめる).
local api = vim.api

local M = {}

M.GROUP = "NeovimGuiImage"

-- The numbers a cell's string holds are below this: two digits of base 112.
M.LIMIT = 112 * 112

---@type integer? The GUI's channel.
M.chan = nil
-- The cell size in points.
M.cell_width, M.cell_height = 0, 0

-- A positive, finite number from an attribute's string, or nil.
---@return number?
local function positive(value)
	local n = type(value) == "string" and tonumber(value) or nil
	if n and n > 0 and n < math.huge then
		return n
	end
end

-- The cell size in a client's attributes, when they follow version 1 of the contract.
---@return number?, number?
local function cell_size(attrs)
	if type(attrs) ~= "table" or attrs.neovim_gui_image ~= "1" then
		return nil
	end
	local w, h = positive(attrs.neovim_gui_cell_width), positive(attrs.neovim_gui_cell_height)
	if w and h then
		return w, h
	end
end

-- Finds the first attached UI that follows the contract, and keeps its channel and cell size.
---@return boolean
function M.find()
	for _, ui in ipairs(api.nvim_list_uis()) do
		local client = ui.chan and ui.chan > 0 and api.nvim_get_chan_info(ui.chan).client
		local w, h = cell_size(client and client.attributes)
		if w then
			M.chan, M.cell_width, M.cell_height = ui.chan, w, h
			return true
		end
	end
	return false
end

-- Reads the cell size again from the GUI's attributes. Returns whether it changed. A value that
-- cannot be read leaves the size as it was.
---@return boolean
function M.update(attrs)
	local w, h = cell_size(attrs)
	if not w or (w == M.cell_width and h == M.cell_height) then
		return false
	end
	M.cell_width, M.cell_height = w, h
	return true
end

function M.define()
	-- A marker needs an attribute of its own to reach the GUI, and must not be a link.
	api.nvim_set_hl(0, M.GROUP, { bold = true })
end

-- C and R for an image of a natural size, in a window of `text_width` columns and `text_height`
-- rows, in the order of the contract's formula (design.md 置き場所). R stays below the window's
-- rows, so that nvim can show all of it, and below what a cell's string can hold.
---@return integer cols, integer rows
function M.placement(width, height, text_width, text_height)
	local fit = math.floor((text_height - 1) * M.cell_height * width / (height * M.cell_width))
	local cols = math.min(math.ceil(width / M.cell_width), text_width, math.max(1, fit))
	local drawn = math.min(cols * M.cell_width, width)
	local rows = math.ceil(drawn * height / width / M.cell_height)
	return cols, math.min(rows, M.LIMIT)
end

-- The UTF-8 of U+0300 + d, for each digit d of base 112.
local DIGITS = {}
for d = 0, 111 do
	local cp = 0x300 + d
	DIGITS[d] = string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
end

local function digits(v)
	return DIGITS[math.floor(v / 112)] .. DIGITS[v % 112]
end

-- Appends to `out` the virt_lines of image `id` placed in `cols` × `rows` cells: row r holds the
-- cells (r, 0) to (r, cols - 1), each a blank and the digits of id, r, c and cols.
---@param out table
function M.lines(id, cols, rows, out)
	local head = " " .. digits(id)
	local tails = {}
	local width = digits(cols)
	for c = 0, cols - 1 do
		tails[c + 1] = digits(c) .. width
	end
	for r = 0, rows - 1 do
		local cell = head .. digits(r)
		local cells = {}
		for c = 1, cols do
			cells[c] = cell .. tails[c]
		end
		out[#out + 1] = { { table.concat(cells), M.GROUP } }
	end
end

function M.load(id, path)
	pcall(vim.rpcnotify, M.chan, "neovim_gui_image_load", id, path)
end

function M.unload(id)
	pcall(vim.rpcnotify, M.chan, "neovim_gui_image_unload", id)
end

return M
