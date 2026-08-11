return {
  {
    "sindrets/diffview.nvim",
    cmd = { "DiffviewOpen", "DiffviewFileHistory" },
    opts = {
      enhanced_diff_hl = true,
      use_icons = true,
      icons = {
        folder_closed = "󰉋",
        folder_open = "󰉒",
      },
      signs = {
        fold_closed = "󰅂",
        fold_open = "󰅀",
        done = "󰄬",
      },
      view = {
        default = {
          winbar_info = true,
        },
      },
      keymaps = {
        view = {
          -- Allow toggling the sidebar from within the diff buffers
          { "n", "<tab>", function() require("diffview.actions").toggle_files() end, { desc = "Toggle sidebar" } },
          -- Move to next file
          { "n", "<s-tab>", function() require("diffview.actions").select_next_entry() end, { desc = "Next file" } },
          -- Open file in a new tab for deep LSP navigation
          { "n", "gf", function() require("diffview.actions").goto_file_tab() end, { desc = "Open file in new tab" } },
          
          -- Comment Interaction
          { "n", "]c", function() require("ncoding.src.gh-pr-review").jump_comment("next") end, { desc = "Next comment" } },
          { "n", "[c", function() require("ncoding.src.gh-pr-review").jump_comment("prev") end, { desc = "Prev comment" } },
          { "n", "r", function() require("ncoding.src.gh-pr-review").reply_comment() end, { desc = "Reply to comment" } },
          { "n", "cn", function() require("ncoding.src.gh-pr-review").add_new_comment() end, { desc = "Add new comment" } },
          { "n", "cx", function() require("ncoding.src.gh-pr-review").delete_draft_comment() end, { desc = "Delete draft comment" } },
          { "n", "cf", function() require("ncoding.src.gh-pr-review").comment_radar() end, { desc = "Comment Radar (Find)" } },
          
          -- Return to HUD
          { "n", "q", function() 
            vim.cmd("DiffviewClose")
            local gh_review = require("ncoding.src.gh-pr-review")
            if gh_review.get_current_pr() then
              gh_review.show_dashboard(gh_review.get_current_pr())
            end
          end, { desc = "Return to PR Dashboard" } },
        },
        file_panel = {
          -- Mark file as reviewed locally
          { "n", "m", function()
            local gh_review = require("ncoding.src.gh-pr-review")
            local lib = require("diffview.lib")
            local view = lib.get_current_view()
            if view then
              -- The file tree is typically in `view.panel` in newer Diffview versions
              local panel = view.panel or view.file_panel
              if panel and panel.get_item_at_cursor then
                local item = panel:get_item_at_cursor()
                if item and item.path then
                  gh_review.toggle_mark(gh_review.get_current_pr(), item.path)
                end
              end
            end
          end, { desc = "Toggle local reviewed mark" } },
          
          -- Select and auto-hide sidebar
          { "n", "<cr>", function()
            local actions = require("diffview.actions")
            actions.select_entry()
            vim.defer_fn(function()
              actions.toggle_files()
            end, 100)
          end, { desc = "Select entry and hide sidebar" } },

          -- Toggle sidebar manually
          { "n", "<tab>", function() require("diffview.actions").toggle_files() end, { desc = "Toggle sidebar" } },
          -- Move to next file
          { "n", "<s-tab>", function() require("diffview.actions").select_next_entry() end, { desc = "Next file" } },
          
          -- Return to HUD
          { "n", "q", function() 
            vim.cmd("DiffviewClose")
            local gh_review = require("ncoding.src.gh-pr-review")
            if gh_review.get_current_pr() then
              gh_review.show_dashboard(gh_review.get_current_pr())
            end
          end, { desc = "Return to PR Dashboard" } },
          
          -- Comment Radar
          { "n", "cf", function() require("ncoding.src.gh-pr-review").comment_radar() end, { desc = "Comment Radar (Find)" } },
        },
      },
      hooks = {
        diff_buf_read = function(bufnr, ctx)
          -- Custom futuristic highlights for the diff buffers
          vim.api.nvim_set_hl(0, "DiffAdd", { fg = "#7ed321", bg = "#1e2d1e", bold = true })
          vim.api.nvim_set_hl(0, "DiffDelete", { fg = "#ff5f5f", bg = "#2d1e1e", bold = true })
          vim.api.nvim_set_hl(0, "DiffChange", { fg = "#4a90e2", bg = "#1e252d" })
          vim.api.nvim_set_hl(0, "DiffText", { fg = "#ffffff", bg = "#4a90e2", bold = true })
          
          -- Render inline PR comments
          local lib = require("diffview.lib")
          local view = lib.get_current_view()
          if view and ctx and ctx.symbol then
            local gh_review = require("ncoding.src.gh-pr-review")
            local layout = view.cur_layout
            if layout and layout[ctx.symbol] and layout[ctx.symbol].file then
              local path = layout[ctx.symbol].file.path
              local side = ctx.symbol == "a" and "left" or "right"
              vim.defer_fn(function()
                gh_review.render_comments(bufnr, path, side)
              end, 50)
            end
          end
        end,
      },
    },
  },
}
