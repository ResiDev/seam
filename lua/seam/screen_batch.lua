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

-- Resolve a file + line to a seam ORow (fn if inside a known node, else file).
local function resolve_place_row(m, path, line)
  local g = m and m.graph
  line = line or 1
  local best = nil
  if g and g.nodes then
    for _, n in pairs(g.nodes) do
      if n.path == path and n.kind ~= 'module' and not n.test then
        local ns = n.line or 1
        local ne = n.end_line or ns
        if line >= ns and line <= ne then
          if not best or (ne - ns) < ((best.end_line or best.line) - best.line) then
            best = n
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

local function notes_for(chunk, grp)
  if chunk.notes and #chunk.notes > 0 then
    return chunk.notes
  end
  local text = (chunk.summary and chunk.summary ~= '') and chunk.summary or (grp and grp.body) or nil
  if text and text ~= '' then
    return { { line = chunk.lines and chunk.lines[1] or 1, text = text } }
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

  if not inline_mode then
    if opts.show_group_body and grp and grp.body and grp.body ~= '' then
      batch.add_prose(out, grp.body, pw, 'SeamTitle', 'SeamText')
    end
    if chunk.summary and chunk.summary ~= '' then
      batch.add_prose(out, chunk.summary, pw, 'SeamRange', 'SeamText')
    end
    out[#out + 1] = row()
  end

  local ns = inline_mode and notes_for(chunk, grp) or nil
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
    draw.put(st.bbuf.pane, { row(), row():add('  Create a review JSON under .reviews/<name>.json', 'SeamLabel') })
    restore_pane_view(saved_view)
    return
  end

  local tour = entry.tour
  local open_rev = entry.status == 'open'
  local h = row():add(' ' .. entry.title, 'SeamBold')
  h:add(open_rev and '   ● open' or '   ✓ closed', open_rev and 'SeamUnread' or 'SeamSignAdd')
  if entry.base and entry.base ~= 'HEAD' then
    h:add('   ' .. entry.base:sub(1, 7) .. ' → now', 'SeamRange')
  end

  local t = row():add(' '):add(' Review Preview ', 'SeamTab')
  t:add('   J / <CR> open   s ' .. (open_rev and 'close' or 'reopen') .. '   R reload   gt tree', 'SeamLabel')
  draw.put(st.bbuf.phead, { h, row(), t })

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

  draw.put(st.bbuf.pane, out)
  vim.wo[st.bwin.pane].wrap = true
  restore_pane_view(saved_view)
  S().paint()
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
    mh:add('  ')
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
  local stats = batch.section_stats(st.root, tour, sec)
  local pw = api.nvim_win_get_width(st.bwin.pane)
  local saved_view = keep_view and api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview) or nil

  if stats.prose_only then
    local h = row():add(' ¶ ', 'SeamTitle'):add(sec.title, 'SeamBold')
    if stats.open_comments > 0 then
      h:add('   ● ' .. stats.open_comments, 'SeamUnread')
    end
    local t = row():add(' '):add(' Prose ', 'SeamTab'):add('   j / k next section   L threads   K reviews', 'SeamLabel')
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
  local n_folded = 0
  for _, entry in ipairs(chunks) do
    if is_chunk_folded(sec_chunk_key(sec, entry.group, entry.ci), false) then
      n_folded = n_folded + 1
    end
  end
  local h = row():add(' ' .. sec.title, 'SeamBold')
  h:add(('   %s · %s'):format(plural(stats.chunks, 'chunk'), plural(#stats.files, 'file')), 'SeamLabel')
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
  t:add(' All Chunks ', 'SeamTab')
  t:add('   notes: ', 'SeamLabel'):add(b.explain_mode, 'SeamTitle'):add(' (E)', 'SeamDim')
  if n_folded > 0 then
    t:add(('   ·   %d/%d folded (<S-Tab> expand)'):format(n_folded, #chunks), 'SeamRange')
  else
    t:add('   ·   <S-Tab> fold chunks', 'SeamDim')
  end
  add_fold_hints(t)
  draw.put(st.bbuf.phead, { h, row(), t })

  local out = { row() }
  if sec.body and sec.body ~= '' then
    batch.add_markdown(out, sec.body, pw, '  ')
    out[#out + 1] = row()
  elseif sec.summary and sec.summary ~= '' then
    batch.add_prose(out, sec.summary, pw, 'SeamTitle', 'SeamText')
    out[#out + 1] = row()
  end

  local chunk_idx = 0
  local code_group_n = 0
  local multi_group = #(sec.groups or {}) > 1
  local first_block = true
  for _, grp in ipairs(sec.groups or {}) do
    if batch.is_prose_group(grp) then
      if not first_block then
        out[#out + 1] = row()
        out[#out + 1] = row()
      end
      first_block = false
      add_prose_group_block(out, grp, pw)
    else
      code_group_n = code_group_n + 1
      if not first_block then
        out[#out + 1] = row()
        out[#out + 1] = row()
      end
      first_block = false
      if multi_group and grp.title and grp.title ~= '' then
        out[#out + 1] = row({ kind = 'group_head', sec_id = sec.id, group_id = grp.id })
          :add(('  %d. '):format(code_group_n), 'SeamTitle')
          :add(grp.title, 'SeamSection')
        out[#out + 1] = row()
      end
      for ci, chunk in ipairs(grp.chunks) do
        if ci > 1 then
          out[#out + 1] = row()
        end
        chunk_idx = chunk_idx + 1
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
            show_group_body = ci == 1,
            chunk_key = ckey,
            default_folded = false,
          })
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
  local orow = resolve_place_row(m, chunk.file, chunk.lines and chunk.lines[1] or 1)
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

local function build_left_home()
  local b = st.batch
  local out, rows = {}, {}
  local w = LEFT_W - 2
  out[#out + 1] = row()
  rows[#out] = nil

  local entries = b.reviews or {}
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
    local prefix = is_open and ' ● ' or ' ✓ '
    local prefix_hl = is_open and 'SeamTitle' or 'SeamSignAdd'
    local mc = entry.counts or { you = 0, waiting = 0, open = 0, total = 0 }
    add_wrapped_left(out, rows, item, prefix, prefix_hl, entry.title, is_open and 'SeamBold' or 'SeamText', '   ', w - 6, function(r)
      if mc.you > 0 then
        r:add('  ●' .. mc.you, 'SeamUnread')
      end
      if mc.waiting > 0 then
        r:add(' ◐' .. mc.waiting, 'SeamRange')
      end
    end)

    local sub = row():add('   ', 'SeamLabel')
    sub:add(plural(entry.sections, 'section'), 'SeamText')
    if entry.base and entry.base ~= 'HEAD' then
      sub:add(' · ', 'SeamLabel'):add(entry.base:sub(1, 7), 'SeamRange')
    end
    if mc.total > 0 then
      sub:add((' · %s'):format(plural(mc.total, 'thread')), 'SeamPath')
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
        meta_r:add('   ')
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
        cr:add('      ')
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
    draw_top_head()
    draw_pane_overview(item.sec, keep_view)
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
  local want_mode = (st.batch and st.batch.level == 'thread') and 'full' or 'split'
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
    badge = badge .. ' %#SeamRange#◐' .. mc.waiting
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
  local want_mode = b.level == 'thread' and 'full' or 'split'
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
  local out, rows
  if b.level == 'home' then
    vim.wo[st.bwin.left].winbar = ' %#SeamBold#Reviews%#SeamLabel#   (J/<CR> open · s close · R reload)'
    out, rows = build_left_home()
  elseif b.level == 'overview' and b.tab == 'threads' then
    vim.wo[st.bwin.left].winbar = left_tab_winbar()
    out, rows = build_left_threads()
  elseif b.level == 'overview' then
    vim.wo[st.bwin.left].winbar = left_tab_winbar()
    out, rows = build_left_changes()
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
    target_line = find_row(rows, #out, function(it)
      return it.si == b.sec_idx
    end)
  else
    local saved = b.sec_cursors[b.sec_idx]
    if saved and saved <= #out and rows[saved] then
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
  if st.batch then
    st.batch.rev = (st.batch.rev or 0) + 1
  end
  if st.screen == 'batch' and valid() then
    M.redraw(true, true)
  elseif st.screen == 'code' then
    require('seam.screen_code').redraw()
  elseif st.screen == 'tree' then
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
      return active_th,
        {
          file = meta.at.path,
          lines = { meta.lnum, meta.lnum },
          from = snip,
          to = snip,
        },
        cur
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
  compose.open {
    win = win,
    buf = buf,
    anchor_row = cur,
    highlight_rows = opts.highlight_rows or { cur, cur },
    indent = indent,
    header_prefix = '╰─ ● ',
    labels = batch.LABELS,
    label_kind = 'note',
    label = loc,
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
    r:add('  ')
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
  if m.kind == 'annotation' then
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
    if #keys > 0 then
      vim.notify(('seam: %s all %s'):format(folded and 'collapsed' or 'expanded', plural(#keys, 'chunk')), vim.log.levels.INFO)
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
  if n > 0 then
    vim.notify(('seam: %s all %s in section'):format(folded and 'collapsed' or 'expanded', plural(n, 'chunk')), vim.log.levels.INFO)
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
  b.shown_key = nil
  layout()
  M.redraw(true, false)
  if b.level == 'thread' or prev.in_pane then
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
  if jump_first_chunk then
    local buf = st.bbuf.pane
    local cur = api.nvim_win_get_cursor(st.bwin.pane)[1]
    if cur == 1 then
      for i = 1, api.nvim_buf_line_count(buf) do
        local m = draw.meta(buf, i)
        if m.kind == 'code' or m.kind == 'chunk_head' or m.kind == 'thread' then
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

local function open_in_seam_code(path, line)
  if not path then
    return
  end
  local b = st.batch
  if valid() then
    b.return_pane = in_pane()
    b.return_pane_view = api.nvim_win_call(st.bwin.pane, vim.fn.winsaveview)
  end
  local m = index.model()
  local orow = resolve_place_row(m, path, line or 1)
  local sc = require 'seam.screen_code'
  if orow.kind == 'fn' then
    sc.open({ kind = 'fn', id = orow.id, line = line or 1 }, { from = 'batch' })
  else
    sc.open({ kind = 'file', path = path, line = line or 1 }, { from = 'batch' })
  end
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
  b.tour = tour
  b.level = 'overview'
  b.tab = 'changes'
  b.thread_filter = 'all'
  b.thread_id = nil
  b.sec_idx = 1
  b.sec_cursors = {}
  b.pane_mode = 'Explain'
  b.folded = {}
  b.chunk_folds = {}
  b.nav_stack = {}
  b.shown_key = nil
  local base = batch.base_ref(tour)
  if base and base ~= 'HEAD' then
    st.range = { from = base }
    st.diff = true
    S().ask_changes()
  end
  M.redraw(true, false)
end

local function open_home()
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
  if b.level == 'overview' then
    if batch.is_prose_section(item.sec) and #(item.sec.groups or {}) == 0 then
      enter_pane(false)
      return
    end
    b.sec_idx = item.si
    b.level = 'section'
    b.pane_mode = 'Explain'
    M.redraw(true, false)
    return
  end
  if item.kind == 'chunk' then
    open_in_seam_code(item.chunk.file, item.chunk.lines and item.chunk.lines[1] or 1)
  elseif item.kind == 'group' then
    if batch.is_prose_group(item.group) then
      enter_pane(false)
    elseif item.group.chunks[1] then
      open_in_seam_code(item.group.chunks[1].file, item.group.chunks[1].lines and item.group.chunks[1].lines[1] or 1)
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
  -- On an inline thread bubble in Changes/Section: drill straight into that thread full-screen!
  if not is_thread_view() and m.kind == 'thread' and m.comment_id then
    M.open_thread(m.comment_id, { return_to = 'changes' })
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
  elseif b.level == 'overview' then
    open_home()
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
  if b.level == 'overview' then
    set_tab(b.tab == 'changes' and 'threads' or 'changes')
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
  if not (b and b.level == 'section' and item and item.kind == 'chunk') then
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
      { { 'J / <CR>', 'open' }, { 's', 'close/reopen' }, { 'R', 'reload' } },
      { { 'gt', 'tree' }, { '?', 'keys' }, 'q' },
    }, 0)
  end
  local has_back = #(b.nav_stack or {}) > 0
  if in_pane() then
    if is_thread_view() then
      local th = b.thread_id and batch.comment_by_id(b.tour, b.thread_id) or nil
      local left = th and ('thread #%d [%s] · %s'):format(th.id, th.label or 'note', batch.comment_loc(th, false)) or 'thread'
      local g2 = { { 'g', 'changes' }, { 'J', 'code' }, { '<S-Tab>', 'chunks' } }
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
    local _, anchor = M.target_at(st.bwin.pane, st.bbuf.pane)
    local loc = anchor and anchor.file and (basename(anchor.file) .. (anchor.lines and (':' .. anchor.lines[1]) or '')) or 'prose'
    local fl = batch.FOLD_LABELS[b.fold_level or 0] or ''
    local left = ('pane · %s  [%s]'):format(loc, b.fold_level and b.fold_level > 0 and fl or b.explain_mode)
    local g2 = { { '<S-Tab>', 'chunks' }, { ']t [t', 'thread' } }
    if has_back then
      g2[#g2 + 1] = { 'gb', 'back' }
    else
      g2[#g2 + 1] = { '2', 'threads' }
    end
    return hints.status(left, {
      { { 'c / V+c', 'new thread' }, { 'r', 'reply' }, { 'a', 'accept' }, { 't', 'label' }, { 'J', 'code' } },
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
      { { 'H / 1', 'changes' }, { 'K', 'reviews' }, { '?', 'keys' }, 'q' },
    }, 0)
  end
  if b.level == 'overview' then
    local item = cur_item()
    local title = item and item.sec and item.sec.title or ''
    local left = ('changes · %s'):format(trunc(title, 34))
    return hints.status(left, {
      { { 'l / <CR>', 'pane' }, { 'J', 'groups' }, { 'L / 2', 'threads' }, { 'K', 'reviews' } },
      { { 'E', b.explain_mode == 'inline' and 'top' or 'inline' }, { 'zm/zr', 'fold' }, { '<M-j> <M-k>', 'scroll' } },
      { { 'gt', 'tree' }, { '?', 'keys' }, 'q' },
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
    if st.batch.level == 'overview' then
      enter_pane(st.batch.tab ~= 'threads')
    else
      enter_from_left()
    end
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
    set_tab 'changes'
  end, o(buf))
  vim.keymap.set('n', '2', function()
    set_tab 'threads'
  end, o(buf))
  vim.keymap.set('n', 'gc', function()
    open_threads_tab()
  end, o(buf))
  vim.keymap.set('n', 'gb', pop_nav, o(buf))
  vim.keymap.set('n', 'f', cycle_thread_filter, o(buf))
  vim.keymap.set('n', 'n', start_general_thread, o(buf))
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
      return it.kind == 'group'
    end)
  end, o(buf))
  vim.keymap.set('n', '{', function()
    jump_left(-1, function(it)
      return it.kind == 'group'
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
  vim.keymap.set('n', 'gt', function()
    S().show()
  end, o(buf))
  vim.keymap.set('n', '?', function()
    hints.open(M.all_keys())
  end, o(buf))
  vim.keymap.set('n', 'q', function()
    S().close()
  end, o(buf))
  S().goto_keys(buf)
end

local function bind_pane(buf)
  vim.keymap.set('n', '<Esc>', leave_pane, o(buf))
  vim.keymap.set('n', '<BS>', go_up, o(buf))
  vim.keymap.set('n', 'K', go_up, o(buf))
  vim.keymap.set('n', 'J', enter_from_pane, o(buf))
  vim.keymap.set('n', '<CR>', enter_from_pane, o(buf))
  vim.keymap.set('n', '1', function()
    set_tab 'changes'
  end, o(buf))
  vim.keymap.set('n', '2', function()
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
  vim.keymap.set('n', 'n', start_general_thread, o(buf))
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
  vim.keymap.set('n', 'gt', function()
    S().show()
  end, o(buf))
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
    batch.reset_cache()
    local reviews = batch.list(st.root)
    st.batch = {
      tour = tour or (reviews[1] and reviews[1].tour) or nil,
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
    st.batch = {
      tour = tour,
      reviews = batch.list(st.root),
      home_idx = 1,
      level = 'overview',
      tab = opts.tab or 'changes',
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
    if base and base ~= 'HEAD' then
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
