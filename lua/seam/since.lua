-- Choosing the two ends of the range of changes, `f` where it starts and `t` where it ends, from the
-- filter: a float with a row a place other branches were left at, the last worked on first, opening
-- to the commits made here since. One end is picked at a time and the other stays, unless the two
-- would then be the wrong way round. With the cursor on a commit, those the range would not hold are
-- dim. Commits selected with `V` are a range alone, both ends at once. `/` types one by name.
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
---@field range seam.Range the range that starts there
---@field to string|nil the commit a range that ends there ends at; none on the first row, the working tree
---@field to_name string|nil
---@field left string|nil of a branch, where it was left
---@field place seam.Place|nil its own, or the one it is under
---@field commit seam.Commit|nil

--- The rows, those of the places `open` holds with their commits under them.
---@param T seam.Timeline
---@param open table<string, boolean> by a place's `from`
---@return seam.SinceRow[]
function M.rows(T, open)
  local out = { { kind = 'head', range = { from = 'HEAD' } } }
  for _, p in ipairs(T.places) do
    local first = p.from == refs.EMPTY
    out[#out + 1] = {
      kind = 'place',
      place = p,
      range = { from = p.from, name = refs.place_name(p) },
      -- a branch ends at its own last commit, which need not be one of those here
      to = first and p.commits[#p.commits].hash or p.tip,
      to_name = refs.place_name(p),
      left = not first and p.from or nil,
    }
    for _, c in ipairs(open[p.from] and p.commits or {}) do
      out[#out + 1] = { kind = 'commit', place = p, commit = c, range = { from = c.from, name = refs.last(c.n) }, to = c.hash }
    end
  end
  return out
end

--- Where a commit is in the line of commits here, the newest 1; nil of one that is not in it.
---@param T seam.Timeline
---@param ref string
---@return integer|nil
local function position(T, ref)
  if ref == 'HEAD' then
    return 1
  end
  local before = ref:sub(-1) == '^'
  if not T.at then
    T.at = {}
    for i, c in ipairs(T.commits) do
      T.at[c.hash] = i
      -- the last of them has a parent that is not in the list, or none
      T.at[c.from] = T.at[c.from] or i + 1
    end
  end
  local i = T.at[before and ref:sub(1, -2) or ref]
  return i and i + (before and 1 or 0)
end

--- The range with one end of it picked, the other as it was. A branch that does not come after the
--- start is taken from where it was left, a commit that does not is that commit alone; a start at or after the end lets the end go, to the working tree.
---@param T seam.Timeline
---@param now seam.Range
---@param x { range: seam.Range, to?: string, to_name?: string, left?: string } a row, or what was typed
---@param ending boolean is it the end that is picked
---@param is_before fun(a: string, b: string): boolean git's say, where the list cannot tell
---@return seam.Range range, 'branch'|'alone'|'open'|nil turned what became of the other end
function M.joined(T, now, x, ending, is_before)
  local from, to = x.range.from, now.to
  if ending then
    from, to = now.from, x.to
  end
  local out = ending and { from = from, name = now.name } or { from = from, name = x.range.name }
  if not to then
    return out
  end
  local a, b = position(T, from), position(T, to)
  local ok = from == refs.EMPTY
  if not ok and a and b then
    ok = a > b
  elseif not ok then
    ok = is_before(from, to)
  end
  if ok then
    out.to, out.to_name = to, ending and x.to_name or not ending and now.to_name or nil
    -- `the last 3 commits` are the last no more
    if (out.name or ''):find '^the last ' then
      out.name = nil
    end
    return out
  elseif ending and x.left and x.left ~= to then
    return { from = x.left, to = to, to_name = x.to_name }, 'branch'
  elseif ending then
    local c = b and T.commits[b]
    return { from = c and c.from == refs.EMPTY and c.from or to .. '^', to = to, to_name = x.to_name }, 'alone'
  end
  return out, 'open'
end

--- The rows of commits the range `r` does not hold, of those under the same place as row `at`.
---@param T seam.Timeline
---@param rows seam.SinceRow[]
---@param at integer
---@param r seam.Range
---@return integer[]
function M.left_out(T, rows, at, r)
  local out = {}
  if not rows[at] or rows[at].kind ~= 'commit' then
    return out
  end
  local first = at
  while rows[first - 1].kind == 'commit' do
    first = first - 1
  end
  local newest, start = r.to and position(T, r.to) or 1, position(T, r.from)
  for i = first, #rows do
    if rows[i].kind ~= 'commit' then
      break
    end
    local n = rows[i].commit.n
    if n < newest or (start and n >= start) then
      out[#out + 1] = i
    end
  end
  return out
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
---@field range seam.Range the one shown now
---@field ending boolean is the end being picked, not the start
---@field before table<string, boolean> what git said of two commits' order
---@field files table<string, integer|false> how many files changed in a range, by its ends; false while git is asked
---@field asking integer
---@field untracked string[]|nil
---@field typing boolean|nil
---@field soon boolean|nil a repaint is on its way
local P -- the open float

local function changes()
  return require 'seam.changes'
end

-- the range picking `x` shows
local function would(x)
  local p = P
  return M.joined(p.T, p.range, x, p.ending, function(a, b)
    local k = a .. ' ' .. b
    if p.before[k] == nil then
      p.before[k] = refs.is_before(p.root, a, b)
    end
    return p.before[k]
  end)
end

local function key_of(r)
  return r.from .. ' ' .. (r.to or '')
end

-- how many commits a range holds, of those here; nil when the list cannot tell
local function size(r)
  local a, b = position(P.T, r.from), r.to and position(P.T, r.to) or 1
  return a and b and a - b or nil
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
  local range = would(x)
  local n, when = size(range), ''
  if x.kind == 'head' then
    r:add('  '):add(P.ending and 'the working tree, as it is now' or 'not committed yet', 'SeamRange')
  elseif x.kind == 'place' then
    r:add(#x.place.commits == 0 and '  ' or P.open[x.place.from] and '▾ ' or '▸ ', 'SeamText')
    names(r, x.place, cn - 8 - r.w)
    n, when = n or not range.to and x.place.n or nil, x.place.when or ''
  else
    r:add('    '):add(draw.trunc(x.commit.subject, cn - 8 - r.w), 'SeamText')
    when = x.commit.when
  end
  right(r, cn, n and n > 0 and tostring(n) or '', 'SeamText')
  local files = P.files[key_of(range)]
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

-- the files changed in the range each row would show, the ones the tree can hold, asked for the rows in view
local function count()
  if not (P and P.untracked) then
    return
  end
  local first, last = vim.fn.line('w0', P.win), vim.fn.line('w$', P.win)
  for i = first, last do
    local x = P.rows[i]
    if P.asking >= AT_ONCE then
      return
    end
    local range = x and would(x)
    local key = range and key_of(range)
    if key and P.files[key] == nil then
      P.files[key], P.asking = false, P.asking + 1
      local p = P
      local cmd = { 'git', '-C', P.root, 'diff', '--name-only', '--no-renames', '--relative', '-z', range.from }
      vim.system(
        vim.list_extend(cmd, { range.to or '--', range.to and '--' or nil }),
        { text = true, env = changes().env },
        vim.schedule_wrap(function(res)
          p.asking = p.asking - 1
          if P ~= p then
            return
          end
          if res.code == 0 then
            local seen, n = {}, 0
            for _, path in ipairs(vim.list_extend(vim.split(res.stdout or '', '\0', { trimempty = true }), range.to and {} or p.untracked)) do
              if not seen[path] and changes().is_ts(path) then
                seen[path], n = true, n + 1
              end
            end
            p.files[key] = n
          end
          paint_soon()
          count()
        end)
      )
    end
  end
end

-- the commits the range at the cursor would leave out, dim: a mark a run of them, so a long list
-- moves as a short one
local function dim()
  if not (P and api.nvim_win_is_valid(P.win)) then
    return
  end
  api.nvim_buf_clear_namespace(P.buf, ns, 0, -1)
  local at = api.nvim_win_get_cursor(P.win)[1]
  if not P.rows[at] then
    return
  end
  local out = M.left_out(P.T, P.rows, at, (would(P.rows[at])))
  local i = 1
  while out[i] do
    local e = i
    while out[e + 1] == out[e] + 1 do
      e = e + 1
    end
    api.nvim_buf_set_extmark(P.buf, ns, out[i] - 1, 0, { end_row = out[e], end_col = 0, strict = false, hl_group = 'SeamDim', priority = 400 })
    i = e + 1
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

-- one end picked, a row or what was typed; what became of the other end is said when it did not stay
local function pick_end(x)
  local range, turned = would(x)
  local was = P.range
  pick(range)
  if turned == 'branch' then
    vim.notify(('seam: all of %s, from where it was left, as it is not after %s'):format(changes().end_name(range), changes().name(was)), vim.log.levels.INFO)
  elseif turned == 'alone' then
    vim.notify(('seam: that commit alone, as it is not after %s; f picks where the range starts'):format(changes().name(was)), vim.log.levels.INFO)
  elseif turned == 'open' and x.kind ~= 'head' then
    vim.notify(
      ('seam: up to the working tree again, as it is not before %s; t picks where the range ends'):format(changes().end_name(was)),
      vim.log.levels.INFO
    )
  end
end

local function type_one()
  local p = P
  p.typing = true
  refs.type(p.root, p.T, p.win, p.ending, function(x)
    p.picked = x
  end, function()
    p.typing = nil
    if P == p and p.picked then
      pick_end(p.picked)
    end
  end)
end

--- Is the cursor in it?
---@return boolean
function M.focused()
  return P ~= nil and api.nvim_get_current_win() == P.win
end

-- the list for one end of the range: what it is called, and the cursor on the end shown now, the
-- place it is under open; for an end at the working tree, the place the range starts at, for its
-- commits are the ones to end at
local function choose(ending)
  P.ending = ending
  local range, T = P.range, P.T
  local title = ending and (' changes from %s, up to '):format(changes().name(range))
    or range.to and (' changes up to %s, from '):format(changes().end_name(range))
    or ' changes from '
  api.nvim_win_set_config(P.win, {
    title = { { title, 'SeamLabel' } },
    title_pos = 'left',
    footer = {
      {
        (' <CR> %s here   %s   V <CR> the selected commits alone   l h open and close   / type one   q back '):format(
          ending and 'ends' or 'starts',
          ending and 'f the start' or 't the end'
        ),
        'SeamLabel',
      },
    },
    footer_pos = 'left',
  })
  local start = position(T, range.from)
  local function starts(x)
    if x.kind == 'commit' then
      return start ~= nil and position(T, x.range.from) == start
    end
    return x.range.from == range.from
  end
  local function ends(x)
    return x.to == range.to
  end
  local function open_for(is_it)
    if vim.iter(M.rows(T, {})):any(is_it) then
      return
    end
    -- under the place with the fewest commits that has it
    local best
    for _, pl in ipairs(T.places) do
      if (not best or pl.n < best.n) and vim.iter(M.rows({ places = { pl } }, { [pl.from] = true })):any(is_it) then
        best = pl
      end
    end
    if best then
      P.open[best.from] = true
    end
  end
  if ending and not range.to then
    open_for(starts)
    for _, pl in ipairs(T.places) do
      if pl.from == range.from then
        P.open[pl.from] = true
      end
    end
  else
    open_for(ending and ends or starts)
  end
  relist(ending and ends or starts)
end

--- Open it over the screen; `done` with the range picked, `closed` whether one was or not, before it.
---@param root string
---@param range seam.Range the one shown now, which the cursor starts on
---@param ending boolean the end is picked first, not the start
---@param done fun(r: seam.Range)
---@param closed? fun()
function M.open(root, range, ending, done, closed)
  if P then
    return
  end
  local T = refs.timeline(root)
  if not T then
    vim.notify('seam: no commit here to start from', vim.log.levels.WARN)
    return closed and closed()
  end
  local W = math.min(110, vim.o.columns - 6)
  P = { T = T, root = root, W = W, range = range, ending = ending, before = {}, open = {}, files = {}, asking = 0, done = done, closed = closed }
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
  choose(ending)

  local function map(lhs, fn)
    vim.keymap.set('n', lhs, fn, { buffer = p.buf, nowait = true, silent = true })
  end
  map('<CR>', function()
    pick_end(current())
  end)
  vim.keymap.set('x', '<CR>', function()
    local a, b = vim.fn.line 'v', vim.fn.line '.'
    api.nvim_feedkeys(vim.keycode '<Esc>', 'nx', false)
    local some = M.alone(P.rows, math.min(a, b), math.max(a, b))
    if some then
      pick(some)
    end
  end, { buffer = p.buf, nowait = true, silent = true })
  map('f', function()
    choose(false)
  end)
  map('t', function()
    choose(true)
  end)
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
