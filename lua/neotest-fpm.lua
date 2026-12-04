-- Minimal neotest adapter for Fortran projects built with fpm
-- (https://fpm.fortran-lang.org). Works with any test framework fpm can run
-- (test-drive, veggies, Fortuno, plain `error stop`), because it only relies on
-- the exit code of `fpm test`.
--
-- Granularity: file and directory. fpm names each test executable after its
-- source file stem (test/check.f90 -> `fpm test check`), so running a test file
-- runs that executable and running a directory/project runs `fpm test`.
-- Per-subroutine results are not reported.
local lib = require("neotest.lib")
local types = require("neotest.types")

local M = { name = "neotest-fpm" }

M.root = lib.files.match_root_pattern("fpm.toml")

function M.filter_dir(name)
  return name ~= "build" and name ~= ".git" and name ~= ".direnv"
end

function M.is_test_file(file_path)
  if not file_path:match("%.[fF]9[05]$") and not file_path:match("%.[fF]08$") then
    return false
  end
  return file_path:match("/test/") ~= nil or file_path:match("/tests/") ~= nil
end

function M.discover_positions(path)
  local name = vim.fn.fnamemodify(path, ":t")
  local line_count = #vim.fn.readfile(path)
  return types.Tree.from_list({
    {
      id = path,
      type = "file",
      path = path,
      name = name,
      range = { 0, 0, math.max(line_count - 1, 0), 0 },
    },
  }, function(pos)
    return pos.id
  end)
end

function M.build_spec(args)
  local position = args.tree:data()
  local root = M.root(position.path)
  if not root then
    return nil
  end

  local command = { "fpm", "test" }
  if position.type == "file" then
    -- Only add the target for files that fpm treats as test executables.
    local stem = vim.fn.fnamemodify(position.path, ":t:r")
    table.insert(command, stem)
  end

  return {
    command = command,
    cwd = root,
    context = { pos_id = position.id },
  }
end

function M.results(spec, result, tree)
  local status = result.code == 0 and "passed" or "failed"
  local results = {}
  for _, node in tree:iter_nodes() do
    local data = node:data()
    results[data.id] = { status = status, output = result.output }
  end
  -- Directory runs may have no file nodes below them (nothing discovered yet).
  if not results[spec.context.pos_id] then
    results[spec.context.pos_id] = { status = status, output = result.output }
  end
  return results
end

return setmetatable(M, {
  __call = function()
    return M
  end,
})
