-- The project settings screen end to end, headless
local function fresh()
  for name in pairs(package.loaded) do
    if name == "steward" or name:match("^steward%.") then
      package.loaded[name] = nil
    end
  end
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(bufnr):match("Steward|settings$") then
      vim.api.nvim_buf_delete(bufnr, { force = true })
    end
  end
  dofile(T.root .. "/plugin/steward.lua")
  return require("steward")
end

local function file()
  return T.dir .. "/config/dev-environment/project-settings.json"
end

local function content(bufnr)
  local size = require("steward.ui.header").size(bufnr)
  return vim.api.nvim_buf_get_lines(bufnr, size, -1, false)
end

T.test("with no file it shows an empty Projects section, and :Steward settings opens it", function()
  T.mkdirs("code")
  fresh()
  vim.cmd("Steward settings")
  local bufnr = vim.api.nvim_get_current_buf()
  T.eq(content(bufnr), { "Projects" })
  T.eq(vim.bo[bufnr].modified, false)
end)

T.test("an edit is saved nested, unknown keys kept", function()
  T.mkdirs("code/acme", "code/beta")
  T.write(file(), vim.json.encode({ projects = { acme = { sql = { dialect = "sqlserver" } } }, theirs = 1 }))
  local bufnr = fresh().settings()
  T.eq(content(bufnr), { "Projects", "   acme", "      sql.dialect: sqlserver" })
  vim.api.nvim_buf_set_lines(bufnr, -2, -1, false, { "      sql.dialect: postgres", "   beta", "      sql.dialect: sqlserver" })
  require("steward.settings").save(bufnr)
  local saved = vim.json.decode(T.read(file()))
  T.eq(saved.projects, { acme = { sql = { dialect = "postgres" } }, beta = { sql = { dialect = "sqlserver" } } })
  T.eq(saved.theirs, 1)
  T.eq(saved.version, 1)
  T.eq(vim.bo[bufnr].modified, false)
end)

T.test("errors leave the file alone", function()
  T.mkdirs("code/acme")
  T.write(file(), '{"projects": {"acme": {"sql": {"dialect": "postgres"}}}}')
  local before = T.read(file())
  local bufnr = fresh().settings()
  local messages = {}
  vim.notify = function(message)
    table.insert(messages, message)
  end
  vim.api.nvim_buf_set_lines(bufnr, -2, -1, false, { "      sql.dialect: oracle" })
  require("steward.settings").save(bufnr)
  T.eq(T.read(file()), before)
  T.ok(messages[1]:find("sql.dialect is sqlserver or postgres", 1, true), vim.inspect(messages))
end)

T.test("the indentation is the level: o below a project opens a setting, guides drawn over them", function()
  T.mkdirs("code/acme")
  local bufnr = fresh().settings()
  local guides = require("steward.ui.guides")
  local size = require("steward.ui.header").size(bufnr)
  vim.api.nvim_buf_set_lines(bufnr, size + 1, -1, false, { "./acme", "      sql.dialect: postgres", "  ApolloEnv", "", "        deep: x" })
  vim.api.nvim_win_set_cursor(0, { size + 2, 0 })
  -- A line keeps its own level, evened out to a whole one (0 and 2 spaces: a project)
  T.eq(guides.indent(size + 2), 3)
  T.eq(guides.indent(size + 3), 6)
  T.eq(guides.indent(size + 4), 3)
  T.eq(guides.indent(size + 6), 6)
  -- A new line below a project or a setting starts as a setting, below the title as a project
  T.eq(guides.indent(size + 5), 6)
  vim.api.nvim_buf_set_lines(bufnr, size + 1, -1, false, { "" })
  T.eq(guides.indent(size + 2), 3)
  T.eq(guides.compute({ "Projects", "   acme", "      sql.dialect: postgres", "   beta" }, require("steward.settings.parse").section_of),
    { [2] = "├─ ", [3] = "│  └─ ", [4] = "└─ " })
end)

T.test("completion: projects one level in, settings two levels in, then their values", function()
  T.mkdirs("code/acme", "code/beta")
  local bufnr = fresh().settings()
  local size = require("steward.ui.header").size(bufnr)
  local choices = require("steward.ui.choices")
  local function words(lines, row)
    vim.api.nvim_buf_set_lines(bufnr, size + 1, -1, false, lines)
    -- An X after the cursor: normal mode keeps the cursor on a character
    local line = lines[row] .. "X"
    vim.api.nvim_buf_set_lines(bufnr, size + row, size + row + 1, false, { line })
    vim.api.nvim_win_set_cursor(0, { size + row + 1, #line - 1 })
    local start = choices.omnifunc(1, "")
    return vim.tbl_map(choices.word, choices.omnifunc(0, line:sub(start + 1, #line - 1)))
  end
  T.eq(words({ "   ./acme", "   " }, 2), { "default", "./beta" })
  T.eq(words({ "   ./acme", "      " }, 2), { "sql.dialect: ", "diagnostics.default: ", "diagnostics." })
  T.eq(words({ "   ./acme", "      sql.dialect: sqlserver", "      diagnostics.default: warn", "      " }, 4), { "diagnostics." })
  T.eq(words({ "   ./acme", "      diagnostics.sql: " }, 2), { "error", "warn", "info", "hint" })
  T.eq(words({ "   ./acme", "      sql.dialect: " }, 2), { "sqlserver", "postgres" })
end)
