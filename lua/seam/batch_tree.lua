-- THROWAWAY EXPERIMENT (rx-split-tree): a folder tree of what the review's
-- range changed, under the review's list, lit by what the list's cursor is
-- on. Hacked in; screen_batch hands over what it needs in `M._bt`.
local api = vim.api
local batch = require 'seam.batch'
local changes = require 'seam.changes'
local code = require 'seam.code'
local draw = require 'seam.draw'
local hints = require 'seam.hints'
local index = require 'seam.index'
local signs = require 'seam.signs'
local st = require 'seam.state'
local tree = require 'seam.tree'
local M = {}

local row, trunc, plural = draw.row, draw.trunc, draw.plural
local SIGN = { new = '+', changed = '~', signature = '~', body = '~', gone = '_' }
local HEIGHTS = { 'third', 'half', 'hidden' }

local function X()
  return require('seam.screen_batch')._bt
end

local function T()
  st.btree = st.btree or { h = 'hidden', open = {}, rows = {}, rev = 0 }
  return st.btree
end

local function win()
  local w = st.bwin and st.bwin.tree
  return w and api.nvim_win_is_valid(w) and w or nil
end

function M.focused()
  local w = win()
  return w ~= nil and api.nvim_get_current_win() == w
end

local function esc(s)
  return (s:gsub('%%', '%%%%'))
end

---------------------------------------------------------------- the model

-- the review's sections numbered as the list numbers them
local function sec_nums(tour)
  local nums, n = {}, 0
  for si, sec in ipairs(tour.sections or {}) do
    if not batch.section_stats(st.root, tour, sec).prose_only then
      n = n + 1
      nums[si] = n
    end
  end
  return nums
end

local function nodes_of(m, path)
  local out = {}
  for _, n in pairs(m and m.graph and m.graph.nodes or {}) do
    if n.path == path and n.kind ~= 'module' and not n.test then
      out[#out + 1] = n
    end
  end
  return out
end

local function build_model()
  local tour = st.batch.tour
  local C = changes.get()
  local m = index.model()
  local files = {}
  if C then
    for _, p in ipairs(C.list) do
      files[p] = { state = C.files[p] }
    end
  end
  for _, sec in ipairs(tour.sections or {}) do
    for _, e in ipairs(batch.section_chunks(sec)) do
      if e.chunk.file then
        files[e.chunk.file] = files[e.chunk.file] or {}
        files[e.chunk.file].inreview = true
      end
    end
  end
  for _, th in ipairs(tour.threads or {}) do
    if th.file then
      files[th.file] = files[th.file] or {}
      files[th.file].inreview = true
    end
  end
  local nfiles, nreview = 0, 0
  for p, f in pairs(files) do
    nfiles = nfiles + 1
    nreview = nreview + (f.inreview and 1 or 0)
    f.decls = {}
    local fd = C and C.files[p] and changes.file(C, p)
    local by_name = {}
    for _, n in ipairs(fd and nodes_of(m, p) or {}) do
      by_name[n.name] = n
    end
    for _, d in ipairs(fd and fd.list or {}) do
      if d.state then
        local at = d.to
        f.decls[#f.decls + 1] = {
          name = d.name,
          kind = d.kind,
          sign = SIGN[d.state],
          s = at and at.s,
          e = at and at.e,
          line = at and at.line,
          node = at and by_name[d.name],
        }
      end
    end
  end
  return { files = files, nfiles = nfiles, nreview = nreview, ready = C ~= nil, ispkg = m and m.ispkg or {} }
end

---------------------------------------------------------------- what is lit

-- the levels: 2 what the cursor is on, 1 what it sits among, nil the rest
local function lit_for(item, model)
  local b = st.batch
  local tour = b.tour
  local lit = { files = {}, decls = {}, extra = {}, any = false, nstrong = 0 }
  local function hit(file, s, e, lv, no_decls)
    if not file then
      return false
    end
    lit.any = true
    if lv == 2 and (lit.files[file] or 0) < 2 then
      lit.nstrong = lit.nstrong + 1
    end
    lit.files[file] = math.max(lit.files[file] or 0, lv)
    local got = false
    local f = model.files[file]
    for _, d in ipairs(not no_decls and f and f.decls or {}) do
      if d.s and (not s or (s <= d.e and (e or s) >= d.s)) then
        local k = file .. '\n' .. d.name
        lit.decls[k] = math.max(lit.decls[k] or 0, lv)
        got = true
      end
    end
    return got
  end
  local function chunk(ch, lv)
    hit(ch.file, ch.lines and ch.lines[1], ch.lines and (ch.lines[2] or ch.lines[1]), lv)
  end
  local function section(sec, lv)
    for _, e in ipairs(batch.section_chunks(sec)) do
      chunk(e.chunk, lv)
    end
  end
  local nums = sec_nums(tour)
  local function sec_name(sec)
    for si, s in ipairs(tour.sections) do
      if s == sec and nums[si] then
        return nums[si] .. '. ' .. sec.title
      end
    end
    return sec.title
  end
  local head, tail
  if not item then
    -- nothing
  elseif item.kind == 'section' or item.kind == 'sec_head' then
    if not batch.is_prose_section(item.sec) then
      section(item.sec, 2)
      head = sec_name(item.sec)
    end
  elseif item.kind == 'group' then
    if not batch.is_prose_group(item.group) then
      section(item.sec, 1)
      for _, ch in ipairs(item.group.chunks or {}) do
        chunk(ch, 2)
      end
      head = (item.code_gi or item.gi) .. '. ' .. item.group.title
    end
  elseif item.kind == 'chunk' then
    section(item.sec, 1)
    chunk(item.chunk, 2)
    local ch = item.chunk
    head = ch.label or ch.file:match '[^/]+$'
    tail = ch.file:match '[^/]+$' .. (ch.lines and (':' .. ch.lines[1] .. '-' .. (ch.lines[2] or ch.lines[1])) or '')
  elseif item.kind == 'thread_item' then
    local th = item.thread
    local si = batch.section_of_comment(tour, th)
    if si then
      section(tour.sections[si], 1)
    end
    local s, e = batch.comment_range(th)
    if th.file then
      local got = hit(th.file, s, e, 2, s == nil)
      if not got and s then
        -- the function the thread is in did not change: a row for it all the same
        local best
        for _, n in ipairs(nodes_of(index.model(), th.file)) do
          local ns, ne = n.line or 1, n.end_line or n.line or 1
          if e >= ns and s <= ne and (not best or (ne - ns) < ((best.end_line or best.line) - best.line)) then
            best = n
          end
        end
        if best then
          lit.extra[th.file] = { name = best.name, kind = 'fn', s = best.line, e = best.end_line or best.line, line = best.line, node = best, extra = true }
          lit.decls[th.file .. '\n' .. best.name] = 2
        end
      end
    end
    head = '#' .. th.id .. ' ' .. batch.thread_title(th)
    tail = si and ('in ' .. sec_name(tour.sections[si])) or (th.file and th.file:match '[^/]+$' or 'general')
  end
  if head and not tail then
    tail = plural(lit.nstrong, 'file')
  end
  lit.head, lit.tail = head, tail
  return lit
end

---------------------------------------------------------------- the rows

local function build_rows(model, lit)
  local t = T()
  local rows = {}
  local vis = {}
  for p, f in pairs(model.files) do
    if t.all or f.inreview then
      vis[p] = f
    end
  end
  local items = tree.walk({ ispkg = model.ispkg, pkgsorted = {} }, vis)
  -- each file left out, counted on the deepest folder shown that holds it
  local dirs, more, elsewhere = {}, {}, 0
  for _, it in ipairs(items) do
    if it.kind == 'dir' then
      dirs[#dirs + 1] = require('seam.outline').full(it)
    end
  end
  for p in pairs(model.files) do
    if not vis[p] then
      local best
      for _, d in ipairs(dirs) do
        if p:sub(1, #d + 1) == d .. '/' and (not best or #d > #best) then
          best = d
        end
      end
      if best then
        more[best] = (more[best] or 0) + 1
      else
        elsewhere = elsewhere + 1
      end
    end
  end
  for _, it in ipairs(items) do
    if it.kind == 'dir' then
      local full = require('seam.outline').full(it)
      local pre = full .. '/'
      local lv, sign = nil, nil
      for p, f in pairs(model.files) do
        if p:sub(1, #pre) == pre then
          if lit.files[p] then
            lv = math.max(lv or 0, lit.files[p])
          end
          if f.state then
            sign = (sign == nil and f.state == 'new' or sign == '+' and f.state == 'new') and '+' or '~'
          end
        end
      end
      rows[#rows + 1] = {
        kind = 'dir',
        key = 'd:' .. full,
        path = full,
        depth = it.depth,
        name = table.concat(it.segs, '/') .. '/',
        lv = lv,
        sign = sign,
        more = more[full],
      }
    else
      local f = it.payload
      local lv = lit.files[it.path]
      local decls = f.decls
      if lit.extra[it.path] then
        decls = vim.list_extend({ lit.extra[it.path] }, decls)
        table.sort(decls, function(a, b)
          return (a.s or 1e9) < (b.s or 1e9)
        end)
      end
      -- closed until opened by hand; a lit file shows its lit declarations alone
      local open = t.open[it.path] == true
      local shown = decls
      if t.open[it.path] == nil and lv then
        shown = vim.tbl_filter(function(d)
          return lit.decls[it.path .. '\n' .. d.name] ~= nil
        end, decls)
        open = #shown > 0
      end
      rows[#rows + 1] = {
        kind = 'file',
        key = 'f:' .. it.path,
        path = it.path,
        depth = it.depth,
        name = it.name,
        lv = lv,
        sign = SIGN[f.state or ''],
        can_open = #decls > 0,
        open = open,
        ndecls = #decls,
        more = open and #decls - #shown or 0,
      }
      if open then
        for _, d in ipairs(shown) do
          rows[#rows + 1] = {
            kind = 'decl',
            key = 'x:' .. it.path .. '\n' .. d.name,
            path = it.path,
            depth = it.depth + 1,
            name = d.name,
            d = d,
            lv = lit.decls[it.path .. '\n' .. d.name],
            sign = d.sign,
          }
        end
      end
    end
  end
  if elsewhere > 0 then
    rows[#rows + 1] = { kind = 'note', key = 'note', depth = 0, name = elsewhere .. ' more changed elsewhere' }
  end
  return rows
end

local W = 54

local function draw_rows(rows, lit, thread)
  local out = {}
  for _, x in ipairs(rows) do
    local r
    if x.kind == 'decl' then
      r = row { at = x.d.line and { path = x.path, line = x.d.line, name = x.name } or nil }
    else
      r = row { kind = x.kind, path = x.path }
    end
    local strong = x.lv == 2 and x.kind ~= 'dir'
    r:add(strong and '▌' or ' ', thread and 'SeamUnread' or 'SeamTitle')
    r:add(x.sign or ' ', x.sign and signs.HL[x.sign])
    r:add ' '
    r:add(string.rep('  ', x.depth))
    local at = r.b
    local room = W - 2 - r.w
    if x.kind == 'note' then
      r:add(x.name, 'SeamLabel')
    elseif x.kind == 'dir' then
      r:add(trunc(x.name, room - 18), 'SeamName')
      if x.more then
        r.virt = { { r.b, '  ' .. x.more .. ' more changed', 'SeamDim', 'eol' } }
      end
    elseif x.kind == 'file' then
      if x.can_open and not x.open then
        r:add('▸ ', 'SeamText')
        room = room - 2
      end
      r:add(trunc(x.name, room - 12), strong and 'SeamBold' or 'SeamName')
      if x.can_open and not x.open then
        r:add('  ' .. x.ndecls, 'SeamLabel')
      elseif x.more > 0 then
        r:add('  +' .. x.more .. ' more', 'SeamLabel')
      end
    else
      local d = x.d
      if not d.line then
        r:add(trunc(d.name, room), 'SeamGone')
      elseif d.node then
        local s = draw.shape(d.node)
        local pre, post = s:match('^(.-)' .. vim.pesc(d.name) .. '(.*)$')
        if not pre or api.nvim_strwidth(s) > room then
          r:add(trunc(s, room), 'SeamName')
        else
          r:add(pre, 'SeamPunct')
          code.add_name(r, x.path, d.line, d.name, 'SeamName', room)
          r:add(post, 'SeamPunct')
        end
      elseif d.kind == 'type' or d.kind == 'class' then
        code.add_name(r, x.path, d.line, d.name, 'SeamType', room)
      else
        code.add_name(r, x.path, d.line, d.name, 'SeamName', room)
        if d.kind == 'fn' then
          r:add('()', 'SeamPunct')
        end
      end
    end
    if lit.any and not x.lv then
      r.h[#r.h + 1] = { 0, r.b, 'SeamLabel', 330 }
    elseif strong then
      r.h[#r.h + 1] = { at, r.b, 'SeamBold', 320 }
      -- with the cursor in the tree its line is the one with a background
      r.bg = not M.focused() and (thread and 'SeamLit' or 'SeamUseLine') or nil
    end
    out[#out + 1] = r
  end
  if #out == 0 then
    out[1] = row():add('   nothing changed in the range', 'SeamLabel')
  end
  return out
end

local function winbar(model, lit)
  local w = win()
  local focus = M.focused()
  local lead = focus and '%#SeamTab# Tree %#SeamLabel# ' or '%#SeamLabel# Tree  '
  if not lit.head then
    local said = 'asking git…'
    if model.ready then
      said = T().all and plural(model.nfiles, 'changed file') or (model.nreview .. ' of ' .. plural(model.nfiles, 'changed file') .. ' in the review')
    end
    return lead .. '%#SeamText#' .. said
  end
  local tail = lit.tail and (' · ' .. lit.tail) or ''
  local room = (w and api.nvim_win_get_width(w) or W) - 8
  local troom = math.max(8, math.min(api.nvim_strwidth(tail), room - 16))
  tail = trunc(tail, troom)
  local head = trunc(lit.head, room - api.nvim_strwidth(tail))
  return lead .. '%#SeamBold#' .. esc(head) .. '%#SeamLabel#' .. esc(tail)
end

---------------------------------------------------------------- the window

local function want_shown()
  local b = st.batch
  return b ~= nil and b.tour ~= nil and (b.level == 'overview' or b.level == 'section') and T().h ~= 'hidden'
end

--- The tree's window under the list, there when it should be, at its height.
function M.ensure()
  if not (st.bwin and st.bwin.mode == 'split' and st.bwin.left and api.nvim_win_is_valid(st.bwin.left)) then
    return
  end
  local t = T()
  local w = win()
  if not want_shown() then
    if w then
      if api.nvim_get_current_win() == w then
        api.nvim_set_current_win(st.bwin.left)
      end
      pcall(api.nvim_win_close, w, true)
      st.bwin.tree = nil
      t.key = nil
    end
    return
  end
  local s = require 'seam.screen'
  local left = st.bwin.left
  if not w then
    w = s.split(st.bbuf.btree, left, 'below')
    s.winopts(w)
    vim.wo[w].winfixheight = true
    vim.wo[w].scrolloff = 2
    vim.wo[w].winhighlight = vim.wo[w].winhighlight .. ',WinBar:SeamLabel,WinBarNC:SeamLabel'
    vim.wo[w].fillchars = vim.wo[w].fillchars:gsub('horizdown:│', 'horizdown:─')
    vim.wo[left].fillchars = (vim.wo[left].fillchars:gsub('horiz: ', 'horiz:─'))
    st.bwin.tree = w
    t.key = nil
    t.hset = nil
  end
  if t.hset ~= t.h then
    local total = api.nvim_win_get_height(left) + api.nvim_win_get_height(w) + 1
    api.nvim_win_set_height(w, math.floor(total * (t.h == 'half' and 0.5 or 0.34)))
    t.hset = t.h
  end
end

local function cur_row()
  local w = win()
  if not w then
    return nil
  end
  return T().rows[api.nvim_win_get_cursor(w)[1]]
end

--- Draw the tree for what the list's cursor is on, when that changed.
function M.sync(force)
  local w = win()
  local b = st.batch
  if not (w and b and b.tour) then
    return
  end
  local t = T()
  local item = X().cur_item()
  if not item and t.key and not force then
    return
  end
  local C = changes.get()
  local focus = M.focused()
  local key = table.concat({ b.level, b.tab or '', item and item.key or '', tostring(C ~= nil), tostring(t.rev), tostring(b.rev or 0), tostring(focus) }, '|')
  if key == t.key and not force then
    return
  end
  t.key = key
  local model = build_model()
  local lit = lit_for(item, model)
  local keep = focus and cur_row()
  local rows = build_rows(model, lit)
  t.rows, t.model, t.lit = rows, model, lit
  local was = st.drawing
  st.drawing = true
  draw.put(st.bbuf.btree, draw_rows(rows, lit, item and item.kind == 'thread_item'))
  vim.wo[w].winbar = winbar(model, lit)
  -- where to look: the lit rows in view
  local h = api.nvim_win_get_height(w) - 1
  local top, fs, ls
  for i, x in ipairs(rows) do
    if x.lv then
      top = top or i
      if x.lv == 2 and x.kind ~= 'dir' then
        fs = fs or i
        ls = i
      end
    end
  end
  if keep then
    for i, x in ipairs(rows) do
      if x.key == keep.key then
        api.nvim_win_set_cursor(w, { i, 0 })
        break
      end
    end
  elseif top then
    fs, ls = fs or top, ls or top
    local topline = math.max(top, ls - h + 1)
    if fs < topline then
      topline = math.max(1, fs - 1)
    end
    api.nvim_win_call(w, function()
      vim.fn.winrestview { topline = topline, lnum = fs, col = 0 }
    end)
  else
    api.nvim_win_call(w, function()
      vim.fn.winrestview { topline = 1, lnum = 1, col = 0 }
    end)
  end
  st.drawing = was
  require('seam.screen').paint()
end

---------------------------------------------------------------- the pane, from the tree

-- the review's chunks for a row: a file's, or a declaration's by its lines
local function stops_for(x)
  local out = {}
  if not x or x.kind == 'note' then
    return out
  end
  for _, sp in ipairs(require('seam.screen_batch').review_stops()) do
    local ch = sp.chunk
    local ok
    if x.kind == 'dir' then
      ok = ch.file:sub(1, #x.path + 1) == x.path .. '/'
    elseif x.kind == 'file' then
      ok = ch.file == x.path
    else
      local d = x.d
      ok = ch.file == x.path and d.s and (not ch.lines or (ch.lines[1] <= d.e and (ch.lines[2] or ch.lines[1]) >= d.s))
    end
    if ok then
      out[#out + 1] = sp
    end
  end
  return out
end

--- The pane for the tree's row under the cursor: the review's chunks for it.
function M.pane(force)
  local w = win()
  if not (w and M.focused()) then
    return
  end
  local t = T()
  local x = cur_row()
  local b = st.batch
  local key = (x and x.key or '') .. '|' .. tostring(t.rev) .. '|' .. tostring(b.rev or 0)
  if t.pane_key == key and not force then
    return
  end
  t.pane_key = key
  b.shown_key = nil
  local tour = b.tour
  local nums = sec_nums(tour)
  local stops = stops_for(x)
  local pw = api.nvim_win_get_width(st.bwin.pane)
  local h = row():add ' '
  if x then
    h:add(x.kind == 'decl' and (x.d.node and draw.shape(x.d.node) or x.name) or x.name, 'SeamBold')
    h:add('   ' .. (x.kind == 'dir' and 'folder' or x.kind == 'file' and 'file in ' or 'in '), 'SeamLabel')
    if x.kind ~= 'dir' then
      draw.path(h, x.kind == 'file' and (x.path:match '^(.*/)' or '') or x.path, x.kind == 'decl' and x.d.line or nil)
    end
    h:add('   ' .. (#stops > 0 and plural(#stops, 'chunk') .. ' of the review' or 'changed, in no goal'), #stops > 0 and 'SeamLabel' or 'SeamRange')
  end
  local tabs = row():add(' '):add(' In the review ', 'SeamTab'):add('   J code   K the list at its first chunk   <M-j> <M-k> scroll', 'SeamLabel')
  draw.put(st.bbuf.phead, { h, row(), tabs })
  local out = { row() }
  if not x then
    -- nothing
  elseif #stops == 0 then
    out[#out + 1] = row():add('  changed, in no goal', 'SeamRange')
    out[#out + 1] = row()
    out[#out + 1] = row():add(
      '  No chunk of this review covers ' .. (x.kind == 'dir' and 'anything under this folder.' or x.kind == 'file' and 'this file.' or 'these lines.'),
      'SeamLabel'
    )
    if x.kind == 'decl' and x.d.s then
      out[#out + 1] = row():add('  ' .. x.path .. ':' .. x.d.s .. '-' .. x.d.e, 'SeamPath')
    end
  elseif x.kind == 'dir' then
    -- a folder: its files, each with the goals it is in
    local seen, order = {}, {}
    for _, sp in ipairs(stops) do
      local f = sp.chunk.file
      if not seen[f] then
        seen[f] = {}
        order[#order + 1] = f
      end
      seen[f][sp.si] = true
    end
    for _, f in ipairs(order) do
      local r = row():add '  '
      draw.path(r, f)
      out[#out + 1] = r
      for si, sec in ipairs(tour.sections) do
        if seen[f][si] then
          out[#out + 1] = row():add('      ' .. (nums[si] or '¶') .. '. ', 'SeamTitle'):add(sec.title, 'SeamText')
        end
      end
      out[#out + 1] = row()
    end
  else
    local last_si
    for i, sp in ipairs(stops) do
      if sp.si ~= last_si then
        last_si = sp.si
        out[#out + 1] = row():add('  ' .. (nums[sp.si] or '¶') .. '. ', 'SeamTitle'):add(sp.sec.title, 'SeamBold')
      end
      out[#out + 1] = row():add('     ' .. sp.code_gi .. '. ', 'SeamLabel'):add(sp.group.title, 'SeamText')
      out[#out + 1] = row()
      X().add_chunk_block(out, tour, sp.sec, sp.group, sp.chunk, i, #stops, { pane_w = pw, explain_mode = b.explain_mode, skip_threads = false })
      out[#out + 1] = row()
    end
  end
  draw.put(st.bbuf.pane, out)
  api.nvim_win_call(st.bwin.pane, function()
    vim.fn.winrestview { topline = 1, lnum = 1, col = 0 }
  end)
  require('seam.screen').paint()
  vim.cmd 'redrawstatus'
end

---------------------------------------------------------------- keys

local function to_list()
  if st.bwin and st.bwin.left and api.nvim_win_is_valid(st.bwin.left) then
    api.nvim_set_current_win(st.bwin.left)
  end
end

function M.focus()
  local w = win()
  if w then
    api.nvim_set_current_win(w)
  else
    vim.notify('seam: the tree is hidden (T shows it)', vim.log.levels.INFO)
  end
end

function M.cycle_height()
  local t = T()
  for i, h in ipairs(HEIGHTS) do
    if h == t.h then
      t.h = HEIGHTS[i % #HEIGHTS + 1]
      break
    end
  end
  M.ensure()
  M.sync(true)
  vim.cmd 'redrawstatus'
end

local function open_code()
  local x = cur_row()
  if not x or x.kind == 'dir' or x.kind == 'note' then
    return
  end
  if x.kind == 'file' then
    local sp = stops_for(x)[1]
    X().open_in_seam_code(x.path, sp and sp.chunk.lines and sp.chunk.lines[1] or 1)
  elseif x.d.line then
    X().open_in_seam_code(x.path, x.d.line, x.d.e, x.name)
  end
end

local function list_at_chunk()
  local sp = stops_for(cur_row())[1]
  local b = st.batch
  if not sp then
    vim.notify('seam: changed, in no goal', vim.log.levels.INFO)
    return
  end
  b.level = 'section'
  b.sec_idx = sp.si
  b.want_key = sp.key
  b.sec_cursors[sp.si] = nil
  b.shown_key = nil
  to_list()
  require('seam.screen_batch').redraw(true, false)
end

local function toggle_open()
  local x = cur_row()
  if not x or x.kind == 'dir' or x.kind == 'note' then
    return
  end
  local t = T()
  local path = x.path
  for i, r in ipairs(t.rows) do
    if r.kind == 'file' and r.path == path then
      t.open[path] = not r.open
      api.nvim_win_set_cursor(win(), { i, 0 })
      break
    end
  end
  t.rev = t.rev + 1
  M.sync(true)
  M.pane(true)
end

local function toggle_all()
  local t = T()
  t.all = not t.all
  t.rev = t.rev + 1
  M.sync(true)
  M.pane(true)
end
M.toggle_all = toggle_all

function M.status()
  local x = cur_row()
  local left = 'tree · ' .. (x and trunc(x.name, 34) or '')
  return hints.status(left, {
    { { 'j k', 'row' }, { 'J', 'code' }, { 'K', 'list at chunk' }, { '<C-k>', 'list' } },
    { { '<Tab>', 'open' }, { 'a', T().all and 'review files' or 'all files' }, { 'T', 'size' }, { '<M-j> <M-k>', 'scroll' } },
  }, 0)
end

function M.init()
  if st.bbuf.btree and api.nvim_buf_is_valid(st.bbuf.btree) then
    return
  end
  local s = require 'seam.screen'
  local buf = draw.scratch 'batch-tree'
  st.bbuf.btree = buf
  local function o()
    return { buffer = buf, nowait = true, silent = true }
  end
  vim.keymap.set('n', '<C-k>', to_list, o())
  vim.keymap.set('n', '<Esc>', to_list, o())
  vim.keymap.set('n', 'J', open_code, o())
  vim.keymap.set('n', '<CR>', open_code, o())
  vim.keymap.set('n', 'K', list_at_chunk, o())
  vim.keymap.set('n', '<Tab>', toggle_open, o())
  vim.keymap.set('n', 'T', M.cycle_height, o())
  vim.keymap.set('n', 'a', toggle_all, o())
  vim.keymap.set('n', '<M-j>', X().scroll_pane '<C-d>', o())
  vim.keymap.set('n', '<M-k>', X().scroll_pane '<C-u>', o())
  vim.keymap.set('n', 'q', function()
    s.close()
  end, o())
  s.goto_keys(buf)
  api.nvim_create_autocmd('CursorMoved', {
    group = s.aug,
    buffer = buf,
    callback = function()
      if st.screen == 'batch' and not st.drawing and M.focused() then
        M.pane()
      end
    end,
  })
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = buf,
    callback = function()
      local w = win()
      if st.screen == 'batch' and w and api.nvim_get_current_win() == w then
        vim.wo[w].cursorline = true
        vim.wo[st.bwin.left].cursorline = false
        vim.wo[st.bwin.pane].cursorline = false
        T().pane_key = nil
        M.sync(true)
        M.pane(true)
      end
    end,
  })
  api.nvim_create_autocmd('WinLeave', {
    group = s.aug,
    buffer = buf,
    callback = function()
      local w = win()
      if w then
        vim.wo[w].cursorline = false
        vim.schedule(function()
          if st.screen == 'batch' and win() then
            M.sync(true)
          end
        end)
      end
    end,
  })
end

return M
