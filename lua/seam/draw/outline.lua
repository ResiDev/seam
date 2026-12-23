-- The tree drawn: the head over everything, the rows on the left, and the
-- pane beside them, its head with the tabs over the view shown.
local api = vim.api
local active = require 'seam.review.active'
local arrange = require 'seam.arrange'
local changes = require 'seam.changes'
local code = require 'seam.code'
local draw = require 'seam.draw'
local index = require 'seam.index'
local lit = require 'seam.review.lit'
local outline = require 'seam.outline'
local reading = require 'seam.reading'
local rindex = require 'seam.review.index'
local signs = require 'seam.signs'
local theme = require 'seam.theme'
local tree = require 'seam.tree'
local views = require 'seam.views'
local M = {}

local row, trunc, shape = draw.row, draw.trunc, draw.shape

-- the tree's width; wider with the counts, `built from` being long, and the
-- sorted list wider again, its names with their files
M.LW = 46
local COUNTS, WIDER = 5, 18
-- and with the counts on a tree that has changes, room for the lines added
-- and removed before them
local STATS = 11
local WORDS = { used = 'most used first', calls = 'built from most first', read = 'to read, by folder' }
local LIT = { f = '%#SeamShowF#', t = '%#SeamShowT#', v = '%#SeamShowV#' }

--- The tree's width: wider with the counts, the sorted list's wider again.
---@param o seam.Outline
---@return integer
function M.width(o)
  return M.LW + (M.counted(o) and COUNTS or 0) + (WORDS[o.order] and WIDER or (o.counts and changes.any()) and STATS or 0)
end

-- where the two counts end, under the ends of `used by` and `built from`
local function ends(o)
  local calls = M.width(o) - 2
  return calls - 12, calls
end

--- What a sorted order is called; nil for the tree.
---@param o seam.Outline
---@return string|nil
function M.order_word(o)
  return o.order == 'read' and o.flat and 'to read, most changed and used first' or WORDS[o.order]
end

local function dir_name(it)
  return table.concat(it.segs or { it.path:match '[^/]+$' }, '/') .. '/'
end

--- A row's name as plain text: `fn()`, `<Component>`, a file's name, a
--- folder's with its slash.
---@param m table
---@param x seam.ORow|nil
---@return string
function M.name(m, x)
  if not x then
    return ''
  elseif x.kind == 'fn' then
    return shape(m.graph.nodes[x.id])
  elseif x.kind == 'file' or x.kind == 'other' then
    return x.path:match '[^/]+$'
  elseif x.kind == 'type' or x.kind == 'test' then
    return x.name
  elseif x.kind == 'name' then
    return (x.n.object and (x.n.object .. '.') or '') .. x.n.name
  elseif x.kind == 'gone' then
    return x.file and x.name or (x.name .. (x.decl.kind == 'fn' and '()' or ''))
  end
  return x.rest or dir_name(x.item)
end

-- a function's name in its shape, coloured as declared; `under` marks the
-- name alone, `dim` all of it
local function fn_name(r, node, room, under, dim)
  local s = shape(node)
  local pre, post = s:match('^(.-)' .. vim.pesc(node.name) .. '(.*)$')
  local at = r.b
  if not pre or api.nvim_strwidth(s) > room then
    r:add(trunc(s, room), 'SeamName')
  else
    r:add(pre, 'SeamPunct')
    local s0 = r.b
    code.add_name(r, node.path, node.line, node.name, 'SeamName', room)
    if under then
      r.h[#r.h + 1] = { s0, r.b, under, 320 }
    end
    r:add(post, 'SeamPunct')
  end
  if dim then
    r.h[#r.h + 1] = { at, r.b, 'SeamDim', 330 }
  end
  return r
end

-- how a call's row marks where it lives
local function call_mark(m, x, node)
  if x.where == 'file' then
    return 'SeamUnder'
  elseif x.where == 'pkg' then
    return theme.hue(index.pkg_of(m, node.path)).under, index.pkg_of(m, node.path)
  end
end

--- The range of changes on a head, when it is not from HEAD to the working tree.
---@param r table a row
---@return table r
function M.range(r)
  local g = changes.range()
  if not changes.is_default(g) then
    r:add('   changes ', 'SeamLabel'):add(changes.name(g), 'SeamRange'):add(' → ', 'SeamLabel'):add(changes.end_name(g), 'SeamRange')
  end
  return r
end

--- The head over the screen: the row under the cursor, or the order.
---@param buf integer
---@param m table
---@param o seam.Outline
---@param x seam.ORow|nil
function M.head(buf, m, o, x)
  local r = row():add(' Seams', 'SeamLabel')
  if WORDS[o.order] then
    r:add('   ' .. M.order_word(o), 'SeamBold')
  elseif x then
    if x.kind == 'type' then
      r:add(' › ', 'SeamLabel'):add(x.path:match '[^/]+$', 'SeamBold')
    end
    r:add(' › ', 'SeamLabel'):add(M.name(m, x), 'SeamBold')
  end
  M.range(r)
  active.head_badge(r)
  draw.put(buf, { r })
end

--- Whether the rows have their two counts: in a sorted order, or the tree
--- with `#` on.
---@param o seam.Outline
---@return boolean
function M.counted(o)
  return WORDS[o.order] ~= nil or o.counts == true
end

--- The tree's bar over its rows: `f t v e`, the keys of what a file lists,
--- each lit when on in the colour its names have in code, `e` a key's;
--- then `s`, lit in a sorted order, and `#`, lit when the rows have their counts, and the counts' titles,
--- the one a sorted order sorts by lit.
---@param o seam.Outline
---@return string
function M.titles(o)
  local G, sel = rindex.active(index.model()), lit.sel()
  local goal = G and sel and G.goals[sel.n]
  if goal then
    local claim = sel.g and goal.groups[sel.g]
    local num = (' %d/%d'):format(goal.n, #G.goals) .. (claim and (' › %d/%d'):format(claim.g, #goal.groups) or '')
    -- the tabs stay ahead of the goal lit; its title in full is in the pane's head
    local tb, tw = arrange.strip('tree', false)
    local room = M.width(o) - tw - api.nvim_strwidth(num) - 4
    local title = room > 6 and trunc(claim and claim.title or goal.title, room) or ''
    return tb .. ' %#SeamGoalNum#' .. num .. '  %#SeamBold#' .. title:gsub('%%', '%%%%')
  end
  -- Tree | Changes | Threads ahead of the tree's own keys, the two of a review dim until
  -- one is chosen
  local bar, w = arrange.strip('tree', M.counted(o))
  local function key(k, gap, on, hl)
    bar = bar .. '%#SeamLabel#' .. gap .. (on and (hl or '%#SeamKey#') or '%#SeamDim#') .. k
    w = w + #gap + #k
  end
  -- with a review chosen, `C`: the sections that cover each row, on or off. Its room is taken
  -- from the gap after the tabs: a bar wider than the tree loses its start, the first tab
  local sections = o.order ~= 'read' and G ~= nil and #G.goals > 0
  for i, k in ipairs(outline.SHOWS) do
    -- `e` apart: it narrows the others
    key(k.key, (i == 1 and not sections or k.key == 'e') and '  ' or ' ', o.shows[k.key], LIT[k.key])
  end
  if o.order == 'read' then
    -- how much is read, and what of the range is not here
    local n, all = reading.progress()
    local hid = reading.hidden()
    -- nothing to read: no titles over nothing
    if changes.get() and all + hid == 0 then
      return bar
    end
    local said = (changes.get() and ('%d of %d read'):format(n, all) or 'to read') .. (hid > 0 and (', %d hidden'):format(hid) or '')
    return bar
      .. '%#SeamBold#   '
      .. said
      .. '%#SeamLabel#'
      .. string.rep(' ', ends(o) - w - 3 - #said - #'used by')
      .. 'used by'
      .. string.rep(' ', 12 - #'tests')
      .. 'tests'
  end
  key('s', '  ', WORDS[o.order] ~= nil)
  key('#', ' ', M.counted(o))
  if sections then
    key('C', ' ', o.covered, '%#SeamGoalNum#')
  end
  if not M.counted(o) then
    return bar
  end
  local USED_END, CALLS_END = ends(o)
  local function hl(which)
    return o.order == which and '%#SeamBold#' or '%#SeamLabel#'
  end
  local used, calls = 'used by', 'built from'
  return bar
    .. '%#SeamLabel#'
    .. string.rep(' ', USED_END - #used - w)
    .. hl 'used'
    .. used
    .. string.rep(' ', CALLS_END - USED_END - #calls)
    .. hl 'calls'
    .. calls
end

-- a row of the tree, saying where it is for gf
local function tree_row(m, x)
  if x.kind == 'fn' then
    local node = m.graph.nodes[x.id]
    return row { at = { path = node.path, line = math.max(1, node.line), name = node.name } }
  elseif x.kind == 'type' then
    return row { at = { path = x.path, line = x.line, name = x.name } }
  end
  if x.kind == 'test' then
    return row { at = { path = x.path, line = x.line or 1 } }
  end
  return row { kind = x.kind == 'other' and 'file' or x.kind, path = x.path }
end

--- The rows of the tree.
---@param buf integer
---@param m table
---@param o seam.Outline
---@param rows seam.ORow[]
function M.rows(buf, m, o, rows)
  local out = {}
  local counted, flat = M.counted(o), WORDS[o.order] ~= nil
  local USED_END, CALLS_END = ends(o)
  local used_hl, calls_hl = o.order == 'used' and 'SeamBold' or 'SeamLabel', o.order == 'calls' and 'SeamBold' or 'SeamLabel'
  local st = require 'seam.state'
  local tcounts = (st.review and st.review.doc) and rindex.open_threads(st.review.doc, m) or nil
  local G, sel = rindex.active(m), lit.sel()
  if G and #G.goals == 0 then
    G = nil
  end
  -- the lines the range added and removed, two columns at the names' right
  -- edge, as wide as the longest of each
  local wa, wd = 0, 0
  for _, x in ipairs(rows) do
    wa = math.max(wa, (x.add or 0) > 0 and #tostring(x.add) + 1 or 0)
    wd = math.max(wd, (x.del or 0) > 0 and #tostring(x.del) + 1 or 0)
  end
  local read_list = o.order == 'read'
  -- its files one after another, each with its folder after its name
  local listed = read_list and o.flat
  local TITLE = {}
  for _, g in ipairs(reading.GROUPS) do
    TITLE[g.key] = g.title
  end
  for _, x in ipairs(rows) do
    local r = tree_row(m, x)
    -- a part of the reading list, its title under the row before it
    if read_list and x.group and out[#out] then
      local over = out[#out].virt_lines or {}
      over[#over + 1] = { { '' } }
      over[#over + 1] = { { '  ' .. TITLE[x.group], 'SeamSection' }, { '  ' .. x.in_group, 'SeamLabel' } }
      out[#out].virt_lines = over
    end
    -- the range's sign in the left column, or a file ticked off
    local ticked = x.sign
      and x.depth ~= nil
      and ((x.kind == 'file' or x.kind == 'other' or x.file) and reading.is_read(x.path) or x.files and reading.all_read(x))
    r:add(ticked and '✓' or x.sign or ' ', x.sign and signs.HL[x.sign])
    r:add ' '
    local ges = G and rindex.chunks(G, m, x)
    local glit = ges and lit.on(ges)
    local gin = ges and lit.within(ges)
    local gstart = r.b
    r:add(string.rep('  ', x.depth))
    local stop = counted and USED_END - 6 or M.width(o) - 1
    local stat = x.sign and ((x.add or 0) > 0 or (x.del or 0) > 0)
    local open = nil
    if tcounts then
      if x.kind == 'fn' and x.id then
        open = tcounts.fns[x.id]
      elseif x.kind == 'file' and x.path then
        open = tcounts.files[x.path]
      elseif x.kind == 'dir' and x.item then
        open = tcounts.dirs[outline.full(x.item)]
      end
    end
    -- its open threads as one mark: yours to answer, else those waiting on the agent
    local tc, tc_hl = require('seam.review.draw').open_mark(open)
    local tmark = stat and tc and ('   ' .. tc) or nil
    -- `C`: the review's sections whose chunks are on this row, `§1·3`
    local cov
    if o.covered and ges then
      local seen, ns = {}, {}
      for _, en in ipairs(ges) do
        if not seen[en.n] then
          seen[en.n] = true
          ns[#ns + 1] = en.n
        end
      end
      table.sort(ns)
      cov = '§' .. table.concat(ns, '·')
    end
    local cmark = stat and cov and ('  ' .. cov) or nil
    -- the name's room ends two columns before what this row has of them
    local own = 0
    if stat then
      own = 2 + (x.add > 0 and #tostring(x.add) + 1 + (wd > 0 and wd + 1 or 0) or #tostring(x.del) + 1)
      stop = stop - own - (tmark and api.nvim_strwidth(tmark) or 0) - (cmark and api.nvim_strwidth(cmark) or 0)
    end
    local room = stop - r.w
    -- in the sorted list a declaration's file, dim after its name: what of
    -- it the name leaves, at least 12 columns of it
    local file = flat and x.depth == 0 and (x.kind == 'fn' or x.kind == 'type') and x.path:match '[^/]+$'
    -- in the reading list a file's folder, its nearest end
    if listed and x.depth == 0 then
      file = x.path:match '^(.*)/[^/]*$'
    end
    if file then
      local left = room - api.nvim_strwidth(M.name(m, x))
      -- in the reading list the name first: its folder has what that leaves, and nothing of too little
      left = listed and x.depth == 0 and left - 2 or math.max(12, left)
      local w = math.min(#file + 2, left)
      if w < 8 then
        w, file = 0, nil
      end
      room = room - w
    end
    if x.kind == 'fn' then
      local node = m.graph.nodes[x.id]
      local under, pkg = call_mark(m, x, node)
      if pkg then
        tree.bar(r, pkg)
        room = room - 1
      end
      -- in the reading list one opens to its tests; in the tree to its calls, which the line under it says
      if reading.on() and x.can_open and not x.open then
        r:add('▸ ', 'SeamText')
        room = room - 2
      end
      fn_name(r, node, room, under, x.seen)
    elseif x.kind == 'gone' then
      if x.can_open and not x.open then
        r:add('▸ ', 'SeamText')
        room = room - 2
      end
      r:add(trunc(M.name(m, x), room), 'SeamGone')
    elseif x.kind == 'test' then
      -- a test's title is what is read here, so it is whole, the rest of it under the row
      local hl, under = x.line and 'SeamText' or 'SeamGone', string.rep(' ', r.w)
      for i, line in ipairs(require('seam.review.draw').wrap_text(x.name, room)) do
        if i == 1 then
          r:add(line, hl)
        else
          r.virt_lines = r.virt_lines or {}
          table.insert(r.virt_lines, { { under }, { line, hl } })
        end
      end
    elseif x.kind == 'type' then
      code.add_name(r, x.path, x.line, x.name, 'SeamType', room)
    else
      if x.can_open and not x.open then
        r:add('▸ ', 'SeamText')
        room = room - 2
      end
      if x.rest then
        r:add(trunc(x.rest, room), 'SeamLabel')
      elseif x.kind == 'dir' then
        local hl = not x.can_open and 'SeamDim' or x.item.ispkg and theme.hue(x.item.pkg).bar or 'SeamName'
        r:add(trunc(dir_name(x.item), room), hl)
      else
        r:add(trunc(x.name or x.item and x.item.name or x.path:match '[^/]+$', room), 'SeamName')
      end
    end
    local left = stop - r.w - 2
    if file and left > 1 then
      local over = listed and x.depth == 0 and api.nvim_strwidth(file) - left or 0
      r:add('  '):add(over > 0 and '…' .. require('seam.cut').last(file, left - 1) or trunc(file, left), 'SeamDim')
    end
    local gend = r.b
    if stat then
      if cmark then
        r:add(cmark, 'SeamGoalNumOff', 180)
        stop = stop + api.nvim_strwidth(cmark)
      end
      if tmark then
        r:add(tmark, tc_hl, 180)
        stop = stop + api.nvim_strwidth(tmark)
      end
      local e = stop + own
      if x.add > 0 then
        local t = '+' .. x.add
        r:to(e - (wd > 0 and wd + 1 or 0) - #t):add(t, 'SeamSignAdd')
      end
      if x.del > 0 then
        local t = '-' .. x.del
        r:to(e - #t):add(t, 'SeamSignDelete')
      end
    end
    if counted and x.used then
      r:to(USED_END - #tostring(x.used)):add(tostring(x.used), used_hl)
      if x.calls then
        r:to(CALLS_END - #tostring(x.calls)):add(tostring(x.calls), calls_hl)
      end
    end
    if read_list and x.tests then
      local t = x.tests
      r:to(CALLS_END - #t.text):add(t.text, t.gone and 'SeamSignDelete' or t.look and 'SeamSignChange' or 'SeamLabel')
    end
    if ticked then
      r.h[#r.h + 1] = { 0, r.b, 'SeamDim', 335 }
    end
    -- its open threads after the row; before the lines added and removed
    -- when it has those, which end at the tree's edge
    if cov and not stat then
      r.virt = r.virt or {}
      r.virt[#r.virt + 1] = { 0, '  ' .. cov, 'SeamGoalNumOff', 'eol', 181, 'combine' }
    end
    if tc and not stat then
      r.virt = r.virt or {}
      r.virt[#r.virt + 1] = { 0, '  ' .. tc, tc_hl, 'eol', 180, 'combine' }
    end
    -- a goal selected: its rows lit, the folders over them as they were, the rest dim
    if sel and G then
      if glit and (x.kind ~= 'dir' or not x.open) then
        r.line_hl = 'SeamGoalLit'
        r.h[#r.h + 1] = { gstart, stat and gend or r.b, 'SeamGoalBold', 340 }
      elseif not gin then
        r.h[#r.h + 1] = { gstart, stat and gend or r.b, 'SeamGoalDim', 335 }
      end
    end
    out[#out + 1] = r
  end
  if #out == 0 and read_list then
    local wait = changes.waiting()
    local C = changes.get()
    local _, at, all = nil, 0, 0
    if C then
      _, at, all = reading.list(m, C)
    end
    out[1] = row():add(
      wait and '  ' .. wait
        or all > at and ('  putting %d changed files in order…'):format(all)
        or reading.hidden() > 0 and ('  the filter hides all %d changed files, F shows it'):format(reading.hidden())
        or changes.refused() and '  ' .. changes.refused()
        or '  nothing changed from '
          .. changes.name(changes.range())
          .. ' to '
          .. (changes.range().to and changes.end_name(changes.range()) or 'the working tree'),
      'SeamLabel'
    )
    -- the range most often starts at HEAD, and what an agent did is committed
    if C and not C.err and #C.list == 0 and not next(C.others) then
      out[2] = row()
      out[3] = row():add('  F f', 'SeamKey'):add(' picks a branch or a commit to start from', 'SeamKeyWord')
    end
  elseif #out == 0 then
    out[1] = row():add('  nothing the filter lets through', 'SeamLabel')
  end
  draw.put(buf, out)
end

--- A name in the code as the pane's head says it: the name, a field's or
--- method's with what it is read from, then what it is and where.
---@param h table a row
---@param n seam.Name
function M.name_head(h, n)
  local s0 = h.b
  if n.object then
    h:add(n.object, 'SeamName'):add('.', 'SeamPunct')
    h:add(n.name, n.kind == 'method' and '@function.method.call' or '@property')
  else
    h:add(n.name, 'SeamName')
  end
  h.h[#h.h + 1] = { s0, h.b, 'SeamBold', 80 }
  local function used()
    if (n.count or 0) > 0 then
      h:add('   used ' .. draw.plural(n.count, 'time'), 'SeamLabel')
    end
  end
  if n.kind == 'value' then
    h:add(n.made_by and ('   made by ' .. n.made_by.name .. ', line ' .. n.at.line) or ('   made at line ' .. n.at.line), 'SeamLabel')
    used()
  elseif n.kind == 'param' then
    h:add('   parameter' .. (n.fn and (' of ' .. n.fn) or '') .. ', line ' .. n.at.line, 'SeamLabel')
    used()
  elseif n.member and n.member.decl then
    -- the path inside its package, the head being narrow
    local p = n.member.decl.path
    local pkg = index.pkg_of(index.model(), p)
    p = (pkg ~= '.' and p:sub(#pkg + 2) or p):gsub('^src/', '')
    h:add('   ' .. (n.kind == 'method' and 'member' or 'field') .. ' of ' .. n.member.decl.name .. ', ', 'SeamLabel')
    h:add(p .. ':' .. n.member.line, 'SeamPath')
  end
end

--- Where a file is, after its name in a head: its folder, or that it is in none.
---@param h table the row
---@param path string
---@param room? integer the folder's columns
function M.file_in(h, path, room)
  local dir = path:match '^(.*/)'
  h:add(dir and '   file in ' or '   file at the top of the repo', 'SeamLabel')
  if dir then
    draw.path(h, dir, nil, room and room - #'   file in ')
  end
end

--- The pane's head: what the row is and where, then the tabs of the views
--- that have something for it, the one shown lit.
---@param buf integer
---@param m table
---@param o seam.Outline
---@param x seam.ORow|nil
---@param sv seam.ViewState
function M.pane_head(buf, m, o, x, sv)
  local h = row():add ' '
  local win = vim.fn.bufwinid(buf)
  local W = win > 0 and api.nvim_win_get_width(win) or vim.o.columns - M.width(o) - 1
  -- a path in the room its head has left, `after` it whole while the file's name leaves the room
  local function path_then(path, line, after)
    draw.path(h, path, line, W - 1 - h.w - api.nvim_strwidth(after))
    h:add(trunc(after, W - 1 - h.w), 'SeamLabel')
  end
  local shown, display = views.shown(x, sv)
  -- what the view counts of the row, in place of what the row says of itself
  local count = shown and shown.count and shown.count(m, x)
  if x and x.kind == 'fn' then
    local node = m.graph.nodes[x.id]
    fn_name(h, node, 60)
    h.h[#h.h + 1] = { 1, h.b, 'SeamBold', 80 }
    h:add('   ' .. node.kind .. ' in ', 'SeamLabel')
    local after = x.note and ('   ' .. x.note) or ''
    if count then
      after = after .. '   ' .. count
    elseif WORDS[o.order] and x.used then
      after = after .. (o.order == 'used' and ('   used by ' .. x.used) or ('   built from ' .. x.calls))
    end
    path_then(node.path, math.max(1, node.line), after)
  elseif x and x.kind == 'test' then
    -- what it says is in the pane, whole
    h:add('test in ', 'SeamLabel')
    draw.path(h, x.path, x.line)
    h:add(count and ('   ' .. count) or '', 'SeamLabel')
  elseif x and x.kind == 'other' then
    h:add(M.name(m, x), 'SeamBold'):add('   file in ', 'SeamLabel')
    path_then(x.path:match '^(.*/)' or '', nil, count and ('   ' .. count) or '')
  elseif x and x.kind == 'file' then
    h:add(M.name(m, x), 'SeamBold')
    local after = count and ('   ' .. count) or (', ' .. draw.plural(#outline.functions(m, x.path), 'function'))
    M.file_in(h, x.path, W - 1 - h.w - api.nvim_strwidth(after))
    h:add(trunc(after, W - 1 - h.w), 'SeamLabel')
  elseif x and x.kind == 'type' then
    local s0 = h.b
    code.add_name(h, x.path, x.line, x.name, 'SeamTypeBold', 60)
    h.h[#h.h + 1] = { s0, h.b, 'SeamBold', 80 }
    h.meta.tv = { key = 'head', id = 1, names = { { s = s0, e = h.b, name = x.name } }, chain = {} }
    h:add('   ' .. x.decl_kind .. ' in ', 'SeamLabel')
    local f = m.flows and m.flows[x.name]
    path_then(
      x.path,
      x.line,
      count and ('   ' .. count) or f and ('   %s return one · %d take one'):format(draw.plural(#f.gives, 'function'), #require('seam.types').takers(f)) or ''
    )
  elseif x and x.kind == 'name' then
    M.name_head(h, x.n)
  elseif x and x.kind == 'gone' then
    h:add(M.name(m, x), 'SeamBold'):add('   ' .. (x.file and 'file' or x.decl.kind == 'fn' and 'function' or 'class') .. ' in ', 'SeamLabel')
    draw.path(h, x.file and (x.path:match '^(.*/)' or '') or x.path)
    if count then
      h:add('   ' .. count, 'SeamLabel')
    end
  elseif x and x.rest then
    h:add(M.name(m, x), 'SeamBold')
  elseif x and count then
    h:add(M.name(m, x), 'SeamBold'):add('   folder in ', 'SeamLabel')
    draw.path(h, outline.full(x.item) .. '/')
    h:add('   ' .. count, 'SeamLabel')
  elseif x then
    h:add(M.name(m, x), 'SeamBold'):add('   folder, ' .. draw.plural(outline.files_under(m, outline.full(x.item)), 'file'), 'SeamLabel')
  end
  -- the tabs, the one shown lit
  local t = row():add ' '
  draw.tabs(t, vim.tbl_map(views.label, views.of(x)), shown and views.label(shown))
  local ds = shown and views.displays(shown, x) or {}
  if shown and shown.list then
    t:add '   '
    for i, d in ipairs(ds) do
      if i > 1 then
        t:add(' · ', 'SeamDim')
      end
      t:add(d, d == display and 'SeamBold' or 'SeamLabel')
    end
  elseif #ds > 1 then
    t:add('   ' .. display, 'SeamLabel')
  end
  -- why the row changed, between its name and the tabs
  local why = row()
  local G = rindex.active(m)
  if G and #G.goals > 0 and x then
    for _, p in ipairs(lit.why(G, m, x, W - 2)) do
      why:add(p[1], p[2])
    end
  end
  draw.put(buf, { h, why, t })
end

--- The view shown for the row, in the pane, from its top unless `keep`
--- keeps where it was scrolled and the cursor.
---@param buf integer
---@param win integer|nil
---@param m table
---@param x seam.ORow|nil
---@param sv seam.ViewState
---@param ctx seam.ViewCtx
---@param keep? boolean
function M.pane(buf, win, m, x, sv, ctx, keep)
  local out = {}
  local v, display = views.shown(x, sv)
  local ok = win and api.nvim_win_is_valid(win)
  local view = keep and ok and api.nvim_win_call(win, vim.fn.winsaveview)
  if ctx then
    -- the rows to draw now: what is in view, and two screens to scroll into
    ctx.want = ok and (view and view.topline or 1) + 3 * api.nvim_win_get_height(win) or nil
  end
  if v then
    v.draw(out, x, m, display, ctx)
  end
  draw.put(buf, out)
  if ok then
    require('seam.tail').start(buf, win, ctx and ctx.rest)
  end
  if win and api.nvim_win_is_valid(win) then
    vim.wo[win].wrap = not (v and v.nowrap)
  end
  if view then
    api.nvim_win_call(win, function()
      vim.fn.winrestview(view)
    end)
  else
    -- a view with a row of its own to rest on: that row, in the middle of the pane, no
    -- further down than its last rows need
    local at = v and v.cursor and win and api.nvim_win_is_valid(win) and v.cursor(out)
    local h = at and api.nvim_win_get_height(win)
    code.scroll_to(win, at or 1, at and math.max(1, math.min(at - math.floor(h / 2), #out - h + 1)) or 1)
    if win and api.nvim_win_is_valid(win) then
      api.nvim_win_call(win, function()
        vim.fn.winrestview { leftcol = 0, col = 0 }
      end)
    end
  end
end

return M
