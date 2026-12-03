-- `gr`, from any screen: the reviews in a float over it, the list left and the review under the
-- cursor right. `<CR>` makes one the active review; the screen under stays the one it was.
local api = vim.api
local active = require 'seam.review.active'
local draw = require 'seam.draw'
local lists = require 'seam.review.lists'
local rdoc = require 'seam.review.doc'
local rdraw = require 'seam.review.draw'
local st = require 'seam.state'
local M = {}

local dlg

local row, trunc, plural = draw.row, draw.trunc, draw.plural

-- how long ago a review's file last changed, in words
local function age(sec)
  if not sec or sec == 0 then
    return nil
  end
  local d = os.time() - sec
  if d < 3600 then
    return 'just now'
  elseif d < 86400 then
    return plural(math.floor(d / 3600), 'hour') .. ' ago'
  elseif d < 2 * 86400 then
    return 'yesterday'
  elseif d < 60 * 86400 then
    return math.floor(d / 86400) .. ' days ago'
  end
  return math.floor(d / (30 * 86400)) .. ' months ago'
end

-- the rows of a review's preview, its head and its tab line
local function preview_rows(entry, pw)
  local doc = entry.doc
  local open_rev = entry.status == 'open'
  local is_active = st.review and st.review.doc and st.review.doc._path == entry.path
  local h = row():add(' ' .. entry.title, 'SeamGoalTitle')
  h:add(open_rev and '   open' or '   ✓ closed', open_rev and 'SeamLabel' or 'SeamSignAdd')
  if is_active then
    h:add('   active', 'SeamTitle')
  end
  if age(entry.mtime) then
    h:add('   ' .. age(entry.mtime), 'SeamLabel')
  end

  local t = row():add(' '):add(' Review Preview ', 'SeamTab')
  if is_active then
    t:add('   active in Seam (x to clear)', 'SeamTitle')
  end

  local out = { row() }
  out[#out + 1] = row():add('  file: ', 'SeamLabel'):add(entry.path:sub(#st.root + 2), 'SeamPath')
  out[#out + 1] = row()

  local first = doc.sections[1]
  if first and rdoc.is_prose_section(first) and first.body and first.body ~= '' then
    local lines = vim.split(first.body, '\n', { plain = true })
    local preview_lines = {}
    for i = 1, math.min(#lines, 12) do
      preview_lines[#preview_lines + 1] = lines[i]
    end
    rdraw.add_markdown(out, table.concat(preview_lines, '\n'), pw, '  ')
    out[#out + 1] = row()
  end

  out[#out + 1] = row():add('  Changes', 'SeamSection')
  out[#out + 1] = row()
  local code_n = 0
  for _, sec in ipairs(doc.sections or {}) do
    local chunks = rdoc.section_chunks(sec)
    local sc_open = rdoc.move_counts(rdoc.section_threads(doc, sec))
    local r = row()
    if #chunks == 0 then
      r:add('  ¶ ', 'SeamTitle'):add(sec.title, 'SeamText')
    else
      code_n = code_n + 1
      r:add(('  %d. '):format(code_n), 'SeamTitle'):add(sec.title, 'SeamText')
      local entries = vim.tbl_map(function(en)
        return en.chunk
      end, chunks)
      r:add(('   (%s)'):format(rdoc.members_text(entries)), 'SeamLabel')
    end
    rdraw.add_open(r, sc_open, '  ')
    out[#out + 1] = r
  end

  local open_list = {}
  for _, th in ipairs(doc.threads or {}) do
    if (th.status or 'open') == 'open' then
      open_list[#open_list + 1] = th
    end
  end
  if #open_list > 0 then
    out[#out + 1] = row()
    out[#out + 1] = row():add(('  Open threads (%d)'):format(#open_list), 'SeamSection')
    out[#out + 1] = row()
    for _, th in ipairs(open_list) do
      local g, ghl = rdraw.move_badge(th)
      local lbl = th.label or 'note'
      local r = row()
      r:add('  ' .. g, ghl):add('#' .. th.id, 'SeamLabel')
      r:add(' ' .. rdraw.label(lbl), rdraw.LABEL_HL[lbl] or 'SeamRange')
      r:add(' ' .. trunc(rdoc.thread_title(th), math.max(20, pw - 32)), 'SeamText')
      r:add('   ' .. rdoc.thread_loc(th, false), 'SeamPath')
      out[#out + 1] = r
    end
  end
  return out, h, t
end

local function list_rows(entries, w)
  local b = st.review or {}
  local out, rows = {}, {}
  w = w or (lists.W - 2)
  out[#out + 1] = row()
  rows[#out] = nil

  if #entries == 0 then
    out[#out + 1] = row():add('  (no reviews in .reviews/)', 'SeamLabel')
    rows[#out] = nil
    return out, rows
  end

  local shown_closed_sep = false
  for ri, entry in ipairs(entries) do
    local is_open = entry.status == 'open'
    if not is_open and not shown_closed_sep then
      shown_closed_sep = true
      if ri > 1 then
        out[#out + 1] = row():add('  ── closed ' .. string.rep('─', math.max(4, w - 12)), 'SeamSep')
        rows[#out] = nil
        out[#out + 1] = row()
        rows[#out] = nil
      end
    end
    local item = { kind = 'review', ri = ri, entry = entry, key = 'rev:' .. entry.path }
    local is_active = b.doc and b.doc._path == entry.path
    local prefix = is_active and ' ◆ ' or (is_open and ' ● ' or ' ✓ ')
    local prefix_hl = is_active and 'SeamTitle' or (is_open and 'SeamTitle' or 'SeamSignAdd')
    local mc = entry.counts or { you = 0, waiting = 0, open = 0, total = 0 }
    -- the name alone on its lines, the brightest thing in the list
    lists.add_wrapped(out, rows, item, prefix, prefix_hl, entry.title, is_open and 'SeamGoalTitle' or 'SeamText', '   ', w - 4)

    local sub = row():add('   ', 'SeamLabel')
    sub:add(plural(entry.sections, 'section'), is_open and 'SeamText' or 'SeamLabel')
    if mc.total > 0 then
      sub:add((' · %s'):format(plural(mc.total, 'thread')), 'SeamLabel')
    end
    local age = age(entry.mtime)
    if age then
      sub:add(' · ' .. age, 'SeamLabel')
    end
    -- the threads' counts at the right edge, the same column on every review
    local yours = mc.you > 0 and rdraw.move_count('you', mc.you) or nil
    local theirs = mc.waiting > 0 and rdraw.move_count('waiting', mc.waiting) or nil
    local cw = (yours and vim.fn.strdisplaywidth(yours) or 0) + (theirs and 2 + vim.fn.strdisplaywidth(theirs) or 0)
    if cw > 0 then
      sub:to(math.max(sub.w + 2, w - cw))
      if yours then
        sub:add(yours, 'SeamUnread')
      end
      if theirs then
        sub:add('  ' .. theirs, 'SeamRange')
      end
    end
    if is_active then
      out[#out + 1] = sub
      rows[#out] = item
      sub = row():add('   the active review', 'SeamTitle')
    end
    out[#out + 1] = sub
    rows[#out] = item

    out[#out + 1] = row()
    rows[#out] = nil
  end

  return out, rows
end

--- `gr`, from any screen: the reviews in a float over it, the list left and the review under
--- the cursor right. `<CR>` makes one the active review; the screen under stays the one it was.
---@param cb? fun(doc: table) run once a review is chosen or made
function M.open(cb)
  if not st.root then
    return
  end
  if dlg and dlg.close then
    dlg.close()
  end
  rdoc.reset_cache()
  st.reviews_cache = nil
  local back = api.nvim_get_current_win()
  local W = math.max(60, math.min(vim.o.columns - 8, math.floor(vim.o.columns * 0.84)))
  local H = math.max(10, math.min(vim.o.lines - 8, math.floor(vim.o.lines * 0.76)))
  local LW = math.min(50, math.floor(W * 0.4))
  local PW = W - LW - 2
  local top = math.floor((vim.o.lines - H - 2) / 2) - 1
  local left = math.floor((vim.o.columns - W - 2) / 2)
  local lbuf, pbuf = draw.scratch 'reviews-list', draw.scratch 'reviews-preview'
  local pwin = api.nvim_open_win(pbuf, false, {
    relative = 'editor',
    row = top,
    col = left + LW + 2,
    width = PW,
    height = H,
    style = 'minimal',
    border = 'rounded',
    focusable = false,
    zindex = 70,
  })
  local lwin = api.nvim_open_win(lbuf, true, {
    relative = 'editor',
    row = top,
    col = left,
    width = LW,
    height = H,
    style = 'minimal',
    border = 'rounded',
    title = ' Reviews ',
    title_pos = 'left',
    footer = ' <CR> use · n new · s close · x none · <Esc> ',
    footer_pos = 'right',
    zindex = 71,
  })
  for _, w in ipairs { lwin, pwin } do
    vim.wo[w].winhighlight = 'NormalFloat:Normal,FloatBorder:SeamSep,CursorLine:SeamGoalLit'
    vim.wo[w].wrap = true
    vim.wo[w].linebreak = true
  end
  vim.wo[lwin].cursorline = true
  vim.wo[lwin].wrap = false

  local entries, rows = {}, {}
  local function cur()
    return rows[api.nvim_win_get_cursor(lwin)[1]]
  end
  local function preview()
    local it = cur()
    if not it then
      draw.put(pbuf, { row(), row():add('  No reviews in .reviews/', 'SeamLabel'), row(), row():add('  n starts one, for threads only', 'SeamPath') })
      return
    end
    local out, h = preview_rows(it.entry, PW)
    table.insert(out, 1, h)
    draw.put(pbuf, out)
    pcall(api.nvim_win_set_cursor, pwin, { 1, 0 })
  end
  local function fill(want)
    entries = rdoc.list(st.root)
    local out
    out, rows = list_rows(entries, LW - 2)
    draw.put(lbuf, out)
    want = want or (st.review and st.review.doc and st.review.doc._path)
    local at
    for i = 1, #out do
      if rows[i] and (not at or (want and rows[i].entry.path == want and rows[at].entry.path ~= want)) then
        at = i
      end
    end
    api.nvim_win_set_cursor(lwin, { at or 1, 0 })
    preview()
  end
  local done = false
  local function close()
    if done then
      return
    end
    done = true
    dlg = nil
    for _, w in ipairs { lwin, pwin } do
      if api.nvim_win_is_valid(w) then
        api.nvim_win_close(w, true)
      end
    end
    for _, bf in ipairs { lbuf, pbuf } do
      if api.nvim_buf_is_valid(bf) then
        pcall(api.nvim_buf_delete, bf, { force = true })
      end
    end
    if api.nvim_win_is_valid(back) then
      api.nvim_set_current_win(back)
    end
  end
  dlg = { close = close }
  local function step(d)
    local n = api.nvim_buf_line_count(lbuf)
    local i = api.nvim_win_get_cursor(lwin)[1]
    local from = rows[i]
    local j = i + d
    while j >= 1 and j <= n and (not rows[j] or (from and rows[j].ri == from.ri)) do
      j = j + d
    end
    if j < 1 or j > n then
      return
    end
    -- a review's first line
    while j > 1 and rows[j - 1] and rows[j - 1].ri == rows[j].ri do
      j = j - 1
    end
    api.nvim_win_set_cursor(lwin, { j, 0 })
    preview()
  end
  local function use()
    local it = cur()
    if it then
      close()
      local doc = active.choose(it.entry.path)
      if doc and cb then
        cb(doc)
      end
    end
  end
  local ko = { buffer = lbuf, nowait = true, silent = true }
  for _, k in ipairs { 'j', '<Down>', '<C-n>' } do
    vim.keymap.set('n', k, function()
      step(1)
    end, ko)
  end
  for _, k in ipairs { 'k', '<Up>', '<C-p>' } do
    vim.keymap.set('n', k, function()
      step(-1)
    end, ko)
  end
  for _, k in ipairs { '<CR>', 'J', 'l' } do
    vim.keymap.set('n', k, use, ko)
  end
  for _, k in ipairs { '<Esc>', 'q', 'K', 'gr', 'h' } do
    vim.keymap.set('n', k, close, ko)
  end
  vim.keymap.set('n', '<M-j>', function()
    api.nvim_win_call(pwin, function()
      vim.cmd 'normal! \5'
    end)
  end, ko)
  vim.keymap.set('n', '<M-k>', function()
    api.nvim_win_call(pwin, function()
      vim.cmd 'normal! \25'
    end)
  end, ko)
  vim.keymap.set('n', 'n', function()
    close()
    active.prompt_new(cb)
  end, ko)
  vim.keymap.set('n', 'x', function()
    close()
    if st.review and st.review.doc then
      active.deactivate()
    end
  end, ko)
  vim.keymap.set('n', 's', function()
    local it = cur()
    if it then
      rdoc.toggle_status(it.entry.doc)
      fill(it.entry.path)
    end
  end, ko)
  vim.keymap.set('n', 'R', function()
    local it = cur()
    rdoc.reset_cache()
    fill(it and it.entry.path)
  end, ko)
  api.nvim_create_autocmd('WinLeave', { buffer = lbuf, once = true, callback = vim.schedule_wrap(close) })
  fill()
end

return M
