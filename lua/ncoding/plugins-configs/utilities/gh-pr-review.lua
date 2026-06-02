return {
  {
    "gh-pr-review",
    dir = "~/.config/nvim/lua/ncoding/src/gh-pr-review",
    cmd = { "GHPR" },
    config = function()
      require("ncoding.src.gh-pr-review").setup()
    end,
    keys = {
      { "<leader>gpr", "<cmd>GHPR<cr>", desc = "GitHub PR Review" },
    },
  },
}
