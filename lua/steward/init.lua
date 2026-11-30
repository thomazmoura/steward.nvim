-- steward.nvim: the environment's settings, edited as text in Neovim: the project folders the
-- tmux session pickers offer (projects.json, :Steward projects) and the tmux theme colours
-- (themes.json, :Steward themes) and the settings per project (project-settings.json, :Steward
-- settings).
local M = {}

local config = require("steward.config")

--- Optional: every option has a default (see config.lua)
function M.setup(opts)
  config.setup(opts)
end

--- The project folders screen
function M.projects()
  return require("steward.projects").open()
end

--- The themes screen
function M.themes()
  return require("steward.themes").open()
end

--- The project settings screen
function M.settings()
  return require("steward.settings").open()
end

--- The screens, in the picker's order (`title` is each screen's header title)
M.SCREENS = {
  { name = "projects", title = "Project folders" },
  { name = "themes", title = "Tmux themes" },
  { name = "settings", title = "Project settings" },
}

--- Pick a screen and go to it (<CR> on a screen's title). The current one is listed but left
--- as it is: opening it again would reload it.
function M.pick()
  local current = vim.bo.filetype:match("^steward%-(.+)$")
  vim.ui.select(M.SCREENS, {
    prompt = "Steward screen",
    format_item = function(screen)
      return screen.title .. (screen.name == current and "  (current)" or "")
    end,
  }, function(screen)
    if screen and screen.name ~= current then
      M[screen.name]()
    end
  end)
end

return M
