-- The review's words beside the code. On the code screen with a review
-- chosen, `gn` folds what it says in the code, the prose over it and each
-- note to a line, anchored where it is said, a thread to its mark at the
-- end of its line, and shows the pane's Explanation, a tab before Code and
-- Types: all of it in the order of its lines, what is said of the line
-- under the cursor lit and brought into view. Folded, the cursor on one of
-- those lines in the code shows Explanation on it, and off them the tab
-- chosen again; `zf` opens one there. `gn` again, and all of it is open in
-- the code as before.
local api = vim.api
local active = require 'seam.review.active'
local code = require 'seam.code'
local draw = require 'seam.draw'
local rdoc = require 'seam.review.doc'
local rdraw = require 'seam.review.draw'
local st = require 'seam.state'
local M = {}

local row = draw.row
local ns = api.nvim_create_namespace 'seam.review.explain'

M.NAME = 'Explanation'

-- the session's: are the words beside, what `zf` opened in the code, the tab left for Explanation
local S = { beside = false, open = {}, tab = nil }

-- the file the code shows, the lines of it shown, and those the review's prose is of
local function shown_code()
  local c = st.code
  local e = c and c.trail[#c.trail]
  if not e then
    return nil
  end
  local s, l = c.s or 1, c.l
  if not l then
    local ok, f = pcall(code.file, e.path)
    l = ok and f and f.lines and #f.lines or s
  end
  return e.path, s, l, c.own or { s, l }
end

--- Is the code screen up with a review chosen?
---@return boolean
function M.on()
  return st.screen == 'code' and st.code ~= nil and active.doc() ~= nil
end

--- Are the review's words beside the code: folded in it, whole in the pane?
---@return boolean
function M.beside()
  return S.beside and M.on()
end

--- Does the review say anything of the code shown?
---@return boolean
function M.any()
  if not M.on() then
    return false
  end
  local doc = active.doc()
  local path, s, l, own = shown_code()
  if not path then
    return false
  end
  return #rdoc.prose_for_file(doc, path, own) > 0 or #rdoc.notes_for_file(doc, path, { s, l }) > 0 or next((rdoc.threads_for_file(doc, path, { s, l }))) ~= nil
end

--- Is the prose (`'prose'`) or a note (`'note:<line>'`) open in the code,
--- the words beside: as `zf` left it, else folded.
---@param key string
---@return boolean
function M.open(key)
  return S.open[key] == true
end

--- `gn`: the review's words beside the code, the pane on its Explanation;
--- or in the code again, the pane on the tab it was on. What `zf` and `za`
--- opened or folded one by one goes with it.
function M.toggle()
  if not M.on() then
    return
  end
  S.beside = not S.beside
  S.open = {}
  if st.review then
    st.review.folded = {}
  end
  local sc = require 'seam.screen_code'
  if S.beside then
    S.tab = st.view.at
    st.view.aside, st.view.at = nil, M.NAME
    if st.pane_off then
      sc.toggle_pane()
    end
  else
    if st.view.at == M.NAME then
      st.view.at = S.tab
    end
    if st.view.aside == M.NAME then
      st.view.aside = nil
    end
  end
  st.code.shown, st.code.expl_on, st.code.auto_expl = nil, nil, nil
  sc.redraw()
end

--- `zf` on the prose or a note in the code, the words beside: open it
--- there, or fold it.
---@param meta table the row's
---@param want_folded boolean|nil true fold, false open, nil the other
---@return boolean done
function M.toggle_item(meta, want_folded)
  local key
  if meta.kind == 'review_prose' then
    key = 'prose'
  elseif meta.kind == 'annotation' and meta.at and meta.at.line then
    key = 'note:' .. meta.at.line
  else
    return false
  end
  local open = M.open(key)
  local want = want_folded == nil and not open or want_folded == false
  if want ~= open then
    S.open[key] = want
    require('seam.screen_code').redraw()
  end
  return true
end

---------------------------------------------------------------- in the code

--- The prose over the code, the words beside: open, or on one line, its
--- first title and how many more.
---@param doc table
---@param path string
---@param range integer[]
---@param width integer
---@return table[]
function M.banner(doc, path, range, width)
  if M.open 'prose' then
    return rdraw.prose_banner_rows(doc, path, range, width, false)
  end
  local entries = rdoc.prose_for_file(doc, path, range)
  if #entries == 0 then
    return {}
  end
  local r = row { kind = 'review_prose' }
  r:add('  ▎ ', 'SeamTitle')
  local more = #entries > 1 and ('  +%d more'):format(#entries - 1) or ''
  local title = entries[1].title or entries[1].body or 'the review'
  r:add(draw.trunc(title, math.max(20, width - 8 - #more)), 'SeamBold')
  if more ~= '' then
    r:add(more, 'SeamDim')
  end
  return { r, row { kind = 'review_prose' } }
end

--- A note in the code, the words beside: open, or on one line, its first,
--- `…` when there is more.
---@param note table
---@param path string
---@param width integer
---@param indent string
---@return table[]
function M.note_short(note, path, width, indent)
  local rows = rdraw.note_rows(note, path, width, indent)
  if M.open('note:' .. (note.line or 1)) then
    return rows
  end
  local r = rows[1]
  if r and #rows > 1 then
    r:add(' …', 'SeamDim')
  end
  return { r }
end

--- The thread hidden on line `lnum` of the code shown, the words beside:
--- there it is its mark at the end of the line alone, until `zf` opens it.
---@param lnum integer|nil
---@return table|nil thread
function M.hidden_on(lnum)
  if not (lnum and M.beside()) then
    return nil
  end
  local path = shown_code()
  local by_line = rdoc.threads_for_file(active.doc(), path, { lnum, lnum })
  local fo = require('seam.review.folds').opts()
  for _, t in ipairs(by_line[lnum] or {}) do
    if rdraw.thread_state(t, fo) == 'gutter' then
      return t
    end
  end
  return nil
end

---------------------------------------------------------------- the pane

-- the source line `l` of `path`, trimmed, for the head of what is said of it
local function excerpt(path, l, room)
  local ok, f = pcall(code.file, path)
  local s = ok and f and f.lines and f.lines[l] or ''
  return draw.trunc(vim.trim(s), room)
end

local function at_row(path, s, e, width)
  local r = row { kind = 'explain_at', at = { path = path, line = s } }
  r:add(' ' .. (e and e > s and ('L%d-%d'):format(s, e) or ('L%d'):format(s)) .. '  ', 'SeamPath')
  r:add(excerpt(path, s, math.max(12, width - r.w - 2)), 'SeamDim')
  return r
end

--- The Explanation's rows for the code shown, and where each entry is in
--- them: `{ line, kind, id, a, z }`, the prose first, on the line it is over.
---@return table[] rows, table[] anchors
function M.rows(width)
  local doc = active.doc()
  local path, s, l, own = shown_code()
  local rows, anchors = { row() }, {}
  if not (doc and path) then
    return rows, anchors
  end
  local banner = rdraw.prose_banner_rows(doc, path, own, width, false)
  if #banner > 0 then
    local a = #rows + 1
    vim.list_extend(rows, banner)
    anchors[#anchors + 1] = { line = st.code.own and own[1] or 0, kind = 'prose', a = a, z = #rows }
  end

  local ents = {}
  for _, n in ipairs(rdoc.notes_for_file(doc, path, { s, l })) do
    ents[#ents + 1] = { line = n.line, order = 0, note = n }
  end
  for _, list in pairs((rdoc.threads_for_file(doc, path, { s, l }))) do
    for _, t in ipairs(list) do
      local ts, te = rdoc.thread_range(t)
      ents[#ents + 1] = { line = ts or te, e = te, order = 1, thread = t }
    end
  end
  table.sort(ents, function(a, b)
    if a.line ~= b.line then
      return a.line < b.line
    end
    if a.order ~= b.order then
      return a.order < b.order
    end
    return (a.thread and a.thread.id or 0) < (b.thread and b.thread.id or 0)
  end)

  for _, en in ipairs(ents) do
    local a = #rows + 1
    rows[#rows + 1] = at_row(path, en.line, en.e, width)
    if en.note then
      vim.list_extend(rows, rdraw.note_rows(en.note, path, width, '  '))
    else
      vim.list_extend(rows, rdraw.thread_rows(en.thread, width, '  ', 'expanded'))
    end
    anchors[#anchors + 1] = {
      line = en.line,
      kind = en.note and 'note' or 'thread',
      id = en.thread and en.thread.id or nil,
      a = a,
      z = #rows,
    }
    rows[#rows + 1] = row()
  end

  if #anchors == 0 then
    rows[#rows + 1] = row():add('  the review says nothing of this code', 'SeamDim')
  end
  return rows, anchors
end

-- the anchors of the Explanation drawn last, and the one lit
local shown = { anchors = {}, lit = nil }

local function showing()
  local v = require('seam.views').shown(require('seam.pane').subject(), st.view)
  return v ~= nil and v.name == M.NAME
end

-- the anchor for `at`: the very note, thread or prose the cursor is on in
-- the code, else what is said of the nearest line at or above it
local function pick(at)
  if not at then
    return shown.anchors[1]
  end
  if at.kind then
    for _, an in ipairs(shown.anchors) do
      if an.kind == at.kind and (at.kind == 'prose' or (at.id and an.id == at.id) or (not at.id and an.line == at.line)) then
        return an
      end
    end
  end
  local best
  for _, an in ipairs(shown.anchors) do
    if an.line <= (at.line or 0) and (not best or an.line >= best.line) then
      best = an
    end
  end
  return best or shown.anchors[1]
end

local function light(force)
  local w = st.cwin
  if not (M.on() and w and w.pane and api.nvim_win_is_valid(w.pane) and showing()) then
    return
  end
  local an = pick(st.code.explain_at)
  if an == shown.lit and not force then
    return
  end
  shown.lit = an
  local buf = st.obuf.pane
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if not an then
    return
  end
  for i = an.a, an.z do
    pcall(api.nvim_buf_set_extmark, buf, ns, i - 1, 0, { line_hl_group = 'SeamUseLine', priority = 40 })
  end
  -- with the cursor in the pane, it is the reader's to move
  if api.nvim_get_current_win() == w.pane then
    return
  end
  api.nvim_win_call(w.pane, function()
    local top, bot = vim.fn.line 'w0', vim.fn.line 'w$'
    local last = api.nvim_buf_line_count(buf)
    if an.a < top or an.z > bot then
      vim.fn.winrestview { topline = math.max(1, an.a - 1), lnum = math.min(an.a, last), col = 0 }
    else
      pcall(api.nvim_win_set_cursor, 0, { an.a, 0 })
    end
  end)
end

--- Where the cursor is in the code, for the Explanation: `{ line }` on a
--- line of code, `{ line, kind, id }` on a note, thread or the prose; the
--- second value true on one of those.
---@param meta table the code row's
---@return table|nil at, boolean on
function M.at_of(meta)
  if meta.kind == 'review_prose' then
    return { line = 0, kind = 'prose' }, true
  elseif meta.kind == 'annotation' then
    return { line = meta.at and meta.at.line, kind = 'note' }, true
  elseif meta.kind == 'thread' and meta.thread_id then
    return { kind = 'thread', id = meta.thread_id, line = math.huge }, true
  end
  local l = meta.lnum or (meta.at and meta.at.line)
  return l and { line = l } or nil, false
end

--- The cursor in the code at `at`: what is said there lit in the pane.
---@param at table|nil
function M.follow(at)
  st.code.explain_at = at
  light(false)
end

--- The cursor moved in the code, on the row `meta`: the words beside, on a
--- note, thread or the prose the pane's Explanation on it, once as the
--- cursor comes onto it, so `<Tab>` away holds there; off them, the tab
--- chosen again. What is said of the line is lit. True when the pane is to
--- be drawn again for it.
---@param meta table
---@return boolean changed
function M.moved(meta)
  if not M.on() then
    return false
  end
  local c = st.code
  local at, on = M.at_of(meta)
  -- on a line of code a thread is hidden on, that thread is what is lit; the
  -- pane stays on its tab, the line's names being its to show
  local hid = not on and meta.kind == 'code' and M.hidden_on(meta.lnum) or nil
  if hid then
    at = { kind = 'thread', id = hid.id, line = meta.lnum }
  end
  local was = st.view.aside
  if M.beside() and M.any() then
    local here = on and (at.kind .. ':' .. tostring(at.id or at.line)) or nil
    if on and here ~= c.expl_on then
      c.auto_expl = true
      st.view.aside = M.NAME
    elseif not on and c.auto_expl then
      c.auto_expl = nil
      if st.view.aside == M.NAME then
        st.view.aside = nil
      end
    end
    c.expl_on = here
  end
  M.follow(at)
  return st.view.aside ~= was
end

--- The pane's Explanation drawn into `out` (seam.views lists it as a tab,
--- there when the review says something of the code shown).
---@param out table[]
---@param ctx seam.ViewCtx
function M.draw(out, ctx)
  local rows, anchors = M.rows(ctx.width)
  vim.list_extend(out, rows)
  shown = { anchors = anchors, lit = nil }
  -- lit once the rows are in the pane
  vim.schedule(function()
    light(true)
  end)
end

return M
