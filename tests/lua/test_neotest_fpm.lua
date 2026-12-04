#!/usr/bin/env lua
-- Tests for lua/neotest-fpm.lua (the local neotest adapter for fpm projects).
-- Runs with plain Lua (no Neovim or neotest required): the few neotest and vim
-- APIs the adapter touches are replaced with minimal stand-ins below.

-- Fake filesystem: files that "exist" (for root detection) and file contents
-- (for readfile).
local fs = {
  exists = {
    ["/proj/fpm.toml"] = true,
    ["/proj/test/check.f90"] = true,
    ["/proj/test/helpers.F90"] = true,
    ["/proj/src/main.f90"] = true,
    ["/other/test/check.f90"] = true,
  },
  lines = {
    ["/proj/test/check.f90"] = { "program check", "end program check", "", "" },
    ["/proj/test/empty.f90"] = {},
  },
}

_G.vim = {
  fn = {
    -- Supports the modifiers the adapter uses: ":t" and ":t:r".
    fnamemodify = function(path, mods)
      local out = path
      for mod in mods:gmatch(":(%a)") do
        if mod == "t" then
          out = out:match("([^/]*)$")
        elseif mod == "r" then
          out = out:gsub("%.[^./]*$", "")
        end
      end
      return out
    end,
    readfile = function(path)
      return fs.lines[path] or {}
    end,
  },
}

-- Stand-in for neotest.lib / neotest.types, just enough for the adapter.
local function parent(path)
  return path:match("^(.*)/[^/]*$")
end

package.loaded["neotest.lib"] = {
  files = {
    -- Mirrors neotest.lib.files.match_root_pattern: walk up from `path`
    -- (file or directory) and return the first directory holding a match.
    match_root_pattern = function(...)
      local patterns = { ... }
      return function(path)
        local dir = parent(path)
        while dir and dir ~= "" do
          for _, pattern in ipairs(patterns) do
            if fs.exists[dir .. "/" .. pattern] then
              return dir
            end
          end
          dir = parent(dir)
        end
        return nil
      end
    end,
  },
}

local Tree = {}
Tree.__index = Tree

function Tree.from_list(list, key)
  local nodes = {}
  for _, item in ipairs(list) do
    table.insert(nodes, setmetatable({ _data = item, _key = key }, Tree))
  end
  return setmetatable({ _data = list[1], _nodes = nodes, _key = key }, Tree)
end

function Tree:data()
  return self._data
end

function Tree:iter_nodes()
  local i = 0
  local nodes = self._nodes
  return function()
    i = i + 1
    if nodes[i] then
      return i, nodes[i]
    end
  end
end

package.loaded["neotest.types"] = { Tree = Tree }

-- Adjust package.path so we can require the module under test
local script_dir = arg[0]:match("(.*/)")
if script_dir then
  package.path = script_dir .. "/../../lua/?.lua;" .. package.path
else
  package.path = "lua/?.lua;" .. package.path
end

local adapter = require("neotest-fpm")

-- Simple test harness
local passed = 0
local failed = 0
local errors = {}

local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    io.write("  PASS  " .. name .. "\n")
  else
    failed = failed + 1
    table.insert(errors, { name = name, err = err })
    io.write("  FAIL  " .. name .. "\n")
    io.write("        " .. tostring(err) .. "\n")
  end
end

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format(
      "%s\n  expected: %s\n  actual:   %s",
      msg or "assertion failed", tostring(expected), tostring(actual)
    ))
  end
end

local function assert_nil(actual, msg)
  if actual ~= nil then
    error(string.format(
      "%s\n  expected nil, got: %s",
      msg or "assertion failed", tostring(actual)
    ))
  end
end

local function assert_list(actual, expected, msg)
  assert_eq(table.concat(actual, " "), table.concat(expected, " "), msg)
end

-- ---------------------------------------------------------------------------
-- Adapter shape
-- ---------------------------------------------------------------------------
test("adapter is named neotest-fpm", function()
  assert_eq(adapter.name, "neotest-fpm")
end)

test("adapter can be called as a constructor and returns itself", function()
  assert_eq(adapter(), adapter)
  assert_eq(adapter({ some = "config" }), adapter)
end)

-- ---------------------------------------------------------------------------
-- root / filter_dir
-- ---------------------------------------------------------------------------
test("root finds the directory containing fpm.toml", function()
  assert_eq(adapter.root("/proj/test/check.f90"), "/proj")
  assert_eq(adapter.root("/proj/src"), "/proj")
end)

test("root is nil outside an fpm project", function()
  assert_nil(adapter.root("/other/test/check.f90"))
end)

test("filter_dir skips build, .git and .direnv", function()
  assert_eq(adapter.filter_dir("build"), false)
  assert_eq(adapter.filter_dir(".git"), false)
  assert_eq(adapter.filter_dir(".direnv"), false)
end)

test("filter_dir keeps ordinary directories", function()
  assert_eq(adapter.filter_dir("test"), true)
  assert_eq(adapter.filter_dir("src"), true)
  assert_eq(adapter.filter_dir("app"), true)
end)

-- ---------------------------------------------------------------------------
-- is_test_file
-- ---------------------------------------------------------------------------
test("is_test_file accepts Fortran files under test/", function()
  assert_eq(adapter.is_test_file("/proj/test/check.f90"), true)
  assert_eq(adapter.is_test_file("/proj/test/helpers.F90"), true)
  assert_eq(adapter.is_test_file("/proj/test/old.f95"), true)
  assert_eq(adapter.is_test_file("/proj/test/old.F95"), true)
  assert_eq(adapter.is_test_file("/proj/test/new.f08"), true)
  assert_eq(adapter.is_test_file("/proj/test/new.F08"), true)
end)

test("is_test_file accepts the tests/ directory too", function()
  assert_eq(adapter.is_test_file("/proj/tests/check.f90"), true)
end)

test("is_test_file accepts nested test directories", function()
  assert_eq(adapter.is_test_file("/proj/test/unit/check.f90"), true)
end)

test("is_test_file rejects Fortran files outside test directories", function()
  assert_eq(adapter.is_test_file("/proj/src/main.f90"), false)
  assert_eq(adapter.is_test_file("/proj/app/main.f90"), false)
end)

test("is_test_file rejects non-Fortran files under test/", function()
  assert_eq(adapter.is_test_file("/proj/test/data.txt"), false)
  assert_eq(adapter.is_test_file("/proj/test/check.py"), false)
  assert_eq(adapter.is_test_file("/proj/test/check.f90.bak"), false)
end)

test("is_test_file does not match directories merely named like test", function()
  assert_eq(adapter.is_test_file("/proj/testdata/check.f90"), false)
  assert_eq(adapter.is_test_file("/proj/my_test/check.f90"), false)
end)

-- ---------------------------------------------------------------------------
-- discover_positions
-- ---------------------------------------------------------------------------
test("discover_positions returns a single file position", function()
  local tree = adapter.discover_positions("/proj/test/check.f90")
  local pos = tree:data()
  assert_eq(pos.type, "file")
  assert_eq(pos.id, "/proj/test/check.f90")
  assert_eq(pos.path, "/proj/test/check.f90")
  assert_eq(pos.name, "check.f90")
end)

test("discover_positions range spans the whole file", function()
  local pos = adapter.discover_positions("/proj/test/check.f90"):data()
  assert_eq(pos.range[1], 0)
  assert_eq(pos.range[3], 3)
end)

test("discover_positions copes with an empty file", function()
  local pos = adapter.discover_positions("/proj/test/empty.f90"):data()
  assert_eq(pos.range[3], 0)
end)

-- ---------------------------------------------------------------------------
-- build_spec
-- ---------------------------------------------------------------------------
test("build_spec for a file runs fpm test with the file stem as target", function()
  local tree = adapter.discover_positions("/proj/test/check.f90")
  local spec = adapter.build_spec({ tree = tree })
  assert_list(spec.command, { "fpm", "test", "check" })
  assert_eq(spec.cwd, "/proj")
  assert_eq(spec.context.pos_id, "/proj/test/check.f90")
end)

test("build_spec keeps the stem of uppercase extensions", function()
  local tree = adapter.discover_positions("/proj/test/helpers.F90")
  local spec = adapter.build_spec({ tree = tree })
  assert_list(spec.command, { "fpm", "test", "helpers" })
end)

test("build_spec for a directory runs fpm test with no target", function()
  local tree = Tree.from_list({
    { id = "/proj/test", type = "dir", path = "/proj/test", name = "test" },
  })
  local spec = adapter.build_spec({ tree = tree })
  assert_list(spec.command, { "fpm", "test" })
  assert_eq(spec.cwd, "/proj")
  assert_eq(spec.context.pos_id, "/proj/test")
end)

test("build_spec returns nil outside an fpm project", function()
  local tree = adapter.discover_positions("/other/test/check.f90")
  assert_nil(adapter.build_spec({ tree = tree }))
end)

-- ---------------------------------------------------------------------------
-- results
-- ---------------------------------------------------------------------------
test("results marks a file passed when fpm exits 0", function()
  local tree = adapter.discover_positions("/proj/test/check.f90")
  local spec = adapter.build_spec({ tree = tree })
  local results = adapter.results(spec, { code = 0, output = "/tmp/out" }, tree)
  assert_eq(results["/proj/test/check.f90"].status, "passed")
  assert_eq(results["/proj/test/check.f90"].output, "/tmp/out")
end)

test("results marks a file failed when fpm exits non-zero", function()
  local tree = adapter.discover_positions("/proj/test/check.f90")
  local spec = adapter.build_spec({ tree = tree })
  local results = adapter.results(spec, { code = 1, output = "/tmp/out" }, tree)
  assert_eq(results["/proj/test/check.f90"].status, "failed")
end)

test("results treats any non-zero exit code as failure", function()
  local tree = adapter.discover_positions("/proj/test/check.f90")
  local spec = adapter.build_spec({ tree = tree })
  local results = adapter.results(spec, { code = 2, output = "/tmp/out" }, tree)
  assert_eq(results["/proj/test/check.f90"].status, "failed")
end)

test("results for a directory run reports the directory itself", function()
  -- A directory node with no discovered children still gets a result.
  local tree = Tree.from_list({
    { id = "/proj/test", type = "dir", path = "/proj/test", name = "test" },
  })
  local spec = adapter.build_spec({ tree = tree })
  local results = adapter.results(spec, { code = 0, output = "/tmp/out" }, tree)
  assert_eq(results["/proj/test"].status, "passed")
end)

test("results does not invent entries for unrelated positions", function()
  local tree = adapter.discover_positions("/proj/test/check.f90")
  local spec = adapter.build_spec({ tree = tree })
  local results = adapter.results(spec, { code = 0, output = "/tmp/out" }, tree)
  local count = 0
  for _ in pairs(results) do
    count = count + 1
  end
  assert_eq(count, 1)
end)

-- ---------------------------------------------------------------------------
-- Results
-- ---------------------------------------------------------------------------
io.write(string.format("\n%d passed, %d failed\n", passed, failed))
if #errors > 0 then
  io.write("\nFailed tests:\n")
  for _, e in ipairs(errors) do
    io.write("  - " .. e.name .. ": " .. tostring(e.err) .. "\n")
  end
end

os.exit(failed == 0 and 0 or 1)
