-- The range's changes worked out ahead while you are idle: once git has
-- said what changed, what the TypeScript server said of each function is
-- read, then the reading list put in order, each changed file parsed and its
-- declarations compared, then the diffs of those first in it made, one small
-- piece every tick and only when no key has been pressed for a moment, so
-- the list and the pane on a changed row draw from what is kept rather than
-- making it while you wait. Lua here has no threads: a piece runs whole, so
-- each is kept small (one file, one diff), and a key pressed puts the rest
-- off until you rest again.
local changes = require 'seam.changes'
local diff = require 'seam.diff'
local index = require 'seam.index'
local reading = require 'seam.reading'
local M = {}

-- pieces run when no key came for IDLE ms, looked at every TICK ms, as many
-- as fit in BUDGET ms of each tick
M.IDLE, M.TICK, M.BUDGET = 250, 25, 8
-- the diffs of the first DIFFS files of the list are made: most are of files you never open, and one
-- past these is made as you come to it, in the time one takes
M.DIFFS = 40

local last = vim.uv.now()
local ns = vim.api.nvim_create_namespace 'seam.warm'
vim.on_key(function()
  last = vim.uv.now()
end, ns)

local timer, queue

-- the pieces for `path`: the whole file's diff, then each changed declaration's own, one each
local function diffs(C, path, out)
  out[#out + 1] = function()
    local A = changes.lines(changes.key(C, path, 'from'))
    local B = changes.lines(changes.key(C, path, 'to'))
    diff.items(A, B, { fold = true })
    for _, d in ipairs(changes.changed(C, path)) do
      table.insert(out, 1, function()
        diff.items(diff.part(A, d.from), diff.part(B, d.to), { fold = true })
      end)
    end
  end
end

local function types()
  local m = index.model()
  if m and index.types_ahead(m, M.BUDGET) then
    table.insert(queue, 1, types)
  end
end

local function list(C)
  local m = index.model()
  if not m then
    return
  elseif reading.ahead(m, C, M.BUDGET) then
    return table.insert(queue, 1, list)
  end
  local n = 0
  for _, e in ipairs(C.reading.out) do
    if C.files[e.path] and n < M.DIFFS then
      n = n + 1
      diffs(C, e.path, queue)
    end
  end
end

local function stop()
  if timer then
    timer:stop()
  end
  queue = nil
end

local function tick(C)
  if changes.get() ~= C or not queue or #queue == 0 then
    return stop()
  end
  if vim.uv.now() - last < M.IDLE then
    return
  end
  local t0 = vim.uv.hrtime()
  repeat
    pcall(table.remove(queue, 1), C)
  until #queue == 0 or (vim.uv.hrtime() - t0) / 1e6 >= M.BUDGET
end

--- Work out what `C` changed ahead, a piece at a time while idle; a later
--- range replaces it.
---@param C seam.Changes|nil
function M.changes(C)
  stop()
  if not C or C.err or #C.list == 0 then
    return
  end
  queue = { types, list }
  timer = timer or vim.uv.new_timer()
  timer:start(
    M.TICK,
    M.TICK,
    vim.schedule_wrap(function()
      tick(C)
    end)
  )
end

--- Pieces still to do, for the checks.
---@return integer
function M.left()
  return queue and #queue or 0
end

return M
