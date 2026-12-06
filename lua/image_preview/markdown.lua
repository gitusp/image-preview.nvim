-- Finds the images of a markdown buffer, and what their destinations name (design.md markdown
-- の画像を見つける).
local api = vim.api

local M = {}

---@class image_preview.Found
---@field row integer The row where the image's syntax ends.
---@field dest string The text of its link_destination.

-- The rows [first, last) that each parser reported changed since the last scan, when it reported
-- any. A parser cannot drop a callback, so each parser gets one, for as long as nvim keeps the
-- parser: the keys are weak, and a span does not hold its parser.
---@type table<vim.treesitter.LanguageTree, integer[]>
local changed = setmetatable({}, { __mode = "k" })

---@return vim.treesitter.LanguageTree?
local function parser_of(buf)
	local parser = vim.treesitter.get_parser(buf, "markdown", { error = false })
	if parser and not changed[parser] then
		local span = {}
		changed[parser] = span
		parser:register_cbs({
			on_changedtree = function(ranges)
				for _, r in ipairs(ranges) do
					-- A Range6 or a Range4.
					local first, last = r[1], (#r == 6 and r[4] or r[3]) + 1
					span[1], span[2] = math.min(span[1] or first, first), math.max(span[2] or last, last)
				end
			end,
		})
	end
	return parser
end

local inline_query ---@type vim.treesitter.Query?
local image_query ---@type vim.treesitter.Query?

-- Appends the images of an (inline) node to out, in the order of the text.
---@param out image_preview.Found[]
local function read_inline(buf, node, out)
	local sr, sc, er, ec = node:range()
	local lines = api.nvim_buf_get_lines(buf, sr, er + 1, false)
	if #lines == 0 then
		return
	end
	lines[#lines] = lines[#lines]:sub(1, ec)
	-- Blanks keep the columns of the rows.
	lines[1] = string.rep(" ", sc) .. lines[1]:sub(sc + 1)
	local text = table.concat(lines, "\n")
	if not text:find("![", 1, true) then
		return
	end
	-- As nvim's injection does, the inline parser does not see the `> ` and the indent of the
	-- continuation rows.
	for child in node:iter_children() do
		if child:type() == "block_continuation" then
			local row, c1, row2, c2 = child:range()
			if row == row2 and c2 > c1 then
				local k = row - sr + 1
				lines[k] = lines[k]:sub(1, c1) .. string.rep(" ", c2 - c1) .. lines[k]:sub(c2 + 1)
			end
		end
	end
	text = table.concat(lines, "\n")
	local parser = vim.treesitter.get_string_parser(text, "markdown_inline")
	local tree = parser:parse()[1]
	if not tree then
		return
	end
	image_query = image_query or vim.treesitter.query.parse("markdown_inline", "(image) @image")
	for _, image in image_query:iter_captures(tree:root(), text) do
		for child in image:iter_children() do
			if child:type() == "link_destination" then
				local _, _, row = image:range()
				out[#out + 1] = { row = sr + row, dest = vim.treesitter.get_node_text(child, text) }
				break
			end
		end
	end
end

-- Parses buf, and finds the images in the rows [first, last), widened to the rows that treesitter
-- reported changed and to whole (inline) nodes. Returns the widened rows and the images, whose
-- rows are all in them. A buffer without a markdown parser has none.
---@return integer first, integer last, image_preview.Found[] found
function M.scan(buf, first, last)
	local found = {}
	local parser = parser_of(buf)
	local tree = parser and parser:parse()[1]
	if not parser or not tree then
		return first, last, found
	end
	local span = changed[parser]
	if span[1] then
		first, last = math.min(first, span[1]), math.max(last, span[2])
		span[1], span[2] = nil, nil
	end
	last = math.min(last, api.nvim_buf_line_count(buf))
	if first >= last then
		return first, last, found
	end
	inline_query = inline_query or vim.treesitter.query.parse("markdown", "(inline) @inline")
	-- Read the nodes before widening: a row belongs to one (inline) node at most, so the widened
	-- rows hold no other node.
	local nodes = {}
	for _, node in inline_query:iter_captures(tree:root(), buf, first, last) do
		nodes[#nodes + 1] = node
	end
	for _, node in ipairs(nodes) do
		local sr, _, er, ec = node:range()
		if ec == 0 and er > sr then
			er = er - 1
		end
		first, last = math.min(first, sr), math.max(last, er + 1)
		read_inline(buf, node, found)
	end
	return first, last, found
end

-- What a destination names: the absolute path or the URL, and whether it is a URL. Nil for one the
-- plugin does not place. `dir` is the directory that a relative path starts from.
---@return string?, boolean?
function M.resolve(dest, dir)
	dest = dest:match("^<(.*)>$") or dest
	dest = dest:gsub("\\(%p)", "%1")
	local scheme = dest:match("^(%a[%w+.-]*):")
	if scheme then
		scheme = scheme:lower()
		if scheme == "http" or scheme == "https" then
			return dest, true
		end
		return nil
	end
	if dest == "" then
		return nil
	end
	local path = dest:gsub("%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end)
	if path:sub(1, 1) ~= "/" then
		path = vim.fs.joinpath(dir, path)
	end
	return vim.fs.normalize(path, { expand_env = false }), false
end

return M
