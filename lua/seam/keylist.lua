-- `?`: every key where the cursor is, in a float with a prompt. Typing
-- narrows the list to the keys whose words have all that is typed, `fold`,
-- `next change`; `<CR>` presses the one selected, so a key is found by what
-- it does and done from there. Grouped as KEYS.md is while nothing is
-- typed.
local api = vim.api
local draw = require 'seam.draw'
local M = {}

---@class seam.KeyEntry
---@field group string
---@field keys string as listed: `]c [c`, `za / zc`
---@field text string what it does
---@field press string|nil the first of the keys, what <CR> presses; nil for one that is no single key

local L -- the list open: { win, buf, iwin, input, back, entries, shown, sel, top }
local ns = api.nvim_create_namespace 'seam.keylist'
local WIDE = 118

--- The keys an entry lists: `]c [c`, `za / zc / <Tab>`, `v / V then c`.
---@param s string
---@return string[]
function M.split(s)
  local out = {}
  for _, k in ipairs(vim.split(s, '%s+', { trimempty = true })) do
    -- `/` between keys, and the search key alone
    if k ~= '/' or s == '/' then
      if k == 'then' then
        return {}
      end
      out[#out + 1] = k
    end
  end
  return out
end

---@param groups seam.KeyGroup[]
---@return seam.KeyEntry[]
function M.entries(groups)
  local out = {}
  for _, g in ipairs(groups) do
    for _, e in ipairs(g[2]) do
      out[#out + 1] = { group = g[1], keys = e[1], text = e[2], press = M.split(e[1])[1] }
    end
  end
  return out
end

-- how well `w` is said by the entry: the key itself, a word of its own in
-- what it does or its group's title, a part of one; nil when it is not
local function said(e, w)
  if vim.tbl_contains(M.split(e.keys), w) then
    return 3
  end
  local text = ' ' .. (e.text .. ' ' .. e.group):lower() .. ' '
  local low = vim.pesc(w:lower())
  return text:find('%f[%w]' .. low .. '%f[%W]') and 2 or text:find(low) and 1 or nil
end

--- The entries that have every word of `query`, in their key, what they do
--- or their group's title, a group whole and the group that says it best
--- first.
---@param entries seam.KeyEntry[]
---@param query string
---@return seam.KeyEntry[]
function M.match(entries, query)
  local words = vim.split(vim.trim(query), '%s+', { trimempty = true })
  if #words == 0 then
    return entries
  end
  local out, score, best, at = {}, {}, {}, {}
  for i, e in ipairs(entries) do
    local n = 0
    for _, w in ipairs(words) do
      local s = said(e, w)
      n = s and n and n + s or nil
    end
    if n then
      out[#out + 1] = e
      score[e], at[e] = n, i
      best[e.group] = math.max(best[e.group] or 0, n)
      at[e.group] = at[e.group] or i
    end
  end
  table.sort(out, function(a, b)
    if a.group ~= b.group then
      if best[a.group] ~= best[b.group] then
        return best[a.group] > best[b.group]
      end
      return at[a.group] < at[b.group]
    end
    return score[a] > score[b] or (score[a] == score[b] and at[a] < at[b])
  end)
  return out
end

-- the rows of the list, each with the entry it is of
local function rows()
  local kw = 0
  for _, e in ipairs(L.entries) do
    kw = math.max(kw, api.nvim_strwidth(e.keys))
  end
  kw = kw + 3
  L.kw = kw
  local words = vim.split(vim.trim(L.query):lower(), '%s+', { trimempty = true })
  -- the words typed, where `text` has them, from byte `at` of row `r`
  local function mark(r, at, text)
    for _, w in ipairs(words) do
      local s, e = text:lower():find(w, 1, true)
      if s then
        r.h[#r.h + 1] = { at + s - 1, at + e, 'SeamPickMatch', 200 }
      end
    end
  end
  local out, group = {}, nil
  for i, e in ipairs(L.shown) do
    if e.group ~= group then
      if group then
        out[#out + 1] = draw.row()
      end
      local t = draw.row():add(' ' .. e.group, 'SeamBold')
      mark(t, 1, e.group)
      out[#out + 1] = t
      group = e.group
    end
    local r = draw.row { entry = i }
    r:add('   '):add(e.keys, 'SeamKey'):to(3 + kw)
    local at = r.b
    r:add(e.text, 'SeamText')
    mark(r, at, e.text)
    out[#out + 1] = r
  end
  if #out == 0 then
    out[1] = draw.row():add('   no key here does that', 'SeamLabel')
  end
  return out
end

local function footer()
  local e = L.shown[L.sel]
  local does = e and e.press and (' <CR> presses ' .. e.press .. '   ') or ' '
  return { { does .. '<C-n> <C-p> move   ? <Esc> close ', 'SeamKeyWord' } }
end

local function drawn()
  local list = rows()
  draw.put(L.buf, list)
  local at
  for i, r in ipairs(list) do
    if r.meta.entry == L.sel then
      at = i
    end
  end
  api.nvim_buf_clear_namespace(L.buf, ns, 0, -1)
  if at then
    api.nvim_buf_set_extmark(L.buf, ns, at - 1, 0, { line_hl_group = 'CursorLine', priority = 95 })
    -- the first of a group with its title
    api.nvim_win_set_cursor(L.win, { L.sel == 1 and 1 or at, 0 })
    if L.sel > 1 then
      local h = api.nvim_win_get_height(L.win)
      api.nvim_win_call(L.win, function()
        local top = vim.fn.line 'w0'
        vim.fn.winrestview { topline = math.max(math.min(top, at - 1), at - h + 1) }
      end)
    end
  end
  api.nvim_win_set_config(L.win, { footer = footer(), footer_pos = 'right' })
end

local function filter()
  if not L then
    return
  end
  local q = api.nvim_buf_get_lines(L.input, 0, 1, false)[1] or ''
  if q ~= L.query then
    L.query, L.sel = q, 1
    L.shown = M.match(L.entries, q)
    drawn()
  end
end

local function move(d)
  if #L.shown > 0 then
    L.sel = (L.sel - 1 + d) % #L.shown + 1
    drawn()
  end
end

-- closed, the cursor back where it was unless it went elsewhere
local function shut(back)
  if not L then
    return
  end
  local l = L
  L = nil
  vim.cmd 'stopinsert'
  for _, w in ipairs { l.iwin, l.win } do
    if api.nvim_win_is_valid(w) then
      api.nvim_win_close(w, true)
    end
  end
  if back and api.nvim_win_is_valid(l.back) then
    api.nvim_set_current_win(l.back)
  end
end

function M.close()
  shut(true)
end

function M.is_open()
  return L ~= nil
end

--- What it shows, for the specs.
---@return { keys: string[], sel: integer }|nil
function M.state()
  return L and {
    sel = L.sel,
    keys = vim.tbl_map(function(e)
      return e.keys
    end, L.shown),
  }
end

--- `<CR>`: the key selected, pressed where the cursor was.
function M.press()
  filter()
  local e = L and L.shown[L.sel]
  if not (e and e.press) then
    return
  end
  shut(true)
  vim.schedule(function()
    api.nvim_feedkeys(vim.keycode(e.press), 'm', false)
  end)
end

---@param groups seam.KeyGroup[]
function M.open(groups)
  if L then
    return M.close()
  end
  local entries = M.entries(groups)
  L = { back = api.nvim_get_current_win(), entries = entries, shown = entries, sel = 1, query = '' }
  local list = rows()
  local w = 0
  for _, r in ipairs(list) do
    w = math.max(w, r.w + 1)
  end
  w = math.min(math.max(w, 60), WIDE, vim.o.columns - 4)
  local h = math.min(#list, vim.o.lines - 8)
  L.buf = draw.scratch 'keys'
  vim.bo[L.buf].bufhidden = 'wipe'
  -- its bottom where the status line's keys are, the prompt over it; it keeps its place as it narrows
  local col = math.max(0, vim.o.columns - w - 3)
  local row = vim.o.lines - 2 - h - 2
  L.win = api.nvim_open_win(L.buf, false, { relative = 'editor', row = row, col = col, width = w, height = h, border = 'rounded', zindex = 40 })
  local wo = vim.wo[L.win]
  wo.cursorline, wo.number, wo.relativenumber, wo.signcolumn = false, false, false, 'no'
  wo.scrolloff = 0
  wo.fillchars = 'eob: '
  -- what does not fit goes on under its words, not under the keys
  wo.wrap, wo.linebreak, wo.breakindent, wo.breakindentopt = true, true, true, 'shift:' .. L.kw
  wo.winhighlight = 'NormalFloat:Normal,FloatBorder:SeamSep,FloatFooter:SeamKeyWord'
  wo.statusline = "%!v:lua.require'seam.screen'.status()"
  L.input = api.nvim_create_buf(false, true)
  local b = L.input
  vim.bo[b].bufhidden = 'wipe'
  vim.bo[b].filetype = 'seampicker'
  vim.b[b].completion = false
  L.iwin = api.nvim_open_win(b, true, {
    relative = 'editor',
    row = row - 2,
    col = col,
    width = w,
    height = 1,
    style = 'minimal',
    border = { '╭', '─', '╮', '│', '┤', '─', '├', '│' },
    title = { { ' keys: type what you want to do ', 'SeamLabel' } },
    zindex = 41,
  })
  vim.wo[L.iwin].winhighlight = 'NormalFloat:Normal,FloatBorder:SeamSep,FloatTitle:SeamLabel'
  vim.wo[L.iwin].statusline = "%!v:lua.require'seam.screen'.status()"
  api.nvim_buf_set_extmark(b, ns, 0, 0, { virt_text = { { ' > ', 'SeamLabel' } }, virt_text_pos = 'inline', right_gravity = false })
  drawn()

  local o = { buffer = b, nowait = true, silent = true }
  local function map(lhs, fn)
    vim.keymap.set({ 'i', 'n' }, lhs, fn, o)
  end
  for lhs, d in pairs { ['<C-n>'] = 1, ['<Down>'] = 1, ['<C-p>'] = -1, ['<Up>'] = -1 } do
    map(lhs, function()
      move(d)
    end)
  end
  map('<CR>', M.press)
  map('<Esc>', M.close)
  map('<C-c>', M.close)
  -- opened to look and closed with the same key; no key's words have a `?`
  map('?', M.close)
  api.nvim_create_autocmd({ 'TextChangedI', 'TextChanged' }, { buffer = b, callback = filter })
  api.nvim_create_autocmd('WinLeave', {
    buffer = b,
    once = true,
    callback = function()
      vim.schedule(function()
        if L and L.input == b then
          shut(false)
        end
      end)
    end,
  })
  vim.cmd 'startinsert!'
end

return M
