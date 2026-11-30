-- The review screens (`Changes | Threads`):
--   Level 0 (home):     Reviews Home — lists all `.reviews/*.json` (and legacy `.batches.json`),
--                       open first then closed; preview on right; `J`/`<CR>` opens, `s` closes/reopens.
--   Level 1 (overview): Left panel has two tabs (`H`/`L` or `1`/`2`):
--                         • Changes: prose sections (`¶`) and numbered code sections (wrapped, zero
--                           truncation). Right = full prose or ALL chunks stacked with inline AI notes
--                           (`E` toggle, `zn` fold), `┏ ┃ ┗` range brackets, and inline thread bubbles.
--                         • Threads: every conversation (line/range-anchored OR general), grouped by
--                           whose move (Your turn / Waiting on agent / Accepted), with color labels &
--                           filter (`f`). Right = full thread conversation with markdown prose, fenced
--                           diagrams, live anchored diff, and attached chunk mini-tours (`msg.chunks`).
--   Level 2 (section):  Groups & Chunks — left shows `▸` groups & chunks (plus `¶` prose groups);
--                       right shows prose, group chunks, or focused chunk (`<Tab>`: Explain/Types/Map).
--   Level 3 (code):     seam.screen_code, sharing the same inline threads, range brackets & fold state;
--                       `K` returns to exact review state.
local api = vim.api
local batch = require 'seam.batch'
local changed = require 'seam.views.changed'
local code = require 'seam.code'
local compose = require 'seam.batch_compose'
local draw = require 'seam.draw'
local hints = require 'seam.hints'
local index = require 'seam.index'
local st = require 'seam.state'
local views = require 'seam.views'
local M = {}

local row, trunc, plural = draw.row, draw.trunc, draw.plural
local LEFT_W = 54
local THREAD_FILTERS = { 'all', 'you', 'waiting', 'open', 'accepted' }
local FILTER_LABELS = { all = 'all', you = 'your turn', waiting = 'waiting', open = 'open', accepted = 'accepted' }

local function S()
  return require 'seam.screen'
end

local function valid()
  local w = st.bwin
  if not w then
    return false
  end
  if not (api.nvim_win_is_valid(w.head) and api.nvim_win_is_valid(w.phead) and api.nvim_win_is_valid(w.pane)) then
    return false
  end
  if w.mode == 'full' then
    return true
  end
  return w.left ~= nil and api.nvim_win_is_valid(w.left)
end
M.valid = valid

local function in_pane()
  return valid() and api.nvim_get_current_win() == st.bwin.pane
end

local function is_thread_view()
  local b = st.batch
  return b ~= nil and (b.level == 'thread' or (b.level == 'overview' and b.tab == 'threads'))
end

local function basename(p)
  return p and (p:match '[^/]+$' or p) or ''
end

local function cur_section()
  local b = st.batch
  return b and b.tour and b.tour.sections[b.sec_idx] or nil
end

local function filtered_threads()
  local b = st.batch
  if not (b and b.tour) then
    return {}
  end
  local flt = b.thread_filter or 'all'
  local order = { you = {}, waiting = {}, accepted = {} }
  for _, th in ipairs(b.tour.threads or {}) do
    local mv = batch.whose_move(th)
    if flt == 'all' or (flt == 'open' and mv ~= 'accepted') or flt == mv then
      order[mv][#order[mv] + 1] = th
    end
  end
  local out = {}
  for _, k in ipairs { 'you', 'waiting', 'accepted' } do
    for _, th in ipairs(order[k]) do
      out[#out + 1] = th
    end
  end
  return out
end

local function cur_item()
  local b = st.batch
  if not (b and valid() and st.bwin.left and api.nvim_win_is_valid(st.bwin.left)) then
    return nil
  end
  local l = api.nvim_win_get_cursor(st.bwin.left)[1]
  return b.rows[l], l
end

--- Current fold options for `batch.splice_code_rows` (shared by batch pane, screen_code, and tree views).
function M.fold_opts()
  local b = st.batch
  return {
    fold_level = b and b.fold_level or 0,
    folded = b and b.folded or {},
    notes_folded = b and b.notes_folded or false,
  }
end

-- Resolve a file + line (or chunk range [s, e] with optional label) to a seam ORow.
-- For a chunk range, prefers a symbol matching `label`, or a single node covering the chunk,
-- rather than grabbing an incidental 1-line `const` that happens to sit on `s`.
local function resolve_place_row(m, path, line, end_line, label)
  local g = m and m.graph
  local s = line or 1
  local e = (end_line and end_line >= s) and end_line or s
  local is_range = end_line ~= nil and e > s
  local want_name = label and (label:match '^<([%a_$][%w_$]*)' or label:match '^([%a_$][%w_$]*)') or nil

  local best = nil
  if g and g.nodes then
    local file_nodes = {}
    for _, n in pairs(g.nodes) do
      if n.path == path and n.kind ~= 'module' and not n.test then
        file_nodes[#file_nodes + 1] = n
      end
    end

    -- 1. If a chunk label names a symbol whose span overlaps [s, e], prefer it
    if want_name then
      for _, n in ipairs(file_nodes) do
        local ns = n.line or 1
        local ne = n.end_line or ns
        if n.name == want_name and ne >= s and ns <= e then
          best = n
          break
        end
      end
    end

    -- 2. Otherwise match by span
    if not best then
      if is_range then
        -- Prefer the tightest node that fully encloses [s, e]
        for _, n in ipairs(file_nodes) do
          local ns = n.line or 1
          local ne = n.end_line or ns
          if ns <= s and ne >= e then
            if not best or (ne - ns) < ((best.end_line or best.line) - best.line) then
              best = n
            end
          end
        end
        -- Or a primary function/component covering most (>= 60%) of the chunk
        if not best then
          local chunk_len = e - s + 1
          local best_ov = 0
          for _, n in ipairs(file_nodes) do
            local ns = n.line or 1
            local ne = n.end_line or ns
            local ov = math.min(ne, e) - math.max(ns, s) + 1
            if ov > best_ov and ov >= chunk_len * 0.6 then
              best, best_ov = n, ov
            end
          end
        end
      else
        for _, n in ipairs(file_nodes) do
          local ns = n.line or 1
          local ne = n.end_line or ns
          if s >= ns and s <= ne then
            if not best or (ne - ns) < ((best.end_line or best.line) - best.line) then
              best = n
            end
          end
        end
      end
    end
  end
  if best then
    return { kind = 'fn', id = best.id, path = best.path, key = 'f:' .. best.path .. '\n' .. best.id }
  end
  return { kind = 'file', path = path, key = 'f:' .. path }
end

local function snippet_at(path, line)
  if not (path and line) then
    return nil
  end
  local f = code.file(path)
  local s = f and f.lines and f.lines[line]
  return s and vim.trim(s) or nil
end

-- Helper: push wrapped text onto the left pane with a prefix on line 1 and hanging indent on continuation lines.
local function add_wrapped_left(out, rows, item, prefix, prefix_hl, text, text_hl, cont_indent, width, suffix_fn)
  local first_w = math.max(14, width - api.nvim_strwidth(prefix))
  local wrapped = batch.wrap_text(text, first_w)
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

local function restore_pane_view(saved_view)
  api.nvim_win_call(st.bwin.pane, function()
    if saved_view then
      local n = api.nvim_buf_line_count(st.bbuf.pane)
      saved_view.lnum = math.max(1, math.min(saved_view.lnum, n))
      saved_view.topline = math.max(1, math.min(saved_view.topline, n))
      vim.fn.winrestview(saved_view)
    else
      vim.fn.winrestview { topline = 1, lnum = 1, col = 0 }
    end
  end)
end

---------------------------------------------------------------- chunk & prose rendering

local function keep_lines_for(tour, chunk, show_notes, skip_threads, highlight_range)
  local keep = {}
  if show_notes and chunk.notes then
    for _, n in ipairs(chunk.notes) do
      if n.line then
        keep[n.line] = true
      end
    end
  end
  if highlight_range then
    for l = highlight_range[1], highlight_range[2] do
      keep[l] = true
    end
  end
  if not skip_threads then
    local by_line, ranges = batch.comments_for_file(tour, chunk.file, chunk.lines)
    for l in pairs(by_line) do
      keep[l] = true
    end
    for _, rg in ipairs(ranges) do
      for l = rg.s, rg.e do
        keep[l] = true
      end
    end
  end
  return keep
end

local function notes_for(chunk)
  if chunk.notes and #chunk.notes > 0 then
    return chunk.notes
  end
  return nil
end

local function is_chunk_folded(key, default_folded)
  local b = st.batch
  if not (b and key) then
    return default_folded == true
  end
  b.chunk_folds = b.chunk_folds or {}
  if b.chunk_folds[key] ~= nil then
    return b.chunk_folds[key]
  end
  return default_folded == true
end

local function sec_chunk_key(sec, grp, ci)
  return ('sec:%s:%s:%d'):format(sec and sec.id or '_', grp and grp.id or '_', ci or 1)
end

local function add_folded_chunk_bar(out, tour, ch, ci, total, key, default_folded, extra_meta, hint)
  local add, del = batch.chunk_stats(st.root, tour, ch)
  local range_str = ch.lines and (':' .. ch.lines[1] .. (ch.lines[2] and ('-' .. ch.lines[2]) or '')) or ''
  local fm = vim.tbl_extend('force', {
    kind = 'msg_chunk_fold',
    chunk_key = key,
    default_folded = default_folded == true,
    chunk = ch,
    at = { path = ch.file, line = ch.lines and ch.lines[1] or 1 },
  }, extra_meta or {})
  local r = row(fm)
  r:add('  ▸ ', 'SeamTitle')
  if total and total > 1 then
    r:add(ci .. '/' .. total .. '  ', 'SeamDim')
  end
  draw.path(r, ch.file)
  if range_str ~= '' then
    r:add(range_str, 'SeamLabel')
  end
  if ch.label then
    r:add('  ' .. ch.label, 'SeamText')
  end
  if add > 0 or del > 0 then
    r:add '  '
    if add > 0 then
      r:add('+' .. add, 'SeamSignAdd')
    end
    if del > 0 then
      r:add((add > 0 and ' ' or '') .. '-' .. del, 'SeamSignDelete')
    end
  end
  if not (extra_meta and extra_meta.thread_page) and tour then
    local by_line = batch.comments_for_file(tour, ch.file, ch.lines)
    local copen = 0
    for _, list in pairs(by_line) do
      copen = copen + batch.open_count(list)
    end
    if copen > 0 then
      r:add('  ●' .. copen, 'SeamUnread')
    end
  end
  if hint and hint ~= '' then
    r:add('   ' .. hint, 'SeamDim')
  end
  out[#out + 1] = r
end

local function add_prose_group_block(out, grp, pw)
  local h = row { kind = 'prose_head', group_id = grp.id }
  h:add('  ¶ ', 'SeamTitle'):add(grp.title, 'SeamBold')
  out[#out + 1] = h
  out[#out + 1] = row()
  batch.add_markdown(out, grp.body or '', pw, '    ')
end

local function add_chunk_block(out, tour, sec, grp, chunk, idx, total, opts)
  opts = opts or {}
  local pw = opts.pane_w or 80
  local inline_mode = opts.explain_mode ~= 'top'
  local fo = M.fold_opts()
  local add, del = batch.chunk_stats(st.root, tour, chunk)
  local range_str = chunk.lines and (':' .. chunk.lines[1] .. (chunk.lines[2] and ('-' .. chunk.lines[2]) or '')) or ''
  local h = row {
    kind = 'chunk_head',
    sec_id = sec and sec.id or nil,
    group_id = grp and grp.id or nil,
    chunk = chunk,
    chunk_key = opts.chunk_key,
    default_folded = opts.default_folded,
    at = { path = chunk.file, line = chunk.lines and chunk.lines[1] or 1 },
  }
  h:add('  ▾ ', 'SeamLabel')
  if total and total > 1 then
    h:add(idx .. '/' .. total .. '  ', 'SeamDim')
  end
  draw.path(h, chunk.file)
  if range_str ~= '' then
    h:add(range_str, 'SeamLabel')
  end
  if chunk.label then
    h:add('  ' .. chunk.label, 'SeamBold')
  end
  if add > 0 or del > 0 then
    h:add '  '
    if add > 0 then
      h:add('+' .. add, 'SeamSignAdd')
    end
    if del > 0 then
      h:add((add > 0 and ' ' or '') .. '-' .. del, 'SeamSignDelete')
    end
  end
  out[#out + 1] = h

  local has_top_prose = false
  if opts.show_group_body and grp and grp.body and grp.body ~= '' then
    batch.add_prose(out, grp.body, pw, 'SeamTitle', 'SeamText')
    has_top_prose = true
  end
  if chunk.summary and chunk.summary ~= '' and chunk.summary ~= (grp and grp.body) then
    batch.add_prose(out, chunk.summary, pw, 'SeamRange', 'SeamText')
    has_top_prose = true
  end
  if has_top_prose then
    out[#out + 1] = row()
  end

  local ns = inline_mode and notes_for(chunk) or nil
  local keep = keep_lines_for(tour, chunk, inline_mode and not fo.notes_folded, opts.skip_threads, opts.highlight_range)
  if ns and not fo.notes_folded then
    for _, n in ipairs(ns) do
      if n.line then
        keep[n.line] = true
      end
    end
  end
  local items, ka, kb = batch.chunk_items(st.root, tour, chunk, opts.whole_file, keep)
  local start_idx = #out + 1
  if #items == 0 then
    out[#out + 1] = row():add('     (no diff lines in this range)', 'SeamLabel')
  else
    changed.lines(out, items, ka, kb, chunk.file, 0, 0)
    for i = start_idx, #out do
      local m = out[i].meta
      if m then
        m.sec_id = sec and sec.id or nil
        m.group_id = grp and grp.id or nil
        m.chunk = chunk
      end
    end
    batch.splice_code_rows(out, start_idx, chunk.file, tour, {
      notes = ns,
      show_notes = inline_mode,
      notes_folded = fo.notes_folded,
      fold_level = fo.fold_level,
      folded = fo.folded,
      skip_threads = opts.skip_threads,
      highlight_range = opts.highlight_range,
      width = pw,
      indent = '       ',
      range = (not opts.whole_file) and chunk.lines or nil,
    })
  end
end

---------------------------------------------------------------- heads & right panes

local function draw_top_head()
  local b = st.batch
  local h = row():add(' Seam', 'SeamLabel')
  if b.level == 'home' then
    h:add(' › ', 'SeamLabel'):add('Reviews', 'SeamBold')
    local open_r = 0
    for _, e in ipairs(b.reviews or {}) do
      if e.status == 'open' then
        open_r = open_r + 1
      end
    end
    h:add(('   %s'):format(plural(#(b.reviews or {}), 'review')), 'SeamLabel')
    if open_r > 0 then
      h:add(('   ● %d open'):format(open_r), 'SeamUnread')
    end
    draw.put(st.bbuf.head, { h })
    return
  end

  local tour = b.tour
  local mc = batch.move_counts(tour.threads)
  h:add(' › ', 'SeamLabel'):add('Reviews', 'SeamText')
  h:add(' › ', 'SeamLabel'):add(tour.title or 'Review', b.level == 'overview' and 'SeamBold' or 'SeamText')
  if b.level == 'section' then
    local sec = cur_section()
    if sec then
      h:add(' › ', 'SeamLabel'):add(sec.title, 'SeamBold')
      h:add(('  [%d/%d]'):format(b.sec_idx, #tour.sections), 'SeamLabel')
    end
  elseif b.level == 'thread' then
    local th = b.thread_id and batch.comment_by_id(tour, b.thread_id) or nil
    h:add(' › ', 'SeamLabel'):add('Threads', 'SeamText')
    if th then
      h:add(' › ', 'SeamLabel'):add('#' .. th.id .. ' ' .. trunc(batch.thread_title(th), 48), 'SeamBold')
    end
  elseif b.level == 'prose' then
    local sec = cur_section()
    if b.prose_group then
      if sec then
        h:add(' › ', 'SeamLabel'):add(sec.title, 'SeamText')
      end
      h:add(' › ', 'SeamLabel'):add(b.prose_group.title, 'SeamBold')
    elseif sec then
      h:add(' › ', 'SeamLabel'):add(sec.title, 'SeamBold')
      h:add(('  [%d/%d]'):format(b.sec_idx, #tour.sections), 'SeamLabel')
    end
  else
    h:add(('   %s'):format(plural(#tour.sections, 'section')), 'SeamLabel')
    if mc.you > 0 then
      h:add('   ● ' .. mc.you .. ' your turn', 'SeamUnread')
    end
    if mc.waiting > 0 then
      h:add('   ◐ ' .. mc.waiting .. ' waiting', 'SeamRange')
    end
  end
  local base = batch.base_ref(tour)
  if base and base ~= 'HEAD' then
    h:add('   ', 'SeamLabel'):add(base:sub(1, 7), 'SeamRange'):add(' → now', 'SeamLabel')
  end
  if tour.status == 'closed' then
    h:add('   ✓ closed', 'SeamSignAdd')
  end
  draw.put(st.bbuf.head, { h })
end

-- Level 0 right pane: preview of highlighted review from `.reviews/`.
local function draw_pane_home(entry, keep_view)
  local pw = api.nvim_win_get_width(st.bwin.pane)
  local saved_view = keep_view and api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview) or nil
  if not entry then
    draw.put(st.bbuf.phead, { row():add(' Reviews', 'SeamBold'), row(), row():add(' No review files found in .reviews/', 'SeamLabel') })
    draw.put(st.bbuf.pane, { row(), row():add('  Press n to start a new threads-only review in .reviews/', 'SeamPath') })
    restore_pane_view(saved_view)
    return
  end

  local out, h, t = M._preview_rows(entry, pw)
  draw.put(st.bbuf.phead, { h, row(), t })
  draw.put(st.bbuf.pane, out)
  vim.wo[st.bwin.pane].wrap = true
  restore_pane_view(saved_view)
  S().paint()
end

-- how long ago a review's file last changed, in words
function M._age(sec)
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
function M._preview_rows(entry, pw)
  local tour = entry.tour
  local open_rev = entry.status == 'open'
  local is_active = st.batch and st.batch.tour and st.batch.tour._path == entry.path
  local h = row():add(' ' .. entry.title, 'SeamGoalTitle')
  h:add(open_rev and '   open' or '   ✓ closed', open_rev and 'SeamLabel' or 'SeamSignAdd')
  if is_active then
    h:add('   active', 'SeamTitle')
  end
  if M._age(entry.mtime) then
    h:add('   ' .. M._age(entry.mtime), 'SeamLabel')
  end

  local t = row():add(' '):add(' Review Preview ', 'SeamTab')
  if is_active then
    t:add('   active in Seam (x to clear)', 'SeamTitle')
  end

  local out = { row() }
  out[#out + 1] = row():add('  file: ', 'SeamLabel'):add(entry.path:sub(#st.root + 2), 'SeamPath')
  out[#out + 1] = row()

  local first = tour.sections[1]
  if first and batch.is_prose_section(first) and first.body and first.body ~= '' then
    local lines = vim.split(first.body, '\n', { plain = true })
    local preview_lines = {}
    for i = 1, math.min(#lines, 12) do
      preview_lines[#preview_lines + 1] = lines[i]
    end
    batch.add_markdown(out, table.concat(preview_lines, '\n'), pw, '  ')
    out[#out + 1] = row()
  end

  out[#out + 1] = row():add('  Changes', 'SeamSection')
  out[#out + 1] = row()
  local code_n = 0
  for _, sec in ipairs(tour.sections or {}) do
    local chunks = batch.section_chunks(sec)
    local sc_open = batch.open_count(batch.section_comments(tour, sec))
    local r = row()
    if #chunks == 0 then
      r:add('  ¶ ', 'SeamTitle'):add(sec.title, 'SeamText')
    else
      code_n = code_n + 1
      r:add(('  %d. '):format(code_n), 'SeamTitle'):add(sec.title, 'SeamText')
      r:add(('   (%s)'):format(plural(#chunks, 'chunk')), 'SeamLabel')
    end
    if sc_open > 0 then
      r:add('  ●' .. sc_open, 'SeamUnread')
    end
    out[#out + 1] = r
  end

  local open_list = {}
  for _, th in ipairs(tour.threads or {}) do
    if (th.status or 'open') == 'open' then
      open_list[#open_list + 1] = th
    end
  end
  if #open_list > 0 then
    out[#out + 1] = row()
    out[#out + 1] = row():add(('  Open threads (%d)'):format(#open_list), 'SeamSection')
    out[#out + 1] = row()
    for _, th in ipairs(open_list) do
      local g, ghl = batch.move_badge(th)
      local lbl = th.label or 'note'
      local r = row()
      r:add('  ' .. g, ghl):add('#' .. th.id, 'SeamLabel')
      r:add(' [' .. lbl .. ']', batch.LABEL_HL[lbl] or 'SeamRange')
      r:add(' ' .. trunc(batch.thread_title(th), math.max(20, pw - 32)), 'SeamText')
      r:add('   ' .. batch.comment_loc(th, false), 'SeamPath')
      out[#out + 1] = r
    end
  end
  return out, h, t
end

-- Check if any message in thread `th` already attaches a chunk covering `th.file` + `th.lines`.
local function thread_messages_cover_anchor(th)
  if not th.file then
    return true
  end
  local s, e = batch.comment_range(th)
  for _, msg in ipairs(th.messages or {}) do
    for _, ch in ipairs(msg.chunks or {}) do
      if ch.file == th.file then
        if not ch.lines or not s or (e >= ch.lines[1] - 2 and s <= (ch.lines[2] or ch.lines[1]) + 2) then
          return true
        end
      end
    end
  end
  return false
end

-- Collect all chunk fold keys (and their default_folded states) for thread `th`.
local function thread_chunk_keys(th)
  local keys = {}
  if not th then
    return keys
  end
  local s = batch.comment_range(th)
  if th.file and s and not thread_messages_cover_anchor(th) then
    keys[#keys + 1] = { key = th.id .. ':anchor', default_folded = false }
  end
  local total_msgs = #(th.messages or {})
  for mi, msg in ipairs(th.messages or {}) do
    local replied = mi < total_msgs
    for ci = 1, #(msg.chunks or {}) do
      keys[#keys + 1] = { key = ('%d:%d:%d'):format(th.id, mi, ci), default_folded = replied }
    end
  end
  return keys
end

-- Level 1 right pane when on the `Threads` tab (or full-screen Thread view):
-- rich single-thread conversation with prose, fenced diagrams, live anchored diff, and attached chunk mini-tours.
local function draw_pane_thread(th, keep_view)
  local b = st.batch
  local tour = b.tour
  local pw = api.nvim_win_get_width(st.bwin.pane)
  local saved_view = keep_view and api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview) or nil

  if not th then
    draw.put(st.bbuf.phead, {
      row():add(' Threads', 'SeamBold'),
      row(),
      row():add(' '):add(' Conversation ', 'SeamTab'):add('   n start general thread · f filter', 'SeamLabel'),
    })
    draw.put(st.bbuf.pane, {
      row(),
      row():add('  No threads match the current filter (' .. (FILTER_LABELS[b.thread_filter or 'all'] or 'all') .. ').', 'SeamLabel'),
      row(),
      row():add('  Press n to start a general thread, or press H to return to Changes and press c on any code line.', 'SeamPath'),
    })
    vim.wo[st.bwin.pane].wrap = true
    restore_pane_view(saved_view)
    return
  end

  local glyph, badge_hl, mv_word = batch.move_badge(th)
  local lbl = th.label or 'note'
  local lbl_hl = batch.LABEL_HL[lbl] or 'SeamRange'
  local s, e = batch.comment_range(th)
  local at = th.file and { path = th.file, line = e or s or 1 } or nil
  local tkeys = thread_chunk_keys(th)
  local n_chunks, n_folded = #tkeys, 0
  for _, tk in ipairs(tkeys) do
    if is_chunk_folded(tk.key, tk.default_folded) then
      n_folded = n_folded + 1
    end
  end

  local h = row():add(' ' .. glyph, badge_hl)
  h:add('#' .. th.id .. ' ', 'SeamLabel')
  h:add('[' .. lbl .. '] ', lbl_hl)
  h:add(trunc(batch.thread_title(th), math.max(24, pw - h.w - 18)), 'SeamBold')
  h:add('   ' .. mv_word, badge_hl)

  local tab = row():add(' '):add(' Thread ', 'SeamTab')
  if th.file then
    tab:add '   '
    draw.path(tab, th.file, s)
    if e and s and e > s then
      tab:add('-' .. e, 'SeamPath')
    end
    local si = batch.section_of_comment(tour, th)
    local sec = si and tour.sections[si] or nil
    if sec then
      tab:add('   ·   ' .. trunc(sec.title, 36), 'SeamLabel')
    end
  else
    tab:add('   general', 'SeamPath')
  end
  if n_chunks > 0 then
    if n_folded > 0 then
      tab:add(('   ·   %d/%d chunks folded (<S-Tab> expand)'):format(n_folded, n_chunks), 'SeamRange')
    else
      tab:add(('   ·   %s (<S-Tab> fold)'):format(plural(n_chunks, 'chunk')), 'SeamDim')
    end
  end
  if #(b.nav_stack or {}) > 0 then
    tab:add('   ·   gb back', 'SeamTitle')
  end
  draw.put(st.bbuf.phead, { h, row(), tab })

  local out = { row() }
  local shown_fold_hint = false
  local function next_fold_hint()
    if shown_fold_hint then
      return nil
    end
    shown_fold_hint = true
    return n_folded > 1 and '(za · <S-Tab> all)' or '(za · <S-Tab>)'
  end

  -- If anchored and no message attaches its own chunk covering the anchor, render the live diff chunk right here!
  if th.file and s and not thread_messages_cover_anchor(th) then
    local ctx_pad = 4
    local anchor_chunk = {
      file = th.file,
      lines = { math.max(1, s - ctx_pad), (e or s) + ctx_pad },
      label = e and e > s and ('anchored L' .. s .. '-' .. e) or ('anchored L' .. s),
    }
    local akey = th.id .. ':anchor'
    if is_chunk_folded(akey, false) then
      add_folded_chunk_bar(out, tour, anchor_chunk, nil, nil, akey, false, {
        comment_id = th.id,
        thread_page = true,
      }, next_fold_hint())
    else
      local head_idx = #out + 1
      add_chunk_block(out, tour, nil, nil, anchor_chunk, nil, nil, {
        pane_w = pw,
        explain_mode = b.explain_mode,
        whole_file = false,
        skip_threads = true,
        highlight_range = { s, e or s },
        chunk_key = akey,
        default_folded = false,
      })
      for k = head_idx, #out do
        local m = out[k].meta
        if m then
          m.comment_id = th.id
          m.thread_page = true
          m.chunk_key = akey
          m.default_folded = false
        end
      end
    end
    out[#out + 1] = row()
    out[#out + 1] = row()
  end

  -- Conversation turns: each message gets rich markdown prose (with fenced diagrams) + attached chunk mini-tours!
  -- Chunks attached to a message that has already been replied to (`mi < #msgs`) default to collapsed (`za` / `zR` expands).
  local total_msgs = #(th.messages or {})
  for mi, msg in ipairs(th.messages or {}) do
    if mi > 1 then
      out[#out + 1] = row()
      out[#out + 1] = row():add('  ' .. string.rep('─', 28), 'SeamDim')
      out[#out + 1] = row()
    end
    local who = msg.author or 'you'
    local is_you = who == 'you'
    local bar_hl = is_you and 'SeamTitle' or 'SeamRange'
    local head_meta = {
      kind = 'thread',
      thread_id = th.id,
      comment_id = th.id,
      msg_idx = mi,
      author = who,
      thread_page = true,
      at = at,
    }
    local body_meta = {
      kind = 'thread',
      thread_id = th.id,
      comment_id = th.id,
      msg_idx = mi,
      msg_body = true,
      author = who,
      msg_col = 4,
      thread_page = true,
      at = at,
    }

    local mh = row(head_meta)
    mh:add '  '
    mh:add('▎ ', bar_hl)
    mh:add(who, is_you and 'SeamTitle' or 'SeamRange')
    mh:add(('  #%d'):format(mi), 'SeamDim')
    out[#out + 1] = mh

    batch.add_markdown(out, msg.text or '', pw, '  ', body_meta, { prefix = '▎ ', hl = bar_hl })

    -- Attached chunks (mini-tour inside the conversation; collapsed by default once replied to)
    if msg.chunks and #msg.chunks > 0 then
      local replied = mi < total_msgs
      out[#out + 1] = row(head_meta)
      for ci, ch in ipairs(msg.chunks) do
        local ckey = ('%d:%d:%d'):format(th.id, mi, ci)
        if is_chunk_folded(ckey, replied) then
          add_folded_chunk_bar(out, tour, ch, ci, #msg.chunks, ckey, replied, {
            comment_id = th.id,
            msg_idx = mi,
            thread_page = true,
          }, next_fold_hint())
        else
          if ci > 1 then
            out[#out + 1] = row(head_meta)
          end
          local start_idx = #out + 1
          local hl_range = (ch.file == th.file and s) and { s, e or s } or nil
          add_chunk_block(out, tour, nil, nil, ch, ci, #msg.chunks, {
            pane_w = pw,
            explain_mode = b.explain_mode,
            whole_file = b.whole_file,
            skip_threads = true,
            highlight_range = hl_range,
            chunk_key = ckey,
            default_folded = replied,
          })
          for k = start_idx, #out do
            local m = out[k].meta
            if m then
              m.comment_id = th.id
              m.msg_idx = mi
              m.thread_page = true
              m.chunk_key = ckey
              m.default_folded = replied
            end
          end
        end
      end
    end
  end

  out[#out + 1] = row()
  draw.put(st.bbuf.pane, out)
  vim.wo[st.bwin.pane].wrap = true
  restore_pane_view(saved_view)
  S().paint()
end

local function add_fold_hints(t)
  local fo = M.fold_opts()
  if fo.fold_level > 0 then
    t:add('   ·   threads: ', 'SeamLabel'):add(batch.FOLD_LABELS[fo.fold_level] or 'folded', 'SeamRange')
  end
  if fo.notes_folded then
    t:add('   ·   notes hidden (zn)', 'SeamRange')
  end
  if st.batch and #(st.batch.nav_stack or {}) > 0 then
    t:add('   ·   gb back', 'SeamTitle')
  end
end

-- Level 1 right pane (`Changes` tab): full prose for prose-only sections, OR all chunks stacked.
local function draw_pane_overview(sec, keep_view)
  local b = st.batch
  local tour = b.tour
  if not sec then
    draw.put(st.bbuf.phead, {
      row():add(' ' .. (tour and tour.title or 'Review'), 'SeamBold'),
      row(),
      row():add(' '):add(' Changes ', 'SeamTab'):add('   threads-only review · L / 2 threads', 'SeamLabel'),
    })
    draw.put(st.bbuf.pane, {
      row(),
      row():add('  This review has no Changes tour sections — it is a threads-only review.', 'SeamLabel'),
      row(),
      row():add('  Press L or 2 to view and manage its Threads, or gt to explore code in Seam Tree.', 'SeamPath'),
    })
    vim.wo[st.bwin.pane].wrap = true
    return
  end
  local stats = batch.section_stats(st.root, tour, sec)
  local pw = api.nvim_win_get_width(st.bwin.pane)
  local saved_view = keep_view and api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview) or nil

  if stats.prose_only then
    local h = row():add(' ¶ ', 'SeamTitle'):add(sec.title, 'SeamBold')
    if stats.open_comments > 0 then
      h:add('   ● ' .. stats.open_comments, 'SeamUnread')
    end
    local t = row():add(' '):add(' Prose ', 'SeamTab')
    if b.level == 'prose' then
      t:add('   j / k scroll   L / H section   K / <Esc> changes', 'SeamLabel')
    else
      t:add('   J full-screen   j / k next section   L threads   gr reviews', 'SeamLabel')
    end
    draw.put(st.bbuf.phead, { h, row(), t })

    local out = { row() }
    local prose = sec.body or sec.summary or ''
    if prose ~= '' then
      batch.add_markdown(out, prose, pw, '  ')
    end
    for _, grp in ipairs(sec.groups or {}) do
      out[#out + 1] = row()
      add_prose_group_block(out, grp, pw)
    end
    draw.put(st.bbuf.pane, out)
    vim.wo[st.bwin.pane].wrap = true
    restore_pane_view(saved_view)
    S().paint()
    return
  end

  local chunks = batch.section_chunks(sec)
  -- RX: a file row of the Changes tab narrows the pane to that file's chunks in the goal
  local flt = b.pane_filter
  if flt then
    chunks = vim.tbl_filter(function(en)
      return en.chunk.file == flt
    end, chunks)
    local fa, fd = 0, 0
    for _, en in ipairs(chunks) do
      local a, d = batch.chunk_stats(st.root, tour, en.chunk)
      fa, fd = fa + a, fd + d
    end
    stats = { chunks = #chunks, files = { flt }, add = fa, del = fd, open_comments = 0 }
  end
  local n_folded = 0
  for _, entry in ipairs(chunks) do
    if is_chunk_folded(sec_chunk_key(sec, entry.group, entry.ci), false) then
      n_folded = n_folded + 1
    end
  end
  local h
  if flt then
    h = row():add(' ' .. basename(flt), 'SeamBold'):add('   file in ', 'SeamLabel')
    draw.path(h, flt:match '^(.*/)' or '')
    h:add('   ' .. plural(#chunks, 'chunk') .. ' for ', 'SeamLabel'):add(trunc(sec.title, 44), 'SeamText')
  else
    h = row():add(' ' .. sec.title, 'SeamBold')
    h:add(('   %s · %s'):format(plural(stats.chunks, 'chunk'), plural(#stats.files, 'file')), 'SeamLabel')
  end
  if stats.add > 0 then
    h:add('  +' .. stats.add, 'SeamSignAdd')
  end
  if stats.del > 0 then
    h:add(' -' .. stats.del, 'SeamSignDelete')
  end
  if stats.open_comments > 0 then
    h:add('   ● ' .. stats.open_comments, 'SeamUnread')
  end

  local t = row():add ' '
  t:add(flt and ' File in goal ' or ' All Chunks ', 'SeamTab')
  t:add('   notes: ', 'SeamLabel'):add(b.explain_mode, 'SeamTitle'):add(' (E)', 'SeamDim')
  if n_folded > 0 then
    t:add(('   ·   %d/%d folded (<S-Tab> expand)'):format(n_folded, #chunks), 'SeamRange')
  else
    t:add('   ·   <S-Tab> fold chunks', 'SeamDim')
  end
  add_fold_hints(t)
  draw.put(st.bbuf.phead, { h, row(), t })

  local out = { row() }
  if flt then
    -- nothing of the goal's own prose on a file row
  elseif sec.body and sec.body ~= '' then
    batch.add_markdown(out, sec.body, pw, '  ')
    out[#out + 1] = row()
  elseif sec.summary and sec.summary ~= '' then
    batch.add_prose(out, sec.summary, pw, 'SeamTitle', 'SeamText')
    out[#out + 1] = row()
  end

  local chunk_idx = 0
  local code_group_n = 0
  local multi_group = #(sec.groups or {}) > 1 or flt ~= nil
  local first_block = true
  for _, grp in ipairs(sec.groups or {}) do
    local has = not flt
    for _, c in ipairs(grp.chunks or {}) do
      has = has or c.file == flt
    end
    if not batch.is_prose_group(grp) then
      code_group_n = code_group_n + 1
    end
    if not has then
      -- RX: no chunk of the file in this group
    elseif batch.is_prose_group(grp) then
      if not first_block then
        out[#out + 1] = row()
        out[#out + 1] = row()
      end
      first_block = false
      add_prose_group_block(out, grp, pw)
    else
      if not first_block then
        out[#out + 1] = row()
        out[#out + 1] = row()
      end
      first_block = false
      if multi_group and grp.title and grp.title ~= '' then
        local gh = row({ kind = 'group_head', sec_id = sec.id, group_id = grp.id }):add(('  %d. '):format(code_group_n), 'SeamTitle')
        batch.add_inline(gh, grp.title, 'SeamSection')
        out[#out + 1] = gh
        out[#out + 1] = row()
      end
      if grp.body and grp.body ~= '' then
        batch.add_prose(out, grp.body, pw, 'SeamTitle', 'SeamText')
        out[#out + 1] = row()
      end
      local shown_here = 0
      for ci, chunk in ipairs(grp.chunks) do
        if flt and chunk.file ~= flt then
          goto next_chunk
        end
        shown_here = shown_here + 1
        if shown_here > 1 then
          out[#out + 1] = row()
        end
        chunk_idx = chunk_idx + 1
        do
          local ckey = sec_chunk_key(sec, grp, ci)
          if is_chunk_folded(ckey, false) then
            add_folded_chunk_bar(out, tour, chunk, chunk_idx, #chunks, ckey, false, {
              sec_id = sec.id,
              group_id = grp.id,
            }, '(za)')
          else
            add_chunk_block(out, tour, sec, grp, chunk, chunk_idx, #chunks, {
              pane_w = pw,
              explain_mode = b.explain_mode,
              whole_file = b.whole_file,
              show_group_body = false,
              chunk_key = ckey,
              default_folded = false,
            })
          end
        end
        ::next_chunk::
      end
    end
  end

  out[#out + 1] = row()
  draw.put(st.bbuf.pane, out)
  vim.wo[st.bwin.pane].wrap = true
  restore_pane_view(saved_view)
  S().paint()
end

-- Which seam views (`Types`, `Map`) apply to `orow`.
local function chunk_modes(orow)
  local modes = { 'Explain' }
  for _, v in ipairs(views.of(orow)) do
    if v.name == 'Types' or v.name == 'Map' then
      modes[#modes + 1] = v.name
    end
  end
  return modes
end

-- Level 2 right pane: section overview, prose group, group's stacked chunks, or focused chunk (Explain / Types / Map).
local function draw_pane_section(item, keep_view)
  local b = st.batch
  local tour = b.tour
  local sec = cur_section()
  local pw = api.nvim_win_get_width(st.bwin.pane)
  if not (item and sec) then
    return
  end

  if item.kind == 'sec_head' then
    return draw_pane_overview(sec, keep_view)
  end

  local saved_view = keep_view and api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview) or nil

  if item.kind == 'group' then
    local grp = item.group
    if batch.is_prose_group(grp) then
      local h = row():add(' ¶ ', 'SeamTitle'):add(grp.title, 'SeamBold')
      local t = row():add(' '):add(' Prose ', 'SeamTab'):add('   j / k move   <M-j> <M-k> scroll   K changes', 'SeamLabel')
      draw.put(st.bbuf.phead, { h, row(), t })
      local out = { row() }
      batch.add_markdown(out, grp.body or '', pw, '  ')
      draw.put(st.bbuf.pane, out)
      vim.wo[st.bwin.pane].wrap = true
      restore_pane_view(saved_view)
      S().paint()
      return
    end

    local h = row():add((' %d. %s'):format(item.code_gi or item.gi, grp.title), 'SeamBold')
    h:add('   ' .. plural(#grp.chunks, 'chunk'), 'SeamLabel')
    local t = row():add(' '):add(' Group ', 'SeamTab')
    t:add('   notes: ', 'SeamLabel'):add(b.explain_mode, 'SeamTitle'):add(' (E)', 'SeamDim')
    add_fold_hints(t)
    draw.put(st.bbuf.phead, { h, row(), t })

    local out = { row() }
    if grp.body and grp.body ~= '' then
      batch.add_prose(out, grp.body, pw, 'SeamTitle', 'SeamText')
      out[#out + 1] = row()
    end
    for ci, chunk in ipairs(grp.chunks) do
      if ci > 1 then
        out[#out + 1] = row()
      end
      local ckey = sec_chunk_key(sec, grp, ci)
      if is_chunk_folded(ckey, false) then
        add_folded_chunk_bar(out, tour, chunk, ci, #grp.chunks, ckey, false, {
          sec_id = sec.id,
          group_id = grp.id,
        }, '(za)')
      else
        add_chunk_block(out, tour, sec, grp, chunk, ci, #grp.chunks, {
          pane_w = pw,
          explain_mode = b.explain_mode,
          whole_file = b.whole_file,
          show_group_body = false,
          chunk_key = ckey,
          default_folded = false,
        })
      end
    end
    out[#out + 1] = row()
    draw.put(st.bbuf.pane, out)
    vim.wo[st.bwin.pane].wrap = true
    restore_pane_view(saved_view)
    S().paint()
    return
  end

  -- Individual chunk row
  local grp, chunk = item.group, item.chunk
  local m = index.model()
  local orow = resolve_place_row(m, chunk.file, chunk.lines and chunk.lines[1] or 1, chunk.lines and chunk.lines[2] or nil, chunk.label)
  local modes = chunk_modes(orow)
  if not vim.tbl_contains(modes, b.pane_mode) then
    b.pane_mode = 'Explain'
  end

  local h = row():add ' '
  h:add(chunk.label or basename(chunk.file), 'SeamBold')
  h:add('   in ', 'SeamLabel')
  draw.path(h, chunk.file, chunk.lines and chunk.lines[1] or nil)
  local ca, cd = batch.chunk_stats(st.root, tour, chunk)
  if ca > 0 then
    h:add('   +' .. ca, 'SeamSignAdd')
  end
  if cd > 0 then
    h:add((ca > 0 and ' ' or '   ') .. '-' .. cd, 'SeamSignDelete')
  end

  local t = row():add ' '
  for i, name in ipairs(modes) do
    if i > 1 then
      t:add '  '
    end
    if name == b.pane_mode then
      t:add(' ' .. name .. ' ', 'SeamTab')
    else
      t:add(name, 'SeamLabel')
    end
  end
  if b.pane_mode == 'Explain' then
    t:add('   notes: ', 'SeamLabel'):add(b.explain_mode, 'SeamTitle'):add(' (E)', 'SeamDim')
    add_fold_hints(t)
    t:add('   ·   ' .. (b.whole_file and 'whole file' or 'chunk only') .. ' (W)', 'SeamLabel')
  else
    t:add('   (<Tab> back to Explain · J code)', 'SeamDim')
  end
  draw.put(st.bbuf.phead, { h, row(), t })

  local out = {}
  if b.pane_mode == 'Explain' then
    out[#out + 1] = row()
    add_chunk_block(out, tour, sec, grp, chunk, nil, nil, {
      pane_w = pw,
      explain_mode = b.explain_mode,
      whole_file = b.whole_file,
      show_group_body = true,
    })
    draw.put(st.bbuf.pane, out)
    vim.wo[st.bwin.pane].wrap = true
  else
    local v
    for _, x in ipairs(views.list) do
      if x.name == b.pane_mode then
        v = x
        break
      end
    end
    if v then
      local ds = views.displays(v, orow)
      st.opens = st.opens or {}
      st.opens[orow.key] = st.opens[orow.key] or {}
      local ctx = {
        open = st.opens[orow.key],
        width = pw,
        height = api.nvim_win_get_height(st.bwin.pane),
        diff = true,
      }
      v.draw(out, orow, m, ds[1], ctx)
    end
    draw.put(st.bbuf.pane, out)
    vim.wo[st.bwin.pane].wrap = not (v and v.nowrap)
  end
  restore_pane_view(saved_view)
  S().paint()
end

---------------------------------------------------------------- left panes (wrapped, zero truncation)

local function build_left_home(entries, w)
  local b = st.batch or {}
  local out, rows = {}, {}
  w = w or (LEFT_W - 2)
  out[#out + 1] = row()
  rows[#out] = nil

  entries = entries or b.reviews or {}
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
    local is_active = b.tour and b.tour._path == entry.path
    local prefix = is_active and ' ◆ ' or (is_open and ' ● ' or ' ✓ ')
    local prefix_hl = is_active and 'SeamTitle' or (is_open and 'SeamTitle' or 'SeamSignAdd')
    local mc = entry.counts or { you = 0, waiting = 0, open = 0, total = 0 }
    -- the name alone on its lines, the brightest thing in the list
    add_wrapped_left(out, rows, item, prefix, prefix_hl, entry.title, is_open and 'SeamGoalTitle' or 'SeamText', '   ', w - 4)

    local sub = row():add('   ', 'SeamLabel')
    sub:add(plural(entry.sections, 'section'), is_open and 'SeamText' or 'SeamLabel')
    if mc.total > 0 then
      sub:add((' · %s'):format(plural(mc.total, 'thread')), 'SeamLabel')
    end
    local age = M._age(entry.mtime)
    if age then
      sub:add(' · ' .. age, 'SeamLabel')
    end
    -- the threads' counts at the right edge, the same column on every review
    local cw = (mc.you > 0 and 1 + #tostring(mc.you) or 0) + (mc.waiting > 0 and 3 + #tostring(mc.waiting) or 0)
    if cw > 0 then
      sub:to(math.max(sub.w + 2, w - cw))
      if mc.you > 0 then
        sub:add('●' .. mc.you, 'SeamUnread')
      end
      if mc.waiting > 0 then
        sub:add(' ◐ ' .. mc.waiting, 'SeamRange')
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

-- Level 1 (`Changes` tab) left pane: prose sections + numbered code sections (no clutter).
local function build_left_changes()
  local b = st.batch
  local tour = b.tour
  local out, rows = {}, {}
  local w = LEFT_W - 2
  local code_num = 0

  out[#out + 1] = row()
  rows[#out] = nil

  for si, sec in ipairs(tour.sections) do
    local stats = batch.section_stats(st.root, tour, sec)
    local item = { kind = 'section', si = si, sec = sec, key = 'sec:' .. sec.id }

    if stats.prose_only then
      add_wrapped_left(out, rows, item, ' ¶ ', 'SeamTitle', sec.title, 'SeamBold', '   ', w - 4, function(r)
        if stats.open_comments > 0 then
          r:add('  ●' .. stats.open_comments, 'SeamUnread')
        end
      end)
      local sub = row():add('   prose', 'SeamText')
      if stats.groups > 0 then
        sub:add(' · ' .. plural(stats.groups, 'note'), 'SeamPath')
      end
      out[#out + 1] = sub
      rows[#out] = item
    else
      code_num = code_num + 1
      local prefix = (' %d. '):format(code_num)
      local cont = string.rep(' ', #prefix)
      add_wrapped_left(out, rows, item, prefix, 'SeamTitle', sec.title, 'SeamBold', cont, w - 4, function(r)
        if stats.open_comments > 0 then
          r:add('  ●' .. stats.open_comments, 'SeamUnread')
        end
      end)

      local r2 = row()
      r2:add(cont .. ('%s · %s  '):format(plural(stats.chunks, 'chunk'), plural(#stats.files, 'file')), 'SeamText')
      if stats.add > 0 then
        r2:add('+' .. stats.add, 'SeamSignAdd')
      end
      if stats.del > 0 then
        r2:add((stats.add > 0 and ' ' or '') .. '-' .. stats.del, 'SeamSignDelete')
      end
      out[#out + 1] = r2
      rows[#out] = item

      local names = {}
      for _, f in ipairs(stats.files) do
        names[#names + 1] = basename(f)
      end
      if #names > 0 then
        for _, line in ipairs(batch.wrap_text(table.concat(names, ', '), math.max(16, w - #cont - 1))) do
          out[#out + 1] = row():add(cont .. line, 'SeamPath')
          rows[#out] = item
        end
      end
    end

    out[#out + 1] = row()
    rows[#out] = nil
  end

  return out, rows
end

---------------------------------------------------------------- RX experiment: goals over paths

-- RX: the Changes tab's arrangement, kept across reviews: 'paths' (goals over folder/file/chunk),
-- 'flat' (goals over one row a chunk) or 'list' (the old section list)
local function goal_view()
  return st.rx_goal_view or 'paths'
end

local rx_orow = setmetatable({}, { __mode = 'k' })

-- a chunk's label, the name of the function it sits in coloured as the tree colours it
local function add_chunk_label(r, m, chunk, room)
  local lbl = chunk.label or basename(chunk.file)
  if api.nvim_strwidth(lbl) > room then
    r:add(trunc(lbl, room), 'SeamName')
    return
  end
  local orow = rx_orow[chunk]
  if not orow then
    orow = resolve_place_row(m, chunk.file, chunk.lines and chunk.lines[1] or 1, chunk.lines and chunk.lines[2] or nil, chunk.label)
    rx_orow[chunk] = orow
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

local function chunk_open(tour, chunk)
  local n = 0
  for _, list in pairs(batch.comments_for_file(tour, chunk.file, chunk.lines)) do
    n = n + batch.open_count(list)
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

-- the keys of the Changes tab's arrangements, over its rows
local function goal_keys_row()
  local v = goal_view()
  local r = row():add '  '
  local function word(s, on)
    r:add(s, on and 'SeamText' or 'SeamDim')
  end
  r:add('o', 'SeamKey'):add ' '
  word('goals', v ~= 'list')
  r:add ' '
  word('sections', v == 'list')
  if v ~= 'list' then
    r:add('   p', 'SeamKey'):add ' '
    word('nested', v == 'paths')
    r:add ' '
    word('flat', v == 'flat')
    r:add('   za', 'SeamKey'):add(' fold', 'SeamDim')
  end
  return r
end

-- Level 1 (`Changes` tab), RX: each goal (section) over the paths it touches, folder / file / chunk,
-- or flat, a row a chunk under its group's title.
local function build_left_goals()
  local b = st.batch
  local tour = b.tour
  local out, rows = {}, {}
  local w = LEFT_W - 2
  local flat = goal_view() == 'flat'
  local m = index.model()
  local folds = b.goal_folds or {}
  local code_num = 0

  out[#out + 1] = goal_keys_row()
  out[#out + 1] = row()

  for si, sec in ipairs(tour.sections) do
    local stats = batch.section_stats(st.root, tour, sec)
    local item = { kind = 'section', si = si, sec = sec, key = 'sec:' .. sec.id }
    if stats.prose_only then
      add_wrapped_left(out, rows, item, ' ¶ ', 'SeamTitle', sec.title, 'SeamBold', '   ', w - 4, function(r)
        if stats.open_comments > 0 then
          r:add('  ●' .. stats.open_comments, 'SeamUnread')
        end
      end)
    else
      code_num = code_num + 1
      local folded = folds[sec.id]
      local prefix = (' %d. '):format(code_num)
      local cont = string.rep(' ', #prefix)
      local st_s = stat_text(stats.add, stats.del)
      local fits = false
      add_wrapped_left(out, rows, item, prefix, 'SeamTitle', sec.title, 'SeamGoalTitle', cont, w - 2, function(r)
        if r.w + 2 + #st_s <= w - 4 and not folded then
          fits = true
          add_stats(r, w, stats.add, stats.del, stats.open_comments)
        end
      end)
      if not fits then
        local r2 = row():add(cont .. (folded and '▸ ' or '') .. ('%s · %s'):format(plural(stats.chunks, 'chunk'), plural(#stats.files, 'file')), 'SeamLabel')
        add_stats(r2, w, stats.add, stats.del, stats.open_comments)
        out[#out + 1] = r2
        rows[#out] = item
      end

      local entries = batch.section_chunks(sec)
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
      local function chunk_row(en, indent, with_path, title)
        local ch = en.chunk
        local ca, cd = batch.chunk_stats(st.root, tour, ch)
        local open = chunk_open(tour, ch)
        local s = stat_text(ca, cd)
        local stop = w - 4 - #s - 2 -- where the names must end
        local cr = row({ at = { path = ch.file, line = ch.lines and ch.lines[1] or 1 } }):add(indent)
        local lbl = ch.label or basename(ch.file)
        if with_path == 'fit' then
          -- does the file's folder fit ahead of it, the label whole?
          return cr.w + #(ch.file:match '([^/]+/)[^/]+$' or '') + #basename(ch.file) + 2 + api.nvim_strwidth(lbl) <= stop
        elseif with_path then
          -- the file, its folder ahead of it when every row of the file has room for it
          if with_path == 'dir' then
            cr:add(ch.file:match '([^/]+/)[^/]+$' or '', 'SeamGoalDir')
          end
          cr:add(basename(ch.file), 'SeamGoalFile'):add '  '
          add_chunk_label(cr, m, ch, math.max(6, stop - cr.w))
        else
          add_chunk_label(cr, m, ch, math.max(12, stop - cr.w))
          -- its group's title, dim, on the group's first row
          local room = stop - cr.w - 2
          if title and room >= 12 then
            cr:add('  '):add(trunc(title, room), 'SeamLabel')
          end
        end
        add_stats(cr, w, ca, cd, open)
        out[#out + 1] = cr
        rows[#out] = chunk_item(en)
      end

      if folded then
        -- its paths hidden
      elseif flat then
        local last_group
        for _, grp in ipairs(sec.groups or {}) do
          if batch.is_prose_group(grp) then
            out[#out + 1] = row():add(cont .. '¶ ' .. trunc(grp.title or '', w - #cont - 3), 'SeamDim')
          end
        end
        local nodir = {}
        for _, en in ipairs(entries) do
          nodir[en.chunk.file] = nodir[en.chunk.file] or not chunk_row(en, cont, 'fit')
        end
        for _, en in ipairs(entries) do
          if en.group ~= last_group then
            last_group = en.group
            if en.group.title and en.group.title ~= '' then
              out[#out + 1] = row():add(cont .. trunc(en.group.title, w - #cont), 'SeamLabel')
            end
          end
          chunk_row(en, cont, nodir[en.chunk.file] and 'file' or 'dir')
        end
      else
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
            chunk_row(en, indent .. '  ', false, title)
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

-- RX: the three tabs at the head of the left column, on the tree and on the review alike:
-- the string for a winbar and its width.
---@param lit 'folder'|'changes'|'threads'
---@param compact? boolean
---@return string, integer
function M.tabs_bar(lit, compact)
  local b = st.batch
  local tour = b and b.tour
  local mc = batch.move_counts(tour and tour.threads or {})
  local s, w = ' ', 1
  -- no review chosen: the two tabs of one there, dim
  local off = tour and '%#SeamLabel#' or '%#SeamDim#'
  if compact then
    -- the tree with its counts' titles: no room for the names of the other two
    return ' %#SeamKey#1%#SeamTab# Tree %#SeamLabel# ' .. (tour and '%#SeamKey#' or '%#SeamDim#') .. '2 3%#SeamLabel#', 12
  end
  for i, name in ipairs { 'Tree', 'Changes', 'Threads' } do
    local on = (i == 1 and lit == 'folder') or name:lower() == lit
    local key = (i == 1 or tour) and '%#SeamKey#' or '%#SeamDim#'
    s = s .. key .. i .. (on and '%#SeamTab#' or (i == 1 and '%#SeamLabel#' or off)) .. ' ' .. name .. ' %#SeamLabel#' .. (i < 3 and ' ' or '')
    w = w + 1 + #name + 2 + (i < 3 and 1 or 0)
  end
  -- the tree keeps its own width: the threads' counts are in the head over it
  if lit ~= 'folder' then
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
local function build_left_threads()
  local b = st.batch
  local tour = b.tour
  local out, rows = {}, {}
  local w = LEFT_W - 2
  local flt = b.thread_filter or 'all'

  local groups = {
    { key = 'you', title = 'Your turn', hl = 'SeamUnread', list = {} },
    { key = 'waiting', title = 'Waiting on agent', hl = 'SeamRange', list = {} },
    { key = 'accepted', title = 'Accepted', hl = 'SeamSignAdd', list = {} },
  }
  local by_key = { you = groups[1].list, waiting = groups[2].list, accepted = groups[3].list }

  for _, th in ipairs(tour.threads or {}) do
    local mv = batch.whose_move(th)
    local keep = flt == 'all' or (flt == 'open' and mv ~= 'accepted') or flt == mv
    if keep then
      by_key[mv][#by_key[mv] + 1] = th
    end
  end

  out[#out + 1] = row()
  rows[#out] = nil

  if flt ~= 'all' then
    local fr = row():add(' filter: ', 'SeamLabel'):add(FILTER_LABELS[flt] or flt, 'SeamTitle'):add('  (f cycle)', 'SeamDim')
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
        local glyph, ghl = batch.move_badge(th)
        local lbl = th.label or 'note'
        local lbl_hl = batch.LABEL_HL[lbl] or 'SeamRange'
        local item = { kind = 'thread_item', thread = th, id = th.id, key = 'th:' .. th.id }

        local title = batch.thread_title(th)
        add_wrapped_left(out, rows, item, ' ' .. glyph, ghl, title, grp.key == 'accepted' and 'SeamText' or 'SeamBold', '   ', w - 2)

        local meta_r = row()
        meta_r:add '   '
        meta_r:add('[' .. lbl .. ']', lbl_hl)
        meta_r:add(' ' .. batch.comment_loc(th, false), 'SeamPath')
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
local function build_left_section()
  local b = st.batch
  local tour = b.tour
  local sec = cur_section()
  local out, rows = {}, {}
  local w = LEFT_W - 2
  if not sec then
    return out, rows
  end

  out[#out + 1] = row()
  rows[#out] = nil

  local sec_open = batch.open_count(batch.section_comments(tour, sec))
  local sec_item = { kind = 'sec_head', sec = sec, key = 'sechead:' .. sec.id }
  add_wrapped_left(out, rows, sec_item, ' § ', 'SeamTitle', sec.title, 'SeamBold', '   ', w - 4, function(r)
    if sec_open > 0 then
      r:add('  ●' .. sec_open, 'SeamUnread')
    end
  end)

  out[#out + 1] = row()
  rows[#out] = nil

  local code_gi = 0
  for gi, grp in ipairs(sec.groups or {}) do
    if batch.is_prose_group(grp) then
      local gitem = { kind = 'group', gi = gi, group = grp, sec = sec, key = 'grp:' .. grp.id }
      add_wrapped_left(out, rows, gitem, ' ¶ ', 'SeamTitle', grp.title, 'SeamBold', '   ', w - 2)
      out[#out + 1] = row():add('   prose', 'SeamPath')
      rows[#out] = gitem
      out[#out + 1] = row()
      rows[#out] = nil
    else
      code_gi = code_gi + 1
      local gitem = { kind = 'group', gi = gi, code_gi = code_gi, group = grp, sec = sec, key = 'grp:' .. grp.id }
      local prefix = (' ▸ %d. '):format(code_gi)
      add_wrapped_left(out, rows, gitem, prefix, 'SeamTitle', grp.title, 'SeamBold', '      ', w - 2)

      for ci, chunk in ipairs(grp.chunks) do
        local ca, cd = batch.chunk_stats(st.root, tour, chunk)
        local by_line = batch.comments_for_file(tour, chunk.file, chunk.lines)
        local copen = 0
        for _, list in pairs(by_line) do
          copen = copen + batch.open_count(list)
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
        local lbl = chunk.label or basename(chunk.file)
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
        out[#out + 1] = row():add('        ' .. basename(chunk.file) .. range_str, 'SeamPath')
        rows[#out] = citem
      end

      out[#out + 1] = row()
      rows[#out] = nil
    end
  end

  return out, rows
end

local function find_row(rows, total, pred)
  for i = 1, total do
    if rows[i] and pred(rows[i], i) then
      return i
    end
  end
  for i = 1, total do
    if rows[i] then
      return i
    end
  end
  return 1
end

local function update_pane(keep_view)
  local b = st.batch
  if not (b and valid()) then
    return
  end
  -- rx-split-tree: the tree under the list follows the list's cursor
  local bt = require 'seam.batch_tree'
  bt.sync()
  if bt.focused() then
    bt.pane(true)
    return
  end
  local item = cur_item()
  if not item then
    if b.level == 'home' then
      draw_top_head()
      draw_pane_home(nil, keep_view)
    elseif b.level == 'overview' and b.tab == 'threads' then
      draw_top_head()
      draw_pane_thread(nil, keep_view)
    end
    return
  end
  local key = table.concat({
    b.level,
    b.tab or 'changes',
    b.thread_filter or 'all',
    item.key,
    b.pane_mode,
    b.explain_mode,
    tostring(b.whole_file),
    tostring(b.fold_level or 0),
    tostring(b.notes_folded or false),
    tostring(b.rev or 0),
    tostring(in_pane()),
  }, '|')
  if b.shown_key == key then
    return
  end
  b.shown_key = key

  if b.level == 'home' then
    b.home_idx = item.ri
    draw_top_head()
    draw_pane_home(item.entry, keep_view)
  elseif b.level == 'overview' and b.tab == 'threads' then
    b.thread_id = item.id
    draw_top_head()
    draw_pane_thread(item.thread, keep_view)
  elseif b.level == 'overview' then
    b.sec_idx = item.si
    b.goal_key = item.key
    draw_top_head()
    if item.kind == 'chunk' then
      -- RX: a chunk row of the Changes tab shows the chunk alone, as the section's list does
      draw_pane_section(item, keep_view)
    else
      b.pane_filter = item.kind == 'gfile' and item.file or nil
      draw_pane_overview(item.sec, keep_view)
      b.pane_filter = nil
    end
  else
    b.sec_cursors[b.sec_idx] = api.nvim_win_get_cursor(st.bwin.left)[1]
    draw_top_head()
    draw_pane_section(item, keep_view)
  end
  vim.cmd 'redrawstatus'
end

local function move_step(dir)
  local b = st.batch
  if not (b and valid()) then
    return
  end
  local cur = api.nvim_win_get_cursor(st.bwin.left)[1]
  local n = api.nvim_buf_line_count(st.bbuf.left)
  local cur_key = b.rows[cur] and b.rows[cur].key or nil
  local i = cur + dir
  while i >= 1 and i <= n do
    local it = b.rows[i]
    if it and it.key ~= cur_key then
      while i > 1 and b.rows[i - 1] and b.rows[i - 1].key == it.key do
        i = i - 1
      end
      api.nvim_win_set_cursor(st.bwin.left, { i, 0 })
      update_pane(false)
      return
    end
    i = i + dir
  end
end

local function jump_left(dir, want)
  local b = st.batch
  if not (b and valid()) then
    return
  end
  local cur = api.nvim_win_get_cursor(st.bwin.left)[1]
  local n = api.nvim_buf_line_count(st.bbuf.left)
  local cur_key = b.rows[cur] and b.rows[cur].key or nil
  local i = cur + dir
  while i >= 1 and i <= n do
    local it = b.rows[i]
    if it and it.key ~= cur_key and want(it) then
      while i > 1 and b.rows[i - 1] and b.rows[i - 1].key == it.key do
        i = i - 1
      end
      api.nvim_win_set_cursor(st.bwin.left, { i, 0 })
      update_pane(false)
      return
    end
    i = i + dir
  end
end

local function jump_pane(dir, pred)
  if not valid() then
    return false
  end
  local buf = st.bbuf.pane
  local n = api.nvim_buf_line_count(buf)
  local cur = api.nvim_win_get_cursor(st.bwin.pane)[1]
  local cur_m = draw.meta(buf, cur)
  local i = cur + dir
  while i >= 1 and i <= n do
    local m = draw.meta(buf, i)
    if pred(m, cur_m) then
      if m.kind == 'thread' and m.comment_id and not m.thread_page then
        while i > 1 and draw.meta(buf, i - 1).comment_id == m.comment_id do
          i = i - 1
        end
        if i == cur and dir < 0 then
          i = i - 1
          goto continue
        end
      end
      api.nvim_win_set_cursor(st.bwin.pane, { i, 0 })
      api.nvim_win_call(st.bwin.pane, function()
        vim.cmd 'normal! zz'
      end)
      S().paint()
      return true
    end
    ::continue::
    i = i + dir
  end
  return false
end

---------------------------------------------------------------- layout & redraw

local function layout()
  local want_mode = (st.batch and (st.batch.level == 'thread' or st.batch.level == 'prose')) and 'full' or 'split'
  if st.screen == 'batch' and valid() and st.bwin.mode == want_mode then
    return
  end
  local s = S()
  st.screen, st.bwin = 'batch', nil
  local head = s.reset_tab()
  api.nvim_win_set_buf(head, st.bbuf.head)
  if want_mode == 'full' then
    local phead = s.split(st.bbuf.phead, head, 'below')
    local pane = s.split(st.bbuf.pane, phead, 'below', true)
    for _, w in ipairs { head, phead } do
      s.winopts(w)
    end
    s.winopts(pane, true)
    s.wrap(pane)
    vim.wo[phead].winfixwidth = false
    vim.wo[pane].winfixwidth = false
    vim.wo[head].winfixheight = true
    vim.wo[phead].winfixheight = true
    for _, w in ipairs { head, phead, pane } do
      vim.wo[w].fillchars = vim.wo[w].fillchars:gsub('horizdown:│', 'horizdown:─')
    end
    vim.wo[head].fillchars = vim.wo[head].fillchars:gsub('horiz: ', 'horiz:─')
    api.nvim_win_set_height(head, 1)
    api.nvim_win_set_height(phead, 3)
    st.bwin = { mode = 'full', head = head, phead = phead, pane = pane }
    api.nvim_set_current_win(pane)
    return
  end
  local left = s.split(st.bbuf.left, head, 'below', true)
  local phead = s.split(st.bbuf.phead, left, 'right')
  local pane = s.split(st.bbuf.pane, phead, 'below')
  for _, w in ipairs { head, phead, pane } do
    s.winopts(w)
  end
  s.winopts(left, true)
  s.wrap(pane)
  vim.wo[phead].winfixwidth = false
  vim.wo[pane].winfixwidth = false
  vim.wo[head].winfixheight = true
  vim.wo[phead].winfixheight = true
  for _, w in ipairs { head, left, phead, pane } do
    vim.wo[w].fillchars = vim.wo[w].fillchars:gsub('horizdown:│', 'horizdown:─')
  end
  vim.wo[head].fillchars = vim.wo[head].fillchars:gsub('horiz: ', 'horiz:─')
  vim.wo[left].winhighlight = vim.wo[left].winhighlight .. ',WinBar:SeamLabel,WinBarNC:SeamLabel'
  api.nvim_win_set_width(left, LEFT_W)
  api.nvim_win_set_height(head, 1)
  api.nvim_win_set_height(phead, 3)
  st.bwin = { mode = 'split', head = head, left = left, phead = phead, pane = pane }
  api.nvim_set_current_win(left)
end

local function left_tab_winbar()
  local b = st.batch
  local mc = batch.move_counts(b.tour and b.tour.threads or {})
  local badge = ''
  if mc.you > 0 then
    badge = badge .. ' %#SeamUnread#●' .. mc.you
  end
  if mc.waiting > 0 then
    badge = badge .. ' %#SeamRange#◐ ' .. mc.waiting
  end
  if b.tab == 'threads' then
    return ' %#SeamLabel# Changes   %#SeamTab# Threads %#SeamLabel#' .. badge .. '%#SeamLabel#   (H/L · n new)'
  end
  return ' %#SeamTab# Changes %#SeamLabel#   Threads' .. badge .. '%#SeamLabel#   (H/L · K home)'
end

function M.redraw(force_pane, keep_pane_view)
  local b = st.batch
  if not b then
    return
  end
  local want_mode = (b.level == 'thread' or b.level == 'prose') and 'full' or 'split'
  if not valid() or st.bwin.mode ~= want_mode then
    layout()
  end
  if not valid() then
    return
  end
  if b.level == 'thread' then
    local th = b.thread_id and batch.comment_by_id(b.tour, b.thread_id) or nil
    if not th then
      local list = filtered_threads()
      th = list[1]
      b.thread_id = th and th.id or nil
    end
    draw_top_head()
    draw_pane_thread(th, keep_pane_view)
    vim.cmd 'redrawstatus'
    return
  end
  if b.level == 'prose' then
    local sec = cur_section()
    draw_top_head()
    if b.prose_group then
      local pw = api.nvim_win_get_width(st.bwin.pane)
      local saved_view = keep_pane_view and api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview) or nil
      local h = row():add(' ¶ ', 'SeamTitle'):add(b.prose_group.title, 'SeamBold')
      local t = row():add(' '):add(' Prose ', 'SeamTab'):add('   j / k scroll   K / <Esc> back', 'SeamLabel')
      draw.put(st.bbuf.phead, { h, row(), t })
      local out = { row() }
      batch.add_markdown(out, b.prose_group.body or '', pw, '  ')
      draw.put(st.bbuf.pane, out)
      vim.wo[st.bwin.pane].wrap = true
      restore_pane_view(saved_view)
      S().paint()
    else
      draw_pane_overview(sec, keep_pane_view)
    end
    if not keep_pane_view then
      for i = 1, api.nvim_buf_line_count(st.bbuf.pane) do
        if vim.trim(api.nvim_buf_get_lines(st.bbuf.pane, i - 1, i, false)[1] or '') ~= '' then
          api.nvim_win_set_cursor(st.bwin.pane, { i, 0 })
          break
        end
      end
    end
    vim.cmd 'redrawstatus'
    return
  end
  require('seam.batch_tree').ensure()
  local out, rows
  if b.level == 'home' then
    vim.wo[st.bwin.left].winbar = ' %#SeamBold#Reviews%#SeamLabel#   (J/<CR> open · s close · R reload)'
    out, rows = build_left_home()
  elseif b.level == 'overview' and b.tab == 'threads' then
    vim.wo[st.bwin.left].winbar = M.tabs_bar 'threads' .. '  n new'
    out, rows = build_left_threads()
  elseif b.level == 'overview' then
    vim.wo[st.bwin.left].winbar = (M.tabs_bar 'changes')
    if goal_view() == 'list' then
      out, rows = build_left_changes()
      out[1] = goal_keys_row()
    else
      out, rows = build_left_goals()
    end
  else
    vim.wo[st.bwin.left].winbar = ' %#SeamBold#Groups & Chunks%#SeamLabel#   (K changes · J code)'
    out, rows = build_left_section()
  end
  b.rows = rows
  st.drawing = true
  draw.put(st.bbuf.left, out)
  local target_line
  if b.level == 'home' then
    target_line = find_row(rows, #out, function(it)
      return it.ri == (b.home_idx or 1)
    end)
  elseif b.level == 'overview' and b.tab == 'threads' then
    target_line = find_row(rows, #out, function(it)
      return it.id == b.thread_id
    end)
  elseif b.level == 'overview' then
    for i = 1, #out do
      if b.goal_key and rows[i] and rows[i].key == b.goal_key then
        target_line = i
        break
      end
    end
    target_line = target_line or find_row(rows, #out, function(it)
      return it.si == b.sec_idx
    end)
  else
    local saved = b.sec_cursors[b.sec_idx]
    local want = b.want_key
    b.want_key = nil
    local at_want = want and find_row(rows, #out, function(it)
      return it.key == want
    end)
    if at_want and rows[at_want] and rows[at_want].key == want then
      target_line = at_want
    elseif saved and saved <= #out and rows[saved] then
      target_line = saved
    else
      target_line = find_row(rows, #out, function(it)
        return it.kind == 'group'
      end)
    end
  end
  api.nvim_win_set_cursor(st.bwin.left, { target_line, 0 })
  st.drawing = false
  if force_pane then
    b.shown_key = nil
  end
  update_pane(keep_pane_view)
end

---------------------------------------------------------------- inline threads: new, reply, edit, delete, label, fold

local function refresh_active_screen()
  st.reviews_cache = nil
  if st.batch then
    st.batch.rev = (st.batch.rev or 0) + 1
  end
  if st.screen == 'batch' and valid() then
    M.redraw(true, true)
  elseif st.screen == 'code' then
    require('seam.screen_code').redraw()
  elseif st.screen == 'tree' then
    require('seam.screen_tree').redraw(true)
    require('seam.pane').redraw()
  end
end

local function comment_last_row(buf, comment_id, hint_row)
  local n = api.nvim_buf_line_count(buf)
  local found = nil
  local start_scan = math.max(1, (hint_row or 1) - 40)
  local end_scan = math.min(n, (hint_row or n) + 80)
  for i = start_scan, end_scan do
    local m = draw.meta(buf, i)
    if m.comment_id == comment_id and m.msg_idx then
      found = i
    end
  end
  if found then
    return found
  end
  for i = 1, n do
    local m = draw.meta(buf, i)
    if m.comment_id == comment_id and (m.msg_idx or not m.thread_page) then
      found = i
    end
  end
  return found
end

local function message_buf_rows(buf, comment_id, msg_idx)
  local n = api.nvim_buf_line_count(buf)
  local s, e = nil, nil
  for i = 1, n do
    local m = draw.meta(buf, i)
    if m.comment_id == comment_id and m.msg_idx == msg_idx and (not m.thread_page or m.msg_body) then
      s = s or i
      e = i
    elseif s then
      break
    end
  end
  return s, e
end

-- Resolve thread + anchor at cursor in any seam code/pane buffer (`win`, `buf`).
function M.target_at(win, buf, fallback_file)
  local b = st.batch
  if not (b and b.tour) then
    return nil, nil, 1
  end
  local cur = api.nvim_win_get_cursor(win)[1]
  local meta = draw.meta(buf, cur)
  local sec = cur_section()

  -- On Threads tab or full-screen Thread view: code lines inside an attached chunk anchor a NEW thread
  -- to that code line, while the active thread itself is returned as `th` for `r`/`a`/`t`!
  if is_thread_view() and buf == st.bbuf.pane then
    local active_th = b.thread_id and batch.comment_by_id(b.tour, b.thread_id) or nil
    if meta.kind == 'code' and meta.at and meta.at.path and meta.lnum then
      local snip = snippet_at(meta.at.path, meta.lnum)
      return active_th, {
        file = meta.at.path,
        lines = { meta.lnum, meta.lnum },
        from = snip,
        to = snip,
      }, cur
    end
    if active_th then
      return active_th,
        active_th.file and {
          file = active_th.file,
          lines = active_th.lines,
          from = active_th.from,
          to = active_th.to,
          section = active_th.section,
          group = active_th.group,
        } or nil,
        cur
    end
  end

  if meta.kind == 'thread' and meta.comment_id then
    local c = batch.comment_by_id(b.tour, meta.comment_id)
    if c then
      return c,
        c.file and {
          file = c.file,
          lines = c.lines,
          from = c.from,
          to = c.to,
          section = c.section,
          group = c.group,
        } or nil,
        cur
    end
  end

  local path = (meta.at and meta.at.path) or fallback_file
  local line = meta.lnum or (meta.at and meta.at.line)
  if path and line then
    local existing = batch.comments_at_line(b.tour, path, line)
    local open_c
    for _, c in ipairs(existing) do
      if (c.status or 'open') == 'open' then
        open_c = c
        break
      end
    end
    local snip = snippet_at(path, line)
    return open_c or existing[1],
      {
        file = path,
        lines = { line, line },
        from = snip,
        to = snip,
        section = meta.sec_id or (sec and sec.id or nil),
        group = meta.group_id,
      },
      cur
  end

  for l = cur, 1, -1 do
    local m = draw.meta(buf, l)
    if m.kind == 'chunk_head' and m.at and m.at.path then
      local p, ln = m.at.path, m.at.line or 1
      local snip = snippet_at(p, ln)
      return nil,
        {
          file = p,
          lines = { ln, ln },
          from = snip,
          to = snip,
          section = m.sec_id or (sec and sec.id or nil),
          group = m.group_id,
        },
        cur
    end
  end
  return nil, nil, cur
end

--- Open the in-place inline composer to start a new thread (with `<C-l>` label picker) or reply to an existing one.
function M.compose_inline(win, buf, opts)
  opts = opts or {}
  local b = st.batch
  if not (b and b.tour) then
    return
  end
  local existing = (not opts.force_new) and opts.comment or nil
  local anchor = opts.anchor
  local general = opts.general == true
  if not existing and not general and not (anchor and anchor.file) then
    vim.notify('seam: move cursor onto a code line (l) to start an anchored thread, or press n in Threads', vim.log.levels.INFO)
    return
  end

  local cur = opts.anchor_row or api.nvim_win_get_cursor(win)[1]
  local indent = opts.indent or (buf == st.bbuf.pane and '       ' or '      ')

  if existing then
    local on_thread_page = is_thread_view() and buf == st.bbuf.pane
    local cstate = batch.comment_state(existing, M.fold_opts())
    if cstate ~= 'expanded' and not on_thread_page then
      b.folded = b.folded or {}
      b.folded[existing.id] = false
      refresh_active_screen()
    end
    local last_row = comment_last_row(buf, existing.id, cur) or cur
    local use_indent = on_thread_page and '  ' or indent
    local label = ('reply #%d (%s)'):format(existing.id, batch.comment_loc(existing, false))
    compose.open {
      win = win,
      buf = buf,
      anchor_row = last_row,
      indent = use_indent,
      header_prefix = on_thread_page and '▎ ' or '   │ ',
      label = label,
      hint = 'send',
      on_save = function(body)
        batch.reply_comment(b.tour, existing.id, body)
        vim.notify('seam: replied to #' .. existing.id .. ' (waiting on agent)', vim.log.levels.INFO)
        refresh_active_screen()
      end,
    }
    return
  end

  if general then
    compose.open {
      win = win,
      buf = buf,
      anchor_row = 1,
      indent = '  ',
      header_prefix = '▎ ',
      labels = batch.LABELS,
      label_kind = 'question',
      label = 'new general thread',
      hint = 'send',
      on_save = function(body, label_kind)
        local th = batch.add_comment(b.tour, {}, body, { label = label_kind or 'question' })
        b.level = 'overview'
        b.tab = 'threads'
        b.thread_id = th.id
        vim.notify(('seam: started [%s] thread #%d'):format(th.label, th.id), vim.log.levels.INFO)
        refresh_active_screen()
      end,
    }
    return
  end

  local s = anchor.lines and anchor.lines[1] or 1
  local e = anchor.lines and (anchor.lines[2] or s) or s
  local loc = basename(anchor.file) .. (e > s and (':' .. s .. '-' .. e) or (':' .. s))
  local compose_lbl = loc
  if st.screen ~= 'batch' and b.tour and b.tour.title then
    compose_lbl = loc .. '  ·  ' .. trunc(b.tour.title, 28)
  end
  compose.open {
    win = win,
    buf = buf,
    anchor_row = cur,
    highlight_rows = opts.highlight_rows or { cur, cur },
    indent = indent,
    header_prefix = '╰─ ● ',
    labels = batch.LABELS,
    label_kind = 'note',
    label = compose_lbl,
    hint = 'send',
    on_save = function(body, label_kind)
      local th = batch.add_comment(b.tour, anchor, body, { label = label_kind or 'note' })
      if (b.fold_level or 0) >= 2 then
        b.folded = b.folded or {}
        b.folded[th.id] = false
      end
      vim.notify(('seam: started [%s] thread #%d on %s'):format(th.label, th.id, loc), vim.log.levels.INFO)
      refresh_active_screen()
    end,
  }
end

--- Visual-mode `c`: start a new range-anchored thread across selected code lines in `win` / `buf`.
function M.visual_compose(win, buf, fallback_file)
  local v1 = vim.fn.line 'v'
  local v2 = vim.fn.line '.'
  local r_start, r_end = math.min(v1, v2), math.max(v1, v2)
  api.nvim_feedkeys(api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)

  local file, min_l, max_l, buf_from, buf_to, sec_id, group_id
  for l = r_start, r_end do
    local m = draw.meta(buf, l)
    if m.kind == 'code' and m.lnum then
      local p = (m.at and m.at.path) or fallback_file
      if p and (not file or file == p) then
        file = p
        min_l = min_l and math.min(min_l, m.lnum) or m.lnum
        max_l = max_l and math.max(max_l, m.lnum) or m.lnum
        buf_from = buf_from or l
        buf_to = l
        sec_id = sec_id or m.sec_id
        group_id = group_id or m.group_id
      end
    end
  end

  if not (file and min_l and max_l) then
    vim.notify('seam: select one or more code lines to anchor a range thread', vim.log.levels.INFO)
    return
  end

  local sec = cur_section()
  local anchor = {
    file = file,
    lines = { min_l, max_l },
    from = snippet_at(file, min_l),
    to = snippet_at(file, max_l),
    section = sec_id or (sec and sec.id or nil),
    group = group_id,
  }
  M.compose_inline(win, buf, {
    force_new = true,
    anchor = anchor,
    anchor_row = buf_to,
    highlight_rows = { buf_from, buf_to },
  })
end

local function own_message_at(win, buf)
  local b = st.batch
  if not (b and b.tour) then
    return nil, nil, 'no review loaded'
  end
  local cur = api.nvim_win_get_cursor(win)[1]
  local m = draw.meta(buf, cur)
  local cid = m.comment_id
  if not cid and is_thread_view() and buf == st.bbuf.pane then
    cid = b.thread_id
  end
  if not cid then
    return nil, nil, 'move cursor onto a thread message'
  end
  local c = batch.comment_by_id(b.tour, cid)
  if not c then
    return nil, nil, 'thread not found'
  end
  if m.msg_idx then
    local msg = c.messages and c.messages[m.msg_idx]
    if not msg then
      return nil, nil, 'message not found'
    end
    if (msg.author or 'you') ~= 'you' then
      return nil, nil, 'only your own messages can be edited or deleted'
    end
    return c, m.msg_idx, nil
  end
  for i = #(c.messages or {}), 1, -1 do
    if (c.messages[i].author or 'you') == 'you' then
      return c, i, nil
    end
  end
  return nil, nil, 'only your own messages can be edited or deleted'
end

--- Inline edit (`e`) over your own message in `win` / `buf`.
function M.edit_at(win, buf)
  local c, mi, err = own_message_at(win, buf)
  if not c then
    vim.notify('seam: ' .. (err or 'cannot edit here'), vim.log.levels.INFO)
    return
  end
  local b = st.batch
  if batch.comment_state(c, M.fold_opts()) ~= 'expanded' and not (is_thread_view() and buf == st.bbuf.pane) then
    b.folded = b.folded or {}
    b.folded[c.id] = false
    refresh_active_screen()
  end
  local sr, er = message_buf_rows(buf, c.id, mi)
  if not sr then
    vim.notify('seam: could not locate message rows to edit', vim.log.levels.WARN)
    return
  end
  local meta = draw.meta(buf, sr)
  local indent = meta.thread_page and '  ' or (buf == st.bbuf.pane and '       ' or '      ')
  compose.open {
    win = win,
    buf = buf,
    anchor_row = er,
    edit_rows = { sr, er },
    indent = indent,
    col_offset = meta.msg_col,
    text = c.messages[mi].text or '',
    hint = 'save',
    on_save = function(body)
      batch.edit_message(b.tour, c.id, mi, body)
      vim.notify('seam: updated message in #' .. c.id, vim.log.levels.INFO)
      refresh_active_screen()
    end,
  }
end

--- Delete (`d`) your own message in `win` / `buf` (saves deleted text in unnamed register `"`).
function M.delete_at(win, buf)
  local c, mi, err = own_message_at(win, buf)
  if not c then
    vim.notify('seam: ' .. (err or 'cannot delete here'), vim.log.levels.INFO)
    return
  end
  local deleted, removed = batch.delete_message(st.batch.tour, c.id, mi)
  if deleted then
    vim.fn.setreg('"', deleted)
    if removed then
      vim.notify('seam: deleted thread #' .. c.id .. ' (saved in unnamed register)', vim.log.levels.INFO)
    else
      vim.notify('seam: deleted message in #' .. c.id .. ' (saved in unnamed register)', vim.log.levels.INFO)
    end
    refresh_active_screen()
  end
end

--- Open a compact floating label picker with single-key shortcuts (`b/f/d/q/e/s/n`) and `j/k` + `<CR>`.
function M.pick_label(thread_id)
  local b = st.batch
  local th = b and b.tour and thread_id and batch.comment_by_id(b.tour, thread_id) or nil
  if not th then
    return
  end
  local back_win = api.nvim_get_current_win()
  local cur_lbl = th.label or 'note'
  local meta_list = batch.LABEL_META
  local rows = {}
  local cur_idx = 1
  for i, item in ipairs(meta_list) do
    local active = item.name == cur_lbl
    if active then
      cur_idx = i
    end
    local r = row()
    r:add(active and ' ● ' or '   ', active and 'SeamTitle' or 'SeamLabel')
    r:add(item.key, 'SeamKey')
    r:add '  '
    r:add('[' .. item.name .. ']', item.hl)
    r:to(22)
    r:add(item.desc, 'SeamLabel')
    rows[#rows + 1] = r
  end

  local pbuf = draw.scratch 'label-picker'
  draw.put(pbuf, rows)
  local width = 48
  local height = #rows
  local win = api.nvim_open_win(pbuf, true, {
    relative = 'cursor',
    row = 1,
    col = 0,
    width = width,
    height = height,
    style = 'minimal',
    border = 'rounded',
    title = (' Label #%d '):format(thread_id),
    title_pos = 'left',
    footer = ' j/k · <CR> · <Esc> ',
    footer_pos = 'right',
    zindex = 70,
  })
  vim.wo[win].cursorline = true
  vim.wo[win].winhighlight = 'NormalFloat:SeamCompose,FloatBorder:SeamSep'
  api.nvim_win_set_cursor(win, { cur_idx, 0 })

  local done = false
  local function close()
    if done then
      return
    end
    done = true
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
    if api.nvim_buf_is_valid(pbuf) then
      pcall(api.nvim_buf_delete, pbuf, { force = true })
    end
    if api.nvim_win_is_valid(back_win) then
      api.nvim_set_current_win(back_win)
    end
  end

  local function choose(name)
    close()
    local lbl = batch.set_label(b.tour, thread_id, name)
    if lbl then
      vim.notify(('seam: thread #%d label -> [%s]'):format(thread_id, lbl), vim.log.levels.INFO)
      refresh_active_screen()
    end
  end

  local ko = { buffer = pbuf, nowait = true, silent = true }
  vim.keymap.set('n', '<Esc>', close, ko)
  vim.keymap.set('n', '<CR>', function()
    local i = api.nvim_win_get_cursor(win)[1]
    if meta_list[i] then
      choose(meta_list[i].name)
    end
  end, ko)
  for _, item in ipairs(meta_list) do
    vim.keymap.set('n', item.key, function()
      choose(item.name)
    end, ko)
  end
  api.nvim_create_autocmd('WinLeave', {
    buffer = pbuf,
    once = true,
    callback = close,
  })
end

--- Cycle label on `thread_id` and refresh.
function M.cycle_label(thread_id)
  local b = st.batch
  if not (b and b.tour and thread_id) then
    return
  end
  local lbl = batch.cycle_label(b.tour, thread_id)
  if lbl then
    vim.notify(('seam: thread #%d label -> [%s]'):format(thread_id, lbl), vim.log.levels.INFO)
    refresh_active_screen()
  end
end

--- Toggle accept (resolved) / reopen on `thread_id` and refresh whichever screen is active.
function M.resolve_thread(thread_id)
  local b = st.batch
  if not (b and b.tour and thread_id) then
    return
  end
  local status = batch.toggle_resolve(b.tour, thread_id)
  if status then
    vim.notify(('seam: thread #%d %s'):format(thread_id, status == 'resolved' and 'accepted' or 'reopened'), vim.log.levels.INFO)
    refresh_active_screen()
  end
end

--- Fold or unfold the chunk, thread, or inline AI note under cursor (`want_folded`: true=close, false=open, nil=toggle).
function M.set_fold_at(win, buf, want_folded, fallback_file)
  local b = st.batch
  if not (b and b.tour) then
    return false
  end
  local cur = api.nvim_win_get_cursor(win)[1]
  local m = draw.meta(buf, cur)
  if m.chunk_key and (m.kind == 'msg_chunk_fold' or m.kind == 'chunk_head' or m.thread_page) then
    b.chunk_folds = b.chunk_folds or {}
    local cur_folded = is_chunk_folded(m.chunk_key, m.default_folded)
    local nxt
    if want_folded == nil then
      nxt = not cur_folded
    else
      nxt = want_folded
    end
    if nxt == cur_folded then
      return true
    end
    b.chunk_folds[m.chunk_key] = nxt
    refresh_active_screen()
    return true
  end
  if m.kind == 'annotation' or m.kind == 'review_prose' then
    if want_folded == nil or want_folded ~= (b.notes_folded or false) then
      M.toggle_notes_fold()
    end
    return true
  end
  if m.thread_page then
    return false
  end
  local c = nil
  if m.kind == 'thread' and m.comment_id then
    c = batch.comment_by_id(b.tour, m.comment_id)
  elseif m.kind == 'code' and m.lnum then
    local p = (m.at and m.at.path) or fallback_file
    if p then
      local list = batch.comments_at_line(b.tour, p, m.lnum)
      c = list[1]
      if not c and b.notes_folded and #batch.notes_for_file(b.tour, p, { m.lnum, m.lnum }) > 0 then
        if want_folded == nil or want_folded == false then
          M.toggle_notes_fold()
        end
        return true
      end
    end
  end
  if not c then
    return false
  end
  b.folded = b.folded or {}
  local cur_state = batch.comment_state(c, M.fold_opts())
  if want_folded == nil then
    b.folded[c.id] = cur_state == 'expanded'
  else
    b.folded[c.id] = want_folded
  end
  refresh_active_screen()
  return true
end

--- Toggle fold on the thread, message chunk, or inline AI note under cursor in `win` / `buf`.
function M.toggle_fold_at(win, buf, fallback_file)
  return M.set_fold_at(win, buf, nil, fallback_file)
end

--- Expand or collapse all chunks in the current thread OR current Changes section.
function M.fold_all_chunks(folded, also_notes)
  local b = st.batch
  if not (b and b.tour) then
    return false
  end
  b.chunk_folds = b.chunk_folds or {}
  if is_thread_view() then
    local th = b.thread_id and batch.comment_by_id(b.tour, b.thread_id) or nil
    local keys = thread_chunk_keys(th)
    for _, tk in ipairs(keys) do
      b.chunk_folds[tk.key] = folded
    end
    if also_notes and not folded then
      b.notes_folded = false
    end
    refresh_active_screen()
    return true
  end
  local sec = cur_section()
  if not sec then
    return false
  end
  local n = 0
  for _, entry in ipairs(batch.section_chunks(sec)) do
    b.chunk_folds[sec_chunk_key(sec, entry.group, entry.ci)] = folded
    n = n + 1
  end
  if also_notes and not folded then
    b.notes_folded = false
  end
  refresh_active_screen()
  return true
end

--- Toggle fold all / expand all chunks in the current thread or Changes section (`<S-Tab>`).
--- If any chunk is collapsed, expands all; otherwise collapses all.
function M.toggle_all_chunks()
  local b = st.batch
  if not (b and b.tour) or b.level == 'home' then
    return false
  end
  if is_thread_view() then
    local th = b.thread_id and batch.comment_by_id(b.tour, b.thread_id) or nil
    local keys = thread_chunk_keys(th)
    if #keys == 0 then
      return false
    end
    local any_folded = false
    for _, tk in ipairs(keys) do
      if is_chunk_folded(tk.key, tk.default_folded) then
        any_folded = true
        break
      end
    end
    return M.fold_all_chunks(not any_folded, false)
  end
  local sec = cur_section()
  if not sec then
    return false
  end
  local chunks = batch.section_chunks(sec)
  if #chunks == 0 then
    return false
  end
  local any_folded = false
  for _, entry in ipairs(chunks) do
    if is_chunk_folded(sec_chunk_key(sec, entry.group, entry.ci), false) then
      any_folded = true
      break
    end
  end
  return M.fold_all_chunks(not any_folded, false)
end

function M.step_fold_level(delta)
  local b = st.batch
  if not b then
    return
  end
  if st.screen == 'batch' and is_thread_view() then
    M.fold_all_chunks(delta > 0, false)
    return
  end
  local cur = b.fold_level or 0
  local nxt = math.max(0, math.min(3, cur + delta))
  b.fold_level = nxt
  b.folded = {}
  vim.notify('seam: threads -> ' .. (batch.FOLD_LABELS[nxt] or tostring(nxt)), vim.log.levels.INFO)
  refresh_active_screen()
end

function M.set_fold_level(level)
  local b = st.batch
  if not b then
    return
  end
  if st.screen == 'batch' and is_thread_view() then
    M.fold_all_chunks(level > 0, level == 0)
    return
  end
  b.fold_level = math.max(0, math.min(3, level))
  b.folded = {}
  if level == 0 then
    b.notes_folded = false
    local sec = cur_section()
    if sec and b.chunk_folds then
      for _, entry in ipairs(batch.section_chunks(sec)) do
        b.chunk_folds[sec_chunk_key(sec, entry.group, entry.ci)] = false
      end
    end
  end
  vim.notify('seam: threads -> ' .. (batch.FOLD_LABELS[b.fold_level] or tostring(b.fold_level)), vim.log.levels.INFO)
  refresh_active_screen()
end

function M.toggle_notes_fold()
  local b = st.batch
  if not b then
    return
  end
  b.notes_folded = not b.notes_folded
  vim.notify('seam: inline notes ' .. (b.notes_folded and 'folded' or 'shown'), vim.log.levels.INFO)
  refresh_active_screen()
end

---------------------------------------------------------------- navigation & tabs

local function push_nav()
  local b = st.batch
  if not (b and b.tour) or b.level == 'home' then
    return
  end
  b.nav_stack = b.nav_stack or {}
  b.nav_stack[#b.nav_stack + 1] = {
    level = b.level,
    tab = b.tab,
    thread_id = b.thread_id,
    sec_idx = b.sec_idx,
    in_pane = in_pane(),
    pane_view = valid() and api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview) or nil,
    return_to = b.return_to,
    return_changes_view = b.return_changes_view,
    prose_return = b.prose_return,
    prose_group = b.prose_group,
  }
  if #b.nav_stack > 30 then
    table.remove(b.nav_stack, 1)
  end
end

local leave_pane

local function pop_nav()
  local b = st.batch
  if not (b and valid()) then
    return false
  end
  local stack = b.nav_stack
  if not (stack and #stack > 0) then
    if b.level == 'thread' and b.return_to then
      leave_pane()
      return true
    end
    vim.notify('seam: nowhere to go back to', vim.log.levels.INFO)
    return false
  end
  local prev = table.remove(stack)
  b.level = prev.level
  b.tab = prev.tab
  b.thread_id = prev.thread_id
  if prev.sec_idx then
    b.sec_idx = prev.sec_idx
  end
  b.return_to = prev.return_to
  b.return_changes_view = prev.return_changes_view
  b.prose_return = prev.prose_return
  b.prose_group = prev.prose_group
  b.shown_key = nil
  layout()
  M.redraw(true, false)
  if b.level == 'thread' or b.level == 'prose' or prev.in_pane then
    api.nvim_set_current_win(st.bwin.pane)
    if prev.pane_view then
      restore_pane_view(prev.pane_view)
      S().paint()
    end
  elseif st.bwin.left and api.nvim_win_is_valid(st.bwin.left) then
    api.nvim_set_current_win(st.bwin.left)
    if prev.pane_view then
      restore_pane_view(prev.pane_view)
      S().paint()
    end
  end
  vim.cmd 'redrawstatus'
  return true
end
M.go_back = pop_nav

local function set_tab(tab_name)
  local b = st.batch
  if not (b and b.tour) then
    return
  end
  if b.level == 'home' then
    return
  end
  b.level = 'overview'
  b.tab = tab_name
  b.shown_key = nil
  M.redraw(true, false)
  if valid() and st.bwin.left and api.nvim_win_is_valid(st.bwin.left) then
    api.nvim_set_current_win(st.bwin.left)
  end
end

local function cycle_thread_filter()
  local b = st.batch
  if not (b and b.level == 'overview' and b.tab == 'threads') then
    return
  end
  local idx = vim.fn.index(THREAD_FILTERS, b.thread_filter or 'all') + 1
  b.thread_filter = THREAD_FILTERS[(idx % #THREAD_FILTERS) + 1]
  vim.notify('seam: threads filter -> ' .. (FILTER_LABELS[b.thread_filter] or b.thread_filter), vim.log.levels.INFO)
  M.redraw(true, false)
end

local function enter_pane(jump_first_chunk)
  if not valid() then
    return
  end
  api.nvim_set_current_win(st.bwin.pane)
  local buf = st.bbuf.pane
  local cur = api.nvim_win_get_cursor(st.bwin.pane)[1]
  if cur == 1 then
    local moved = false
    if jump_first_chunk then
      for i = 1, api.nvim_buf_line_count(buf) do
        local m = draw.meta(buf, i)
        if m.kind == 'code' or m.kind == 'chunk_head' or m.kind == 'thread' then
          api.nvim_win_set_cursor(st.bwin.pane, { i, 0 })
          moved = true
          break
        end
      end
    end
    if not moved then
      for i = 1, api.nvim_buf_line_count(buf) do
        if vim.trim(api.nvim_buf_get_lines(buf, i - 1, i, false)[1] or '') ~= '' then
          api.nvim_win_set_cursor(st.bwin.pane, { i, 0 })
          break
        end
      end
    end
  end
  st.batch.shown_key = nil
  update_pane(true)
end

--- Open a thread full-screen from anywhere (Seam Code, Changes pane, or Threads tab).
--- `opts.return_to` (`'code'` | `'changes'` | nil) controls where `K` / `<Esc>` goes back to.
---@param thread_id integer
---@param opts? { return_to?: 'code'|'changes' }
function M.open_thread(thread_id, opts)
  opts = opts or {}
  M.init()
  local b = st.batch
  if not (b and b.tour) then
    return
  end
  if opts.return_to == 'changes' and valid() then
    push_nav()
    b.return_changes_view = api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview)
  else
    b.return_changes_view = nil
  end
  b.return_to = opts.return_to
  b.thread_id = thread_id
  b.level = 'thread'
  b.shown_key = nil
  layout()
  M.redraw(true, false)
end

leave_pane = function()
  local b = st.batch
  if not (b and valid()) then
    return
  end
  if b.level == 'prose' then
    local ret = b.prose_return or 'overview'
    b.prose_return = nil
    b.prose_group = nil
    b.level = ret
    b.tab = 'changes'
    b.shown_key = nil
    M.redraw(true, false)
    if valid() and st.bwin.left and api.nvim_win_is_valid(st.bwin.left) then
      api.nvim_set_current_win(st.bwin.left)
    end
    return
  end
  if b.level == 'thread' then
    local ret = b.return_to
    local saved_changes = b.return_changes_view
    b.return_to = nil
    b.return_changes_view = nil
    if ret == 'changes' and b.nav_stack and #b.nav_stack > 0 then
      local top_nav = b.nav_stack[#b.nav_stack]
      if top_nav.level == 'overview' and top_nav.tab == 'changes' then
        table.remove(b.nav_stack)
      end
    end
    if ret == 'code' then
      b.level = 'overview'
      b.tab = 'threads'
      require('seam.screen_code').resume()
      return
    end
    if ret == 'tree' then
      b.level = 'overview'
      b.tab = 'threads'
      S().show()
      local w = require('seam.pane').wins()
      if w and w.pane and api.nvim_win_is_valid(w.pane) then
        api.nvim_set_current_win(w.pane)
      end
      return
    end
    if ret == 'changes' then
      b.level = 'overview'
      b.tab = 'changes'
      b.shown_key = nil
      M.redraw(true, false)
      api.nvim_set_current_win(st.bwin.pane)
      if saved_changes then
        restore_pane_view(saved_changes)
        S().paint()
      end
      return
    end
    b.level = 'overview'
    b.tab = 'threads'
    b.shown_key = nil
    M.redraw(true, false)
    if valid() and st.bwin.left and api.nvim_win_is_valid(st.bwin.left) then
      api.nvim_set_current_win(st.bwin.left)
    end
    return
  end
  if st.bwin.left and api.nvim_win_is_valid(st.bwin.left) then
    api.nvim_set_current_win(st.bwin.left)
  end
  st.batch.shown_key = nil
  update_pane(true)
end

local function open_in_seam_code(path, line, end_line, label, stop)
  if not path then
    return
  end
  local b = st.batch
  if valid() then
    b.return_pane = in_pane()
    b.return_pane_view = api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview)
  end
  local m = index.model()
  local orow = resolve_place_row(m, path, line or 1, end_line, label)
  local sc = require 'seam.screen_code'
  if orow.kind == 'fn' then
    local node = m and m.graph and m.graph.nodes[orow.id]
    local target_line = nil
    if line and node then
      local ns, ne = node.line or 1, node.end_line or node.line or 1
      if line >= ns and line <= ne then
        target_line = line
      end
    end
    sc.open({ kind = 'fn', id = orow.id, line = target_line }, { from = 'batch', stop = stop })
  else
    sc.open({ kind = 'file', path = path, line = line or 1 }, { from = 'batch', stop = stop })
  end
end

---------------------------------------------------------------- the review's stops, for the code screen

---@class seam.ReviewStop one chunk of the review, in the order it is read
---@field si integer its section
---@field code_gi integer its group's number among the section's code groups
---@field sec table
---@field group table
---@field chunk table
---@field key string its row's key on the section's list

--- The active review's chunks in reading order: section by section, each
--- code group's chunks in turn; prose sections and groups have none.
---@return seam.ReviewStop[]
function M.review_stops()
  local tour = M.active_tour()
  local out = {}
  for si, sec in ipairs(tour and tour.sections or {}) do
    local code_gi = 0
    for gi, grp in ipairs(sec.groups or {}) do
      if not batch.is_prose_group(grp) then
        code_gi = code_gi + 1
        for ci, ch in ipairs(grp.chunks or {}) do
          if ch.file then
            out[#out + 1] = {
              si = si,
              code_gi = code_gi,
              sec = sec,
              group = grp,
              chunk = ch,
              key = ('chunk:%s:%d:%s'):format(grp.id, ci, ch.file),
            }
          end
        end
      end
    end
  end
  return out
end

local function stop_index(key)
  for i, sp in ipairs(M.review_stops()) do
    if sp.key == key then
      return i
    end
  end
end

--- The stop the code screen is on: the one it was opened on, else the
--- first chunk of `path` holding `line`, else the first of `path`.
---@param path string|nil
---@param line integer|nil
---@return integer|nil
function M.stop_at(path, line)
  local first
  for i, sp in ipairs(M.review_stops()) do
    local ch = sp.chunk
    if ch.file == path then
      local a = ch.lines and ch.lines[1] or 1
      local z = ch.lines and (ch.lines[2] or a) or math.huge
      if line and line >= a and line <= z then
        return i
      end
      first = first or i
    end
  end
  return first
end

--- Open stop `i` on the code screen, the review's section list left on it
--- for `K`.
---@param i integer
function M.open_stop(i)
  local sp = M.review_stops()[i]
  local b = st.batch
  if not (sp and b) then
    return
  end
  b.sec_idx = sp.si
  if b.level == 'overview' and goal_view() ~= 'list' then
    -- RX: K comes back to the Changes tab on this chunk's row
    b.tab = 'changes'
    b.goal_key = sp.key
    if b.goal_folds then
      b.goal_folds[sp.sec.id] = nil
    end
  else
    b.level = 'section'
  end
  b.pane_mode = 'Explain'
  b.want_key = sp.key
  b.shown_key = nil
  local ch = sp.chunk
  open_in_seam_code(ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label, i)
end

--- `L` `H` on the code screen in a review: the next or previous stop.
---@param d integer
---@param from integer|nil the stop the code screen is on
function M.step_stop(d, from)
  local n = #M.review_stops()
  if n == 0 then
    return
  end
  local i = from and (from + d) or (d > 0 and 1 or n)
  if i < 1 or i > n then
    vim.api.nvim_echo({ { d > 0 and 'seam: the last part of the review' or 'seam: the first part of the review', 'SeamDim' } }, false, {})
    return
  end
  M.open_stop(i)
end

--- Where the code screen is in the review, on the head `r`:
--- `● title  ›  § 2 section  ›  1. group  ›  chunk   3/12`.
---@param r table
---@param i integer|nil the stop
---@param width integer
function M.head_place(r, i, width)
  local tour = M.active_tour()
  if not tour then
    return
  end
  local stops = M.review_stops()
  local sp = i and stops[i]
  r:add('   │   ', 'SeamSep')
  r:add('● ', 'SeamTitle')
  r:add(trunc(tour.title or 'Review', 28), 'SeamText')
  if not sp then
    r:add(('   %d parts'):format(#stops), 'SeamDim')
    r:add('   L first', 'SeamDim')
    return
  end
  local room = math.max(16, math.floor((width - r.w - 24) / 3))
  r:add('  ›  ', 'SeamSep')
  r:add('§' .. sp.si .. ' ', 'SeamTitle')
  r:add(trunc(sp.sec.title or '', room), 'SeamBold')
  r:add('  ›  ', 'SeamSep')
  r:add(sp.code_gi .. '. ', 'SeamTitle')
  r:add(trunc(sp.group.title or '', room), 'SeamText')
  r:add('  ›  ', 'SeamSep')
  r:add(trunc(sp.chunk.label or basename(sp.chunk.file), room), 'SeamName')
  r:add(('   %d/%d'):format(i, #stops), 'SeamRange')
end

-- Find the backticked prose reference under (or nearest to) the cursor on its line.
-- Returns `ref, exact` where `exact` is true when cursor col sits inside `[ref.s, ref.e)`.
local function prose_ref_at(win, buf)
  if not (win and api.nvim_win_is_valid(win) and buf and api.nvim_buf_is_valid(buf)) then
    return nil, false
  end
  local cur = api.nvim_win_get_cursor(win)
  local refs = draw.meta(buf, cur[1]).refs
  if not (refs and #refs > 0) then
    return nil, false
  end
  local col = cur[2]
  local best, best_d = nil, math.huge
  for _, rf in ipairs(refs) do
    if col >= rf.s and col < rf.e then
      return rf, true
    end
    local d = col < rf.s and (rf.s - col) or (col - (rf.e - 1))
    if d < best_d then
      best, best_d = rf, d
    end
  end
  return best, false
end

local function open_ref_target(t)
  if not t then
    return
  end
  local b = st.batch
  if valid() then
    b.return_pane = in_pane()
    b.return_pane_view = api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview)
  end
  local sc = require 'seam.screen_code'
  if t.kind == 'fn' and t.id then
    sc.open({ kind = 'fn', id = t.id, line = t.line or 1 }, { from = 'batch' })
  elseif t.kind == 'type' and t.decl then
    sc.open(sc.type_at(t.decl), { from = 'batch' })
  elseif t.path then
    open_in_seam_code(t.path, t.line or 1)
  end
end

-- Follow a resolved prose reference: jump immediately if unique, else pop a 1-key picker.
local function follow_prose_ref(ref)
  if not (ref and ref.targets and #ref.targets > 0) then
    return false
  end
  if #ref.targets == 1 then
    open_ref_target(ref.targets[1])
    return true
  end
  local back_win = api.nvim_get_current_win()
  local targets = ref.targets
  local rows, max_w = {}, 34
  for i, t in ipairs(targets) do
    local key = i <= 9 and tostring(i) or ' '
    local r = row()
    r:add(' ' .. key .. ' ', 'SeamKey')
    local lbl = t.name and (t.kind == 'type' and t.name or (t.node_kind == 'value' and t.name or (t.name .. '()'))) or basename(t.path)
    r:add(' ' .. lbl .. '  ', t.kind == 'type' and 'SeamType' or 'SeamBold')
    local loc = (t.path or '') .. (t.line and t.line > 1 and (':' .. t.line) or '')
    r:add(loc, 'SeamPath')
    r:add ' '
    rows[#rows + 1] = r
    max_w = math.max(max_w, r.w)
  end
  local pbuf = draw.scratch 'ref-picker'
  draw.put(pbuf, rows)
  local pw = math.min(max_w + 2, math.max(44, vim.o.columns - 8))
  local ph = math.min(#rows, 12)
  local pwin = api.nvim_open_win(pbuf, true, {
    relative = 'cursor',
    row = 1,
    col = 0,
    width = pw,
    height = ph,
    style = 'minimal',
    border = 'rounded',
    title = ' Jump to `' .. trunc(ref.text or '', 32) .. '` ',
    title_pos = 'left',
    footer = ' 1-9 / <CR> open · <Esc> cancel ',
    footer_pos = 'right',
    zindex = 120,
  })
  vim.wo[pwin].cursorline = true
  vim.wo[pwin].winhighlight = 'NormalFloat:Normal,FloatBorder:SeamSep,FloatTitle:SeamTitle'

  local closed = false
  local function close_picker(restore)
    if closed then
      return
    end
    closed = true
    if api.nvim_win_is_valid(pwin) then
      api.nvim_win_close(pwin, true)
    end
    if api.nvim_buf_is_valid(pbuf) then
      pcall(api.nvim_buf_delete, pbuf, { force = true })
    end
    if restore and api.nvim_win_is_valid(back_win) then
      api.nvim_set_current_win(back_win)
    end
  end
  local function choose(idx)
    local t = targets[idx]
    close_picker(false)
    if t then
      open_ref_target(t)
    end
  end

  local po = { buffer = pbuf, nowait = true, silent = true }
  for i = 1, math.min(9, #targets) do
    vim.keymap.set('n', tostring(i), function()
      choose(i)
    end, po)
  end
  vim.keymap.set('n', '<CR>', function()
    choose(api.nvim_win_get_cursor(pwin)[1])
  end, po)
  vim.keymap.set('n', '<Esc>', function()
    close_picker(true)
  end, po)
  vim.keymap.set('n', 'q', function()
    close_picker(true)
  end, po)
  api.nvim_create_autocmd('BufLeave', {
    buffer = pbuf,
    once = true,
    callback = function()
      close_picker(false)
    end,
  })
  return true
end

-- Jump cursor in the pane to the next or previous underlined prose reference (`]r` / `[r`).
local function jump_prose_ref(dir)
  if not valid() then
    return
  end
  local buf, win = st.bbuf.pane, st.bwin.pane
  local cur = api.nvim_win_get_cursor(win)
  local stops = {}
  for i = 1, api.nvim_buf_line_count(buf) do
    for _, rf in ipairs(draw.meta(buf, i).refs or {}) do
      stops[#stops + 1] = { i, rf.s }
    end
  end
  if #stops == 0 then
    return
  end
  local pick
  if dir > 0 then
    for _, s in ipairs(stops) do
      if s[1] > cur[1] or (s[1] == cur[1] and s[2] > cur[2]) then
        pick = s
        break
      end
    end
    pick = pick or stops[1]
  else
    for k = #stops, 1, -1 do
      local s = stops[k]
      if s[1] < cur[1] or (s[1] == cur[1] and s[2] < cur[2]) then
        pick = s
        break
      end
    end
    pick = pick or stops[#stops]
  end
  api.nvim_win_set_cursor(win, pick)
  vim.cmd 'redrawstatus'
end

-- Jump from a thread in the `Threads` tab or full-screen Thread view straight to its anchored line in `Changes`!
local function jump_to_thread_in_changes(th)
  local b = st.batch
  if not (b and b.tour and th) then
    return
  end
  if not th.file then
    vim.notify('seam: this is a general thread (not anchored to a file line)', vim.log.levels.INFO)
    return
  end
  local si = batch.section_of_comment(b.tour, th)
  if not si then
    local s, e = batch.comment_range(th)
    open_in_seam_code(th.file, e or s or 1)
    return
  end
  push_nav()
  b.level = 'overview'
  b.tab = 'changes'
  b.sec_idx = si
  b.folded = b.folded or {}
  b.folded[th.id] = false
  -- Ensure the chunk containing `th` is expanded in Changes so the anchor + thread are visible
  local sec = b.tour.sections[si]
  if sec and b.chunk_folds then
    local s, e = batch.comment_range(th)
    for _, entry in ipairs(batch.section_chunks(sec)) do
      local ch = entry.chunk
      if ch.file == th.file and (not ch.lines or not s or (e >= ch.lines[1] - 2 and s <= (ch.lines[2] or ch.lines[1]) + 2)) then
        b.chunk_folds[sec_chunk_key(sec, entry.group, entry.ci)] = false
      end
    end
  end
  M.redraw(true, false)
  api.nvim_set_current_win(st.bwin.pane)
  local buf = st.bbuf.pane
  local target_row = nil
  local s, e = batch.comment_range(th)
  for i = 1, api.nvim_buf_line_count(buf) do
    local m = draw.meta(buf, i)
    if m.kind == 'thread' and m.comment_id == th.id then
      target_row = i
      break
    end
    if not target_row and m.kind == 'code' and m.at and m.at.path == th.file and m.lnum == (e or s) then
      target_row = i
    end
  end
  if target_row then
    api.nvim_win_set_cursor(st.bwin.pane, { target_row, 0 })
    api.nvim_win_call(st.bwin.pane, function()
      vim.cmd 'normal! zz'
    end)
    S().paint()
  end
end

-- Open the `Threads` tab focused on `thread_id` (or first thread).
local function open_threads_tab(thread_id)
  local b = st.batch
  if not (b and b.tour) then
    return
  end
  if b.level ~= 'overview' or b.tab ~= 'threads' then
    push_nav()
  end
  if thread_id then
    b.thread_id = thread_id
  end
  set_tab 'threads'
end

local function open_review(path)
  local tour, err = batch.load(path)
  if not tour then
    vim.notify('seam: ' .. (err or 'could not load review'), vim.log.levels.ERROR)
    return
  end
  local b = st.batch
  batch.reset_cache()
  st.reviews_cache = nil
  b.tour = tour
  b.level = 'overview'
  b.tab = #(tour.sections or {}) > 0 and 'changes' or 'threads'
  b.thread_filter = 'all'
  b.thread_id = nil
  b.sec_idx = 1
  b.goal_key = nil
  b.goal_folds = {}
  b.sec_cursors = {}
  b.pane_mode = 'Explain'
  b.folded = {}
  b.chunk_folds = {}
  b.nav_stack = {}
  b.shown_key = nil
  local base = batch.base_ref(tour)
  if base and base ~= '' then
    st.range = { from = base }
    st.diff = true
    S().ask_changes()
  end
  M.redraw(true, false)
end

---------------------------------------------------------------- normal Seam integration: active review, head badge, switcher & picker

--- Currently active review for this Seam session (nil when none selected).
---@return table|nil
function M.active_tour()
  return st.batch and st.batch.tour or nil
end

--- Cached count of open reviews in `st.root` (refreshes at most every 2s or on mutation).
---@return integer
function M.open_reviews_count()
  if not st.root then
    return 0
  end
  local now = vim.uv.now()
  local c = st.reviews_cache
  if c and c.root == st.root and (now - c.ts) < 2000 then
    return c.open
  end
  local open = 0
  for _, e in ipairs(batch.list(st.root)) do
    if e.status == 'open' then
      open = open + 1
    end
  end
  st.reviews_cache = { root = st.root, open = open, ts = now }
  return open
end

--- Append a quiet active-review or open-reviews badge onto Seam Tree / Code top head bars.
---@param r table draw.row
function M.head_badge(r)
  if not st.root then
    return
  end
  local tour = M.active_tour()
  if tour then
    local mc = batch.move_counts(tour.threads)
    r:add('   │   ', 'SeamSep')
    r:add('● ', 'SeamTitle')
    r:add(trunc(tour.title or 'Review', math.max(30, vim.o.columns - r.w - 22)), 'SeamText')
    if mc.you > 0 then
      r:add('  ●' .. mc.you, 'SeamUnread')
    end
    if mc.waiting > 0 then
      r:add(' ◐ ' .. mc.waiting, 'SeamRange')
    end
    r:add('  (gr)', 'SeamDim')
    return
  end
  local n = M.open_reviews_count()
  if n > 0 then
    r:add('   │   ', 'SeamSep')
    r:add('reviews: ', 'SeamLabel')
    r:add(n .. ' open', 'SeamRange')
    r:add('  (gr)', 'SeamDim')
  end
end

--- Make `tour` the active review for this Seam session without changing screens.
---@param tour table
function M.activate(tour)
  if not tour then
    return
  end
  batch.reset_cache()
  st.reviews_cache = nil
  local has_sec = #(tour.sections or {}) > 0
  if not st.batch then
    st.batch = {
      tour = tour,
      reviews = batch.list(st.root),
      home_idx = 1,
      level = 'overview',
      tab = has_sec and 'changes' or 'threads',
      thread_filter = 'all',
      thread_id = nil,
      sec_idx = 1,
      sec_cursors = {},
      pane_mode = 'Explain',
      explain_mode = 'inline',
      whole_file = false,
      fold_level = 0,
      folded = {},
      chunk_folds = {},
      nav_stack = {},
      notes_folded = false,
      rows = {},
      shown_key = nil,
      rev = 0,
    }
  else
    st.batch.tour = tour
    st.batch.tab = has_sec and 'changes' or 'threads'
    st.batch.sec_idx = 1
    st.batch.goal_key = nil
    st.batch.goal_folds = {}
    st.batch.thread_id = nil
    st.batch.folded = {}
    st.batch.chunk_folds = {}
    st.batch.shown_key = nil
  end
  refresh_active_screen()
end

--- Clear the active review so normal Seam shows pure code with no review overlays.
function M.deactivate()
  st.reviews_cache = nil
  if st.batch then
    st.batch.tour = nil
    st.batch.level = 'home'
    st.batch.shown_key = nil
  end
  if st.code and st.code.from == 'batch' then
    st.code.from = nil
  end
  vim.notify('seam: active review cleared', vim.log.levels.INFO)
  if st.screen == 'batch' then
    S().show()
    return
  end
  refresh_active_screen()
end

--- Prompt for a title, create a fresh threads-only `.reviews/<slug>.json`, activate it, and call `cb(tour)`.
---@param cb? fun(tour: table)
function M.prompt_new_review(cb)
  if not st.root then
    return
  end
  local r = vim.system({ 'git', '-C', st.root, 'rev-parse', '--abbrev-ref', 'HEAD' }, { text = true }):wait()
  local branch = (r.code == 0 and r.stdout) and vim.trim(r.stdout) or ''
  local default_title = (branch ~= '' and branch ~= 'HEAD' and branch ~= 'main' and branch ~= 'master') and branch or 'Review notes'
  vim.ui.input({ prompt = 'New review title: ', default = default_title }, function(input)
    if not input or vim.trim(input) == '' then
      return
    end
    local tour, err = batch.create(st.root, input)
    if not tour then
      vim.notify('seam: ' .. (err or 'could not create review'), vim.log.levels.ERROR)
      return
    end
    M.activate(tour)
    vim.notify('seam: created review "' .. tour.title .. '"', vim.log.levels.INFO)
    if cb then
      cb(tour)
    elseif st.screen == 'batch' then
      st.batch.level = 'overview'
      st.batch.tab = 'threads'
      M.redraw(true, false)
    end
  end)
end

--- Compact floating picker to select/switch the active review (or create a new threads-only review).
---@param cb? fun(tour: table) called after activating a review
---@param opts? { title?: string, allow_none?: boolean, allow_home?: boolean }
function M.pick_review(cb, opts)
  opts = opts or {}
  if not st.root then
    return
  end
  local back_win = api.nvim_get_current_win()
  local entries = batch.list(st.root)
  local active_path = st.batch and st.batch.tour and st.batch.tour._path or nil

  -- Only list open reviews when picking a comment target; list all when switching via gR
  local shown = {}
  for _, e in ipairs(entries) do
    if opts.allow_none or e.status == 'open' then
      shown[#shown + 1] = e
    end
  end

  local actions = {}
  local rows = {}
  for i, e in ipairs(shown) do
    if i <= 9 then
      local is_act = active_path ~= nil and e.path == active_path
      local mc = e.counts or { you = 0, waiting = 0 }
      local r = row()
      r:add(is_act and ' ● ' or '   ', is_act and 'SeamTitle' or 'SeamLabel')
      r:add(tostring(i), 'SeamKey')
      r:add '  '
      r:add(trunc(e.title, 34), e.status == 'open' and 'SeamBold' or 'SeamLabel')
      if e.status == 'closed' then
        r:add('  ✓ closed', 'SeamSignAdd')
      else
        if mc.you > 0 then
          r:add('  ●' .. mc.you, 'SeamUnread')
        end
        if mc.waiting > 0 then
          r:add(' ◐ ' .. mc.waiting, 'SeamRange')
        end
      end
      rows[#rows + 1] = r
      actions[#actions + 1] = { key = tostring(i), kind = 'entry', entry = e }
    end
  end

  local nr = row()
  nr:add('   '):add('n', 'SeamKey'):add('  + New review (threads only)', 'SeamTitle')
  rows[#rows + 1] = nr
  actions[#actions + 1] = { key = 'n', kind = 'new' }

  if opts.allow_home then
    local hr = row()
    hr:add('   '):add('o', 'SeamKey'):add('  Open Reviews Home', 'SeamText')
    rows[#rows + 1] = hr
    actions[#actions + 1] = { key = 'o', kind = 'home' }
  end
  if opts.allow_none and active_path then
    local xr = row()
    xr:add('   '):add('x', 'SeamKey'):add('  Clear active review (plain code)', 'SeamText')
    rows[#rows + 1] = xr
    actions[#actions + 1] = { key = 'x', kind = 'clear' }
  end

  local pbuf = draw.scratch 'review-picker'
  draw.put(pbuf, rows)
  local width = 56
  local win = api.nvim_open_win(pbuf, true, {
    relative = 'cursor',
    row = 1,
    col = 0,
    width = width,
    height = #rows,
    style = 'minimal',
    border = 'rounded',
    title = opts.title or ' Active review ',
    title_pos = 'left',
    footer = ' 1-9 / n / <CR> · <Esc> ',
    footer_pos = 'right',
    zindex = 70,
  })
  vim.wo[win].cursorline = true
  vim.wo[win].winhighlight = 'NormalFloat:SeamCompose,FloatBorder:SeamSep'

  local done = false
  local function close()
    if done then
      return
    end
    done = true
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
    if api.nvim_buf_is_valid(pbuf) then
      pcall(api.nvim_buf_delete, pbuf, { force = true })
    end
    if api.nvim_win_is_valid(back_win) then
      api.nvim_set_current_win(back_win)
    end
  end

  local function run(act)
    close()
    if act.kind == 'entry' then
      local tour = batch.load(act.entry.path)
      if tour then
        M.activate(tour)
        vim.notify('seam: active review -> "' .. tour.title .. '"', vim.log.levels.INFO)
        if cb then
          cb(tour)
        end
      end
    elseif act.kind == 'new' then
      M.prompt_new_review(cb)
    elseif act.kind == 'home' then
      M.reviews_dialog()
    elseif act.kind == 'clear' then
      M.deactivate()
    end
  end

  local ko = { buffer = pbuf, nowait = true, silent = true }
  vim.keymap.set('n', '<Esc>', close, ko)
  vim.keymap.set('n', 'q', close, ko)
  vim.keymap.set('n', '<CR>', function()
    local i = api.nvim_win_get_cursor(win)[1]
    if actions[i] then
      run(actions[i])
    end
  end, ko)
  for _, act in ipairs(actions) do
    vim.keymap.set('n', act.key, function()
      run(act)
    end, ko)
  end
  api.nvim_create_autocmd('WinLeave', {
    buffer = pbuf,
    once = true,
    callback = close,
  })
end

--- Ensure an active review exists before creating a thread from normal Seam:
--- if one is active, runs `cb(tour)` immediately; else opens the 1-key review picker.
---@param cb fun(tour: table)
function M.ensure_active_review(cb)
  local tour = M.active_tour()
  if tour then
    cb(tour)
    return
  end
  M.pick_review(cb, { title = ' Add thread to review ' })
end

-- RX: the review at `path` made the active one, the screen staying the one it is
local function choose_review(path)
  local tour, err = batch.load(path)
  if not tour then
    vim.notify('seam: ' .. (err or 'could not load review'), vim.log.levels.ERROR)
    return
  end
  local was = st.batch and st.batch.tour and st.batch.tour._path
  if was ~= tour._path or not st.batch then
    M.activate(tour)
    local b = st.batch
    b.level = 'overview'
    b.thread_filter = 'all'
    b.sec_cursors = {}
    b.pane_mode = 'Explain'
    b.nav_stack = {}
    local base = batch.base_ref(tour)
    if base and base ~= '' then
      st.range = { from = base }
      st.diff = true
      S().ask_changes()
    end
  end
  if st.batch.level == 'home' then
    st.batch.level = 'overview'
  end
  if st.screen == 'batch' and valid() then
    M.redraw(true, false)
  elseif st.screen == 'tree' then
    require('seam.screen_tree').redraw(true)
  elseif st.screen == 'code' then
    require('seam.screen_code').redraw()
  end
end

--- RX: `gr`, from any screen: the reviews in a float over it, the list left and the review under
--- the cursor right. `<CR>` makes one the active review; the screen under stays the one it was.
function M.reviews_dialog()
  if not st.root then
    return
  end
  if M._dlg and M._dlg.close then
    M._dlg.close()
  end
  batch.reset_cache()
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
    local out, h = M._preview_rows(it.entry, PW)
    table.insert(out, 1, h)
    draw.put(pbuf, out)
    pcall(api.nvim_win_set_cursor, pwin, { 1, 0 })
  end
  local function fill(want)
    entries = batch.list(st.root)
    local out
    out, rows = build_left_home(entries, LW - 2)
    draw.put(lbuf, out)
    local active = st.batch and st.batch.tour and st.batch.tour._path
    want = want or active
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
    M._dlg = nil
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
  M._dlg = { close = close }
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
      choose_review(it.entry.path)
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
  for _, k in ipairs { '<Esc>', 'q', 'K', 'gr', 'gR', 'h' } do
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
    M.prompt_new_review()
  end, ko)
  vim.keymap.set('n', 'x', function()
    close()
    if st.batch and st.batch.tour then
      M.deactivate()
    end
  end, ko)
  vim.keymap.set('n', 's', function()
    local it = cur()
    if it then
      batch.toggle_review_status(it.entry.tour)
      fill(it.entry.path)
    end
  end, ko)
  vim.keymap.set('n', 'R', function()
    local it = cur()
    batch.reset_cache()
    fill(it and it.entry.path)
  end, ko)
  api.nvim_create_autocmd('WinLeave', { buffer = lbuf, once = true, callback = vim.schedule_wrap(close) })
  fill()
end

--- `gr` from normal Seam (Tree or Code): the reviews, in a float over the screen.
---@param _from? 'tree'|'code'
function M.open_from_seam(_from)
  M.reviews_dialog()
end

local function open_home()
  do
    return M.reviews_dialog()
  end
  local b = st.batch
  if not b then
    return
  end
  local cur_path = b.tour and b.tour._path or nil
  b.reviews = batch.list(st.root)
  b.home_idx = 1
  if cur_path then
    for i, e in ipairs(b.reviews) do
      if e.path == cur_path then
        b.home_idx = i
        break
      end
    end
  end
  b.level = 'home'
  b.shown_key = nil
  api.nvim_set_current_win(st.bwin.left)
  M.redraw(true, false)
end

local function toggle_home_review_status()
  local b = st.batch
  if not (b and b.level == 'home') then
    return
  end
  local item = cur_item()
  if not (item and item.kind == 'review') then
    return
  end
  local path = item.entry.path
  local new_st = batch.toggle_review_status(item.entry.tour)
  if new_st then
    vim.notify(('seam: review "%s" marked %s'):format(item.entry.title, new_st), vim.log.levels.INFO)
    b.reviews = batch.list(st.root)
    for i, e in ipairs(b.reviews) do
      if e.path == path then
        b.home_idx = i
        break
      end
    end
    M.redraw(true, false)
  end
end

local function enter_from_left()
  local b = st.batch
  local item = cur_item()
  if not (b and item) then
    return
  end
  if b.level == 'home' then
    if item.kind == 'review' then
      open_review(item.entry.path)
    end
    return
  end
  if b.level == 'overview' and b.tab == 'threads' then
    if item.kind == 'thread_item' then
      b.thread_id = item.id
      b.level = 'thread'
      b.shown_key = nil
      M.redraw(true, false)
    end
    return
  end
  if b.level == 'overview' and (item.kind == 'chunk' or item.kind == 'gfile') then
    -- RX: a chunk row, or a file's first chunk, on the code screen; K comes back here
    local it = item.kind == 'gfile' and item.first or item
    local ch = it.chunk
    b.sec_idx = it.si
    b.goal_key = item.key
    open_in_seam_code(ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label, stop_index(it.key))
    return
  end
  if b.level == 'overview' then
    if batch.is_prose_section(item.sec) then
      b.sec_idx = item.si
      b.prose_return = 'overview'
      b.prose_group = nil
      b.level = 'prose'
      b.shown_key = nil
      M.redraw(true, false)
      return
    end
    b.sec_idx = item.si
    b.level = 'section'
    b.pane_mode = 'Explain'
    M.redraw(true, false)
    return
  end
  if item.kind == 'chunk' then
    local ch = item.chunk
    open_in_seam_code(ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label, stop_index(item.key))
  elseif item.kind == 'group' then
    if batch.is_prose_group(item.group) then
      b.prose_return = 'section'
      b.prose_group = item.group
      b.level = 'prose'
      b.shown_key = nil
      M.redraw(true, false)
    elseif item.group.chunks[1] then
      local ch = item.group.chunks[1]
      local key = ('chunk:%s:%d:%s'):format(item.group.id, 1, ch.file)
      open_in_seam_code(ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label, stop_index(key))
    end
  end
end

local function enter_from_pane()
  local b = st.batch
  if not b then
    return
  end
  if b.level == 'home' then
    leave_pane()
    return
  end
  local cur = api.nvim_win_get_cursor(st.bwin.pane)[1]
  local m = draw.meta(st.bbuf.pane, cur)
  -- Expand a collapsed chunk in place on `<CR>` / `J`
  if m.kind == 'msg_chunk_fold' and m.chunk_key then
    M.toggle_fold_at(st.bwin.pane, st.bbuf.pane)
    return
  end
  local ref, exact = prose_ref_at(st.bwin.pane, st.bbuf.pane)
  -- On an inline thread bubble in Changes/Section: follow exact prose ref under cursor, else open thread full-screen
  if not is_thread_view() and m.kind == 'thread' and m.comment_id then
    if ref and exact then
      follow_prose_ref(ref)
      return
    end
    M.open_thread(m.comment_id, { return_to = 'changes' })
    return
  end
  -- On prose / notes / thread messages (non-code rows): follow the backticked reference on this line
  if ref and m.kind ~= 'code' and m.kind ~= 'chunk_head' then
    follow_prose_ref(ref)
    return
  end
  local _, anchor = M.target_at(st.bwin.pane, st.bbuf.pane)
  if anchor and anchor.file then
    local s = anchor.lines and anchor.lines[1] or 1
    local e = anchor.lines and (anchor.lines[2] or s) or s
    open_in_seam_code(anchor.file, e or s)
  end
end

local function go_up()
  local b = st.batch
  if not b then
    return
  end
  if in_pane() then
    leave_pane()
    return
  end
  if b.level == 'section' then
    b.level = 'overview'
    b.tab = 'changes'
    b.pane_mode = 'Explain'
    M.redraw(true, false)
  end
end

local function step_section(d)
  local b = st.batch
  if not (b and b.tour) or b.level == 'home' then
    return
  end
  if b.level == 'thread' then
    local list = filtered_threads()
    if #list == 0 then
      return
    end
    local idx = 1
    for i, th in ipairs(list) do
      if th.id == b.thread_id then
        idx = i
        break
      end
    end
    local nxt = list[((idx - 1 + d) % #list) + 1]
    b.thread_id = nxt.id
    b.shown_key = nil
    M.redraw(true, false)
    return
  end
  if b.level == 'prose' then
    if b.prose_group then
      return
    end
    local n = #b.tour.sections
    if n == 0 then
      return
    end
    b.sec_idx = ((b.sec_idx - 1 + d) % n) + 1
    local nxt = cur_section()
    if nxt and batch.is_prose_section(nxt) then
      b.level = 'prose'
    else
      b.level = 'section'
      b.pane_mode = 'Explain'
    end
    b.shown_key = nil
    M.redraw(true, false)
    return
  end
  if b.level == 'overview' then
    -- RX: Folder | Changes | Threads
    if b.tab == 'changes' and d < 0 then
      M.rx_folder()
    elseif b.tab == 'changes' then
      set_tab 'threads'
    elseif d < 0 then
      set_tab 'changes'
    end
    return
  end
  local n = #b.tour.sections
  if n == 0 then
    return
  end
  b.sec_idx = ((b.sec_idx - 1 + d) % n) + 1
  b.pane_mode = 'Explain'
  M.redraw(true, false)
end

local function toggle_explain_mode()
  local b = st.batch
  if not b or b.level == 'home' then
    return
  end
  b.explain_mode = b.explain_mode == 'inline' and 'top' or 'inline'
  b.shown_key = nil
  update_pane(true)
  vim.notify('seam: notes ' .. (b.explain_mode == 'inline' and 'inline in code' or 'pinned at top'), vim.log.levels.INFO)
end

local function toggle_whole_file()
  local b = st.batch
  if not b or b.level == 'home' then
    return
  end
  b.whole_file = not b.whole_file
  b.shown_key = nil
  update_pane(true)
end

local function step_pane_mode()
  local b = st.batch
  local item = cur_item()
  if not (b and (b.level == 'section' or (b.level == 'overview' and b.tab == 'changes')) and item and item.kind == 'chunk') then
    return
  end
  local orow = resolve_place_row(index.model(), item.chunk.file, item.chunk.lines and item.chunk.lines[1] or 1)
  local modes = chunk_modes(orow)
  local idx = vim.fn.index(modes, b.pane_mode) + 1
  b.pane_mode = modes[(idx % #modes) + 1]
  b.shown_key = nil
  update_pane(false)
end

local function scroll_pane(k)
  return function()
    if not valid() then
      return
    end
    local keys = (vim.v.count > 0 and vim.v.count or '') .. vim.keycode(k)
    api.nvim_win_call(st.bwin.pane, function()
      vim.cmd('normal! ' .. keys)
    end)
    S().paint()
  end
end

---------------------------------------------------------------- status & help

function M.all_keys()
  local b = st.batch
  if b and b.level == 'home' then
    return {
      {
        'Reviews Home (Level 0)',
        {
          { 'j k', 'move between reviews (live preview on right)' },
          { 'J / <CR> / l', 'open highlighted review' },
          { 's', 'mark review closed or reopen it' },
          { 'R', 'rescan .reviews/ folder' },
          { 'gt', 'switch to seam Tree screen (gb returns here)' },
          { 'q', 'close seam' },
        },
      },
    }
  end
  if in_pane() then
    return {
      {
        'Threads & Folding (Right Pane)',
        {
          { 'c', 'start a new inline thread on this code line (<C-l> picks label)' },
          { 'v / V then c', 'start a new range-anchored thread across selected lines' },
          { 'r', 'reply inline to the thread under cursor or on this line' },
          { 'e / d', 'inline edit / delete your own message (deleted text -> " register)' },
          { 'a', 'accept (resolve) or reopen thread' },
          { 't', 'pick thread label (b/f/d/q/e/s/n)' },
          { 'za / zc / zo / <Tab>', 'toggle / collapse / expand chunk, thread, or note under cursor' },
          { '<S-Tab>', 'toggle fold all / expand all chunks in current thread or section' },
          { 'zR / zM / zC / zO', 'expand / collapse all chunks or inline threads' },
          { 'zm / zr / zn', 'step inline thread fold level · toggle inline AI notes' },
        },
      },
      {
        'Navigation',
        {
          { '} {', 'jump to next / previous chunk, group, or prose block' },
          { ']t [t', 'jump to next / previous inline thread' },
          { 'g', 'in Threads: jump to this thread in Changes; in Changes: open thread in Threads' },
          { 'gb', 'jump back to where you came from (e.g. Changes -> Thread)' },
          { 'J / <CR>', 'expand folded chunk, open thread full-screen, or open seam Code on this line' },
          { '1 / 2 / gc', 'switch to Changes / Threads tab' },
          { 'E / W', 'toggle AI notes inline vs top / chunk vs whole file' },
          { '<Esc> / K', 'back to left pane / previous view' },
        },
      },
    }
  end
  if b and b.level == 'overview' and b.tab == 'threads' then
    return {
      {
        'Threads Tab',
        {
          { 'j k', 'move between threads (full conversation + chunks show live on right)' },
          { 'J', 'open highlighted thread full-screen' },
          { 'l / <CR>', 'enter the thread pane to read chunks, reply, edit or jump to code' },
          { 'n / c', 'start a new general (unanchored) thread (<C-l> picks label)' },
          { 'r', 'reply inline to highlighted thread' },
          { 'a', 'accept (resolve) or reopen highlighted thread' },
          { 't', 'pick label on highlighted thread (b/f/d/q/e/s/n)' },
          { 'g', 'jump to highlighted thread inside Changes (gb returns here)' },
          { '<S-Tab> / zR / zM', 'toggle / expand / collapse all chunks in highlighted thread' },
          { 'f', 'cycle filter: all -> your turn -> waiting -> open -> accepted' },
          { 'H / L / 1', 'switch back to Changes tab' },
          { 'K / <BS>', 'up to Reviews Home' },
        },
      },
    }
  end
  if b and b.level == 'overview' then
    return {
      {
        'Changes Tab',
        {
          { 'j k', 'move across prose & code sections (all chunks show live on right)' },
          { 'l / <CR>', 'enter right pane to read & start/reply to inline threads' },
          { 'J', 'drill into grouped Groups & Chunks (with Types / Map)' },
          { 'H / L / 2 / gc', 'switch to Threads tab' },
          { 'K / <BS>', 'up to Reviews Home' },
          { 'E / zn / zm / zr', 'notes inline/top · fold notes · fold threads' },
          { ']t [t', 'jump to next / previous section with open threads' },
        },
      },
      {
        'Pane & Seam',
        {
          { '<C-d> <C-u> <M-j> <M-k>', 'scroll the right pane' },
          { 'gt', 'switch to seam Tree screen (gb returns here)' },
          { 'gf', 'open file in your code tab' },
          { 'q', 'close seam' },
        },
      },
    }
  end
  return {
    {
      'Groups & Chunks (Level 2)',
      {
        { 'j k', 'move across groups, prose notes & chunks' },
        { '} {', 'jump to next / previous group' },
        { 'l', 'enter right pane to start/reply to inline threads on any line or range' },
        { 'J / <CR>', 'open seam Code screen on this chunk (K returns here)' },
        { 'K / <BS>', 'back to Changes tab' },
        { 'L H', 'next / previous section' },
        { '<Tab>', 'cycle right pane: Explain · Types · Map' },
        { 'gc / 2', 'switch to Threads tab' },
        { 'E / zn / zm / zr', 'notes inline/top · fold notes · fold threads' },
        { '<S-Tab> / W', 'toggle fold all chunks · chunk vs whole-file diff' },
      },
    },
  }
end

function M.status()
  local b = st.batch
  if not b then
    return ''
  end
  if b.level == 'home' then
    local item = cur_item()
    local title = item and item.entry and item.entry.title or 'Reviews'
    return hints.status('reviews · ' .. trunc(title, 36), {
      { { 'J / <CR>', 'open' }, { 'n', 'new' }, { 's', 'close/reopen' }, { 'x', 'clear active' }, { 'R', 'reload' } },
      { { 'gt', 'tree' }, { '?', 'keys' }, 'q' },
    }, 0)
  end
  local has_back = #(b.nav_stack or {}) > 0
  if require('seam.batch_tree').focused() then
    return require('seam.batch_tree').status()
  end
  if in_pane() then
    local pref = prose_ref_at(st.bwin.pane, st.bbuf.pane)
    if is_thread_view() then
      local th = b.thread_id and batch.comment_by_id(b.tour, b.thread_id) or nil
      local left = th and ('thread #%d [%s] · %s'):format(th.id, th.label or 'note', batch.comment_loc(th, false)) or 'thread'
      local g2 = { { 'g', 'changes' }, { 'J', pref and trunc(pref.text, 22) or 'code' }, { ']r [r', 'ref' }, { '<S-Tab>', 'chunks' } }
      if b.level == 'thread' then
        g2[#g2 + 1] = { 'H/L', 'thread' }
      end
      if has_back then
        g2[#g2 + 1] = { 'gb', 'back' }
      end
      return hints.status(left, {
        { { 'r', 'reply' }, { 'e/d', 'edit/del' }, { 'a', 'accept' }, { 't', 'label' } },
        g2,
        { { b.level == 'thread' and 'K / <Esc>' or '<Esc>', 'threads' }, { '?', 'keys' }, 'q' },
      }, 0)
    end
    if b.level == 'prose' then
      local sec = cur_section()
      local title = (b.prose_group and b.prose_group.title) or (sec and sec.title) or 'prose'
      local left = 'prose · ' .. trunc(title, 40)
      local g1 = {}
      if pref then
        g1[#g1 + 1] = { 'J / <CR>', trunc(pref.text, 24) }
      end
      g1[#g1 + 1] = { ']r [r', 'ref' }
      if not b.prose_group then
        g1[#g1 + 1] = { 'H/L', 'section' }
      end
      g1[#g1 + 1] = { '2', 'threads' }
      if has_back then
        g1[#g1 + 1] = { 'gb', 'back' }
      end
      return hints.status(left, {
        g1,
        { { 'K / <Esc>', b.prose_return == 'section' and 'section' or 'changes' }, { '?', 'keys' }, 'q' },
      }, 0)
    end
    local _, anchor = M.target_at(st.bwin.pane, st.bbuf.pane)
    local loc = anchor and anchor.file and (basename(anchor.file) .. (anchor.lines and (':' .. anchor.lines[1]) or '')) or 'prose'
    local fl = batch.FOLD_LABELS[b.fold_level or 0] or ''
    local left = ('pane · %s  [%s]'):format(loc, b.fold_level and b.fold_level > 0 and fl or b.explain_mode)
    local g2 = { { '<S-Tab>', 'chunks' }, { ']t [t', 'thread' }, { ']r [r', 'ref' } }
    if has_back then
      g2[#g2 + 1] = { 'gb', 'back' }
    else
      g2[#g2 + 1] = { '2', 'threads' }
    end
    return hints.status(left, {
      { { 'c / V+c', 'new thread' }, { 'r', 'reply' }, { 'a', 'accept' }, { 't', 'label' }, { 'J', pref and trunc(pref.text, 20) or 'code' } },
      g2,
      { { '<Esc>', 'left' }, { '?', 'keys' }, 'q' },
    }, 0)
  end
  if b.level == 'overview' and b.tab == 'threads' then
    local flt = FILTER_LABELS[b.thread_filter or 'all'] or 'all'
    local mc = batch.move_counts(b.tour.threads)
    local left = ('threads (%s) · %d your turn · %d waiting'):format(flt, mc.you, mc.waiting)
    return hints.status(left, {
      { { 'l / <CR>', 'open' }, { 'n', 'new thread' }, { 'r', 'reply' }, { 'a', 'accept' }, { 't', 'label' }, { 'f', 'filter' } },
      { { '1 2 3', 'tabs' }, { 'gr', 'reviews' } },
      { { '?', 'keys' }, 'q' },
    }, 0)
  end
  if b.level == 'overview' then
    local item = cur_item()
    local title = item and item.sec and item.sec.title or ''
    local is_prose = item and item.sec and batch.is_prose_section(item.sec)
    local left = ('changes · %s'):format(trunc(title, 34))
    local v = goal_view()
    local on_code = item and (item.kind == 'chunk' or item.kind == 'gfile')
    local g1 = { { item and item.kind == 'chunk' and 'J / <CR>' or 'J', on_code and 'code' or is_prose and 'read' or 'groups' }, { 'l', 'pane' } }
    if v ~= 'list' then
      g1[#g1 + 1] = { 'za', 'fold' }
      g1[#g1 + 1] = { 'p', v == 'flat' and 'nested' or 'flat' }
    end
    g1[#g1 + 1] = { 'o', v == 'list' and 'goals' or 'sections' }
    return hints.status(left, {
      g1,
      { { '1 2 3', 'tabs' }, { 'gr', 'reviews' } },
      { { 'E', b.explain_mode == 'inline' and 'top' or 'inline' }, { '?', 'keys' }, 'q' },
    }, 0)
  end
  local item = cur_item()
  local where = item and (item.kind == 'chunk' and basename(item.chunk.file) or item.kind == 'group' and item.group.title or 'section') or ''
  local left = ('section %d/%d · %s'):format(b.sec_idx, #b.tour.sections, trunc(where, 30))
  return hints.status(left, {
    { { 'l', 'pane' }, { 'J', 'code' }, { 'K', 'changes' }, { 'L H', 'section' } },
    { { '<Tab>', 'view' }, { '2', 'threads' }, { 'zm/zr', 'fold' } },
    { { 'gt', 'tree' }, { '?', 'keys' }, 'q' },
  }, 0)
end

function M.subject_place()
  local b = st.batch
  if not b or b.level == 'home' then
    return nil
  end
  if in_pane() then
    local ref = prose_ref_at(st.bwin.pane, st.bbuf.pane)
    if ref and ref.targets and ref.targets[1] and ref.targets[1].path then
      local t = ref.targets[1]
      return { path = t.path, line = t.line or 1, name = t.name }
    end
    local _, anchor = M.target_at(st.bwin.pane, st.bbuf.pane)
    if anchor and anchor.file then
      return { path = anchor.file, line = (anchor.lines and anchor.lines[1]) or 1 }
    end
  end
  local item = cur_item()
  if item and item.kind == 'thread_item' and item.thread and item.thread.file then
    local s = batch.comment_range(item.thread)
    return { path = item.thread.file, line = s or 1 }
  elseif item and item.kind == 'chunk' then
    return { path = item.chunk.file, line = item.chunk.lines and item.chunk.lines[1] or 1 }
  elseif item and item.kind == 'gfile' then
    return { path = item.file, line = 1 }
  elseif item and item.kind == 'group' and item.group.chunks and item.group.chunks[1] then
    local c = item.group.chunks[1]
    return { path = c.file, line = c.lines and c.lines[1] or 1 }
  elseif item and item.kind == 'section' then
    local chunks = batch.section_chunks(item.sec)
    if chunks[1] then
      return { path = chunks[1].chunk.file, line = chunks[1].chunk.lines and chunks[1].chunk.lines[1] or 1 }
    end
  end
  return nil
end

---------------------------------------------------------------- keys & init

local function o(buf)
  return { buffer = buf, nowait = true, silent = true }
end

local function item_has_open_comment(it)
  local tour = st.batch and st.batch.tour
  if not tour then
    return false
  end
  if it.kind == 'thread_item' then
    return (it.thread.status or 'open') == 'open'
  elseif it.kind == 'section' then
    return batch.open_count(batch.section_comments(tour, it.sec)) > 0
  elseif it.kind == 'chunk' then
    local by_line = batch.comments_for_file(tour, it.chunk.file, it.chunk.lines)
    for _, list in pairs(by_line) do
      if batch.open_count(list) > 0 then
        return true
      end
    end
  elseif it.kind == 'group' then
    for _, c in ipairs(it.group.chunks or {}) do
      local by_line = batch.comments_for_file(tour, c.file, c.lines)
      for _, list in pairs(by_line) do
        if batch.open_count(list) > 0 then
          return true
        end
      end
    end
  end
  return false
end

local function start_general_thread()
  local b = st.batch
  if not (b and b.tour) or b.level == 'home' then
    return
  end
  if b.level ~= 'overview' or b.tab ~= 'threads' then
    set_tab 'threads'
  end
  api.nvim_set_current_win(st.bwin.pane)
  M.compose_inline(st.bwin.pane, st.bbuf.pane, { force_new = true, general = true })
end

local function reveal_in_tree()
  local b = st.batch
  if not b or b.level == 'home' then
    S().show()
    return
  end
  local m = index.model()
  if not in_pane() then
    local item = cur_item()
    if item and item.kind == 'chunk' and item.chunk and item.chunk.file then
      local ch = item.chunk
      local orow = resolve_place_row(m, ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label)
      S().show(orow.kind == 'fn' and orow.id or ch.file)
      return
    elseif item and item.kind == 'group' and item.group and item.group.chunks and item.group.chunks[1] then
      local ch = item.group.chunks[1]
      local orow = resolve_place_row(m, ch.file, ch.lines and ch.lines[1] or 1, ch.lines and ch.lines[2] or nil, ch.label)
      S().show(orow.kind == 'fn' and orow.id or ch.file)
      return
    elseif item and item.kind == 'gfile' then
      S().show(item.file)
      return
    end
  end
  local place = M.subject_place()
  if place and place.path then
    local orow = resolve_place_row(m, place.path, place.line or 1)
    S().show(orow.kind == 'fn' and orow.id or place.path)
    return
  end
  S().show()
end
-- RX: the Folder tab is the tree, on the row of what the cursor is on, its pane drawn now
function M.rx_folder()
  -- a goal is lit in the tree only when `]g` lit one: from a thread it is then the thread's
  local b = st.batch
  local goals = require 'seam.goals'
  local th = goals.sel()
    and b
    and b.tour
    and (b.level == 'thread' or (b.level == 'overview' and b.tab == 'threads'))
    and b.thread_id
    and batch.comment_by_id(b.tour, b.thread_id)
  local clear = false
  if th then
    clear = true
    for si, sec in ipairs(b.tour.sections) do
      if th.section and sec.id == th.section then
        b.sec_idx, clear = si, false
      end
    end
  end
  reveal_in_tree()
  if clear then
    goals.clear()
    pcall(function()
      require('seam.screen_tree').redraw(true)
    end)
  end
  pcall(function()
    require('seam.pane').flush()
  end)
end

--- RX: from the tree, the review's Changes or Threads tab, the cursor on the first chunk (or
--- thread) of the tree's row `x` when there is one, else where that tab was left.
---@param tab 'changes'|'threads'
---@param x table|nil the tree's row
function M.rx_tab(tab, x)
  local b = st.batch
  if not (b and b.tour) then
    return M.open_from_seam()
  end
  M.init()
  local path, s, e, dir
  if x and x.kind == 'fn' then
    local n = index.model().graph.nodes[x.id]
    if n then
      path, s, e = n.path, n.line or 1, n.end_line or n.line or 1
    end
  elseif x and x.kind == 'type' then
    path, s, e = x.path, x.line, x.end_line or x.line
  elseif x and x.kind == 'dir' and x.item then
    dir = require('seam.outline').full(x.item) .. '/'
  elseif x and x.path then
    path = x.path
  end
  if tab == 'changes' then
    local function score(sp)
      local ch = sp.chunk
      if dir then
        return ch.file:sub(1, #dir) == dir and 1 or 0
      elseif not (path and ch.file == path) then
        return 0
      elseif s and ch.lines and (ch.lines[2] or ch.lines[1]) >= s and ch.lines[1] <= e then
        return 2
      end
      return 1
    end
    local best, best_n, cur_n = nil, 0, 0
    for _, sp in ipairs(M.review_stops()) do
      local n = score(sp)
      if sp.key == b.goal_key or (b.goal_key == 'gf:' .. sp.sec.id .. ':' .. sp.chunk.file) then
        cur_n = math.max(cur_n, n)
      end
      if n > best_n then
        best, best_n = sp, n
      end
    end
    -- the row left stays when it is as good a match as any
    if best and best_n > cur_n then
      b.sec_idx = best.si
      b.goal_key = best.key
      if b.goal_folds then
        b.goal_folds[best.sec.id] = nil
      end
    end
  elseif path then
    for _, th in ipairs(filtered_threads()) do
      if th.file == path then
        b.thread_id = th.id
        break
      end
    end
  end
  b.level = 'overview'
  b.tab = tab
  b.shown_key = nil
  M.show()
  if valid() and st.bwin.left and api.nvim_win_is_valid(st.bwin.left) then
    api.nvim_set_current_win(st.bwin.left)
  end
end

local function rx_toggle_fold()
  local b = st.batch
  local item = cur_item()
  if not (b and b.level == 'overview' and b.tab == 'changes' and goal_view() ~= 'list' and item and item.sec) then
    return
  end
  b.goal_folds = b.goal_folds or {}
  b.goal_folds[item.sec.id] = not b.goal_folds[item.sec.id] or nil
  b.goal_key = 'sec:' .. item.sec.id
  M.redraw(true, false)
end

local function rx_view(key)
  return function()
    local b = st.batch
    if not (b and b.level == 'overview' and b.tab == 'changes') then
      return
    end
    local v = goal_view()
    if key == 'o' then
      if v == 'list' then
        st.rx_goal_view = st.rx_goal_prev or 'paths'
      else
        st.rx_goal_prev, st.rx_goal_view = v, 'list'
      end
    elseif v ~= 'list' then
      st.rx_goal_view = v == 'flat' and 'paths' or 'flat'
    end
    M.redraw(true, false)
  end
end

local function bind_left(buf)
  vim.keymap.set('n', 'j', function()
    move_step(1)
  end, o(buf))
  vim.keymap.set('n', 'k', function()
    move_step(-1)
  end, o(buf))
  vim.keymap.set('n', '<Down>', function()
    move_step(1)
  end, o(buf))
  vim.keymap.set('n', '<Up>', function()
    move_step(-1)
  end, o(buf))
  vim.keymap.set('n', 'l', function()
    if st.batch.level == 'home' then
      enter_from_left()
    else
      enter_pane(st.batch.tab ~= 'threads')
    end
  end, o(buf))
  vim.keymap.set('n', '<CR>', function()
    local it = cur_item()
    if st.batch.level == 'overview' and not (st.batch.tab == 'changes' and it and it.kind == 'chunk') then
      enter_pane(st.batch.tab ~= 'threads')
    else
      enter_from_left()
    end
  end, o(buf))
  vim.keymap.set('n', 'gr', M.reviews_dialog, o(buf))
  vim.keymap.set('n', 'gR', M.reviews_dialog, o(buf))
  vim.keymap.set('n', 'za', rx_toggle_fold, o(buf))
  vim.keymap.set('n', 'p', rx_view 'p', o(buf))
  vim.keymap.set('n', 'o', rx_view 'o', o(buf))
  vim.keymap.set('n', '3', function()
    set_tab 'threads'
  end, o(buf))
  vim.keymap.set('n', 'J', enter_from_left, o(buf))
  vim.keymap.set('n', '<BS>', go_up, o(buf))
  vim.keymap.set('n', 'K', go_up, o(buf))
  vim.keymap.set('n', '<BS>', go_up, o(buf))
  vim.keymap.set('n', 'L', function()
    step_section(1)
  end, o(buf))
  vim.keymap.set('n', 'H', function()
    step_section(-1)
  end, o(buf))
  vim.keymap.set('n', '1', function()
    M.rx_folder()
  end, o(buf))
  vim.keymap.set('n', '2', function()
    set_tab 'changes'
  end, o(buf))
  vim.keymap.set('n', 'gc', function()
    open_threads_tab()
  end, o(buf))
  vim.keymap.set('n', 'gb', pop_nav, o(buf))
  vim.keymap.set('n', 'f', cycle_thread_filter, o(buf))
  vim.keymap.set('n', 'n', function()
    if st.batch and st.batch.level == 'home' then
      M.prompt_new_review()
      return
    end
    start_general_thread()
  end, o(buf))
  vim.keymap.set('n', 'x', function()
    if st.batch and st.batch.level == 'home' then
      M.deactivate()
    end
  end, o(buf))
  vim.keymap.set('n', 'c', function()
    if st.batch.level == 'home' then
      return
    end
    if st.batch.level == 'overview' and st.batch.tab == 'threads' then
      start_general_thread()
      return
    end
    enter_pane(true)
    vim.notify('seam: pick a code line (or V select a range) and press c to start a thread', vim.log.levels.INFO)
  end, o(buf))
  vim.keymap.set('n', 'r', function()
    local it = cur_item()
    if it and it.kind == 'thread_item' and it.thread then
      api.nvim_set_current_win(st.bwin.pane)
      M.compose_inline(st.bwin.pane, st.bbuf.pane, { force_new = false, comment = it.thread })
    end
  end, o(buf))
  vim.keymap.set('n', 'a', function()
    local it = cur_item()
    if it and it.kind == 'thread_item' and it.thread then
      M.resolve_thread(it.thread.id)
    end
  end, o(buf))
  vim.keymap.set('n', 't', function()
    local it = cur_item()
    if it and it.kind == 'thread_item' and it.thread then
      M.pick_label(it.thread.id)
    end
  end, o(buf))
  vim.keymap.set('n', 'g', function()
    local it = cur_item()
    if it and it.kind == 'thread_item' and it.thread then
      jump_to_thread_in_changes(it.thread)
    end
  end, o(buf))
  vim.keymap.set('n', '}', function()
    jump_left(1, function(it)
      return it.kind == 'group' or it.kind == 'section'
    end)
  end, o(buf))
  vim.keymap.set('n', '{', function()
    jump_left(-1, function(it)
      return it.kind == 'group' or it.kind == 'section'
    end)
  end, o(buf))
  vim.keymap.set('n', ']t', function()
    jump_left(1, item_has_open_comment)
  end, o(buf))
  vim.keymap.set('n', '[t', function()
    jump_left(-1, item_has_open_comment)
  end, o(buf))
  vim.keymap.set('n', 's', toggle_home_review_status, o(buf))
  vim.keymap.set('n', 'R', function()
    if st.batch and st.batch.level == 'home' then
      open_home()
    end
  end, o(buf))
  vim.keymap.set('n', 'E', toggle_explain_mode, o(buf))
  vim.keymap.set('n', '<Tab>', step_pane_mode, o(buf))
  vim.keymap.set('n', '<S-Tab>', M.toggle_all_chunks, o(buf))
  vim.keymap.set('n', 'W', toggle_whole_file, o(buf))
  vim.keymap.set('n', 'zm', function()
    M.step_fold_level(1)
  end, o(buf))
  vim.keymap.set('n', 'zr', function()
    M.step_fold_level(-1)
  end, o(buf))
  vim.keymap.set('n', 'zM', function()
    M.set_fold_level(3)
  end, o(buf))
  vim.keymap.set('n', 'zR', function()
    M.set_fold_level(0)
  end, o(buf))
  vim.keymap.set('n', 'zC', function()
    M.fold_all_chunks(true, false)
  end, o(buf))
  vim.keymap.set('n', 'zO', function()
    M.fold_all_chunks(false, false)
  end, o(buf))
  vim.keymap.set('n', 'zn', M.toggle_notes_fold, o(buf))
  for _, k in ipairs { '<C-d>', '<C-u>', '<C-e>', '<C-y>' } do
    vim.keymap.set('n', k, scroll_pane(k), o(buf))
  end
  vim.keymap.set('n', '<M-j>', scroll_pane '<C-d>', o(buf))
  vim.keymap.set('n', '<M-k>', scroll_pane '<C-u>', o(buf))
  vim.keymap.set('n', 'gt', reveal_in_tree, o(buf))
  vim.keymap.set('n', '?', function()
    hints.open(M.all_keys())
  end, o(buf))
  vim.keymap.set('n', 'q', function()
    S().close()
  end, o(buf))
  S().goto_keys(buf)
end

local function bind_pane(buf)
  vim.keymap.set('n', 'gr', M.reviews_dialog, o(buf))
  vim.keymap.set('n', 'gR', M.reviews_dialog, o(buf))
  vim.keymap.set('n', '<Esc>', leave_pane, o(buf))
  vim.keymap.set('n', '<BS>', go_up, o(buf))
  vim.keymap.set('n', 'K', go_up, o(buf))
  vim.keymap.set('n', 'J', enter_from_pane, o(buf))
  vim.keymap.set('n', '<CR>', enter_from_pane, o(buf))
  vim.keymap.set('n', '1', function()
    M.rx_folder()
  end, o(buf))
  vim.keymap.set('n', '2', function()
    set_tab 'changes'
  end, o(buf))
  vim.keymap.set('n', '3', function()
    set_tab 'threads'
  end, o(buf))
  vim.keymap.set('n', 'g', function()
    local b = st.batch
    if not (b and b.tour) then
      return
    end
    if is_thread_view() then
      local th = b.thread_id and batch.comment_by_id(b.tour, b.thread_id) or nil
      if th then
        jump_to_thread_in_changes(th)
      end
      return
    end
    local th = M.target_at(st.bwin.pane, st.bbuf.pane)
    if th then
      open_threads_tab(th.id)
    end
  end, o(buf))
  vim.keymap.set('n', 'gc', function()
    local th = M.target_at(st.bwin.pane, st.bbuf.pane)
    open_threads_tab(th and th.id or nil)
  end, o(buf))
  vim.keymap.set('n', 'gb', pop_nav, o(buf))
  vim.keymap.set('n', '}', function()
    jump_pane(1, function(m)
      return m.kind == 'chunk_head' or m.kind == 'msg_chunk_fold' or m.kind == 'prose_head' or m.kind == 'group_head'
    end)
  end, o(buf))
  vim.keymap.set('n', '{', function()
    jump_pane(-1, function(m)
      return m.kind == 'chunk_head' or m.kind == 'msg_chunk_fold' or m.kind == 'prose_head' or m.kind == 'group_head'
    end)
  end, o(buf))
  vim.keymap.set('n', ']t', function()
    jump_pane(1, function(m, cur_m)
      return m.kind == 'thread' and m.comment_id ~= cur_m.comment_id
    end)
  end, o(buf))
  vim.keymap.set('n', '[t', function()
    jump_pane(-1, function(m, cur_m)
      return m.kind == 'thread' and m.comment_id ~= cur_m.comment_id
    end)
  end, o(buf))
  vim.keymap.set('n', ']r', function()
    jump_prose_ref(1)
  end, o(buf))
  vim.keymap.set('n', '[r', function()
    jump_prose_ref(-1)
  end, o(buf))
  vim.keymap.set('n', 'L', function()
    step_section(1)
  end, o(buf))
  vim.keymap.set('n', 'H', function()
    step_section(-1)
  end, o(buf))
  vim.keymap.set('n', 'E', toggle_explain_mode, o(buf))
  vim.keymap.set('n', '<Tab>', function()
    if not M.toggle_fold_at(st.bwin.pane, st.bbuf.pane) then
      step_pane_mode()
    end
  end, o(buf))
  vim.keymap.set('n', '<S-Tab>', M.toggle_all_chunks, o(buf))
  vim.keymap.set('n', 'W', toggle_whole_file, o(buf))
  vim.keymap.set('n', 'za', function()
    M.toggle_fold_at(st.bwin.pane, st.bbuf.pane)
  end, o(buf))
  vim.keymap.set('n', 'zc', function()
    M.set_fold_at(st.bwin.pane, st.bbuf.pane, true)
  end, o(buf))
  vim.keymap.set('n', 'zo', function()
    M.set_fold_at(st.bwin.pane, st.bbuf.pane, false)
  end, o(buf))
  vim.keymap.set('n', 'zm', function()
    M.step_fold_level(1)
  end, o(buf))
  vim.keymap.set('n', 'zr', function()
    M.step_fold_level(-1)
  end, o(buf))
  vim.keymap.set('n', 'zM', function()
    M.set_fold_level(3)
  end, o(buf))
  vim.keymap.set('n', 'zR', function()
    M.set_fold_level(0)
  end, o(buf))
  vim.keymap.set('n', 'zC', function()
    M.fold_all_chunks(true, false)
  end, o(buf))
  vim.keymap.set('n', 'zO', function()
    M.fold_all_chunks(false, false)
  end, o(buf))
  vim.keymap.set('n', 'zn', M.toggle_notes_fold, o(buf))
  vim.keymap.set('n', 'n', function()
    if st.batch and st.batch.level == 'home' then
      M.prompt_new_review()
      return
    end
    start_general_thread()
  end, o(buf))
  vim.keymap.set('n', 'x', function()
    if st.batch and st.batch.level == 'home' then
      M.deactivate()
    end
  end, o(buf))
  vim.keymap.set('n', 'c', function()
    local b = st.batch
    local cur = api.nvim_win_get_cursor(st.bwin.pane)[1]
    local m = draw.meta(st.bbuf.pane, cur)
    if is_thread_view() and m.kind ~= 'code' then
      start_general_thread()
      return
    end
    local _, anchor, anchor_row = M.target_at(st.bwin.pane, st.bbuf.pane)
    M.compose_inline(st.bwin.pane, st.bbuf.pane, { force_new = true, anchor = anchor, anchor_row = anchor_row })
  end, o(buf))
  vim.keymap.set('n', 'r', function()
    local c, anchor, cur = M.target_at(st.bwin.pane, st.bbuf.pane)
    if not c then
      vim.notify('seam: no thread here to reply to (press c to start one)', vim.log.levels.INFO)
      return
    end
    M.compose_inline(st.bwin.pane, st.bbuf.pane, { force_new = false, comment = c, anchor = anchor, anchor_row = cur })
  end, o(buf))
  vim.keymap.set('x', 'c', function()
    M.visual_compose(st.bwin.pane, st.bbuf.pane)
  end, o(buf))
  vim.keymap.set('n', 'e', function()
    M.edit_at(st.bwin.pane, st.bbuf.pane)
  end, o(buf))
  vim.keymap.set('n', 'd', function()
    M.delete_at(st.bwin.pane, st.bbuf.pane)
  end, o(buf))
  vim.keymap.set('n', 'a', function()
    local c = M.target_at(st.bwin.pane, st.bbuf.pane)
    if not c then
      vim.notify('seam: put cursor on a thread or anchored line to accept', vim.log.levels.INFO)
      return
    end
    M.resolve_thread(c.id)
  end, o(buf))
  vim.keymap.set('n', 't', function()
    local c = M.target_at(st.bwin.pane, st.bbuf.pane)
    if not c then
      vim.notify('seam: put cursor on a thread or anchored line to pick a label', vim.log.levels.INFO)
      return
    end
    M.pick_label(c.id)
  end, o(buf))
  vim.keymap.set('n', 'gt', reveal_in_tree, o(buf))
  vim.keymap.set('n', '?', function()
    hints.open(M.all_keys())
  end, o(buf))
  vim.keymap.set('n', 'q', function()
    S().close()
  end, o(buf))
  S().goto_keys(buf)
end

function M.init()
  if st.bbuf and api.nvim_buf_is_valid(st.bbuf.left) then
    return
  end
  local s = S()
  st.bbuf = {
    head = draw.scratch 'batch-head',
    left = draw.scratch 'batch-left',
    phead = draw.scratch 'batch-phead',
    pane = draw.scratch 'batch-pane',
  }
  bind_left(st.bbuf.left)
  bind_pane(st.bbuf.pane)
  bind_pane(st.bbuf.phead)
  -- rx-split-tree: what the tree under the list borrows
  M._bt = {
    cur_item = cur_item,
    add_chunk_block = add_chunk_block,
    open_in_seam_code = open_in_seam_code,
    scroll_pane = scroll_pane,
  }
  require('seam.batch_tree').init()
  vim.keymap.set('n', 'q', function()
    s.close()
  end, o(st.bbuf.head))
  api.nvim_create_autocmd('CursorMoved', {
    group = s.aug,
    buffer = st.bbuf.left,
    callback = function()
      if st.screen == 'batch' and not st.drawing then
        update_pane(false)
      end
    end,
  })
  api.nvim_create_autocmd('CursorMoved', {
    group = s.aug,
    buffer = st.bbuf.pane,
    callback = function()
      if st.screen == 'batch' and not st.drawing then
        vim.cmd 'redrawstatus'
      end
    end,
  })
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.bbuf.pane,
    callback = function()
      if st.screen == 'batch' and valid() and not compose.is_open() then
        vim.wo[st.bwin.pane].cursorline = true
        if st.bwin.left and api.nvim_win_is_valid(st.bwin.left) then
          vim.wo[st.bwin.left].cursorline = false
          st.batch.shown_key = nil
          update_pane(true)
        else
          vim.cmd 'redrawstatus'
        end
      end
    end,
  })
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.bbuf.left,
    callback = function()
      if st.screen == 'batch' and valid() and not compose.is_open() then
        if st.bwin.left and api.nvim_win_is_valid(st.bwin.left) then
          vim.wo[st.bwin.left].cursorline = true
        end
        vim.wo[st.bwin.pane].cursorline = false
        st.batch.shown_key = nil
        update_pane(true)
      end
    end,
  })
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.bbuf.head,
    callback = function()
      if st.screen == 'batch' and valid() then
        api.nvim_set_current_win((st.bwin.left and api.nvim_win_is_valid(st.bwin.left)) and st.bwin.left or st.bwin.pane)
      end
    end,
  })
  api.nvim_create_autocmd('WinEnter', {
    group = s.aug,
    buffer = st.bbuf.phead,
    callback = function()
      if st.screen == 'batch' and valid() then
        api.nvim_set_current_win(st.bwin.pane)
      end
    end,
  })
end

--- Open or return to the review screen (preserving level, tab, section, pane focus, and cursor).
function M.show(tour, opts)
  opts = opts or {}
  M.init()
  if opts.home then
    if st.screen ~= 'tree' and st.screen ~= 'code' and not (st.screen == 'batch' and valid()) then
      S().show()
    end
    return M.reviews_dialog()
  end
  if false then
    batch.reset_cache()
    st.reviews_cache = nil
    local reviews = batch.list(st.root)
    local prev_tour = st.batch and st.batch.tour or nil
    st.batch = {
      tour = tour or prev_tour,
      reviews = reviews,
      home_idx = 1,
      level = 'home',
      tab = 'changes',
      thread_filter = 'all',
      thread_id = nil,
      sec_idx = 1,
      sec_cursors = {},
      pane_mode = 'Explain',
      explain_mode = 'inline',
      whole_file = false,
      fold_level = 0,
      folded = {},
      chunk_folds = {},
      nav_stack = {},
      notes_folded = false,
      rows = {},
      shown_key = nil,
      rev = 0,
    }
  elseif tour then
    batch.reset_cache()
    st.reviews_cache = nil
    st.batch = {
      tour = tour,
      reviews = batch.list(st.root),
      home_idx = 1,
      level = 'overview',
      tab = opts.tab or (#(tour.sections or {}) > 0 and 'changes' or 'threads'),
      thread_filter = 'all',
      thread_id = nil,
      sec_idx = 1,
      sec_cursors = {},
      pane_mode = 'Explain',
      explain_mode = 'inline',
      whole_file = false,
      fold_level = 0,
      folded = {},
      chunk_folds = {},
      nav_stack = {},
      notes_folded = false,
      rows = {},
      shown_key = nil,
      rev = 0,
    }
    local base = batch.base_ref(tour)
    if base and base ~= '' then
      st.range = { from = base }
      st.diff = true
      S().ask_changes()
    end
  end
  if not st.batch then
    vim.notify('seam: no review loaded', vim.log.levels.WARN)
    return
  end
  layout()
  M.redraw(true, false)
  if st.batch.return_pane and valid() then
    local saved = st.batch.return_pane_view
    st.batch.return_pane = nil
    st.batch.return_pane_view = nil
    api.nvim_set_current_win(st.bwin.pane)
    if saved then
      restore_pane_view(saved)
      S().paint()
    end
  end
end

return M
