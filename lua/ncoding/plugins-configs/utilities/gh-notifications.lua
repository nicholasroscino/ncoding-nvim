return {
  {
    dir = "~/.config/nvim/lua/ncoding/src/gh-notifications",
    name = "gh-notifications",
    config = function()
      require("ncoding.src.gh-notifications").setup({
        interval = 60000, -- 1 minute
      })
    end,
  },
}
