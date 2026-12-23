-- Choosing where the range of changes starts, `f` in the filter: a float with a row a place other branches were left at, the last worked
-- on first, opening to the commits made here since. With the cursor on one of those,
-- the ones before it, which the range does not hold, are dim. Commits selected with `V` are a range
-- alone, from the first of them to the last, whatever came after. `/` types one by name.
local api = vim.api
local draw = require 'seam.draw'
local picker = require 'seam.picker'
local refs = require 'seam.refs'
local M = {}

local ns = api.nvim_create_namespace 'seam.since'

local ZINDEX = 55
-- git diffs counted at one time
local AT_ONCE = 6

---@class seam.SinceRow
---@field kind 'head'|'place'|'commit'
---@field range seam.Range what picking it shows
---@field place seam.Place|nil its own, or the one it is under
---@field commit seam.Commit|nil

--- The rows, those of the places `open` holds with their commits under them.
---@param T seam.Timeline
---@param open table<string, boolean> by a place's `from`
---@return seam.SinceRow[]
function M.rows(T, open)
  local out = { { kind = 'head', range = { from = 'HEAD' } } }
  for _, p in ipairs(T.places) do
    out[#out + 1] = { kind = 'place', place = p, range = { from = p.from, name = refs.place_name(p) } }
    for _, c in ipairs(open[p.from] and p.commits or {}) do
      out[#out + 1] = { kind = 'commit', place = p, commit = c, range = { from = c.from, name = refs.last(c.n) } }
    end
  end
  return out
end

--- The commits a range picked at row `at` leaves out: those under the same place, further down.
---@param rows seam.SinceRow[]
---@param at integer
---@return integer|nil first, integer|nil last
function M.left_out(rows, at)
  if not rows[at] or rows[at].kind ~= 'commit' then
    return nil
  end
  local last = at
  while rows[last + 1] and rows[last + 1].kind == 'commit' do
    last = last + 1
  end
  if last > at then
    return at + 1, last
  end
end

--- The range of the commits in rows `s` to `e` alone; nil when there is none among them.
---@param rows seam.SinceRow[]
---@param s integer
---@param e integer
---@return seam.Range|nil
function M.alone(rows, s, e)
  local new, old
  for i = s, e do
    local c = rows[i] and rows[i].kind == 'commit' and rows[i].commit
    new, old = new or c or nil, c or old
  end
  -- the first commit of all has none before it to name
  return new and { from = old.from == refs.EMPTY and old.from or old.hash .. '^', to = new.hash } or nil
end

---@class seam.SinceFloat
---@field T seam.Timeline
---@field root string
---@field open table<string, boolean>
---@field rows seam.SinceRow[]
---@field files table<string, integer|false> how many files changed since, by `from`; false while git is asked
---@field asking integer
---@field untracked string[]|nil
---@field typing boolean|nil
---@field soon boolean|nil a repaint is on its way
local P -- the open float

local function changes()
  return require 'seam.changes'
end

-- the columns, from the right: how many commits, how many files, how long ago
local function columns()
  return P.W - 36, P.W - 26, P.W - 21
end

-- the branches of a place, as many as fit
local function names(r, p, room)
  if #p.names == 0 then
    return r:add('the first commit', 'SeamRange')
  end
  local stop = r.w + room
  for i, n in ipairs(p.names) do
    local more = i < #p.names and #('  +' .. (#p.names - i)) or 0
    if i > 1 and r.w + 2 + api.nvim_strwidth(n) + more > stop then
      return r:add('  +' .. (#p.names - i + 1), 'SeamLabel')
    end
    r:add(i > 1 and '  ' or ''):add(draw.trunc(n, room - more), i == 1 and 'SeamRange' or 'SeamLabel')
  end
  return r
end

local function right(r, col, s, hl)
  return r:to(col - api.nvim_strwidth(s)):add(s, hl)
end

local function row(x)
  local cn, cf, cw = columns()
  local r = draw.row(x):add ' '
  local n, when = 0, ''
  if x.kind == 'head' then
    r:add('  '):add('not committed yet', 'SeamRange')
  elseif x.kind == 'place' then
    r:add(#x.place.commits == 0 and '  ' or P.open[x.place.from] and '▾ ' or '▸ ', 'SeamText')
    names(r, x.place, cn - 8 - r.w)
    n, when = x.place.n, x.place.when or ''
  else
    r:add('    '):add(draw.trunc(x.commit.subject, cn - 8 - r.w), 'SeamText')
    n, when = x.commit.n, x.commit.when
  end
  right(r, cn, n > 0 and tostring(n) or '', 'SeamText')
  local files = P.files[x.range.from]
  right(r, cf, files and tostring(files) or '', 'SeamText')
  return r:to(cw):add(when, 'SeamLabel')
end

local paint

-- the counts that land together, drawn once
local function paint_soon()
  local p = P
  if not p.soon then
    p.soon = true
    vim.defer_fn(function()
      p.soon = nil
      if P == p then
        paint()
      end
    end, 40)
  end
end

-- the files changed since `from`, the ones the tree can hold, asked for the rows in view
local function count()
  if not (P and P.untracked) then
    return
  end
  local first, last = vim.fn.line('w0', P.win), vim.fn.line('w$', P.win)
  for i = first, last do
    local x = P.rows[i]
    local from = x and x.range.from
    if P.asking >= AT_ONCE then
      return
    end
    if from and P.files[from] == nil then
      P.files[from], P.asking = false, P.asking + 1
      local p = P
      vim.system(
        { 'git', '-C', P.root, 'diff', '--name-only', '--no-renames', '--relative', '-z', from, '--' },
        { text = true, env = changes().env },
        vim.schedule_wrap(function(res)
          p.asking = p.asking - 1
          if P ~= p then
            return
          end
          if res.code == 0 then
            local seen, n = {}, 0
            for _, path in ipairs(vim.list_extend(vim.split(res.stdout or '', '\0', { trimempty = true }), p.untracked)) do
              if not seen[path] and changes().is_ts(path) then
                seen[path], n = true, n + 1
              end
            end
            p.files[from] = n
          end
          paint_soon()
          count()
        end)
      )
    end
  end
end

-- the commits the range at the cursor leaves out, dim: one mark, so a long list moves as a short one
local function dim()
  if not (P and api.nvim_win_is_valid(P.win)) then
    return
  end
  api.nvim_buf_clear_namespace(P.buf, ns, 0, -1)
  local first, last = M.left_out(P.rows, api.nvim_win_get_cursor(P.win)[1])
  if first then
    api.nvim_buf_set_extmark(P.buf, ns, first - 1, 0, { end_row = last, end_col = 0, strict = false, hl_group = 'SeamDim', priority = 400 })
  end
end

function paint()
  if not (P and api.nvim_win_is_valid(P.win)) then
    return
  end
  local view = api.nvim_win_call(P.win, vim.fn.winsaveview)
  draw.put(P.buf, vim.tbl_map(row, P.rows))
  api.nvim_win_call(P.win, function()
    vim.fn.winrestview(view)
  end)
  dim()
end

-- how many rows the float may show
local function room()
  return math.max(3, vim.o.lines - 10)
end

-- the rows again, the cursor on the first `want` holds for
local function relist(want)
  P.rows = M.rows(P.T, P.open)
  local at = 1
  for i, x in ipairs(P.rows) do
    if want(x) then
      at = i
      break
    end
  end
  -- the lines there before the cursor goes to one
  api.nvim_win_set_config(P.win, { height = math.min(#P.rows + 1, room()) })
  vim.bo[P.buf].modifiable = true
  api.nvim_buf_set_lines(P.buf, 0, -1, false, vim.fn['repeat']({ '' }, #P.rows))
  vim.bo[P.buf].modifiable = false
  api.nvim_win_set_cursor(P.win, { at, 0 })
  paint()
  -- a place opened near the bottom: its commits in view
  api.nvim_win_call(P.win, function()
    if #P.rows <= api.nvim_win_get_height(P.win) - 1 then
      vim.fn.winrestview { topline = 1 }
    end
  end)
  count()
end

local function current()
  return P.rows[api.nvim_win_get_cursor(P.win)[1]]
end

local function on_place(p)
  return function(x)
    return x.kind == 'place' and x.place == p
  end
end

local function open()
  local x = current()
  if x.kind ~= 'place' or #x.place.commits == 0 then
    return
  end
  if P.open[x.place.from] then
    return vim.cmd 'normal! j'
  end
  P.open[x.place.from] = true
  relist(on_place(x.place))
  -- the place to the top when its commits run past the bottom
  if vim.fn.line '.' + #x.place.commits > vim.fn.line 'w$' then
    vim.cmd 'normal! zt'
    count()
  end
end

local function shut()
  local x = current()
  if x.place and P.open[x.place.from] then
    P.open[x.place.from] = nil
    relist(on_place(x.place))
  end
end

local function shut_all()
  local x = current()
  P.open = {}
  relist(function(y)
    return y.place == x.place
  end)
end

--- Close it, nothing picked.
function M.close()
  if not P then
    return
  end
  local p = P
  P = nil
  if api.nvim_win_is_valid(p.win) then
    api.nvim_win_close(p.win, true)
  end
  if p.closed then
    p.closed()
  end
  vim.cmd 'redrawstatus'
end

local function pick(range)
  local done = P.done
  M.close()
  done(range)
end

local function type_one()
  local p = P
  p.typing = true
  refs.type(p.root, p.T, p.win, function(range)
    p.picked = range
  end, function()
    p.typing = nil
    if P == p and p.picked then
      pick(p.picked)
    end
  end)
end

--- Is the cursor in it?
---@return boolean
function M.focused()
  return P ~= nil and api.nvim_get_current_win() == P.win
end

--- Open it over the screen; `done` with the range picked, `closed` whether one was or not, before it.
---@param root string
---@param range seam.Range the one shown now, which the cursor starts on
---@param done fun(r: seam.Range)
---@param closed? fun()
function M.open(root, range, done, closed)
  if P then
    return
  end
  local T = refs.timeline(root)
  if not T then
    vim.notify('seam: no commit here to start from', vim.log.levels.WARN)
    return closed and closed()
  end
  local W = math.min(110, vim.o.columns - 6)
  P = { T = T, root = root, W = W, open = {}, files = {}, asking = 0, done = done, closed = closed }
  local p = P
  P.buf = draw.scratch 'since'
  vim.bo[P.buf].bufhidden = 'wipe'
  vim.bo[P.buf].filetype = 'seamsince'
  P.win = api.nvim_open_win(P.buf, true, {
    relative = 'editor',
    row = 2,
    col = math.floor((vim.o.columns - W) / 2),
    width = W,
    height = 3,
    border = 'rounded',
    title = { { ' changes since ', 'SeamLabel' } },
    title_pos = 'left',
    footer = { { ' <CR> show them   V <CR> the selected commits alone   l h open and close   - close all   / type one   q back ', 'SeamLabel' } },
    footer_pos = 'left',
    zindex = ZINDEX,
  })
  local wo = vim.wo[P.win]
  wo.cursorline, wo.wrap, wo.number, wo.relativenumber, wo.signcolumn = true, false, false, false, 'no'
  wo.winhighlight = 'NormalFloat:Normal,FloatBorder:SeamLabel,FloatTitle:SeamLabel,FloatFooter:SeamLabel,WinBar:SeamLabel,WinBarNC:SeamLabel'
  wo.statusline = "%!v:lua.require'seam.screen'.status()"
  local cn, cf, cw = columns()
  wo.winbar = '%#SeamLabel#' .. (' '):rep(cn - 7) .. 'commits' .. (' '):rep(cf - cn - 5) .. 'files' .. (' '):rep(cw - cf) .. 'last commit'

  -- one place alone: its commits are what there is to choose
  if #T.places == 1 then
    P.open[T.places[1].from] = true
  end
  local function is_shown(x)
    if range.to then
      return x.kind == 'commit' and x.commit.hash == range.to
    end
    return x.range.from == range.from
  end
  -- the range shown starts at a commit: open the place with the fewest that has it
  if not vim.iter(M.rows(T, {})):any(is_shown) then
    local best
    for _, pl in ipairs(T.places) do
      if (not best or pl.n < best.n) and vim.iter(M.rows({ places = { pl } }, { [pl.from] = true })):any(is_shown) then
        best = pl
      end
    end
    if best then
      P.open[best.from] = true
    end
  end
  relist(is_shown)

  local function map(lhs, fn)
    vim.keymap.set('n', lhs, fn, { buffer = p.buf, nowait = true, silent = true })
  end
  map('<CR>', function()
    pick(current().range)
  end)
  vim.keymap.set('x', '<CR>', function()
    local a, b = vim.fn.line 'v', vim.fn.line '.'
    api.nvim_feedkeys(vim.keycode '<Esc>', 'nx', false)
    local some = M.alone(P.rows, math.min(a, b), math.max(a, b))
    if some then
      pick(some)
    end
  end, { buffer = p.buf, nowait = true, silent = true })
  map('l', open)
  map('<Right>', open)
  map('h', shut)
  map('<Left>', shut)
  map('-', shut_all)
  map('/', type_one)
  for _, k in ipairs { 'q', '<Esc>' } do
    map(k, M.close)
  end
  api.nvim_create_autocmd('CursorMoved', { buffer = p.buf, callback = dim })
  api.nvim_create_autocmd('WinScrolled', { pattern = tostring(p.win), callback = count })
  api.nvim_create_autocmd('WinLeave', {
    buffer = p.buf,
    callback = function()
      vim.schedule(function()
        if P == p and not p.typing and not picker.is_open() and api.nvim_get_current_win() ~= p.win then
          M.close()
        end
      end)
    end,
  })
  vim.system(
    { 'git', '-C', root, 'ls-files', '--others', '--exclude-standard', '-z' },
    { text = true, env = changes().env },
    vim.schedule_wrap(function(res)
      p.untracked = vim.split(res.stdout or '', '\0', { trimempty = true })
      if P == p then
        count()
      end
    end)
  )
  vim.cmd 'redrawstatus'
end

return M
