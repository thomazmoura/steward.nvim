-- The project settings screen (:Steward settings): project-settings.json as an editable buffer,
-- in the style of the other screens, with the settings nested under their project.
--
--   Project settings
--   Code folder  ~/code
--   Saved in     ~/.config/dev-environment/project-settings.json
--                                                       Reload
--   ─────────────────────────── ◇ ───────────────────────────
--   Projects   a project folder, then its settings one level under it
--   ├─ default   every other project
--   │  └─ diagnostics.default: warn   lowest diagnostic level shown in the code
--   ├─ ./RelentlessBadger   folder  ~/code/RelentlessBadger
--   │  ├─ sql.dialect: postgres   language servers of its .sql files
--   │  └─ diagnostics.postgres_lsp: hint   the same, for a language server or a filetype
--   ├─ ~/work/client-x   folder (missing)
--   │  └─ sql.dialect: sqlserver   language servers of its .sql files
--   └─ ApolloEnv   named session
--      └─ sql.dialect: postgres   language servers of its .sql files
--
-- The indentation is the hierarchy: one level in, a project (a folder or a session's name, as
-- the themes screen's keys); two levels in, a setting of the project above. o below a project
-- or a setting opens a setting's line, and <C-d> (or <<) on it makes it a new project's.
-- dev-environment's NeoVim gives a file the settings of the deepest folder holding it, else of
-- its session, else of default (modules/nvim-config/lua/config/project_settings.lua; the
-- diagnostics.* keys layer a project's over default's), and reads the file again
-- when it changes, so a save applies to the next buffer it checks. <leader><leader> saves.
local M = {}

local choices = require("steward.ui.choices")
local config = require("steward.config")
local guides = require("steward.ui.guides")
local header = require("steward.ui.header")
local parse = require("steward.settings.parse")
local paths = require("steward.paths")
local send = require("steward.ui.send")
local split = require("steward.themes.parse").split
local store = require("steward.store")

local NAME = "Steward|settings"
local ns = vim.api.nvim_create_namespace("steward_settings")

-- Buffer -> { root, file, loaded = { [project] = true, [project\0key] = value }, extra, broken }
local buffers = {}

local function notify(message, level)
  vim.notify("Steward: " .. message, level or vim.log.levels.INFO)
end

local function home_short(path)
  return (vim.fn.fnamemodify(path, ":~"))
end

local function content_lines(bufnr)
  local size = header.size(bufnr)
  return vim.api.nvim_buf_get_lines(bufnr, size, -1, false), size + 1
end

--- The level of a line under the title: its own (parse.level: two levels in is a setting, else a
--- project), so leaving insert mode only evens out a partial indent. An empty line (a new one,
--- from o) starts as a setting below a project or a setting, as a project below the title.
local function level(bufnr, lnum, line)
  if vim.trim(line) ~= "" then
    return parse.level(line)
  end
  local first = header.size(bufnr) + 1
  for above = lnum - 1, first, -1 do
    local text = vim.api.nvim_buf_get_lines(bufnr, above - 1, above, false)[1] or ""
    if parse.section_of(text) then
      return 1
    elseif vim.trim(text) ~= "" then
      return 2
    end
  end
  return 1
end

--- The local sessions' names and prefix+$ labels (dev-environment's Set-SessionLabel.sh), which a
--- SessionName project can match: { [name] = true }. Asked of tmux once per load.
local function known_names()
  local names = {}
  for _, label in ipairs(require("steward.tmux").labels()) do
    if label.target == "" then
      names[label.label] = true
    end
  end
  for _, session in ipairs(require("steward.tmux").sessions()) do
    if session.target == "" then
      names[session.name] = true
    end
  end
  return names
end

--- The entries of the buffer as edited, checked: entries, errors
local function read(bufnr)
  local state = buffers[bufnr]
  local lines, first = content_lines(bufnr)
  local entries, errors = parse.parse(lines, first)
  vim.list_extend(errors, parse.validate(entries, state.root, state.names))
  return entries, errors
end

--- The title in bold and hints after each line: where a relative project is, whether it exists,
--- what a setting does, and errors and "new"/"changed" against what was loaded
local function decorate(bufnr)
  local state = buffers[bufnr]
  if not state or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  local lines, first = content_lines(bufnr)
  guides.draw(bufnr, first, parse.section_of)
  for index, line in ipairs(lines) do
    local lnum = first + index - 2
    local section = parse.section_of(line)
    if section then
      vim.api.nvim_buf_set_extmark(bufnr, ns, lnum, 0, { end_col = #line, hl_group = "StewardSection" })
      vim.api.nvim_buf_set_extmark(bufnr, ns, lnum, 0, { virt_text = { { "  " .. section.hint, "StewardHint" } } })
    elseif vim.trim(line) ~= "" then
      local indent, key, _, colon = split(line)
      if parse.level(line) == 1 then
        vim.api.nvim_buf_set_extmark(bufnr, ns, lnum, indent, { end_col = #line, hl_group = "StewardValue" })
      elseif key and key ~= "" then
        vim.api.nvim_buf_set_extmark(bufnr, ns, lnum, indent, { end_col = colon - 1, hl_group = "StewardKey" })
      end
    end
  end
  local entries = read(bufnr)
  local function put(item, chunks)
    vim.api.nvim_buf_set_extmark(bufnr, ns, item.lnum - 1, 0, { virt_text = chunks })
  end
  local function add(chunks, text, hl)
    table.insert(chunks, { "  " .. text, hl })
  end
  for _, project in ipairs(entries.projects) do
    local chunks = {}
    if project.kind == "directory" then
      if project.state == "missing" then
        add(chunks, "folder (missing)", "StewardMuted")
      elseif project.state == "file" then
        add(chunks, "not a folder", "StewardError")
      else
        add(chunks, "folder", "StewardKind")
      end
      if not project.key:match("^[/~]") then
        add(chunks, home_short(project.path), "StewardHint")
      end
    elseif project.kind == "session" then
      if project.known then
        add(chunks, "named session", "StewardKind")
      else
        add(chunks, "named session (no such name)", "StewardMuted")
      end
    elseif project.kind == "default" then
      add(chunks, "every other project", "StewardKind")
    else
      add(chunks, "not a project: a folder or a session's name", "StewardError")
    end
    if project.duplicate then
      add(chunks, "duplicate", "StewardError")
    end
    if #project.settings == 0 then
      add(chunks, "no settings", "StewardMuted")
    end
    if not state.loaded[project.key] then
      add(chunks, "new", "StewardNew")
    end
    put(project, chunks)
    for _, item in ipairs(project.settings) do
      local setting_chunks = {}
      if item.invalid then
        add(setting_chunks, table.concat(item.known.values, " or "), "StewardError")
      elseif item.known then
        add(setting_chunks, item.known.hint, "StewardHint")
      else
        add(setting_chunks, "not a setting steward knows", "StewardMuted")
      end
      if item.duplicate then
        add(setting_chunks, "duplicate", "StewardError")
      elseif item.error and not item.invalid then
        add(setting_chunks, "invalid key", "StewardError")
      end
      local before = state.loaded[project.key .. "\0" .. item.key]
      if before == nil then
        add(setting_chunks, "new", "StewardNew")
      elseif before ~= item.value then
        add(setting_chunks, "changed from " .. before, "StewardNew")
      end
      put(item, setting_chunks)
    end
  end
end

local function info(state)
  local chunks = {
    { { "Code folder  ", "StewardKey" }, { home_short(state.root), "StewardValue" },
      { "  where relative projects are", "StewardHint" } },
    { { "Saved in     ", "StewardKey" }, { home_short(state.file), "StewardHint" } },
  }
  if state.broken then
    table.insert(chunks, { { "Not read     ", "StewardKey" }, { state.broken, "StewardError" } })
  end
  return chunks
end

--- Fill the buffer from the file (what is saved, dropping any edit)
local function load(bufnr)
  local state = buffers[bufnr]
  state.root = paths.code_folder(config.options.projects.code_folder)
  state.file = config.settings_file()
  state.names = known_names()
  local data, err = store.load_settings(state.file)
  state.broken = err
  state.extra = data and data.extra or {}
  data = data or { projects = {} }
  state.loaded = {}
  for _, project in ipairs(data.projects) do
    state.loaded[project.key] = true
    for _, leaf in ipairs(parse.flatten(project.settings)) do
      state.loaded[project.key .. "\0" .. leaf.key] = parse.show(leaf.value)
    end
  end
  local HEADER = header.new("Project settings", info(state), {
    "\u{f021} Reload",
    function(b)
      M.reload(b)
    end,
  })
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, header.with(HEADER, parse.render(data)))
  header.attach(bufnr, HEADER)
  vim.bo[bufnr].modified = false
  decorate(bufnr)
  if err then
    notify(err .. " (saving replaces it)", vim.log.levels.WARN)
  end
end

--- Save the edited projects and settings to project-settings.json
function M.save(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local state = buffers[bufnr]
  if not state then
    return
  end
  local entries, errors = read(bufnr)
  local edited = header.check(bufnr)
  if edited then
    table.insert(errors, 1, edited)
  end
  if #errors > 0 then
    notify("Fix errors before saving:\n" .. table.concat(errors, "\n"), vim.log.levels.ERROR)
    return
  end
  if state.broken then
    local choice = vim.fn.confirm(state.file .. " could not be read. Replace it?", "&Replace\n&Cancel", 2)
    if choice ~= 1 then
      return
    end
  end
  local values = parse.values(entries)
  values.extra = state.extra
  local ok, err = store.save_settings(state.file, values)
  if not ok then
    notify("could not save " .. state.file .. ": " .. tostring(err), vim.log.levels.ERROR)
    return
  end
  local view = vim.fn.winsaveview()
  load(bufnr)
  vim.fn.winrestview(view)
  notify("saved " .. home_short(state.file) .. " (NeoVim applies it to the next file it checks)")
end

--- Load the file again, asking first when there are edits
function M.reload(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not buffers[bufnr] then
    return
  end
  if vim.bo[bufnr].modified then
    local choice = vim.fn.confirm("Discard the pending changes and reload?", "&Reload\n&Cancel", 2)
    if choice ~= 1 then
      return
    end
  end
  load(bufnr)
end

--- The project lines' numbers, in order (for { and }: the next/previous project)
local function project_lines(bufnr)
  local lines, first = content_lines(bufnr)
  local result = {}
  for index, line in ipairs(lines) do
    if vim.trim(line) ~= "" and not parse.section_of(line) and parse.level(line) == 1 then
      table.insert(result, first + index - 1)
    end
  end
  return result
end

local function jump(bufnr, direction)
  local cursor = vim.api.nvim_win_get_cursor(0)[1]
  local targets = project_lines(bufnr)
  for index = direction > 0 and 1 or #targets, direction > 0 and #targets or 1, direction do
    local lnum = targets[index]
    if (direction > 0 and lnum > cursor) or (direction < 0 and lnum < cursor) then
      vim.api.nvim_win_set_cursor(0, { lnum, 0 })
      return
    end
  end
end

--- The project the line `lnum` belongs to (its own line or the nearest project above), or nil
local function project_of(bufnr, lnum)
  local entries = parse.parse((content_lines(bufnr)), header.size(bufnr) + 1)
  local result
  for _, project in ipairs(entries.projects) do
    if project.lnum <= lnum then
      result = project
    end
  end
  return result
end

--- Where the completed text of the cursor's line starts (0-based): a project from the indent; a
--- setting's key from the indent, its value once the text before the cursor has a ": "
local function completion_start(line)
  local before = line:sub(1, vim.api.nvim_win_get_cursor(0)[2])
  local indent = #(before:match("^%s*") or "")
  if parse.level(line) == 1 then
    return indent
  end
  local after = before:sub(indent + 1):match(".*:%s+()")
  return after and indent + after - 1 or indent
end

--- What a project can be, for completion, as the themes screen's keys: { word, menu } for the
--- local sessions' prefix+$ labels and names, then the folders the session pickers offer (the
--- code folder's and what projects.json adds), as the projects screen shows them, with ./ before
--- one that has no /, so it does not read as a session's name; and any folder once the text
--- starts with / or ~. Projects already listed are left out.
local function project_candidates(bufnr, base, lnum)
  local state = buffers[bufnr]
  local used = {}
  for _, project in ipairs(parse.parse((content_lines(bufnr)), header.size(bufnr) + 1).projects) do
    if project.lnum ~= lnum then
      used[parse.kind(project.key) == "directory" and paths.resolve(project.key, state.root) or project.key] = true
    end
  end
  local result, seen = {}, {}
  local function add(word, menu)
    local identity = parse.kind(word) == "directory" and paths.resolve(word, state.root) or word
    if word ~= "" and not used[identity] and not seen[word] then
      seen[word] = true
      table.insert(result, { word = word, menu = menu })
    end
  end
  local function nameable(name)
    return name ~= "" and parse.kind(name) == "session" and not name:find("@", 1, true)
  end
  add("default", "every other project")
  for _, label in ipairs(require("steward.tmux").labels()) do
    if label.target == "" and nameable(label.label) then
      add(label.label, "named session")
    end
  end
  for _, session in ipairs(require("steward.tmux").sessions()) do
    if session.target == "" and nameable(session.name) then
      add(session.name, "session")
    end
  end
  local projects = store.load(config.projects_file()) or { parents = {}, folders = {} }
  for _, path in ipairs(paths.projects(state.root, projects)) do
    local shown = paths.shown(path, state.root)
    if parse.kind(shown) ~= "directory" then
      shown = "./" .. shown
    end
    add(shown, "folder")
  end
  local first = base:sub(1, 1)
  if first == "/" or first == "~" then
    for _, folder in ipairs(vim.fn.getcompletion(base, "dir")) do
      add(#folder > 1 and (folder:gsub("/+$", "")) or folder, "folder")
    end
  end
  return result
end

--- What the cursor's line offers, by its indentation: two levels in, the known settings the
--- project lacks, and after a setting's ": " its values; one level in, a project (see
--- project_candidates)
local function line_choices(bufnr, lnum)
  if not buffers[bufnr] or lnum <= header.size(bufnr) then
    return nil
  end
  local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1] or ""
  if parse.section_of(line) then
    return nil
  end
  local start = completion_start(line)
  local base = line:sub(start + 1, vim.api.nvim_win_get_cursor(0)[2])
  if parse.level(line) == 1 then
    return project_candidates(bufnr, base, lnum)
  end
  if start > #(line:match("^%s*") or "") then
    local _, key = split(line)
    local setting = key and parse.setting(key)
    return setting and vim.deepcopy(setting.values) or nil
  end
  local project = project_of(bufnr, lnum)
  local used = {}
  for _, item in ipairs(project and project.settings or {}) do
    if item.lnum ~= lnum then
      used[item.key] = true
    end
  end
  local result = {}
  for _, setting in ipairs(parse.SETTINGS) do
    if setting.pattern then
      -- A family of keys: the language servers running in this Neovim, then the stem to finish
      local names = {}
      for _, client in ipairs(vim.lsp.get_clients()) do
        names[client.name] = true
      end
      names = vim.tbl_keys(names)
      table.sort(names)
      for _, name in ipairs(names) do
        local key = setting.key .. name
        if key:match(setting.pattern) and not used[key] then
          table.insert(result, { word = key .. parse.SEPARATOR, menu = setting.hint })
        end
      end
      table.insert(result, { word = setting.key, menu = setting.hint })
    elseif not used[setting.key] then
      table.insert(result, { word = setting.key .. parse.SEPARATOR, menu = setting.hint })
    end
  end
  return result
end

local function setup_keymaps(bufnr)
  local function map(mode, lhs, fn, desc)
    vim.keymap.set(mode, lhs, fn, { buffer = bufnr, silent = true, nowait = true, desc = "Steward: " .. desc })
  end
  send.map(bufnr, function()
    M.save(bufnr)
  end, "Save project-settings.json")
  map("n", "<leader>R", function()
    M.reload(bufnr)
  end, "Reload project-settings.json")
  map("n", "<CR>", function()
    local action = header.action(bufnr, vim.api.nvim_win_get_cursor(0)[1])
    if action then
      action(bufnr)
    end
  end, "Run the header's action")
  map("n", "gf", function()
    local project = project_of(bufnr, vim.api.nvim_win_get_cursor(0)[1])
    if project then
      vim.cmd.edit(vim.fn.fnameescape(paths.resolve(project.key, buffers[bufnr].root)))
    end
  end, "Open the project's folder")
  choices.map(bufnr)
  map("n", "}", function()
    jump(bufnr, 1)
  end, "Next project")
  map("n", "{", function()
    jump(bufnr, -1)
  end, "Previous project")
end

local function setup_autocmds(bufnr)
  local group = vim.api.nvim_create_augroup("steward_settings_" .. bufnr, { clear = true })
  send.ignore_write(bufnr, group)
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = group,
    buffer = bufnr,
    callback = function()
      decorate(bufnr)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = bufnr,
    callback = function()
      buffers[bufnr] = nil
      pcall(vim.api.nvim_del_augroup_by_id, group)
    end,
  })
end

--- Open the screen (or go to it, when it is open; reload it, when it is the current buffer)
function M.open()
  for bufnr in pairs(buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      if bufnr == vim.api.nvim_get_current_buf() then
        M.reload(bufnr)
      else
        vim.api.nvim_win_set_buf(0, bufnr)
      end
      return bufnr
    end
  end
  local bufnr = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_name(bufnr, NAME)
  vim.bo[bufnr].buftype = "acwrite"
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].filetype = "steward-settings"
  guides.setup_buffer(bufnr, function(b)
    return header.size(b) + 1
  end, parse.section_of, level)
  choices.attach(bufnr, { choices = line_choices, start = completion_start })
  buffers[bufnr] = { loaded = {} }
  setup_keymaps(bufnr)
  setup_autocmds(bufnr)
  vim.api.nvim_win_set_buf(0, bufnr)
  load(bufnr)
  local projects = project_lines(bufnr)
  vim.api.nvim_win_set_cursor(0, { projects[1] or (header.size(bufnr) + 1), 0 })
  return bufnr
end

return M
