-- The rows of the review's left column: the Changes tab (each goal over the paths it touches),
-- the Threads tab (by whose move it is) and a section's groups and chunks. Each returns the rows
-- and, by line, the item a row stands for: { kind, key, ... }.
local api = vim.api
local active = require 'seam.review.active'
local code = require 'seam.code'
local draw = require 'seam.draw'
local index = require 'seam.index'
local rdoc = require 'seam.review.doc'
local rdraw = require 'seam.review.draw'
local rindex = require 'seam.review.index'
local st = require 'seam.state'
local M = {}

M.W = 54

local row, trunc, plural = draw.row, draw.trunc, draw.plural

--- `text` wrapped onto `out`, `prefix` on its first line and `cont_indent` under it, each line
--- standing for `item` in `rows`; `suffix_fn` adds to the last.
function M.add_wrapped(out, rows, item, prefix, prefix_hl, text, text_hl, cont_indent, width, suffix_fn)
  local first_w = math.max(14, width - api.nvim_strwidth(prefix))
  local wrapped = rdraw.wrap_text(text, first_w)
  if #wrapped == 0 then
    wrapped = { '' }
  end
  for i, line in ipairs(wrapped) do
    local r = row()
    if i == 1 then
      r:add(prefix, prefix_hl)
    else
      r:add(cont_indent)
    end
    r:add(line, text_hl)
    if i == #wrapped and suffix_fn then
      suffix_fn(r)
    end
    out[#out + 1] = r
    rows[#out] = item
  end
end

local orow_of = setmetatable({}, { __mode = 'k' })

-- a chunk's label, the name of the function it sits in coloured as the tree colours it
local function add_chunk_label(r, m, chunk, room)
  local lbl = chunk.label or rdoc.basename(chunk.file)
  if api.nvim_strwidth(lbl) > room then
    r:add(trunc(lbl, room), 'SeamName')
    return
  end
  local orow = orow_of[chunk]
  if not orow then
    orow = rindex.row(m, chunk.file, chunk.lines and chunk.lines[1] or 1, chunk.lines and chunk.lines[2] or nil, chunk.label)
    orow_of[chunk] = orow
  end
  local node = orow.kind == 'fn' and m and m.graph and m.graph.nodes[orow.id] or nil
  local a, z
  if node and node.name and node.name ~= '' then
    a, z = lbl:find(node.name, 1, true)
  end
  if not a then
    r:add(lbl, 'SeamName')
    return
  end
  r:add(lbl:sub(1, a - 1), 'SeamPunct')
  code.add_name(r, node.path, math.max(1, node.line or 1), node.name, 'SeamName', room)
  local rest = lbl:sub(z + 1)
  r:add(rest, rest:match '^[%(%)<>/ ]*$' and 'SeamPunct' or 'SeamText')
end

local function chunk_open(doc, chunk)
  local n = 0
  for _, list in pairs(rdoc.threads_for_file(doc, chunk.file, chunk.lines)) do
    n = n + rdoc.open_count(list)
  end
  return n
end

local function stat_text(a, d)
  return (a > 0 and ('+' .. a) or '') .. (d > 0 and ((a > 0 and ' ' or '') .. '-' .. d) or '')
end

-- `+a -d` ending at one column and `●n` after it, the same columns on every row
local function add_stats(r, w, a, d, open)
  local s = stat_text(a, d)
  if s ~= '' then
    r:to(math.max(r.w + 1, w - 4 - #s))
    if a > 0 then
      r:add('+' .. a, 'SeamSignAdd')
    end
    if d > 0 then
      r:add((a > 0 and ' ' or '') .. '-' .. d, 'SeamSignDelete')
    end
  end
  if open > 0 then
    r:to(math.max(r.w + 1, w - 2)):add('●' .. open, 'SeamUnread')
  end
end

-- The `Changes` tab's left column: each goal (a section) over the paths it touches, folder / file / chunk.
function M.changes()
  local b = st.review
  local doc = b.doc
  local out, rows = {}, {}
  local w = M.W - 2
  local m = index.model()
  local folds = b.goal_folds or {}
  local code_num = 0

  for si, sec in ipairs(doc.sections) do
    local stats = rdoc.section_stats(st.root, doc, sec)
    local item = { kind = 'section', si = si, sec = sec, key = 'sec:' .. sec.id }
    if stats.prose_only then
      M.add_wrapped(out, rows, item, ' ¶ ', 'SeamTitle', sec.title, 'SeamBold', '   ', w - 4, function(r)
        if stats.open_threads > 0 then
          r:add('  ●' .. stats.open_threads, 'SeamUnread')
        end
      end)
    else
      code_num = code_num + 1
      local folded = folds[sec.id]
      local prefix = (' %d. '):format(code_num)
      local cont = string.rep(' ', #prefix)
      local st_s = stat_text(stats.add, stats.del)
      local fits = false
      M.add_wrapped(out, rows, item, prefix, 'SeamTitle', sec.title, 'SeamGoalTitle', cont, w - 2, function(r)
        if r.w + 2 + #st_s <= w - 4 and not folded then
          fits = true
          add_stats(r, w, stats.add, stats.del, stats.open_threads)
        end
      end)
      if not fits then
        local r2 = row():add(cont .. (folded and '▸ ' or '') .. ('%s · %s'):format(plural(stats.chunks, 'chunk'), plural(#stats.files, 'file')), 'SeamLabel')
        add_stats(r2, w, stats.add, stats.del, stats.open_threads)
        out[#out + 1] = r2
        rows[#out] = item
      end

      local entries = rdoc.section_chunks(sec)
      local function chunk_item(en)
        return {
          kind = 'chunk',
          si = si,
          sec = sec,
          gi = en.gi,
          ci = en.ci,
          group = en.group,
          chunk = en.chunk,
          key = ('chunk:%s:%d:%s'):format(en.group.id, en.ci, en.chunk.file),
        }
      end
      local function chunk_row(en, indent, title)
        local ch = en.chunk
        local ca, cd = rdoc.chunk_stats(st.root, doc, ch)
        local open = chunk_open(doc, ch)
        local s = stat_text(ca, cd)
        local stop = w - 4 - #s - 2 -- where the names must end
        local cr = row({ at = { path = ch.file, line = ch.lines and ch.lines[1] or 1 } }):add(indent)
        add_chunk_label(cr, m, ch, math.max(12, stop - cr.w))
        -- its group's title, dim, on the group's first row
        local room = stop - cr.w - 2
        if title and room >= 12 then
          cr:add('  '):add(trunc(title, room), 'SeamLabel')
        end
        add_stats(cr, w, ca, cd, open)
        out[#out + 1] = cr
        rows[#out] = chunk_item(en)
      end

      if not folded then
        -- the paths as a tree: a folder said once, over what is in it; a folder with one
        -- thing in it on that thing's row
        local root = { kids = {}, order = {} }
        for _, en in ipairs(entries) do
          local node = root
          local parts = vim.split(en.chunk.file, '/', { plain = true })
          for i, part in ipairs(parts) do
            local leaf = i == #parts
            local k = (leaf and 'f:' or 'd:') .. part
            local kid = node.kids[k]
            if not kid then
              kid = { name = part, file = leaf and en.chunk.file or nil, kids = {}, order = {}, list = {} }
              node.kids[k] = kid
              node.order[#node.order + 1] = kid
            end
            node = kid
          end
          table.insert(node.list, en)
        end
        local titled = {}
        local function emit_file(f, indent, ahead)
          local fr = row({ kind = 'file', path = f.file }):add(indent)
          if ahead then
            fr:add(ahead, 'SeamGoalDir')
          end
          fr:add(f.name, 'SeamGoalFile')
          out[#out + 1] = fr
          rows[#out] = { kind = 'gfile', si = si, sec = sec, file = f.file, first = chunk_item(f.list[1]), key = 'gf:' .. sec.id .. ':' .. f.file }
          for _, en in ipairs(f.list) do
            local title = not titled[en.group] and en.group.title or nil
            titled[en.group] = true
            chunk_row(en, indent .. '  ', title)
          end
        end
        local function emit(node, indent)
          for _, kid in ipairs(node.order) do
            if kid.file then
              emit_file(kid, indent)
            else
              local name, k = kid.name .. '/', kid
              while #k.order == 1 and not k.order[1].file do
                k = k.order[1]
                name = name .. k.name .. '/'
              end
              local only = #k.order == 1 and k.order[1] or nil
              if only and #indent + #name + #only.name <= w then
                emit_file(only, indent, name)
              else
                out[#out + 1] = row():add(indent .. trunc(name, w - #indent), 'SeamGoalDir')
                emit(k, indent .. '  ')
              end
            end
          end
        end
        emit(root, cont)
      end
    end
    out[#out + 1] = row()
  end
  return out, rows
end

-- The three tabs at the head of the left column, on the tree and on the review alike:
-- the string for a winbar and its width.
---@param shown 'folder'|'changes'|'threads'
---@param compact? boolean
---@return string, integer
function M.tabs_bar(shown, compact)
  local b = st.review
  local doc = b and b.doc
  local mc = rdoc.move_counts(doc and doc.threads or {})
  local s, w = ' ', 1
  -- no review chosen: the two tabs of one there, dim
  local off = doc and '%#SeamLabel#' or '%#SeamDim#'
  if compact then
    -- the tree with its counts' titles: no room for the names of the other two
    return ' %#SeamKey#1%#SeamTab# Tree %#SeamLabel# ' .. (doc and '%#SeamKey#' or '%#SeamDim#') .. '2 3%#SeamLabel#', 12
  end
  for i, name in ipairs { 'Tree', 'Changes', 'Threads' } do
    local on = (i == 1 and shown == 'folder') or name:lower() == shown
    local key = (i == 1 or doc) and '%#SeamKey#' or '%#SeamDim#'
    s = s .. key .. i .. (on and '%#SeamTab#' or (i == 1 and '%#SeamLabel#' or off)) .. ' ' .. name .. ' %#SeamLabel#' .. (i < 3 and ' ' or '')
    w = w + 1 + #name + 2 + (i < 3 and 1 or 0)
  end
  -- the tree keeps its own width: the threads' counts are in the head over it
  if shown ~= 'folder' then
    if mc.you > 0 then
      s = s .. '%#SeamUnread#●' .. mc.you
      w = w + 1 + #tostring(mc.you)
    end
    if mc.waiting > 0 then
      s = s .. ' %#SeamRange#◐ ' .. mc.waiting
      w = w + 3 + #tostring(mc.waiting)
    end
  end
  return s .. '%#SeamLabel#', w
end

-- Level 1 (`Threads` tab) left pane: threads grouped by whose move (Your turn / Waiting / Accepted).
function M.threads()
  local b = st.review
  local doc = b.doc
  local out, rows = {}, {}
  local w = M.W - 2
  local flt = b.thread_filter or 'all'

  local groups = {
    { key = 'you', title = 'Your turn', hl = 'SeamUnread', list = {} },
    { key = 'waiting', title = 'Waiting on agent', hl = 'SeamRange', list = {} },
    { key = 'accepted', title = 'Accepted', hl = 'SeamSignAdd', list = {} },
  }
  local by_key = { you = groups[1].list, waiting = groups[2].list, accepted = groups[3].list }

  for _, th in ipairs(doc.threads or {}) do
    local mv = rdoc.whose_move(th)
    local keep = flt == 'all' or (flt == 'open' and mv ~= 'accepted') or flt == mv
    if keep then
      by_key[mv][#by_key[mv] + 1] = th
    end
  end

  out[#out + 1] = row()
  rows[#out] = nil

  if flt ~= 'all' then
    local fr = row():add(' filter: ', 'SeamLabel'):add(active.FILTER_LABELS[flt] or flt, 'SeamTitle'):add('  (f cycle)', 'SeamDim')
    out[#out + 1] = fr
    rows[#out] = nil
    out[#out + 1] = row()
    rows[#out] = nil
  end

  local any = false
  for _, grp in ipairs(groups) do
    if #grp.list > 0 then
      any = true
      local gh = row():add(' ' .. grp.title .. ' (' .. #grp.list .. ') ', grp.hl)
      gh:add(string.rep('─', math.max(4, w - gh.w - 1)), 'SeamSep')
      out[#out + 1] = gh
      rows[#out] = nil

      for _, th in ipairs(grp.list) do
        local glyph, ghl = rdraw.move_badge(th)
        local lbl = th.label or 'note'
        local lbl_hl = rdraw.LABEL_HL[lbl] or 'SeamRange'
        local item = { kind = 'thread_item', thread = th, id = th.id, key = 'th:' .. th.id }

        local title = rdoc.thread_title(th)
        M.add_wrapped(out, rows, item, ' ' .. glyph, ghl, title, grp.key == 'accepted' and 'SeamText' or 'SeamBold', '   ', w - 2)

        local meta_r = row()
        meta_r:add '   '
        meta_r:add('[' .. lbl .. ']', lbl_hl)
        meta_r:add(' ' .. rdoc.thread_loc(th, false), 'SeamPath')
        local nmsg = #(th.messages or {})
        local nch = 0
        for _, m in ipairs(th.messages or {}) do
          nch = nch + #(m.chunks or {})
        end
        meta_r:add((' · %s'):format(plural(nmsg, 'msg')), 'SeamLabel')
        if nch > 0 then
          meta_r:add((' · %s'):format(plural(nch, 'chunk')), 'SeamLabel')
        end
        out[#out + 1] = meta_r
        rows[#out] = item

        out[#out + 1] = row()
        rows[#out] = nil
      end
    end
  end

  if not any then
    out[#out + 1] = row():add('  No threads here yet.', 'SeamLabel')
    rows[#out] = nil
    out[#out + 1] = row():add('  Press n to start one, or H for Changes.', 'SeamPath')
    rows[#out] = nil
  end

  return out, rows
end

-- Level 2 left pane: grouped `▸` groups & chunks (plus `¶` prose groups).
function M.section()
  local b = st.review
  local doc = b.doc
  local sec = active.section()
  local out, rows = {}, {}
  local w = M.W - 2
  if not sec then
    return out, rows
  end

  out[#out + 1] = row()
  rows[#out] = nil

  local sec_open = rdoc.open_count(rdoc.section_threads(doc, sec))
  local sec_item = { kind = 'sec_head', sec = sec, key = 'sechead:' .. sec.id }
  M.add_wrapped(out, rows, sec_item, ' § ', 'SeamTitle', sec.title, 'SeamBold', '   ', w - 4, function(r)
    if sec_open > 0 then
      r:add('  ●' .. sec_open, 'SeamUnread')
    end
  end)

  out[#out + 1] = row()
  rows[#out] = nil

  local code_gi = 0
  for gi, grp in ipairs(sec.groups or {}) do
    if rdoc.is_prose_group(grp) then
      local gitem = { kind = 'group', gi = gi, group = grp, sec = sec, key = 'grp:' .. grp.id }
      M.add_wrapped(out, rows, gitem, ' ¶ ', 'SeamTitle', grp.title, 'SeamBold', '   ', w - 2)
      out[#out + 1] = row():add('   prose', 'SeamPath')
      rows[#out] = gitem
      out[#out + 1] = row()
      rows[#out] = nil
    else
      code_gi = code_gi + 1
      local gitem = { kind = 'group', gi = gi, code_gi = code_gi, group = grp, sec = sec, key = 'grp:' .. grp.id }
      local prefix = (' ▸ %d. '):format(code_gi)
      M.add_wrapped(out, rows, gitem, prefix, 'SeamTitle', grp.title, 'SeamBold', '      ', w - 2)

      for ci, chunk in ipairs(grp.chunks) do
        local ca, cd = rdoc.chunk_stats(st.root, doc, chunk)
        local by_line = rdoc.threads_for_file(doc, chunk.file, chunk.lines)
        local copen = 0
        for _, list in pairs(by_line) do
          copen = copen + rdoc.open_count(list)
        end
        local citem = {
          kind = 'chunk',
          gi = gi,
          ci = ci,
          group = grp,
          chunk = chunk,
          sec = sec,
          key = ('chunk:%s:%d:%s'):format(grp.id, ci, chunk.file),
        }

        local stat_str = (ca > 0 and ('+' .. ca) or '') .. (cd > 0 and ((ca > 0 and ' ' or '') .. '-' .. cd) or '')
        local badge = copen > 0 and (' ●' .. copen) or ''
        local lbl = chunk.label or rdoc.basename(chunk.file)
        local cr = row { at = { path = chunk.file, line = chunk.lines and chunk.lines[1] or 1 } }
        cr:add '      '
        local room = math.max(12, w - 8 - #stat_str - #badge)
        cr:add(#lbl > room and trunc(lbl, room) or lbl, 'SeamName')
        if stat_str ~= '' then
          cr:to(math.max(cr.w + 2, w - #stat_str - #badge))
          if ca > 0 then
            cr:add('+' .. ca, 'SeamSignAdd')
          end
          if cd > 0 then
            cr:add((ca > 0 and ' ' or '') .. '-' .. cd, 'SeamSignDelete')
          end
        end
        if copen > 0 then
          cr:add(' ●' .. copen, 'SeamUnread')
        end
        out[#out + 1] = cr
        rows[#out] = citem

        local range_str = chunk.lines and (':' .. chunk.lines[1] .. '-' .. (chunk.lines[2] or chunk.lines[1])) or ''
        out[#out + 1] = row():add('        ' .. rdoc.basename(chunk.file) .. range_str, 'SeamPath')
        rows[#out] = citem
      end

      out[#out + 1] = row()
      rows[#out] = nil
    end
  end

  return out, rows
end

--- Has the item an open thread: a thread's own row, a section, a group or a chunk with one on its lines?
---@param it table
---@return boolean
function M.has_open_thread(it)
  local doc = st.review and st.review.doc
  if not doc then
    return false
  end
  if it.kind == 'thread_item' then
    return (it.thread.status or 'open') == 'open'
  elseif it.kind == 'section' then
    return rdoc.open_count(rdoc.section_threads(doc, it.sec)) > 0
  elseif it.kind == 'chunk' then
    local by_line = rdoc.threads_for_file(doc, it.chunk.file, it.chunk.lines)
    for _, list in pairs(by_line) do
      if rdoc.open_count(list) > 0 then
        return true
      end
    end
  elseif it.kind == 'group' then
    for _, c in ipairs(it.group.chunks or {}) do
      local by_line = rdoc.threads_for_file(doc, c.file, c.lines)
      for _, list in pairs(by_line) do
        if rdoc.open_count(list) > 0 then
          return true
        end
      end
    end
  end
  return false
end

return M
