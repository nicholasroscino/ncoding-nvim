local M = {}

-- Local state for marks (PR Number -> { FilePath -> Boolean })
local pr_marks = {}
local current_pr = nil
local inline_comments = {}
local ns_id = vim.api.nvim_create_namespace("gh_pr_inline_comments")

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
    if callback then callback(obj.stdout) end
  end)
end

-- Fetch inline comments
local function fetch_inline_comments(pr_number)
  inline_comments = {}
  local cmd = { "gh", "api", string.format("/repos/:owner/:repo/pulls/%s/comments", pr_number) }
  vim.system(cmd, { text = true }, function(obj)
    if obj.code ~= 0 then return end
    pcall(function()
      local comments = vim.json.decode(obj.stdout)
      local organized = {}
      for _, c in ipairs(comments) do
        local path = c.path
        if not organized[path] then organized[path] = { left = {}, right = {} } end
        
        local side = c.side == "RIGHT" and "right" or "left"
        local line = c.line or c.original_line
        if line then
          if not organized[path][side][line] then organized[path][side][line] = {} end
          table.insert(organized[path][side][line], c)
        end
      end
      inline_comments = organized
    end)
  end)
end

-- Wrap text to a specific width
local function wrap_text(text, width)
  local lines = {}
  for _, line in ipairs(vim.split(text, "\n")) do
    if #line <= width then
      table.insert(lines, line)
    else
      local current_line = ""
      for word in line:gmatch("%S+") do
        if #current_line + #word + 1 > width then
          table.insert(lines, current_line)
          current_line = word
        else
          if current_line == "" then current_line = word else current_line = current_line .. " " .. word end
        end
      end
      if current_line ~= "" then table.insert(lines, current_line) end
    end
  end
  return lines
end

-- Render inline comments in a buffer
function M.render_comments(bufnr, path, side)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)
  
  local file_comments = inline_comments[path]
  if not file_comments or not file_comments[side] then return end

  -- Calculate available width for wrapping
  local winid = vim.fn.bufwinid(bufnr)
  local win_width = winid ~= -1 and vim.api.nvim_win_get_width(winid) or 80
  local wrap_width = math.max(40, win_width - 15) -- Leave room for the box border and indentation

  for line, comments in pairs(file_comments[side]) do
    local extmark_line = line - 1
    local virt_lines = {}

    for i, c in ipairs(comments) do
      local author = c.user and c.user.login or (c.author and c.author.login or "ghost")
      
      table.insert(virt_lines, {
        { "  ╭─", "DiagnosticInfo" },
        { string.format(" 󰆈 @%s ", author), "DiagnosticOk" },
        { string.rep("─", math.min(20, wrap_width - #author - 10)), "DiagnosticInfo" },
      })
      
      local wrapped_lines = wrap_text(c.body or "", wrap_width)
      for _, bline in ipairs(wrapped_lines) do
        table.insert(virt_lines, {
          { "  │ ", "DiagnosticInfo" },
          { bline, "Normal" }
        })
      end
      
      table.insert(virt_lines, {
        { "  ╰" .. string.rep("─", math.min(wrap_width, 40)), "DiagnosticInfo" }
      })
      
      if i < #comments then
        table.insert(virt_lines, { { " ", "" } })
      end
    end
    
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, extmark_line, 0, {
      virt_lines = virt_lines,
      virt_lines_above = false,
      -- Store metadata for lookup
      id = comments[1].id
    })
  end
end

-- Jump to next/prev comment thread
function M.jump_comment(dir)
  local bufnr = vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local cur_line = cursor[1]
  
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns_id, 0, -1, {})
  if #marks == 0 then return end
  
  local target_line = nil
  if dir == "next" then
    for _, mark in ipairs(marks) do
      if mark[2] + 1 > cur_line then
        target_line = mark[2] + 1
        break
      end
    end
    if not target_line then target_line = marks[1][2] + 1 end
  else
    for i = #marks, 1, -1 do
      local mark = marks[i]
      if mark[2] + 1 < cur_line then
        target_line = mark[2] + 1
        break
      end
    end
    if not target_line then target_line = marks[#marks][2] + 1 end
  end
  
  if target_line then
    vim.api.nvim_win_set_cursor(0, { target_line, 0 })
  end
end

-- Floating Input Framework
function M.input_float(title, callback)
  local buf = vim.api.nvim_create_buf(false, true)
  local width = 60
  local height = 10
  
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = { { " " .. title .. " ", "DiagnosticOk" } },
    title_pos = "center"
  })
  
  vim.api.nvim_set_option_value("filetype", "markdown", { buf = buf })
  vim.cmd("startinsert")
  
  local function submit()
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local body = table.concat(lines, "\n")
    vim.api.nvim_win_close(win, true)
    if body and body ~= "" then callback(body) end
  end
  
  vim.keymap.set("n", "<CR>", submit, { buffer = buf })
  vim.keymap.set("n", "q", function() vim.api.nvim_win_close(win, true) end, { buffer = buf })
  vim.keymap.set("i", "<C-s>", submit, { buffer = buf })
end

-- Reply to a comment thread
function M.reply_comment()
  local bufnr = vim.api.nvim_get_current_buf()
  local line = vim.api.nvim_win_get_cursor(0)[1]
  
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns_id, {line-1, 0}, {line-1, -1}, { details = true })
  if #marks == 0 then
    vim.notify("No comment thread found on this line.", vim.log.levels.WARN)
    return
  end
  
  local thread_id = marks[1][4].id
  M.input_float("REPLY TO THREAD", function(body)
    gh_exec({ "api", "--method", "POST", string.format("/repos/:owner/:repo/pulls/%s/comments", current_pr), "-f", "body=" .. body, "-f", "in_reply_to=" .. thread_id }, function()
      vim.schedule(function()
        vim.notify("Reply transmitted.", vim.log.levels.INFO, { title = "GH Review" })
        fetch_inline_comments(current_pr)
      end)
    end)
  end)
end

-- Add a new comment
function M.add_new_comment()
  local lib = require("diffview.lib")
  local view = lib.get_current_view()
  if not view then return end
  
  local bufnr = vim.api.nvim_get_current_buf()
  local line = vim.api.nvim_win_get_cursor(0)[1]
  
  -- Determine file path and side from Diffview view
  local path, side_key
  for symbol, win in pairs(view.cur_layout) do
    if win.file and win.file.bufnr == bufnr then
      path = win.file.path
      side_key = symbol
      break
    end
  end
  
  if not path then return end
  local side = side_key == "a" and "LEFT" or "RIGHT"

  M.input_float("NEW COMMENT", function(body)
    gh_exec({ 
      "api", "--method", "POST", string.format("/repos/:owner/:repo/pulls/%s/comments", current_pr),
      "-f", "body=" .. body,
      "-f", "path=" .. path,
      "-f", "side=" .. side,
      "-i", "line=" .. line
    }, function()
      vim.schedule(function()
        vim.notify("Comment posted.", vim.log.levels.INFO, { title = "GH Review" })
        fetch_inline_comments(current_pr)
      end)
    end)
  end)
end

-- Submit a full review
function M.submit_review()
  vim.ui.select({
    "1. 🟢 Approve",
    "2. 💬 Comment Only",
    "3. 🔴 Request Changes"
  }, {
    prompt = "SUBMIT REVIEW FOR PR #" .. current_pr .. ":",
  }, function(choice)
    if not choice then return end
    local type = choice:match("Approve") and "--approve" or (choice:match("Request") and "--request-changes" or "--comment")
    
    M.input_float("REVIEW SUMMARY", function(body)
      gh_exec({ "pr", "review", current_pr, type, "-b", body }, function()
        vim.schedule(function()
          vim.notify("Review submitted successfully.", vim.log.levels.INFO, { title = "GH Review" })
        end)
      end)
    end)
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
  fetch_inline_comments(current_pr)
  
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

-- The Mission Briefing HUD
function M.show_dashboard(pr_number)
  vim.notify("Initializing Mission Briefing...", vim.log.levels.INFO, { title = "GH Review" })
  
  gh_exec({ "pr", "view", pr_number, "--json", "number,title,state,author,headRefName,baseRefName,mergeable,statusCheckRollup,reviews,body,comments" }, function(stdout)
    local data = vim.json.decode(stdout)
    
    vim.schedule(function()
      local approved, changes_req = 0, 0
      if data.reviews then
        for _, r in ipairs(data.reviews) do
          if r.state == "APPROVED" then approved = approved + 1 end
          if r.state == "CHANGES_REQUESTED" then changes_req = changes_req + 1 end
        end
      end
      
      local merge_status = data.mergeable == "MERGEABLE" and "🟢 Clean" or (data.mergeable == "CONFLICTING" and "🔴 Conflicts" or "🟡 Unknown")
      
      local ci_state = (data.statusCheckRollup and type(data.statusCheckRollup) == "table" and data.statusCheckRollup.state) or "UNKNOWN"
      local ci_str = "🟡 Pending/Unknown"
      if ci_state == "SUCCESS" then ci_str = "🟢 Passed" end
      if ci_state == "FAILURE" then ci_str = "🔴 Failed" end

      local buf = vim.api.nvim_create_buf(false, true)
      
      local screen_w = vim.opt.columns:get()
      local screen_h = vim.opt.lines:get()
      local width = math.floor(screen_w * 0.8)
      local height = math.floor(screen_h * 0.8)
      
      local win = vim.api.nvim_open_win(buf, true, {
        relative = "editor",
        row = math.floor((screen_h - height) / 2),
        col = math.floor((screen_w - width) / 2),
        width = width,
        height = height,
        style = "minimal",
        border = "double",
        title = " 🚀 MISSION BRIEFING ",
        title_pos = "center"
      })
      
      local separator = string.rep("═", width)
      local state_icon = data.state == "OPEN" and "󰊤" or (data.state == "MERGED" and "" or "󰅖")
      
      local lines = {
        string.format(" 󰈚 PR #%d: %s [%s %s]", data.number, data.title, state_icon, data.state),
        separator,
        string.format(" 󰄛 AUTHOR:   %s", data.author.login),
        string.format("  MERGE:    %s  %s", data.headRefName, data.baseRefName),
        string.format("  STATUS:   %s", merge_status),
        string.format(" 🚦 CI/CD:   %s", ci_str),
        string.format("  REVIEWS:  %d Approved, %d Requested", approved, changes_req),
        separator,
        " 󰦨 PAYLOAD (Description):",
        ""
      }
      
      -- Splitting body and handling empty body
      local body_lines = vim.split(data.body or "No description provided.", "\n")
      for _, line in ipairs(body_lines) do table.insert(lines, " " .. line) end
      
      -- Append Comments
      if data.comments and #data.comments > 0 then
        table.insert(lines, "")
        table.insert(lines, separator)
        table.insert(lines, string.format("  COMMUNICATIONS (%d):", #data.comments))
        table.insert(lines, "")
        
        for _, comment in ipairs(data.comments) do
          local author = comment.author and comment.author.login or "ghost"
          table.insert(lines, string.format("  👤 @%s:", author))
          local comment_body = vim.split(comment.body or "", "\n")
          for _, c_line in ipairs(comment_body) do
            table.insert(lines, "     " .. c_line)
          end
          table.insert(lines, "")
        end
      end
      
      -- Padding to keep footer at the bottom
      while #lines < height - 2 do table.insert(lines, "") end
      
      table.insert(lines, separator)
      table.insert(lines, " [d] Quick Diff  │  [c] Checkout Review  │  [b] Browser  │  [s] Submit Review  │  [q] Abort")
      
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      
      -- Buffer options
      vim.api.nvim_set_option_value("filetype", "markdown", { buf = buf })
      vim.api.nvim_set_option_value("modifiable", false, { buf = buf })
      vim.api.nvim_set_option_value("bufhidden", "wipe", { buf = buf })
      
      -- Highlights
      pcall(vim.api.nvim_buf_add_highlight, buf, -1, "DiffviewFilePanelTitle", 0, 0, -1)
      pcall(vim.api.nvim_buf_add_highlight, buf, -1, "DiffviewFilePanelTitle", 2, 0, -1)
      pcall(vim.api.nvim_buf_add_highlight, buf, -1, "DiffviewFilePanelTitle", 3, 0, -1)
      pcall(vim.api.nvim_buf_add_highlight, buf, -1, "DiffviewFilePanelTitle", 4, 0, -1)
      pcall(vim.api.nvim_buf_add_highlight, buf, -1, "DiffviewFilePanelCounter", #lines - 1, 0, -1)
      
      -- Keymaps
      local map_opts = { buffer = buf, nowait = true, noremap = true, silent = true }
      local close_hud = function()
        if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
      end
      
      local abort_and_return = function()
        close_hud()
        -- Return to the Telescope picker
        vim.schedule(function() M.picker() end)
      end
      
      vim.keymap.set("n", "q", abort_and_return, map_opts)
      vim.keymap.set("n", "<Esc>", abort_and_return, map_opts)
      
      vim.keymap.set("n", "d", function()
        close_hud()
        M.open_review(data.number, "quick")
      end, map_opts)
      
      vim.keymap.set("n", "c", function()
        close_hud()
        M.open_review(data.number, "checkout")
      end, map_opts)
      
      vim.keymap.set("n", "b", function()
        vim.fn.jobstart({ "gh", "pr", "view", tostring(data.number), "--web" })
      end, map_opts)

      vim.keymap.set("n", "s", function()
        M.submit_review()
      end, map_opts)
      
    end)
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
            -- Launch the Mission Briefing HUD instead of standard prompt
            M.show_dashboard(selection.value.number)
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
