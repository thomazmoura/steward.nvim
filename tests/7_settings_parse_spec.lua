-- The project settings screen's text: render, parse, validate, values, and the file in the store
local parse = require("steward.settings.parse")
local store = require("steward.store")

local function check(lines)
  local entries, errors = parse.parse(lines)
  vim.list_extend(errors, parse.validate(entries, T.dir .. "/code", { ApolloEnv = true }))
  return entries, errors
end

local function has(errors, text)
  for _, err in ipairs(errors) do
    if err:find(text, 1, true) then
      return true
    end
  end
  error(("no error with %q in %s"):format(text, vim.inspect(errors)), 2)
end

T.test("render nests the settings under their project, dotted and sorted", function()
  T.eq(parse.render({
    projects = {
      { key = "acme", settings = { sql = { dialect = "postgres" }, zeta = true, alpha = { list = { 1, 2 } } } },
      { key = "~/empty", settings = {} },
    },
  }), {
    "Projects",
    "   acme",
    "      alpha.list: [1,2]",
    "      sql.dialect: postgres",
    "      zeta: true",
    "   ~/empty",
  })
end)

T.test("parse and values give the nested settings back", function()
  T.mkdirs("code/acme", "code/beta")
  local entries, errors = check({
    "Projects",
    "   acme/",
    "      sql.dialect: postgres",
    "      other.flag: true",
    "      other.name: x",
    "   ApolloEnv",
    "   ~/nowhere",
  })
  T.eq(errors, {})
  T.eq({ entries.projects[1].kind, entries.projects[1].state }, { "directory", "folder" })
  T.eq({ entries.projects[2].kind, entries.projects[2].known }, { "session", true })
  T.eq({ entries.projects[3].kind, entries.projects[3].state }, { "directory", "missing" })
  T.eq(parse.values(entries).projects, {
    { key = "./acme", settings = { sql = { dialect = "postgres" }, other = { flag = true, name = "x" } } },
    { key = "ApolloEnv", settings = {} },
    { key = "~/nowhere", settings = {} },
  })
end)

T.test("a known setting's value is a choice", function()
  T.mkdirs("code/acme")
  local entries, errors = check({ "Projects", "   acme", "      sql.dialect: mysql" })
  has(errors, "sql.dialect is sqlserver or postgres")
  T.ok(entries.projects[1].settings[1].invalid)
end)

T.test("errors: a setting before a project, duplicates, bad keys, a value and an object", function()
  T.mkdirs("code/acme")
  T.write(T.dir .. "/code/file", "")
  local _, errors = check({
    "      sql.dialect: postgres",
    "Projects",
    "      early: x",
    "   ./acme",
    "      sql.dialect: postgres",
    "      sql.dialect: sqlserver",
    "      bad..key: x",
    "      a: 1",
    "      a.b: 2",
    "   acme/",
    "   ./file",
    "      no colon",
    "   Proj@host",
    "   default",
  })
  has(errors, "Line 1: not under the")
  has(errors, "Line 3: a setting before any project")
  has(errors, "Line 6: sql.dialect is already on line 5")
  has(errors, "Line 7: \"bad..key\"")
  has(errors, "Line 8: a has settings under it")
  has(errors, "Line 10: ./acme is already on line 4")
  has(errors, "Line 11: ./file is a file")
  has(errors, "Line 12: a setting is key: value")
  has(errors, "Line 13: Proj@host: a project is a folder, a session's name or default")
  for _, message in ipairs(errors) do
    T.ok(not message:find("^Line 14"), "default is a project: " .. message)
  end
end)

T.test("default is a project; diagnostics.* take a level, for any server or filetype", function()
  local entries, errors = check({
    "Projects",
    "   default",
    "      diagnostics.default: warn",
    "   acme",
    "      diagnostics.postgres_lsp: hint",
    "      diagnostics.sql: info",
    "      diagnostics.ts_ls: loud",
  })
  T.eq(entries.projects[1].kind, "default")
  T.eq(errors, { "Line 7: diagnostics.ts_ls is error or warn or info or hint" })
  T.eq(entries.projects[2].settings[1].known.key, "diagnostics.")
  T.eq(parse.setting("diagnostics.default").pattern, nil)
  T.eq(parse.setting("diagnostics.a.b"), nil)
end)

T.test("the indentation is the hierarchy: one level a project, two a setting", function()
  local entries = check({ "Projects", "a.b: c", "   x: y", "      k: v", "         deeper: w" })
  T.eq(vim.tbl_map(function(project)
    return project.key
  end, entries.projects), { "a.b: c", "x: y" })
  T.eq(entries.projects[2].settings[1].key, "k")
  T.eq(entries.projects[2].settings[2].key, "deeper")
end)

T.test("a missing folder and an unknown name are allowed; a missing title is not", function()
  local entries, errors = check({ "Projects", "   ./later", "      sql.dialect: postgres", "   Nobody" })
  T.eq(errors, {})
  T.eq(entries.projects[2].known, false)
  _, errors = check({ "   later" })
  has(errors, "title is missing")
end)

T.test("the store reads and writes the file, sorted, unknown keys kept", function()
  local path = T.dir .. "/project-settings.json"
  T.write(path, vim.json.encode({
    version = 1,
    theirs = { kept = true },
    projects = { zeta = { sql = { dialect = "sqlserver" } }, Acme = { sql = { dialect = "postgres" } }, bad = "x" },
  }))
  local data = store.load_settings(path)
  T.eq(vim.tbl_map(function(project)
    return project.key
  end, data.projects), { "Acme", "zeta" })
  T.ok(store.save_settings(path, data))
  T.eq(T.read(path), table.concat({
    "{",
    '  "version": 1,',
    '  "projects": {',
    '    "Acme": { "sql": { "dialect": "postgres" } },',
    '    "zeta": { "sql": { "dialect": "sqlserver" } }',
    "  },",
    '  "theirs": {"kept":true}',
    "}",
    "",
  }, "\n"))
  T.eq(store.load_settings(T.dir .. "/none.json"), { projects = {}, extra = {} })
end)

T.test("the store puts default first", function()
  local path = T.dir .. "/project-settings.json"
  T.write(path, vim.json.encode({
    version = 1,
    projects = { Acme = { sql = { dialect = "postgres" } }, default = { diagnostics = { default = "warn" } }, Zeta = {} },
  }))
  T.eq(vim.tbl_map(function(project)
    return project.key
  end, store.load_settings(path).projects), { "default", "Acme", "Zeta" })
end)
