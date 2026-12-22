-- The rest of a view too long to draw at once: a folder's diff is every
-- changed file under it, one after another, seconds of work for a big range
-- and most of it never looked at. The view draws what the pane shows and a
-- few screens more, and says how to go on (seam.Rest); the rest is drawn
-- here, under what is there, a few files at a time: while you are idle up to
-- ROWS rows, past that as the pane is scrolled near its end, or as ]c asks
-- for a change further down. Its last row says how much is left.
local api = vim.api
local draw = require 'seam.draw'
local M = {}

---@class seam.Rest
---@field next fun(out: table[]) the rows of the next piece added to `out`
---@field left fun(): integer pieces not drawn yet
---@field word string what a piece is, for the row that counts them

-- drawn without being asked for, up to this many rows
M.ROWS = 2000
-- no key for IDLE ms, then BUDGET ms of drawing every TICK ms; a piece runs whole
M.IDLE, M.TICK, M.BUDGET = 150, 20, 8

---@type { buf: integer, win: integer, rest: seam.Rest, said: boolean }|nil
local cur
local timer
local last_key = 0
vim.on_key(function()
  last_key = vim.uv.now()
end, api.nvim_create_namespace 'seam.tail')

local function valid()
  return cur ~= nil and api.nvim_buf_is_valid(cur.buf) and api.nvim_win_is_valid(cur.win) and api.nvim_win_get_buf(cur.win) == cur.buf
end

-- how many rows the view has, the one that counts the rest left out
local function drawn()
  return api.nvim_buf_line_count(cur.buf) - (cur.said and 1 or 0)
end

local function count_row(rest)
  local r = draw.row()
  r:add(' ⋯ ' .. draw.plural(rest.left(), 'more ' .. rest.word) .. ', drawn as you scroll', 'SeamLabel')
  return r
end

--- Nothing left to draw: the pane shows something else.
function M.stop()
  cur = nil
  if timer then
    timer:stop()
  end
end

-- pieces drawn under the last one until `enough` says so, at least one
local function go_on(enough)
  local out, rest, at = {}, cur.rest, drawn()
  repeat
    rest.next(out)
  until rest.left() == 0 or enough(out)
  local left = rest.left() > 0
  if left then
    out[#out + 1] = count_row(rest)
  end
  draw.append(cur.buf, at, out)
  cur.said = left
  if not left then
    M.stop()
  end
end

local function tick()
  if not valid() then
    return M.stop()
  elseif drawn() >= M.ROWS then
    timer:stop()
  elseif vim.uv.now() - last_key >= M.IDLE then
    local t0 = vim.uv.hrtime()
    go_on(function()
      return (vim.uv.hrtime() - t0) / 1e6 >= M.BUDGET
    end)
  end
end

--- `out`, just drawn in `buf`, shown in `win`, is followed by `rest`.
---@param buf integer
---@param win integer
---@param rest seam.Rest|nil
function M.start(buf, win, rest)
  M.stop()
  if not rest or rest.left() == 0 then
    return
  end
  cur = { buf = buf, win = win, rest = rest, said = false }
  draw.append(buf, drawn(), { count_row(rest) })
  cur.said = true
  timer = timer or vim.uv.new_timer()
  timer:start(M.TICK, M.TICK, vim.schedule_wrap(tick))
end

--- The pane was scrolled: two screens past its last line drawn, if they are not.
function M.near()
  if not valid() then
    return
  end
  local want = vim.fn.line('w$', cur.win) + 2 * api.nvim_win_get_height(cur.win)
  if drawn() < want then
    local at = drawn()
    go_on(function(out)
      return at + #out >= want
    end)
  end
end

--- Is there more than what is drawn in `buf`?
---@param buf integer
---@return boolean
function M.left(buf)
  return valid() and cur.buf == buf
end

--- One more piece of `buf` drawn; false when there is none.
---@param buf integer
---@return boolean
function M.more(buf)
  if not M.left(buf) then
    return false
  end
  go_on(function()
    return true
  end)
  return true
end

return M
