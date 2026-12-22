-- The Map's flow: what the row calls above, gathered under heads (a folder,
-- or the type each gives), a line down the left through the heads into the
-- row, written as what it takes → its name → what it gives; from its name
-- a line on down to its callers, gathered the same way. Each item
-- where it is and its name in columns, then its signature straight after;
-- nothing is cut: a line too long for the pane goes on under itself, and
-- a flow taller than the pane has its smallest groups closed to a line
-- each. An empty row between groups and where an item asks, between files.
-- Pure: pieces in, rows out with what each name stands for in `meta.hits`.
local canvas = require 'seam.map.canvas'
local draw = require 'seam.draw'
local fold = require 'seam.map.fold'
local M = {}

-- the column the line down the left runs in
M.G = 1

-- the rows the line falls under the row before it turns to its callers,
-- so they stand apart from it
M.DROP = 2

---@class seam.FlowItem
---@field cols table[][] each column's pieces `{ text, hl, hit }`, aligned down the side
---@field tail table[]|nil pieces straight after the columns, going on under themselves past the pane's edge
---@field gap boolean|nil an empty row before it

---@class seam.FlowGroup
---@field head table[] pieces
---@field items seam.FlowItem[]
---@field key string|nil what it is opened by, else its head's text
---@field files integer|nil the files its items are in, for its closed line
---@field names integer|nil the names it holds, for its closed line and its fold, else its items
---@field closed table[]|nil pieces its closed line says after ▸, in place of its head and its count

local function width(segs)
  local n = 0
  for _, s in ipairs(segs) do
    n = n + vim.fn.strchars(s[1])
  end
  return n
end

-- what a group is opened by: its key, else its head's text
local function key_of(g)
  if g.key then
    return g.key
  end
  local t = {}
  for _, s in ipairs(g.head) do
    t[#t + 1] = s[1]
  end
  return table.concat(t)
end

-- each column as wide as its widest down the side
local function widths(groups)
  local ws = {}
  for _, g in ipairs(groups) do
    for _, it in ipairs(g.items) do
      for k, c in ipairs(it.cols) do
        ws[k] = math.max(ws[k] or 0, width(c))
      end
    end
  end
  return ws
end

-- a head's join to the line down at `x`: the line's branch, then a stroke
local function join(cv, x, y)
  cv:bit(x, y, 2, 'SeamMapLine')
  cv:put(x + 1, y, '─', 'SeamMapLine')
end

-- pieces as words, each its pieces up to and taking a space, so a line
-- breaks only between them; an arrow keeps to the word after it
local function words(segs)
  local out, cur = {}, { pieces = {}, w = 0 }
  local function close()
    local text = ''
    for _, p in ipairs(cur.pieces) do
      text = text .. p[1]
    end
    if vim.trim(text) == '→' then
      return
    end
    if #cur.pieces > 0 then
      out[#out + 1] = cur
    end
    cur = { pieces = {}, w = 0 }
  end
  for _, s in ipairs(segs) do
    local i = 1
    while i <= #s[1] do
      local sp = s[1]:find(' ', i, true)
      local e = sp or #s[1]
      local text = s[1]:sub(i, e)
      -- the mark of where the row's name starts kept on its first letter
      cur.pieces[#cur.pieces + 1] = { text, s[2], s[3], from = i == 1 and s.from or nil }
      cur.w = cur.w + vim.fn.strchars(text)
      if sp then
        close()
      end
      i = e + 1
    end
  end
  close()
  return out
end

--- Pieces in lines of at most `room` columns, broken between words; a word
--- longer than a line has a line of its own and goes past it. With them
--- how far in from the first each line starts: 2, or with `hang`,
--- `hang` past the middle of the marked piece (`from`) once a line has
--- it, so a line falling from there runs clear of the lines under it; each line
--- after the first ends 2 past where the first may.
---@param segs table[]
---@param room integer
---@param hang integer|nil
---@return table[][] lines
---@return integer[] indents
function M.wrap(segs, room, hang)
  room = math.max(room, 8)
  local lines, indents, cur, w = {}, { 0 }, {}, 0
  local at -- the middle of the marked piece, from the first line's start
  for _, wd in ipairs(words(segs)) do
    local bare = wd.w - #(wd.pieces[#wd.pieces][1]:match ' *$')
    -- a line goes on from its first letter
    if not (w == 0 and #lines > 0 and bare == 0) then
      if w > 0 and w + bare > math.max(room - math.max(indents[#lines + 1] - 2, 0), 8) then
        lines[#lines + 1], cur, w = cur, {}, 0
        indents[#lines + 1] = at and at + hang or 2
      end
      for _, p in ipairs(wd.pieces) do
        if hang and p.from then
          at = indents[#lines + 1] + w + math.floor(vim.fn.strchars(p[1]) / 2)
        end
        cur[#cur + 1] = p
        w = w + vim.fn.strchars(p[1])
      end
    end
  end
  if #cur > 0 then
    lines[#lines + 1] = cur
  end
  -- no spaces at a line's end, to run past the pane
  for _, l in ipairs(lines) do
    while #l > 0 and l[#l][1]:match '^ *$' do
      l[#l] = nil
    end
    local last = l[#l]
    if last then
      l[#l] = { (last[1]:gsub(' +$', '')), last[2], last[3], from = last.from }
    end
  end
  return lines, indents
end

-- an item's rows from `y`: its columns, then its tail from after them,
-- going on two columns in under itself, after an empty row with `gap`;
-- the row after it
local function put_item(cv, it, ws, x, y, width)
  if it.gap then
    y = y + 1
  end
  for k, c in ipairs(it.cols) do
    if cv then
      cv:seg(c, x, y)
    end
    x = x + ws[k] + 2
  end
  x = x + 1
  local lines = it.tail and M.wrap(it.tail, width - x - 2) or {}
  for k, l in ipairs(lines) do
    if cv then
      cv:seg(l, k == 1 and x or x + 2, y + k - 1)
    end
  end
  return y + math.max(#lines, 1)
end

-- the rows a group takes open from column `x`, its head among them
local function rows_of(g, ws, x, width)
  local y = 1
  for _, it in ipairs(g.items) do
    y = put_item(nil, it, ws, x, y, width)
  end
  return y
end

-- a group closed at `x`, `y`: its head after ▸, how many names in how many
-- files, or what it says closed; all of it opening it with l
local function put_closed(cv, g, k, x, y)
  local hit = { fold = k, label = key_of(g) }
  local segs = { { '▸ ', 'SeamLabel', hit } }
  for _, s in ipairs(g.closed or g.head) do
    segs[#segs + 1] = { s[1], s[2], hit }
  end
  if not g.closed then
    local count = draw.plural(g.names or #g.items, 'name') .. (g.files and (' in ' .. draw.plural(g.files, 'file')) or '')
    segs[#segs + 1] = { '  ' .. count, 'SeamLabel', hit }
  end
  cv:seg(segs, x, y)
end

--- The rows: `top` above, a line down from its heads into `centre`, from
--- the middle of the centre's name (`centre.from`, its piece), else its end, a line on
--- down to `bottom`'s heads. Past `height` rows the groups
--- of both sides with the fewest names close to a line each
--- (seam.map.fold), but as `open` and `all` have them; each opened by
--- `left:` above or `right:` below, then its key.
---@param top seam.FlowGroup[]
---@param centre { segs: table[], from: integer|nil }
---@param bottom seam.FlowGroup[]
---@param o { width: integer, height: integer|nil, open: table<string, boolean>|nil, all: 'open'|'shut'|nil }
---@return table[]
function M.draw(top, centre, bottom, o)
  local G = M.G
  local cv = canvas.new()
  local ws, bws = widths(top), widths(bottom)
  local cx = #top > 0 and G + 5 or 0
  -- the centre, going on under itself clear of the line from its name;
  -- the middle of its name and where it ends
  local segs = { unpack(centre.segs) }
  local n_ = centre.from and segs[centre.from]
  if n_ then
    segs[centre.from] = { n_[1], n_[2], n_[3], from = true }
  end
  local lines, ins = M.wrap(segs, o.width - cx - 2, 2)
  local ox, oline, e
  for li, l in ipairs(lines) do
    local x = cx + ins[li]
    for _, s in ipairs(l) do
      if s.from then
        ox, oline = x + math.floor(vim.fn.strchars(s[1]) / 2), li
      end
      x = x + vim.fn.strchars(s[1])
    end
    e = x
  end
  local bx = ox and math.min(ox, cx + 2) or e + 3
  -- what closes: the rows left once the row, the line alone and the empty
  -- rows between groups are taken, shared by both sides
  local keys, gs = {}, {}
  local function measure(list, side, ws_, x)
    for _, g in ipairs(list) do
      keys[g] = side .. ':' .. key_of(g)
      gs[#gs + 1] = { key = keys[g], lines = rows_of(g, ws_, x, o.width), n = g.names or #g.items }
    end
  end
  measure(top, 'left', ws, G + 5)
  measure(bottom, 'right', bws, bx + 5)
  local fixed = #lines + #top + (#bottom > 0 and M.DROP + #bottom or 0)
  if o.labels then
    fixed = fixed + (#top > 0 and 2 or 0) + (#bottom > 0 and 2 or 0)
  end
  local shut = fold.closed(gs, (o.height or math.huge) - fixed, o.open or {}, o.all)
  -- the columns as wide as the open groups need; narrower, they take no
  -- more rows than measured
  local function open_of(list)
    return vim.tbl_filter(function(g)
      return not shut[keys[g]]
    end, list)
  end
  ws, bws = widths(open_of(top)), widths(open_of(bottom))
  -- a side's groups from `y` on the line down at `x`: each head, its items
  -- under it, or its closed line; the last head's row and the row after
  local function side(list, ws_, x, y)
    local last
    for gi, g in ipairs(list) do
      if gi > 1 then
        y = y + 1
      end
      join(cv, x, y)
      last = y
      if shut[keys[g]] then
        put_closed(cv, g, keys[g], x + 3, y)
        y = y + 1
      else
        cv:seg(fold.head(g.head, keys[g]), x + 3, y)
        y = y + 1
        for _, it in ipairs(g.items) do
          local cols = {}
          for i, c in ipairs(it.cols) do
            cols[i] = fold.inside(c, keys[g])
          end
          y = put_item(cv, { cols = cols, tail = it.tail and fold.inside(it.tail, keys[g]), gap = it.gap }, ws_, x + 5, y, o.width)
        end
      end
    end
    return last, y
  end
  local y = 0
  if #top > 0 then
    -- what the side is to the row over it, then a row of the line alone
    -- between the calls and the row
    local y0 = 0
    if o.labels then
      cv:seg({ { o.labels[1], 'SeamSection' } }, G, 0)
      y0 = 2
    end
    y = select(2, side(top, ws, G, y0)) + 1
    cv:v(G, y0, y)
    cv:bit(G, y, 2, 'SeamMapLine')
    cv:put(G + 1, y, '──▶', 'SeamMapLine')
  end
  local oy
  for li, l in ipairs(lines) do
    local x = cx + ins[li]
    if li == oline then
      oy = y
    end
    cv:seg(l, x, y)
    y = y + 1
  end
  y = y - 1
  if #bottom > 0 then
    local top_y
    if ox then
      -- from under its name's middle down a while, left, then down under the row
      local turn = y + M.DROP
      top_y = turn
      cv:v(ox, oy, turn)
      if bx < ox then
        cv:h(bx, ox, turn)
      else
        top_y = oy
      end
      y = turn + 1
    else
      top_y = y
      cv:put(e + 1, y, '──', 'SeamMapLine')
      cv:bit(bx, y, 8, 'SeamMapLine')
      y = y + M.DROP
    end
    if o.labels then
      cv:seg({ { o.labels[2], 'SeamSection' } }, bx + 3, y + 1)
      y = y + 2
    end
    local last = side(bottom, bws, bx, y + 1)
    cv:v(bx, top_y, last)
  end
  return cv:rows(1)
end

return M
