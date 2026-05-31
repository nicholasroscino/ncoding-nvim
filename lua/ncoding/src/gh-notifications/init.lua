local M = {}

M.last_url = nil
local last_check_time = nil
local poll_interval = 60000 -- 1 minute in ms

local function open_url(url)
  if not url then return end
  local os_name = vim.loop.os_uname().sysname
  local cmd
  if os_name == "Darwin" then
    cmd = "open"
  elseif os_name == "Linux" then
    cmd = "xdg-open"
  else
    vim.notify("Unsupported OS for opening URLs", vim.log.levels.ERROR)
    return
  end
  vim.fn.jobstart({ cmd, url }, { detach = true })
end

local function api_to_html_url(api_url)
  if type(api_url) ~= "string" then return nil end
  local url = api_url:gsub("api.github.com/repos", "github.com")
  url = url:gsub("/pulls/", "/pull/")
  return url
end

function M.open_last()
  if M.last_url then
    open_url(M.last_url)
  else
    vim.notify("No recent GitHub notification to open", vim.log.levels.WARN, { title = "GitHub" })
  end
end

local function fetch_notifications(opts)
  opts = opts or {}
  local url_path = "notifications"
  
  if not opts.force and last_check_time then
    url_path = url_path .. "?since=" .. last_check_time
  end

  local cmd = { "gh", "api", url_path }

  vim.system(cmd, { text = true }, function(obj)
    if obj.code ~= 0 then
      if obj.stderr and obj.stderr ~= "" then
        if not obj.stderr:match("not found") then
          vim.schedule(function()
            vim.notify("Failed to fetch GitHub notifications: " .. obj.stderr, vim.log.levels.ERROR, { title = "GitHub" })
          end)
        end
      end
      return
    end

    local status, notifications = pcall(vim.json.decode, obj.stdout)
    if not status or not notifications or #notifications == 0 then
      if not opts.force then
        last_check_time = os.date("!%Y-%m-%dT%H:%M:%SZ")
      end
      return
    end

    -- If force/limit, we only care about the first one
    local notes_to_show = notifications
    if opts.limit then
      notes_to_show = { notifications[1] }
    end

    -- Update last check time to the latest notification's updated_at (only for regular polling)
    local latest_time = last_check_time
    for _, note in ipairs(notes_to_show) do
      if not opts.force then
        if not latest_time or note.updated_at > latest_time then
          latest_time = note.updated_at
        end
      end

      local title = note.subject.title
      local repo = note.repository.full_name
      
      -- Fallback logic for URL
      local url = api_to_html_url(note.subject.url)
      if not url then
        if note.subject.type == "CheckSuite" then
          url = note.repository.html_url .. "/actions"
        else
          url = note.repository.html_url
        end
      end
      
      M.last_url = url

      vim.schedule(function()
        vim.notify(string.format("[%s]\n%s", repo, title), vim.log.levels.INFO, {
          title = "GitHub",
        })
      end)
    end
    
    if not opts.force then
      last_check_time = latest_time
    end
  end)
end

function M.show_last_unread()
  fetch_notifications({ force = true, limit = true })
end

function M.setup(opts)
  opts = opts or {}
  poll_interval = opts.interval or poll_interval
  
  -- Initialize last_check_time to NOW to avoid showing old notifications on startup
  last_check_time = os.date("!%Y-%m-%dT%H:%M:%SZ")

  -- Set up timer
  local timer = vim.uv.new_timer()
  timer:start(poll_interval, poll_interval, vim.schedule_wrap(function()
    fetch_notifications()
  end))

  vim.api.nvim_create_user_command("GHOpenNotification", M.open_last, { desc = "Open the last GitHub notification in browser" })
  vim.api.nvim_create_user_command("GHLastNotification", M.show_last_unread, { desc = "Show the latest unread GitHub notification" })
end

return M
