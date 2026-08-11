local M = {}

-- Local state for marks (PR Number -> { FilePath -> Boolean })
local pr_marks = {}
local current_pr = nil
local current_head_oid = nil
local inline_comments = {}
local draft_comments = {} -- { [pr_number] = { {path=..., line=..., side=..., body=...}, ... } }
local draft_replies = {} -- { [pr_number] = { {thread_id=..., path=..., line=..., side=..., body=...}, ... } }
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
  
  local file_comments = inline_comments[path] or { left = {}, right = {} }
  local my_side_comments = file_comments[side] or {}
  
  -- Merge API comments with local drafts for display
  local display_lines = {}
  for line, comments in pairs(my_side_comments) do
    display_lines[line] = {}
    for _, c in ipairs(comments) do table.insert(display_lines[line], c) end
  end
  
  if draft_comments[current_pr] then
    for _, dc in ipairs(draft_comments[current_pr]) do
      if dc.path == path and dc.side:lower() == side then
        if not display_lines[dc.line] then display_lines[dc.line] = {} end
        table.insert(display_lines[dc.line], { is_draft = true, body = dc.body, author = { login = "YOU" } })
      end
    end
  end
  
  if draft_replies[current_pr] then
    for _, dr in ipairs(draft_replies[current_pr]) do
      if dr.path == path and dr.side:lower() == side then
        if not display_lines[dr.line] then display_lines[dr.line] = {} end
        table.insert(display_lines[dr.line], { is_draft = true, body = dr.body, author = { login = "YOU" } })
      end
    end
  end
  
  -- Calculate available width for wrapping
  local winid = vim.fn.bufwinid(bufnr)
  local win_width = winid ~= -1 and vim.api.nvim_win_get_width(winid) or 80
  local wrap_width = math.max(40, win_width - 15) -- Leave room for the box border and indentation

  for line, comments in pairs(display_lines) do
    local extmark_line = line - 1
    local virt_lines = {}
    local thread_id = nil

    for i, c in ipairs(comments) do
      if c.id and not thread_id then thread_id = c.id end
      local author = c.user and c.user.login or (c.author and c.author.login or "ghost")
      local badge = c.is_draft and " [DRAFT]" or ""
      local hl_group = c.is_draft and "DiagnosticWarn" or "DiagnosticInfo"
      
      table.insert(virt_lines, {
        { "  ╭─", hl_group },
        { string.format(" 󰆈 @%s%s ", author, badge), c.is_draft and "DiagnosticWarn" or "DiagnosticOk" },
        { string.rep("─", math.max(1, math.min(20, wrap_width - #author - #badge - 10))), hl_group },
      })
      
      local wrapped_lines = wrap_text(c.body or "", wrap_width)
      for _, bline in ipairs(wrapped_lines) do
        table.insert(virt_lines, {
          { "  │ ", hl_group },
          { bline, "Normal" }
        })
      end
      
      table.insert(virt_lines, {
        { "  ╰" .. string.rep("─", math.min(wrap_width, 40)), hl_group }
      })
      
      if i < #comments then
        table.insert(virt_lines, { { " ", "" } })
      end
    end
    
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns_id, extmark_line, 0, {
      virt_lines = virt_lines,
      virt_lines_above = false,
      -- Store metadata for lookup
      id = thread_id
    })
  end
end

-- Telescope Comment Radar
function M.comment_radar()
  local lib = require("diffview.lib")
  local view = lib.get_current_view()
  if not view then
    vim.notify("Comment Radar requires an active Diffview PR session.", vim.log.levels.WARN)
    return
  end
  
  local all_comments = {}
  
  -- Gather published comments
  for path, sides in pairs(inline_comments) do
    for side, lines in pairs(sides) do
      for line, comments in pairs(lines) do
        for _, c in ipairs(comments) do
          table.insert(all_comments, {
            path = path,
            side = side,
            line = line,
            body = c.body,
            author = c.user and c.user.login or (c.author and c.author.login or "ghost"),
            is_draft = false
          })
        end
      end
    end
  end
  
  -- Gather draft comments
  if draft_comments[current_pr] then
    for _, c in ipairs(draft_comments[current_pr]) do
      table.insert(all_comments, {
        path = c.path,
        side = c.side:lower(),
        line = c.line,
        body = c.body,
        author = "YOU",
        is_draft = true
      })
    end
  end
  
  -- Gather draft replies
  if draft_replies[current_pr] then
    for _, c in ipairs(draft_replies[current_pr]) do
      table.insert(all_comments, {
        path = c.path,
        side = c.side:lower(),
        line = c.line,
        body = c.body,
        author = "YOU",
        is_draft = true
      })
    end
  end

  if #all_comments == 0 then
    vim.notify("No comments found in this PR.", vim.log.levels.INFO)
    return
  end

  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")
  local previewers = require("telescope.previewers")
  local putils = require("telescope.previewers.utils")

  pickers.new({}, {
    prompt_title = "📡 COMMENT RADAR",
    finder = finders.new_table({
      results = all_comments,
      entry_maker = function(entry)
        local badge = entry.is_draft and "[DRAFT] " or ""
        local text = string.format("%s@%s: %s", badge, entry.author, entry.body:gsub("\n", " "))
        return {
          value = entry,
          display = string.format("%-30s | %s", entry.path, text),
          ordinal = entry.path .. " " .. text,
        }
      end,
    }),
    sorter = conf.generic_sorter({}),
    previewer = previewers.new_buffer_previewer({
      title = "Code Preview",
      define_preview = function(self, entry, status)
        local filepath = entry.value.path
        local line = entry.value.line
        
        -- Try to read the local file
        local lines = {}
        if vim.fn.filereadable(filepath) == 1 then
          lines = vim.fn.readfile(filepath)
        else
          lines = { "File not found locally: " .. filepath, "Comment was left on line: " .. line }
        end
        
        vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
        
        -- Syntax highlighting
        putils.highlighter(self.state.bufnr, filepath)
        
        -- Highlight the specific line and center it
        if #lines > 0 then
          -- Safely clamp the line number to ensure it doesn't exceed the buffer's actual length
          local safe_line = math.max(1, math.min(line, #lines))
          
          pcall(vim.api.nvim_buf_add_highlight, self.state.bufnr, -1, "TelescopePreviewLine", safe_line - 1, 0, -1)
          pcall(vim.api.nvim_win_set_cursor, self.state.winid, { safe_line, 0 })
          -- Center the line in the preview window
          pcall(vim.api.nvim_win_call, self.state.winid, function()
            vim.cmd("normal! zz")
          end)

          -- Add virtual text for the comment right inside the previewer!
          local virt_lines = {}
          local badge = entry.value.is_draft and " [DRAFT]" or ""
          local hl_group = entry.value.is_draft and "DiagnosticWarn" or "DiagnosticInfo"
          
          table.insert(virt_lines, {
            { "  ╭─", hl_group },
            { string.format(" 󰆈 @%s%s ", entry.value.author, badge), entry.value.is_draft and "DiagnosticWarn" or "DiagnosticOk" },
            { string.rep("─", 20), hl_group },
          })
          
          local wrapped_lines = wrap_text(entry.value.body or "", 60)
          for _, bline in ipairs(wrapped_lines) do
            table.insert(virt_lines, {
              { "  │ ", hl_group },
              { bline, "Normal" }
            })
          end
          
          table.insert(virt_lines, {
            { "  ╰" .. string.rep("─", 40), hl_group }
          })
          
          pcall(vim.api.nvim_buf_set_extmark, self.state.bufnr, ns_id, safe_line - 1, 0, {
            virt_lines = virt_lines,
            virt_lines_above = false,
          })
        end
      end,
    }),
    attach_mappings = function(prompt_bufnr, map)
      actions.select_default:replace(function()
        actions.close(prompt_bufnr)
        local selection = action_state.get_selected_entry().value
        
        -- Find the file item in Diffview's FileDict
        local target_item = nil
        for _, category in ipairs({"working", "staged", "conflicting"}) do
          for _, item in ipairs(view.files[category] or {}) do
            if item.path == selection.path then
              target_item = item
              break
            end
          end
          if target_item then break end
        end
        
        if target_item then
          -- Instruct Diffview to open this file
          view:set_file(target_item, false)
          
          -- Wait for Diffview to arrange its buffers, then jump to the line
          vim.defer_fn(function()
            -- Ensure tree is hidden for maximum focus
            require("diffview.actions").toggle_files()
            
            -- Find the correct window for the 'side'
            local target_winid = nil
            local target_symbol = selection.side == "left" and "a" or "b"
            
            if view.cur_layout and view.cur_layout.windows then
              for _, win in ipairs(view.cur_layout.windows) do
                if win.symbol == target_symbol then
                  target_winid = win.id
                  break
                end
              end
            end
            
            if target_winid and vim.api.nvim_win_is_valid(target_winid) then
              vim.api.nvim_set_current_win(target_winid)
              -- Make sure line isn't out of bounds
              local line_count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(target_winid))
              local safe_line = math.max(1, math.min(selection.line, line_count))
              pcall(vim.api.nvim_win_set_cursor, target_winid, { safe_line, 0 })
              vim.cmd("normal! zz") -- Center screen
            end
          end, 200)
        else
          vim.notify("Could not locate file in Diffview.", vim.log.levels.WARN)
        end
      end)
      return true
    end,
  }):find()
end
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
  
  -- Virtual lines don't have their own cursor positions, so the user might be 
  -- resting their cursor on the line immediately above or below the comment block.
  -- We search a radius of 1 line around the cursor to find the closest thread.
  local search_start = math.max(0, line - 2)
  local search_end = line
  
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns_id, {search_start, 0}, {search_end, -1}, { details = true })
  if #marks == 0 then
    vim.notify("No comment thread found near this line.", vim.log.levels.WARN)
    return
  end
  
  -- Use the closest mark found in the radius
  local thread_id = marks[#marks][1]
  if not thread_id then return end

  local lib = require("diffview.lib")
  local view = lib.get_current_view()
  if not view then return end
  
  local path, side_key
  if view.cur_layout and view.cur_layout.windows then
    for _, win in ipairs(view.cur_layout.windows) do
      if win.file and win.file.bufnr == bufnr then
        path = win.file.path
        side_key = win.symbol
        break
      end
    end
  end
  if not path then return end
  
  -- We want to reply to the specific line the thread is attached to, 
  -- which is the line of the extmark itself (+1 because extmarks are 0-based)
  local thread_line = marks[#marks][2] + 1

  M.input_float("DRAFT REPLY", function(body)
    if not draft_replies[current_pr] then draft_replies[current_pr] = {} end
    table.insert(draft_replies[current_pr], {
      thread_id = thread_id,
      body = body,
      path = path,
      line = thread_line,
      side = side_key == "a" and "left" or "right"
    })
    
    vim.schedule(function()
      vim.notify("Draft reply saved.", vim.log.levels.INFO, { title = "GH Review" })
      M.render_comments(bufnr, path, side_key == "a" and "left" or "right")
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
  local path, side
  if view.cur_layout and view.cur_layout.windows then
    for _, win in ipairs(view.cur_layout.windows) do
      if win.file and win.file.bufnr == bufnr then
        path = win.file.path
        side = win.symbol == "a" and "LEFT" or "RIGHT"
        break
      end
    end
  end
  
  if not path then 
    vim.notify("Could not determine file path for comment. Are you in a diff buffer?", vim.log.levels.ERROR)
    return 
  end

  M.input_float("DRAFT NEW COMMENT", function(body)
    if not draft_comments[current_pr] then draft_comments[current_pr] = {} end
    table.insert(draft_comments[current_pr], {
      path = path,
      line = line,
      side = side,
      body = body
    })
    vim.schedule(function()
      vim.notify("Draft comment saved.", vim.log.levels.INFO, { title = "GH Review" })
      M.render_comments(bufnr, path, side:lower())
    end)
  end)
end

-- Delete a draft comment on the current line
function M.delete_draft_comment()
  local lib = require("diffview.lib")
  local view = lib.get_current_view()
  if not view then return end
  
  local bufnr = vim.api.nvim_get_current_buf()
  local line = vim.api.nvim_win_get_cursor(0)[1]
  
  local path, side_key
  if view.cur_layout and view.cur_layout.windows then
    for _, win in ipairs(view.cur_layout.windows) do
      if win.file and win.file.bufnr == bufnr then
        path = win.file.path
        side_key = win.symbol
        break
      end
    end
  end
  if not path then return end
  
  local side = side_key == "a" and "left" or "right"
  local deleted = false
  
  -- We check both the exact line and extmark lines (since replies are attached to thread line)
  local search_start = math.max(0, line - 2)
  local search_end = line
  local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns_id, {search_start, 0}, {search_end, -1}, { details = true })
  local thread_line = line
  if #marks > 0 then
    thread_line = marks[#marks][2] + 1
  end

  if draft_comments[current_pr] then
    for i = #draft_comments[current_pr], 1, -1 do
      local c = draft_comments[current_pr][i]
      if c.path == path and c.side:lower() == side and (c.line == line or c.line == thread_line) then
        table.remove(draft_comments[current_pr], i)
        deleted = true
      end
    end
  end

  if draft_replies[current_pr] then
    for i = #draft_replies[current_pr], 1, -1 do
      local r = draft_replies[current_pr][i]
      if r.path == path and r.side:lower() == side and (r.line == line or r.line == thread_line) then
        table.remove(draft_replies[current_pr], i)
        deleted = true
      end
    end
  end

  if deleted then
    vim.notify("Draft removed.", vim.log.levels.INFO, { title = "GH Review" })
    M.render_comments(bufnr, path, side)
  else
    vim.notify("No draft found here to remove.", vim.log.levels.WARN, { title = "GH Review" })
  end
end

-- Dual-Pane Review Summary UI
function M.review_summary_ui(title, callback)
  local width = math.floor(vim.o.columns * 0.8)
  local top_height = math.floor(vim.o.lines * 0.5)
  local bot_height = 10
  
  -- Gather draft comments to display
  local lines = {}
  local function append_drafts(drafts, label)
    if not drafts or #drafts == 0 then return end
    table.insert(lines, string.format("## 🚀 %s", label))
    for _, d in ipairs(drafts) do
      table.insert(lines, string.format("### 📄 %s (Line: %s)", d.path, d.line))
      table.insert(lines, "> " .. d.body:gsub("\n", "\n> "))
      
      -- Attempt to show surrounding code context
      if vim.fn.filereadable(d.path) == 1 then
        local file_lines = vim.fn.readfile(d.path)
        local start_line = math.max(1, d.line - 5)
        local end_line = math.min(#file_lines, d.line + 5)
        
        local ext = d.path:match("^.+%.(.+)$") or ""
        table.insert(lines, "```" .. ext)
        for i = start_line, end_line do
          local prefix = (i == d.line) and "-> " or "   "
          table.insert(lines, prefix .. string.format("%4d: ", i) .. file_lines[i])
        end
        table.insert(lines, "```")
      end
      table.insert(lines, "")
      table.insert(lines, string.rep("─", 40))
      table.insert(lines, "")
    end
  end
  
  append_drafts(draft_comments[current_pr], "Draft Comments")
  append_drafts(draft_replies[current_pr], "Draft Replies")
  
  if #lines == 0 then
    table.insert(lines, "No draft comments. You are submitting a general review.")
  end
  
  -- Top Buffer (Read-only list of drafts with context)
  local top_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(top_buf, 0, -1, false, lines)
  vim.api.nvim_set_option_value("filetype", "markdown", { buf = top_buf })
  vim.api.nvim_set_option_value("modifiable", false, { buf = top_buf })
  
  local top_win = vim.api.nvim_open_win(top_buf, false, {
    relative = "editor",
    row = math.floor((vim.o.lines - (top_height + bot_height)) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = top_height,
    style = "minimal",
    border = "rounded",
    title = { { " 📋 PENDING REVIEW ITEMS ", "DiagnosticInfo" } },
    title_pos = "center"
  })
  
  -- Bottom Buffer (Input for summary)
  local bot_buf = vim.api.nvim_create_buf(false, true)
  local bot_win = vim.api.nvim_open_win(bot_buf, true, {
    relative = "editor",
    row = math.floor((vim.o.lines - (top_height + bot_height)) / 2) + top_height + 1,
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = bot_height,
    style = "minimal",
    border = "rounded",
    title = { { " " .. title .. " ", "DiagnosticOk" } },
    title_pos = "center"
  })
  
  vim.api.nvim_set_option_value("filetype", "markdown", { buf = bot_buf })
  vim.cmd("startinsert")
  
  local function close_all()
    if vim.api.nvim_win_is_valid(top_win) then vim.api.nvim_win_close(top_win, true) end
    if vim.api.nvim_win_is_valid(bot_win) then vim.api.nvim_win_close(bot_win, true) end
  end
  
  local function submit()
    local input_lines = vim.api.nvim_buf_get_lines(bot_buf, 0, -1, false)
    local body = table.concat(input_lines, "\n")
    close_all()
    if body then callback(body) end
  end
  
  vim.keymap.set("n", "<CR>", submit, { buffer = bot_buf })
  vim.keymap.set("i", "<C-s>", submit, { buffer = bot_buf })
  vim.keymap.set("n", "q", close_all, { buffer = bot_buf })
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
    local action_type = choice:match("Approve") and "--approve" or (choice:match("Request") and "--request-changes" or "--comment")
    
    M.review_summary_ui("REVIEW SUMMARY", function(body)
      
      -- Gather all pending tasks
      local comments = draft_comments[current_pr] or {}
      local replies = draft_replies[current_pr] or {}
      
      -- 1. Recursive function to send NEW inline comments
      local function send_comments(idx, on_complete)
        if idx > #comments then
          on_complete()
          return
        end
        local c = comments[idx]
        gh_exec({ 
          "api", "--method", "POST", string.format("/repos/:owner/:repo/pulls/%s/comments", current_pr),
          "-f", "body=" .. c.body,
          "-f", "path=" .. c.path,
          "-f", "side=" .. c.side,
          "-f", "commit_id=" .. current_head_oid,
          "-F", "line=" .. tostring(c.line)
        }, function()
          send_comments(idx + 1, on_complete)
        end)
      end

      -- 2. Recursive function to send REPLIES
      local function send_replies(idx, on_complete)
        if idx > #replies then
          on_complete()
          return
        end
        local r = replies[idx]
        gh_exec({
          "api", "--method", "POST", string.format("/repos/:owner/:repo/pulls/%s/comments", current_pr), 
          "-f", "body=" .. r.body, 
          "-F", "in_reply_to=" .. r.thread_id
        }, function()
          send_replies(idx + 1, on_complete)
        end)
      end

      -- 3. Function to submit the final REVIEW STATE and Summary
      local function send_final_review()
        local args = { "pr", "review", current_pr, action_type }
        if body and body ~= "" then
          table.insert(args, "-b")
          table.insert(args, body)
        end
        
        gh_exec(args, function()
          draft_comments[current_pr] = nil
          draft_replies[current_pr] = nil
          vim.schedule(function()
            vim.notify("Review published successfully!", vim.log.levels.INFO, { title = "GH Review" })
            fetch_inline_comments(current_pr)
          end)
        end)
      end

      -- Execute the chain: Comments -> Replies -> Final Review
      send_comments(1, function()
        send_replies(1, function()
          send_final_review()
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
  
  gh_exec({ "pr", "view", pr_number, "--json", "headRefName,baseRefName,headRefOid" }, function(stdout)
    local data = vim.json.decode(stdout)
    local head = data.headRefName
    local base = data.baseRefName
    current_head_oid = data.headRefOid
    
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
  current_pr = tostring(pr_number)
  fetch_inline_comments(current_pr)
  
  vim.notify("Initializing Mission Briefing...", vim.log.levels.INFO, { title = "GH Review" })
  
  gh_exec({ "pr", "view", pr_number, "--json", "number,title,state,author,headRefName,baseRefName,headRefOid,mergeable,statusCheckRollup,reviews,body,comments" }, function(stdout)
    local data = vim.json.decode(stdout)
    current_head_oid = data.headRefOid
    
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
