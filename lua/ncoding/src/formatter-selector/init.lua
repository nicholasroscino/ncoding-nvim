local M = {}
local pickers = require("telescope.pickers")
local finders = require("telescope.finders")
local conf = require("telescope.config").values
local actions = require("telescope.actions")
local action_state = require("telescope.actions.state")

function M.show()
	local ft = vim.bo.filetype
	local conform = require("conform")
	local formatters_by_ft = conform.formatters_by_ft[ft]

	if not formatters_by_ft then
		vim.notify("No formatters configured for " .. ft, vim.log.levels.WARN)
		return
	end

	-- If it's a function, we might not be able to easily reorder it by modifying the table
	if type(formatters_by_ft) == "function" then
		vim.notify("Formatters for " .. ft .. " are configured as a function and cannot be dynamically reordered.", vim.log.levels.WARN)
		return
	end

	-- If it's a string, make it a table
	local current_formatters = {}
	if type(formatters_by_ft) == "string" then
		table.insert(current_formatters, formatters_by_ft)
	elseif type(formatters_by_ft) == "table" then
		for _, f in ipairs(formatters_by_ft) do
			if type(f) == "string" then
				table.insert(current_formatters, f)
			end
		end
	end

	if #current_formatters == 0 then
		vim.notify("No formatters found for " .. ft, vim.log.levels.WARN)
		return
	end

	pickers
		.new({}, {
			prompt_title = "Select Primary Formatter for " .. ft,
			finder = finders.new_table({
				results = current_formatters,
			}),
			sorter = conf.generic_sorter({}),
			attach_mappings = function(prompt_bufnr, map)
				actions.select_default:replace(function()
					local selection = action_state.get_selected_entry()
					actions.close(prompt_bufnr)

					local selected_formatter = selection.value

					-- Reorder: move selected to the front, and remove duplicates of it
					local new_formatters = { selected_formatter }
					for _, f in ipairs(current_formatters) do
						if f ~= selected_formatter then
							table.insert(new_formatters, f)
						end
					end

					-- Keep options like stop_after_first
					if type(formatters_by_ft) == "table" then
						for k, v in pairs(formatters_by_ft) do
							if type(k) == "string" then
								new_formatters[k] = v
							end
						end
					end

					conform.formatters_by_ft[ft] = new_formatters
					vim.notify("Set primary formatter for " .. ft .. " to " .. selected_formatter)
				end)
				return true
			end,
		})
		:find()
end

function M.setup()
	vim.api.nvim_create_user_command("Formatter", function()
		M.show()
	end, { desc = "Select primary formatter for current filetype" })
end

return M
