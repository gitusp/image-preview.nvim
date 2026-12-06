-- Images in nvim's windows, on GUIs that follow neovim-gui's image contract. docs/design.md is the
-- specification.
local M = {}

local started = false

---@param opts table? No options yet.
function M.setup(opts)
	vim.validate("opts", opts, "table", true)
	if started then
		return
	end
	started = true
	-- Without either, the plugin does nothing at all (design.md 約束を確かめる).
	if not vim.api.nvim__ns_set or not require("image_preview.contract").find() then
		return
	end
	require("image_preview.layout").start()
end

return M
