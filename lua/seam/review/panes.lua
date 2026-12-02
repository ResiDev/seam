-- What the review draws right of its list: the head over the screen, and the pane with its own
-- head for a section of the Changes tab, a group or a chunk of a section, and a thread; the block
-- a chunk is drawn as, its diff with the notes and threads on its lines.
local api = vim.api
local active = require 'seam.review.active'
local changed = require 'seam.views.changed'
local draw = require 'seam.draw'
local folds = require 'seam.review.folds'
local index = require 'seam.index'
local rdoc = require 'seam.review.doc'
local rdraw = require 'seam.review.draw'
local rindex = require 'seam.review.index'
local st = require 'seam.state'
local views = require 'seam.views'
local M = {}

local row, trunc, plural = draw.row, draw.trunc, draw.plural

local function S()
  return require 'seam.screen'
end

--- The pane's scroll and cursor as `saved_view` had them, else its top.
---@param saved_view table|nil a winsaveview() of the pane
function M.restore_view(saved_view)
  api.nvim_win_call(st.rwin.pane, function()
    if saved_view then
      local n = api.nvim_buf_line_count(st.rbuf.pane)
      saved_view.lnum = math.max(1, math.min(saved_view.lnum, n))
      saved_view.topline = math.max(1, math.min(saved_view.topline, n))
      vim.fn.winrestview(saved_view)
    else
      vim.fn.winrestview { topline = 1, lnum = 1, col = 0 }
    end
  end)
end

local function keep_lines_for(doc, chunk, show_notes, skip_threads, highlight_range)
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
    local by_line, ranges = rdoc.threads_for_file(doc, chunk.file, chunk.lines)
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

local function add_folded_chunk_bar(out, doc, ch, ci, total, key, default_folded, extra_meta, hint)
  local add, del = rdoc.chunk_stats(st.root, doc, ch)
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
  if not (extra_meta and extra_meta.thread_page) and doc then
    rdraw.add_open(r, require('seam.review.lists').chunk_moves(doc, ch), '  ')
  end
  if hint and hint ~= '' then
    r:add('   ' .. hint, 'SeamDim')
  end
  out[#out + 1] = r
end

local function add_prose_group_block(out, grp, pw, quiet)
  local h = row { kind = 'prose_head', group_id = grp.id }
  h:add('  ¶ ', 'SeamTitle'):add(grp.title, 'SeamBold')
  out[#out + 1] = h
  if quiet then
    h:add('  (s)', 'SeamDim')
    return
  end
  out[#out + 1] = row()
  rdraw.add_markdown(out, grp.body or '', pw, '    ')
end

local function add_chunk_block(out, doc, sec, grp, chunk, idx, total, opts)
  opts = opts or {}
  local pw = opts.pane_w or 80
  local inline_mode = opts.explain_mode ~= 'top'
  local fo = folds.opts()
  -- the review's words on this chunk hidden, its code alone: `s` shows its group's
  local quiet = folds.quiet(grp and grp.id)
  local add, del = rdoc.chunk_stats(st.root, doc, chunk)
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
  local said = #(chunk.notes or {}) + ((chunk.summary and chunk.summary ~= '') and 1 or 0)
  if quiet and grp and said > 0 then
    h:add(('  %s (s)'):format(plural(said, 'note')), 'SeamDim')
  end

  local has_top_prose = false
  if not quiet and opts.show_group_body and grp and grp.body and grp.body ~= '' then
    rdraw.add_prose(out, grp.body, pw, 'SeamTitle', 'SeamText')
    has_top_prose = true
  end
  if not quiet and chunk.summary and chunk.summary ~= '' and chunk.summary ~= (grp and grp.body) then
    rdraw.add_prose(out, chunk.summary, pw, 'SeamRange', 'SeamText')
    has_top_prose = true
  end
  if has_top_prose then
    out[#out + 1] = row()
  end

  local ns = inline_mode and notes_for(chunk) or nil
  if quiet and grp then
    -- no mark a noted line: the chunk's head counts them
    ns = nil
  end
  local keep = keep_lines_for(doc, chunk, inline_mode and not quiet, opts.skip_threads, opts.highlight_range)
  if ns and not quiet then
    for _, n in ipairs(ns) do
      if n.line then
        keep[n.line] = true
      end
    end
  end
  local items, ka, kb = rdoc.chunk_items(st.root, doc, chunk, opts.whole_file, keep)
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
    rdraw.splice_code_rows(out, start_idx, chunk.file, doc, {
      notes = ns,
      show_notes = inline_mode,
      notes_folded = quiet,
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

--- The head over the screen: the review, and where in it.
function M.head()
  local b = st.review
  local h = row():add(' Seam', 'SeamLabel')
  local doc = b.doc
  local mc = rdoc.move_counts(doc.threads)
  h:add(' › ', 'SeamLabel'):add('Reviews', 'SeamText')
  h:add(' › ', 'SeamLabel'):add(doc.title or 'Review', b.level == 'overview' and 'SeamBold' or 'SeamText')
  if b.level == 'section' then
    local sec = active.section()
    if sec then
      h:add(' › ', 'SeamLabel'):add(sec.title, 'SeamBold')
      h:add(('  [%d/%d]'):format(b.sec_idx, #doc.sections), 'SeamLabel')
    end
  elseif b.level == 'thread' then
    local th = b.thread_id and rdoc.thread_by_id(doc, b.thread_id) or nil
    h:add(' › ', 'SeamLabel'):add('Threads', 'SeamText')
    if th then
      h:add(' › ', 'SeamLabel'):add('#' .. th.id .. ' ' .. trunc(rdoc.thread_title(th), 48), 'SeamBold')
    end
  elseif b.level == 'prose' then
    local sec = active.section()
    if b.prose_group then
      if sec then
        h:add(' › ', 'SeamLabel'):add(sec.title, 'SeamText')
      end
      h:add(' › ', 'SeamLabel'):add(b.prose_group.title, 'SeamBold')
    elseif sec then
      h:add(' › ', 'SeamLabel'):add(sec.title, 'SeamBold')
      h:add(('  [%d/%d]'):format(b.sec_idx, #doc.sections), 'SeamLabel')
    end
  else
    h:add(('   %s'):format(plural(#doc.sections, 'section')), 'SeamLabel')
    if mc.you > 0 then
      h:add('   ' .. rdraw.move_count('you', mc.you) .. ' your turn', 'SeamUnread')
    end
    if mc.waiting > 0 then
      h:add('   ' .. rdraw.move_count('waiting', mc.waiting) .. ' waiting', 'SeamRange')
    end
  end
  local base = rdoc.base_ref(doc)
  if base and base ~= 'HEAD' then
    h:add('   ', 'SeamLabel'):add(base:sub(1, 7), 'SeamRange'):add(' → now', 'SeamLabel')
  end
  if doc.status == 'closed' then
    h:add('   ✓ closed', 'SeamSignAdd')
  end
  draw.put(st.rbuf.head, { h })
end

-- Level 1 right pane when on the `Threads` tab (or full-screen Thread view):
-- rich single-thread conversation with prose, fenced diagrams, live anchored diff, and attached chunk mini-tours.
function M.thread(th, keep_view)
  local b = st.review
  local doc = b.doc
  local pw = api.nvim_win_get_width(st.rwin.pane)
  local saved_view = keep_view and api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview) or nil

  if not th then
    draw.put(st.rbuf.phead, {
      row():add(' Threads', 'SeamBold'),
      row(),
      row():add(' '):add(' Conversation ', 'SeamTab'):add('   n start general thread · f filter', 'SeamLabel'),
    })
    draw.put(st.rbuf.pane, {
      row(),
      row():add('  No threads match the current filter (' .. (active.FILTER_LABELS[b.thread_filter or 'all'] or 'all') .. ').', 'SeamLabel'),
      row(),
      row():add('  Press n to start a general thread, or press H to return to Changes and press c on any code line.', 'SeamPath'),
    })
    vim.wo[st.rwin.pane].wrap = true
    M.restore_view(saved_view)
    return
  end

  local glyph, badge_hl, mv_word = rdraw.move_badge(th)
  local lbl = th.label or 'note'
  local lbl_hl = rdraw.LABEL_HL[lbl] or 'SeamRange'
  local s, e = rdoc.thread_range(th)
  local at = th.file and { path = th.file, line = e or s or 1 } or nil
  local tkeys = folds.thread_keys(th)
  local n_chunks, n_folded = #tkeys, 0
  for _, tk in ipairs(tkeys) do
    if folds.chunk_folded(tk.key, tk.default_folded) then
      n_folded = n_folded + 1
    end
  end

  local h = row():add(' ' .. glyph, badge_hl)
  h:add('#' .. th.id .. ' ', 'SeamLabel')
  h:add(rdraw.label(lbl) .. ' ', lbl_hl)
  h:add(trunc(rdoc.thread_title(th), math.max(24, pw - h.w - 18)), 'SeamBold')
  h:add('   ' .. mv_word, badge_hl)

  local tab = row():add(' '):add(' Thread ', 'SeamTab')
  if th.file then
    tab:add '   '
    draw.path(tab, th.file, s)
    if e and s and e > s then
      tab:add('-' .. e, 'SeamPath')
    end
    local si = rdoc.section_of_thread(doc, th)
    local sec = si and doc.sections[si] or nil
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
  draw.put(st.rbuf.phead, { h, row(), tab })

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
  if th.file and s and not folds.covers_anchor(th) then
    local ctx_pad = 4
    local anchor_chunk = {
      file = th.file,
      lines = { math.max(1, s - ctx_pad), (e or s) + ctx_pad },
      label = e and e > s and ('anchored L' .. s .. '-' .. e) or ('anchored L' .. s),
    }
    local akey = th.id .. ':anchor'
    if folds.chunk_folded(akey, false) then
      add_folded_chunk_bar(out, doc, anchor_chunk, nil, nil, akey, false, {
        thread_id = th.id,
        thread_page = true,
      }, next_fold_hint())
    else
      local head_idx = #out + 1
      add_chunk_block(out, doc, nil, nil, anchor_chunk, nil, nil, {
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
          m.thread_id = th.id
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
      msg_idx = mi,
      author = who,
      thread_page = true,
      at = at,
    }
    local body_meta = {
      kind = 'thread',
      thread_id = th.id,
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

    rdraw.add_markdown(out, msg.text or '', pw, '  ', body_meta, { prefix = '▎ ', hl = bar_hl })

    -- Attached chunks (mini-tour inside the conversation; collapsed by default once replied to)
    if msg.chunks and #msg.chunks > 0 then
      local replied = mi < total_msgs
      out[#out + 1] = row(head_meta)
      for ci, ch in ipairs(msg.chunks) do
        local ckey = ('%d:%d:%d'):format(th.id, mi, ci)
        if folds.chunk_folded(ckey, replied) then
          add_folded_chunk_bar(out, doc, ch, ci, #msg.chunks, ckey, replied, {
            thread_id = th.id,
            msg_idx = mi,
            thread_page = true,
          }, next_fold_hint())
        else
          if ci > 1 then
            out[#out + 1] = row(head_meta)
          end
          local start_idx = #out + 1
          local hl_range = (ch.file == th.file and s) and { s, e or s } or nil
          add_chunk_block(out, doc, nil, nil, ch, ci, #msg.chunks, {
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
              m.thread_id = th.id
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
  draw.put(st.rbuf.pane, out)
  vim.wo[st.rwin.pane].wrap = true
  M.restore_view(saved_view)
  S().paint()
end

local function add_fold_hints(t)
  local fo = folds.opts()
  if fo.fold_level > 0 then
    t:add('   ·   threads: ', 'SeamLabel'):add(rdraw.FOLD_LABELS[fo.fold_level] or 'folded', 'SeamRange')
  end
  if fo.notes_folded then
    t:add('   ·   explanations hidden (s this group, zn all)', 'SeamRange')
  end
  if st.review and #(st.review.nav_stack or {}) > 0 then
    t:add('   ·   gb back', 'SeamTitle')
  end
end

-- Level 1 right pane (`Changes` tab): full prose for prose-only sections, OR all chunks stacked.
function M.overview(sec, keep_view)
  local b = st.review
  local doc = b.doc
  if not sec then
    draw.put(st.rbuf.phead, {
      row():add(' ' .. (doc and doc.title or 'Review'), 'SeamBold'),
      row(),
      row():add(' '):add(' Changes ', 'SeamTab'):add('   threads-only review · L / 3 threads', 'SeamLabel'),
    })
    draw.put(st.rbuf.pane, {
      row(),
      row():add('  This review has no Changes tour sections — it is a threads-only review.', 'SeamLabel'),
      row(),
      row():add('  Press 3 to view and manage its Threads, or gh to explore code in Seam Tree.', 'SeamPath'),
    })
    vim.wo[st.rwin.pane].wrap = true
    return
  end
  local stats = rdoc.section_stats(st.root, doc, sec)
  local pw = api.nvim_win_get_width(st.rwin.pane)
  local saved_view = keep_view and api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview) or nil

  if stats.prose_only then
    local h = row():add(' ¶ ', 'SeamTitle'):add(sec.title, 'SeamBold')
    rdraw.add_open(h, stats.moves, '   ')
    local t = row():add(' '):add(' Prose ', 'SeamTab')
    if b.level == 'prose' then
      t:add('   j / k scroll   L / H section   K / <Esc> changes', 'SeamLabel')
    else
      t:add('   J full-screen   j / k next row   L / H next section   3 threads   gr reviews', 'SeamLabel')
    end
    draw.put(st.rbuf.phead, { h, row(), t })

    local out = { row() }
    local prose = sec.body or sec.summary or ''
    if prose ~= '' then
      rdraw.add_markdown(out, prose, pw, '  ')
    end
    for _, grp in ipairs(sec.groups or {}) do
      out[#out + 1] = row()
      add_prose_group_block(out, grp, pw)
    end
    draw.put(st.rbuf.pane, out)
    vim.wo[st.rwin.pane].wrap = true
    M.restore_view(saved_view)
    S().paint()
    return
  end

  local chunks = rdoc.section_chunks(sec)
  -- a file row of the Changes tab narrows the pane to that file's chunks in the goal
  local flt = b.pane_filter
  if flt then
    chunks = vim.tbl_filter(function(en)
      return en.chunk.file == flt
    end, chunks)
    local fa, fd = 0, 0
    for _, en in ipairs(chunks) do
      local a, d = rdoc.chunk_stats(st.root, doc, en.chunk)
      fa, fd = fa + a, fd + d
    end
    stats = { chunks = #chunks, files = { flt }, add = fa, del = fd, open_threads = 0, moves = { you = 0, waiting = 0 } }
  end
  local n_folded = 0
  for _, entry in ipairs(chunks) do
    if folds.chunk_folded(folds.sec_key(sec, entry.group, entry.ci), false) then
      n_folded = n_folded + 1
    end
  end
  local h
  if flt then
    h = row():add(' ' .. rdoc.basename(flt), 'SeamBold'):add('   file in ', 'SeamLabel')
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
  rdraw.add_open(h, stats.moves, '   ')

  local t = row():add ' '
  t:add(flt and ' File in goal ' or ' All Chunks ', 'SeamTab')
  t:add('   notes: ', 'SeamLabel'):add(b.explain_mode, 'SeamTitle'):add(' (E)', 'SeamDim')
  if n_folded > 0 then
    t:add(('   ·   %d/%d folded (<S-Tab> expand)'):format(n_folded, #chunks), 'SeamRange')
  else
    t:add('   ·   <S-Tab> fold chunks', 'SeamDim')
  end
  add_fold_hints(t)
  draw.put(st.rbuf.phead, { h, row(), t })

  local out = { row() }
  if flt then
    -- nothing of the goal's own prose on a file row
  elseif folds.quiet('sec:' .. sec.id) then
    -- the section's own words hidden: `s` on its head
  elseif sec.body and sec.body ~= '' then
    rdraw.add_markdown(out, sec.body, pw, '  ')
    out[#out + 1] = row()
  elseif sec.summary and sec.summary ~= '' then
    rdraw.add_prose(out, sec.summary, pw, 'SeamTitle', 'SeamText')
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
    if not rdoc.is_prose_group(grp) then
      code_group_n = code_group_n + 1
    end
    if not has then
      -- no chunk of the file in this group
    elseif rdoc.is_prose_group(grp) then
      if not first_block then
        out[#out + 1] = row()
        out[#out + 1] = row()
      end
      first_block = false
      add_prose_group_block(out, grp, pw, folds.quiet(grp.id))
    else
      if not first_block then
        out[#out + 1] = row()
        out[#out + 1] = row()
      end
      first_block = false
      if multi_group and grp.title and grp.title ~= '' then
        local gh = row({ kind = 'group_head', sec_id = sec.id, group_id = grp.id }):add(('  %d. '):format(code_group_n), 'SeamTitle')
        rdraw.add_inline(gh, grp.title, 'SeamSection')
        out[#out + 1] = gh
        out[#out + 1] = row()
      end
      if grp.body and grp.body ~= '' and not folds.quiet(grp.id) then
        rdraw.add_prose(out, grp.body, pw, 'SeamTitle', 'SeamText')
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
          local ckey = folds.sec_key(sec, grp, ci)
          if folds.chunk_folded(ckey, false) then
            add_folded_chunk_bar(out, doc, chunk, chunk_idx, #chunks, ckey, false, {
              sec_id = sec.id,
              group_id = grp.id,
            }, '(za)')
          else
            add_chunk_block(out, doc, sec, grp, chunk, chunk_idx, #chunks, {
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
  draw.put(st.rbuf.pane, out)
  vim.wo[st.rwin.pane].wrap = true
  M.restore_view(saved_view)
  S().paint()
end

-- A prose group of a section read full-screen.
function M.prose_group(grp, keep_view)
  local pw = api.nvim_win_get_width(st.rwin.pane)
  local saved_view = keep_view and api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview) or nil
  local h = row():add(' ¶ ', 'SeamTitle'):add(grp.title, 'SeamBold')
  local t = row():add(' '):add(' Prose ', 'SeamTab'):add('   j / k scroll   K / <Esc> back', 'SeamLabel')
  draw.put(st.rbuf.phead, { h, row(), t })
  local out = { row() }
  rdraw.add_markdown(out, grp.body or '', pw, '  ')
  draw.put(st.rbuf.pane, out)
  vim.wo[st.rwin.pane].wrap = true
  M.restore_view(saved_view)
  S().paint()
end

-- Which seam views (`Types`, `Map`) apply to `orow`.
function M.chunk_modes(orow)
  local modes = { 'Explain' }
  for _, v in ipairs(views.of(orow)) do
    if v.name == 'Types' or v.name == 'Map' then
      modes[#modes + 1] = v.name
    end
  end
  return modes
end

-- Level 2 right pane: section overview, prose group, group's stacked chunks, or focused chunk (Explain / Types / Map).
function M.section(item, keep_view)
  local b = st.review
  local doc = b.doc
  local sec = active.section()
  local pw = api.nvim_win_get_width(st.rwin.pane)
  if not (item and sec) then
    return
  end

  if item.kind == 'sec_head' then
    return M.overview(sec, keep_view)
  end

  local saved_view = keep_view and api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview) or nil

  if item.kind == 'group' then
    local grp = item.group
    if rdoc.is_prose_group(grp) then
      local h = row():add(' ¶ ', 'SeamTitle'):add(grp.title, 'SeamBold')
      local t = row():add(' '):add(' Prose ', 'SeamTab'):add('   j / k move   <M-j> <M-k> scroll   K changes', 'SeamLabel')
      draw.put(st.rbuf.phead, { h, row(), t })
      local out = { row() }
      rdraw.add_markdown(out, grp.body or '', pw, '  ')
      draw.put(st.rbuf.pane, out)
      vim.wo[st.rwin.pane].wrap = true
      M.restore_view(saved_view)
      S().paint()
      return
    end

    local h = row():add((' %d. %s'):format(item.code_gi or item.gi, grp.title), 'SeamBold')
    h:add('   ' .. plural(#grp.chunks, 'chunk'), 'SeamLabel')
    local t = row():add(' '):add(' Group ', 'SeamTab')
    t:add('   notes: ', 'SeamLabel'):add(b.explain_mode, 'SeamTitle'):add(' (E)', 'SeamDim')
    add_fold_hints(t)
    draw.put(st.rbuf.phead, { h, row(), t })

    local out = { row() }
    if grp.body and grp.body ~= '' and not folds.quiet(grp.id) then
      rdraw.add_prose(out, grp.body, pw, 'SeamTitle', 'SeamText')
      out[#out + 1] = row()
    end
    for ci, chunk in ipairs(grp.chunks) do
      if ci > 1 then
        out[#out + 1] = row()
      end
      local ckey = folds.sec_key(sec, grp, ci)
      if folds.chunk_folded(ckey, false) then
        add_folded_chunk_bar(out, doc, chunk, ci, #grp.chunks, ckey, false, {
          sec_id = sec.id,
          group_id = grp.id,
        }, '(za)')
      else
        add_chunk_block(out, doc, sec, grp, chunk, ci, #grp.chunks, {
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
    draw.put(st.rbuf.pane, out)
    vim.wo[st.rwin.pane].wrap = true
    M.restore_view(saved_view)
    S().paint()
    return
  end

  -- Individual chunk row
  local grp, chunk = item.group, item.chunk
  local m = index.model()
  local orow = rindex.row(m, chunk.file, chunk.lines and chunk.lines[1] or 1, chunk.lines and chunk.lines[2] or nil, chunk.label)
  local modes = M.chunk_modes(orow)
  if not vim.tbl_contains(modes, b.pane_mode) then
    b.pane_mode = 'Explain'
  end

  local h = row():add ' '
  h:add(chunk.label or rdoc.basename(chunk.file), 'SeamBold')
  h:add('   in ', 'SeamLabel')
  draw.path(h, chunk.file, chunk.lines and chunk.lines[1] or nil)
  local ca, cd = rdoc.chunk_stats(st.root, doc, chunk)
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
  draw.put(st.rbuf.phead, { h, row(), t })

  local out = {}
  if b.pane_mode == 'Explain' then
    out[#out + 1] = row()
    add_chunk_block(out, doc, sec, grp, chunk, nil, nil, {
      pane_w = pw,
      explain_mode = b.explain_mode,
      whole_file = b.whole_file,
      show_group_body = true,
    })
    draw.put(st.rbuf.pane, out)
    vim.wo[st.rwin.pane].wrap = true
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
        height = api.nvim_win_get_height(st.rwin.pane),
        diff = true,
      }
      v.draw(out, orow, m, ds[1], ctx)
    end
    draw.put(st.rbuf.pane, out)
    vim.wo[st.rwin.pane].wrap = not (v and v.nowrap)
  end
  M.restore_view(saved_view)
  S().paint()
end

return M
