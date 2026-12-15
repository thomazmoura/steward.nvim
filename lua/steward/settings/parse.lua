-- The project settings screen's text, both ways: the lines it shows for project-settings.json
-- (render) and the entries read back from the edited lines (parse), with what blocks a save
-- (validate).
--
--   Projects                       the section title, as rendered (case aside)
--      ./RelentlessBadger          a project, one level in: a folder or a session's name, as
--         sql.dialect: postgres    the themes screen's keys (see below); its settings two
--      ApolloEnv                   levels in, under it (the screen draws tree guides over the
--         sql.dialect: sqlserver   indentation)
--
-- The indentation tells them apart: a line indented two levels (M.level) is a setting of the
-- project above it, as key: value (split as on the themes screen: at the last ":" followed by a
-- blank); any other line is a project. A project is, as a themes.json key (themes/parse.lua's
-- key_kind):
--   Directory     path-like (it starts with / or ~, or has a /): relative to the code folder,
--                 ~/... or absolute, as projects.json's paths. A folder of the code folder is
--                 ./name. The files in it, or in a folder under it (the deepest project wins)
--   SessionName   anything else: NeoVim in the tmux session of that name or prefix+$ label
--   default       the files no other project sets a section for
-- dev-environment's NeoVim (config/project_settings.lua) takes a setting from the deepest
-- Directory holding the file, else from its session's SessionName, else from default. A folder that does not exist
-- and a name no session has are allowed (shown muted). default is a project; default (ssh|docker)
-- and @Host keys are not.
-- A setting's key is its path in the project's object, dotted: sql.dialect is
-- { "sql": { "dialect": ... } }. The settings in M.SETTINGS are checked (their values are a
-- choice); others are kept as typed, a value that reads as JSON (true, 3, [1, 2]) as that,
-- anything else as a string.
local M = {}

local paths = require("steward.paths")
local themes = require("steward.themes.parse")
local split = themes.split

M.SECTION = { key = "projects", title = "Projects", hint = "a project folder, then its settings one level under it" }

local LEVELS = { "error", "warn", "info", "hint" }

-- The settings dev-environment reads, in completion's order: their key (or, for a family of
-- keys, a Lua `pattern` and the `key` completion offers as their stem), the values they take and
-- what they do. diagnostics.* is config/diagnostic_levels.lua's: the lowest level shown in the
-- code, the default one first, overridden per language server (postgres_lsp) or filetype (sql).
M.SETTINGS = {
  {
    key = "sql.dialect",
    values = { "sqlserver", "postgres" },
    hint = "language servers of its .sql files",
  },
  {
    key = "diagnostics.default",
    values = LEVELS,
    hint = "lowest diagnostic level shown in the code",
  },
  {
    key = "diagnostics.",
    pattern = "^diagnostics%.[%w_%-]+$",
    values = LEVELS,
    hint = "the same, for a language server or a filetype",
  },
}

M.SEPARATOR = ": "

local WIDTH = require("steward.ui.guides").WIDTH
local PROJECT_INDENT = string.rep(" ", WIDTH)
local SETTING_INDENT = string.rep(" ", 2 * WIDTH)

--- The definition of a known setting, or nil
---@param key string
---@return table|nil
function M.setting(key)
  for _, setting in ipairs(M.SETTINGS) do
    if setting.key == key and not setting.pattern then
      return setting
    end
  end
  for _, setting in ipairs(M.SETTINGS) do
    if setting.pattern and key:match(setting.pattern) then
      return setting
    end
  end
end

--- The section a line is the title of, or nil
---@param line string
---@return table|nil
function M.section_of(line)
  if vim.trim(line):lower() == M.SECTION.title:lower() then
    return M.SECTION
  end
end

--- The level of a line under the title, from its indentation: 2 (a setting) when it is indented
--- two levels or more, else 1 (a project)
---@param line string
---@return number
function M.level(line)
  return #(line:match("^ *")) >= 2 * WIDTH and 2 or 1
end

--- What a project's key is: "directory" or "session" (or another of the themes keys' kinds, which
--- are not projects), and the key as typed
---@param key string
---@return string kind
function M.kind(key)
  return (themes.key_kind(key))
end

--- How a JSON value is written on a line: a string as itself, anything else as JSON
function M.show(value)
  if type(value) == "string" then
    return value
  end
  if type(value) == "table" and vim.tbl_isempty(value) then
    return "{}"
  end
  return vim.json.encode(value)
end

--- A typed value as saved: what it reads as in JSON when that is not a string (true, 3, [1]),
--- else the text itself
function M.value(text)
  local ok, decoded = pcall(vim.json.decode, text)
  if ok and decoded ~= nil and decoded ~= vim.NIL and type(decoded) ~= "string" then
    return decoded
  end
  return text
end

--- The leaves of a settings object as { key = "a.b", value } pairs, sorted by key. An object
--- with keys is gone into; anything else (a string, a list, an empty object) is a leaf.
---@param settings table
---@return table[]
function M.flatten(settings)
  local result = {}
  local function walk(value, prefix)
    local keys = vim.tbl_keys(value)
    table.sort(keys)
    for _, key in ipairs(keys) do
      local child = value[key]
      local dotted = prefix and (prefix .. "." .. key) or key
      if type(child) == "table" and not vim.islist(child) and not vim.tbl_isempty(child) then
        walk(child, dotted)
      else
        table.insert(result, { key = dotted, value = child })
      end
    end
  end
  walk(settings, nil)
  return result
end

--- The screen's lines for `data` ({ projects = { { key, settings } } }, in order)
---@param data table
---@return string[]
function M.render(data)
  local lines = { M.SECTION.title }
  for _, project in ipairs(data.projects or {}) do
    table.insert(lines, PROJECT_INDENT .. project.key)
    for _, leaf in ipairs(M.flatten(project.settings or {})) do
      table.insert(lines, SETTING_INDENT .. leaf.key .. M.SEPARATOR .. M.show(leaf.value))
    end
  end
  return lines
end

--- A typed project as it is saved: a folder's trailing slashes dropped (but for /), and ./
--- before it when that leaves no / (acme/ is ./acme, not the session acme)
local function clean_project(key)
  key = vim.trim(key)
  if #key > 1 and M.kind(key) == "directory" then
    key = key:gsub("/+$", "")
    if M.kind(key) ~= "directory" then
      key = "./" .. key
    end
  end
  return key
end

--- The entries of the edited lines and the errors that block saving. `first` is the buffer line
--- number of lines[1].
---   projects: { { key, lnum, settings = { { key, value (as typed), lnum } } } }
---@param lines string[]
---@param first number|nil
---@return table entries
---@return string[] errors
function M.parse(lines, first)
  first = first or 1
  local entries = { projects = {} }
  local errors = {}
  local titled, current = false, nil
  for index, line in ipairs(lines) do
    local lnum = first + index - 1
    if M.section_of(line) then
      if titled then
        table.insert(errors, ("Line %d: a second %q title"):format(lnum, M.SECTION.title))
      end
      titled = true
    elseif vim.trim(line) ~= "" then
      local _, key, value = split(line)
      if not titled then
        table.insert(errors, ("Line %d: not under the %q title"):format(lnum, M.SECTION.title))
      elseif M.level(line) == 1 then
        current = { key = clean_project(line), lnum = lnum, settings = {} }
        table.insert(entries.projects, current)
      elseif not current then
        table.insert(errors, ("Line %d: a setting before any project: put a project one level in above it"):format(lnum))
      elseif not key or key == "" or value == "" then
        table.insert(errors, ("Line %d: a setting is key: value"):format(lnum))
      else
        table.insert(current.settings, { key = key, value = value, lnum = lnum })
      end
    end
  end
  if not titled then
    table.insert(errors, ("The %q title is missing: put it back, or <leader>R reloads"):format(M.SECTION.title))
  end
  return entries, errors
end

--- Check the entries, for the screen's hints and the save. Projects gain `kind`; a directory
--- `path` (resolved) and `state` ("folder", "missing" or "file"), a session name `known` when
--- `names` has it. Settings gain `known` (their M.SETTINGS entry). Both gain `error`, and
--- `duplicate` when repeated. Returns the errors that block saving.
---@param entries table From M.parse
---@param root string The code folder
---@param names table|nil The local sessions' names and prefix+$ labels: { [name] = true }
---@return string[] errors
function M.validate(entries, root, names)
  names = names or {}
  local errors = {}
  local function fail(item, message)
    item.error = true
    table.insert(errors, ("Line %d: %s"):format(item.lnum, message))
  end
  local seen_projects = {}
  for _, project in ipairs(entries.projects) do
    project.kind = M.kind(project.key)
    local identity = project.key
    if project.kind == "directory" then
      project.path = paths.resolve(project.key, root)
      identity = project.path
      local stat = (vim.uv or vim.loop).fs_stat(project.path)
      project.state = not stat and "missing" or (stat.type == "directory" and "folder" or "file")
      if project.state == "file" then
        fail(project, ("%s is a file, not a folder"):format(project.key))
      end
    elseif project.kind == "session" then
      project.known = names[project.key] == true
    elseif project.kind ~= "default" then
      fail(project, ("%s: a project is a folder, a session's name or default (no @host: each machine has its own file)"):format(project.key))
    end
    if seen_projects[identity] then
      project.duplicate = true
      fail(project, ("%s is already on line %d: put its settings together"):format(project.key, seen_projects[identity]))
    else
      seen_projects[identity] = project.lnum
    end

    local seen_keys = {}
    for _, item in ipairs(project.settings) do
      item.known = M.setting(item.key)
      local well_formed = true
      for _, part in ipairs(vim.split(item.key, ".", { plain = true })) do
        well_formed = well_formed and part:match("^[%w_%-]+$") ~= nil
      end
      if not well_formed then
        fail(item, ("%q: a key is names of letters, digits, _ and -, joined by dots"):format(item.key))
      elseif seen_keys[item.key] then
        item.duplicate = true
        fail(item, ("%s is already on line %d"):format(item.key, seen_keys[item.key]))
      else
        seen_keys[item.key] = item.lnum
      end
      if item.known and not vim.tbl_contains(item.known.values, item.value) then
        item.invalid = true
        fail(item, ("%s is %s"):format(item.key, table.concat(item.known.values, " or ")))
      end
    end
    -- a.b and a.b.c cannot both be: a.b would be a value and an object
    for _, item in ipairs(project.settings) do
      for _, other in ipairs(project.settings) do
        if other ~= item and vim.startswith(other.key, item.key .. ".") and not item.error then
          fail(item, ("%s has settings under it (%s, line %d): it cannot have a value too"):format(item.key, other.key, other.lnum))
        end
      end
    end
  end
  return errors
end

--- What project-settings.json is written with: { projects = { { key, settings } } }, each
--- project's settings as the nested object their dotted keys make
---@param entries table From M.parse, after M.validate
---@return table
function M.values(entries)
  local projects = {}
  for _, project in ipairs(entries.projects) do
    local settings = {}
    for _, item in ipairs(project.settings) do
      local parts = vim.split(item.key, ".", { plain = true })
      local node = settings
      for index = 1, #parts - 1 do
        node[parts[index]] = node[parts[index]] or {}
        node = node[parts[index]]
      end
      node[parts[#parts]] = item.known and item.value or M.value(item.value)
    end
    table.insert(projects, { key = project.key, settings = settings })
  end
  return { projects = projects }
end

return M
