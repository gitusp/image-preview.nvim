-- Images in nvim's windows, on GUIs that follow neovim-gui's image contract. docs/design.md is the
-- specification.
local M = {}

local started = false

-- The version of the API below: 1 once setup started, with nvim__ns_set and a GUI that follows the
-- contract, else nil. It also tells that this plugin places no markdown image: markdown-style.nvim
-- places them, and only when this is 1 (design.md API). A new function keeps the version, and its
-- users check that it is there. The version changes only when a function's meaning does (D9).
---@type integer?
M.api = nil

---@param opts table? No options yet.
function M.setup(opts)
	vim.validate("opts", opts, "table", true)
	if started then
		return
	end
	started = true
	local api = vim.api
	local contract = require("image_preview.contract")
	-- Without either, the plugin does nothing at all (design.md 約束を確かめる).
	if not api.nvim__ns_set or not contract.find() then
		return
	end
	local images = require("image_preview.images")
	local group = api.nvim_create_augroup("image_preview", { clear = true })
	contract.define()
	api.nvim_create_autocmd("ColorScheme", { group = group, callback = contract.define })
	api.nvim_create_autocmd("User", {
		group = group,
		pattern = "NeovimGuiImage",
		callback = function(args)
			images.reply(args.data)
		end,
	})
	api.nvim_create_autocmd("ChanInfo", {
		group = group,
		callback = function()
			local info = vim.v.event.info
			if info and info.id == contract.chan and contract.update(info.client and info.client.attributes) then
				images.resized()
			end
		end,
	})
	api.nvim_create_autocmd("FocusGained", { group = group, callback = images.check_all })
	M.api = 1
	require("image_preview.layout").start()
end

-- The API for plugins that place images in their own virt_lines (design.md API). Call it only when
-- M.api is 1.

local SCHEMES = { http = true, https = true }

-- The image of src, held by buf: src is an absolute path, or an http or https URL. A new image
-- starts to load, or to fetch. A path that is no file is held, and loads once it is one.
---@param src string
---@param buf integer
---@return image_preview.Image
function M.hold(src, buf)
	vim.validate("src", src, "string")
	vim.validate("buf", buf, "number")
	local scheme = src:match("^(%a[%w+.-]*):")
	local url = scheme ~= nil and SCHEMES[scheme:lower()] == true
	if not url and src:sub(1, 1) ~= "/" then
		error("image_preview.hold: not an absolute path, nor an http or https URL: " .. src, 2)
	end
	return require("image_preview.images").hold(src, url, buf)
end

-- buf lets go of the image. With no buffer left that holds it, its fetch stops and the GUI unloads
-- it. The caller takes its cells of the image away first.
---@param img image_preview.Image
---@param buf integer
function M.release(img, buf)
	require("image_preview.images").release(img, buf)
end

-- Whether the GUI holds the image or loads it: letting go of it would load it again on the next
-- hold.
---@param img image_preview.Image
---@return boolean
function M.loaded(img)
	return require("image_preview.images").in_gui(img)
end

-- Why the GUI could not read the image, from its reply to the last load. Nil before the first
-- reply, after a reply that read it, and for a URL whose fetch failed. Each reply fires User
-- ImagePreviewChanged. Added after api 1: check that it is there.
---@param img image_preview.Image
---@return string?
function M.error(img)
	return img.error
end

-- The cells of the image as virt_lines: the widest placement within `width` × `height` cells, at
-- most the image's natural width and at least 1 column. #lines is R. Nil while the GUI does not
-- hold the image, and with no width. After User ImagePreviewChanged with data.src of the image, the lines
-- may differ: place them again before the autocmd returns.
---@param img image_preview.Image
---@param width integer
---@param height integer
---@return table[]?
function M.lines(img, width, height)
	local cols, rows = require("image_preview.images").fit(img, width, height)
	if not cols then
		return nil
	end
	local lines = {}
	require("image_preview.contract").lines(img.shown.id, cols, rows, lines)
	return lines
end

return M
