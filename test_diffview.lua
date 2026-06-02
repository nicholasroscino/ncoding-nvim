local lib = require("diffview.lib")
local view = lib.get_current_view()
if view then
  local files = view.files
  -- We move the first working file to staged
  if #files.working > 0 then
    local file = table.remove(files.working, 1)
    table.insert(files.staged, file)
    files:update_file_trees()
    view.panel:sync()
  end
end
