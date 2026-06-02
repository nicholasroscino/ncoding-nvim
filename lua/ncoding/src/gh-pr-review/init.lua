local M = {}

-- Local state for marks (PR Number -> { FilePath -> Boolean })
local pr_marks = {}
local current_pr = nil

-- Utility to run GH commands
local function gh_exec(args, callback)
  local cmd = { "gh" }
  vim.list_extend(cmd, args)
  
  vim.system(cmd, { text = true }, function(obj)
    if obj.code ~= 0 then
      vim.schedule(function()
        vim.notify("GH Error: " .. (obj.stderr or "Unknown error"), vim.log.levels.ERROR)
      end)
      return
    end
    callback(obj.stdout)
  end)
end

-- Toggle mark for a file in a PR
function M.toggle_mark(pr_number, file_path)
  if not pr_number then 
    vim.notify("No active PR detected for marking", vim.log.levels.WARN)
    return 
  end
  local pr_key = tostring(pr_number)
  if not pr_marks[pr_key] then
    pr_marks[pr_key] = {}
  end
  
  local is_marked = not pr_marks[pr_key][file_path]
  pr_marks[pr_key][file_path] = is_marked
  
  -- Visually move the file in Diffview
  local lib = require("diffview.lib")
  local view = lib.get_current_view()
  if view and view.files then
    local files = view.files
    
    if is_marked then
      -- Move from working to staged
      for i, f in ipairs(files.working) do
        if f.path == file_path then
          table.insert(files.staged, table.remove(files.working, i))
          break
        end
      end
    else
      -- Move from staged to working
      for i, f in ipairs(files.staged) do
        if f.path == file_path then
          table.insert(files.working, table.remove(files.staged, i))
          break
        end
      end
    end
    
    -- Force Diffview to recalculate the trees and redraw the sidebar
    if files.update_file_trees then files:update_file_trees() end
    local panel = view.panel or view.file_panel
    if panel and panel.sync then panel:sync() end
  end
  
  local status = is_marked and "󰄬 REVIEWED" or "󰄱 UNREVIEWED"
  vim.notify(string.format("%s: %s", status, file_path), vim.log.levels.INFO, { title = "GH Review" })
end

function M.get_current_pr()
  return current_pr
end

-- Professional View: Using Diffview.nvim
function M.open_review(pr_number, mode)
  current_pr = tostring(pr_number)
  vim.notify("Fetching PR #" .. pr_number .. " details...", vim.log.levels.INFO, { title = "GitHub Review" })
  
  gh_exec({ "pr", "view", pr_number, "--json", "headRefName,baseRefName" }, function(stdout)
    local data = vim.json.decode(stdout)
    local head = data.headRefName
    local base = data.baseRefName
    
    if mode == "checkout" then
      vim.schedule(function()
        vim.notify("Checking out PR #" .. pr_number .. " locally...", vim.log.levels.INFO, { title = "GitHub Review" })
      end)
      gh_exec({ "pr", "checkout", pr_number }, function()
        vim.schedule(function()
          vim.notify("🚀 Launching Checkout Review vs " .. base, vim.log.levels.INFO, {
            title = "GH Review",
            render = "minimal",
          })
          -- Compare local working tree (now checked out to PR branch) to the base branch
          vim.cmd(string.format("DiffviewOpen origin/%s", base))
        end)
      end)
    else
      vim.schedule(function()
        vim.notify("🚀 Launching Quick Review: " .. base .. " ↔ " .. head, vim.log.levels.INFO, {
          title = "GH Review",
          render = "minimal",
        })
        -- Read-only comparison between remotes
        vim.cmd(string.format("DiffviewOpen origin/%s...origin/%s", base, head))
      end)
    end
  end)
end

function M.picker()
  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")
  local previewers = require("telescope.previewers")

  gh_exec({ "pr", "list", "--json", "number,title,author,updatedAt,body,state" }, function(stdout)
    local prs = vim.json.decode(stdout)
    
    vim.schedule(function()
      local entry_display = require("telescope.pickers.entry_display")
      local displayer = entry_display.create({
        separator = " ",
        items = {
          { width = 4 }, -- Status Icon
          { width = 4 }, -- Reviewed Mark
          { width = 7 }, -- Number
          { width = 50 }, -- Title
          { width = 15 }, -- Author
          { width = 10 }, -- State
        },
      })

      local make_display = function(entry)
        local state_icon = ""
        local state_hl = "TelescopeResultsIdentifier"
        
        if entry.value.state == "OPEN" then
          state_icon = "󰊤"
          state_hl = "DiagnosticOk" -- Green
        elseif entry.value.state == "CLOSED" then
          state_icon = "󰅖"
          state_hl = "DiagnosticError" -- Red
        elseif entry.value.state == "MERGED" then
          state_icon = ""
          state_hl = "DiagnosticInfo" -- Purple/Blue
        end

        -- Check if PR has any marked files (Mini-indicator)
        local pr_num = tostring(entry.value.number)
        local mark_icon = ""
        if pr_marks[pr_num] then
          local count = 0
          for _, v in pairs(pr_marks[pr_num]) do if v then count = count + 1 end end
          if count > 0 then mark_icon = "󰄬" end
        end

        return displayer({
          { state_icon, state_hl },
          { mark_icon, "DiagnosticOk" },
          { "#" .. entry.value.number, "TelescopeResultsNumber" },
          { entry.value.title, "TelescopeResultsNormal" },
          { "󰄛 " .. entry.value.author.login, "TelescopeResultsVariable" },
          { "[" .. entry.value.state .. "]", state_hl },
        })
      end

      pickers.new({}, {
        prompt_title = "  GITHUB REPOSITORY PROTOCOL",
        finder = finders.new_table({
          results = prs,
          entry_maker = function(entry)
            return {
              value = entry,
              display = make_display,
              ordinal = entry.title .. entry.author.login .. entry.number,
            }
          end,
        }),
        sorter = conf.generic_sorter({}),
        -- Futuristic Previewer
        previewer = previewers.new_buffer_previewer({
          title = "󰋽 SYSTEM DECRYPTED DATA",
          define_preview = function(self, entry)
            local lines = {
              " ╭──────────────────────────────────────────────────────────╮",
              string.format(" │  󰊤 TITLE: %-46s  │", entry.value.title:sub(1, 46)),
              string.format(" │  󰈚 NUMBER: #%-45d  │", entry.value.number),
              string.format(" │  󰄛 AUTHOR: %-46s  │", entry.value.author.login:sub(1, 46)),
              string.format(" │  󰃭 STATE:  %-46s  │", entry.value.state),
              " ╰──────────────────────────────────────────────────────────╯",
              "",
              " 󰦨  RAW BODY TRANSMISSION:",
              string.rep("━", vim.api.nvim_win_get_width(0) - 4),
              "",
            }
            vim.list_extend(lines, vim.split(entry.value.body or "", "\n"))
            vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
            vim.api.nvim_set_option_value("filetype", "markdown", { buf = self.state.bufnr })
          end,
        }),
        attach_mappings = function(prompt_bufnr, map)
          actions.select_default:replace(function()
            actions.close(prompt_bufnr)
            local selection = action_state.get_selected_entry()
            
            -- Ask user for the review mode
            vim.ui.select({
              "1. 🚀 Quick Review (Read-only, Fast)",
              "2. 📦 Checkout Review (Full LSP, Local Branch)"
            }, {
              prompt = "Choose Review Mode for PR #" .. selection.value.number .. ":",
            }, function(choice)
              if not choice then return end
              local mode = choice:match("^1") and "quick" or "checkout"
              M.open_review(selection.value.number, mode)
            end)
            
          end)
          return true
        end,
      }):find()
    end)
  end)
end

function M.setup()
  vim.api.nvim_create_user_command("GHPR", M.picker, { desc = "List GitHub PRs" })
end

return M
