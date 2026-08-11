return {
	{
		dir = "~/.config/nvim/lua/ncoding/src/formatter-selector",
		name = "formatter-selector",
		dependencies = {
			"stevearc/conform.nvim",
			"nvim-telescope/telescope.nvim",
		},
		config = function()
			require("ncoding.src.formatter-selector").setup()
		end,
	},
}
