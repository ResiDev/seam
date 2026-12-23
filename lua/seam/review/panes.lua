-- What the review draws right of its list: the head over the screen, and the pane with its own
-- head for a section, a group or one of its members, and a thread; the block a chunk is drawn
-- as, its diff with its threads on their lines and its notes marked by the numbers. A chunk with
-- no lines, a file a group lists, is its file's whole diff, the unchanged runs folded.
local api = vim.api
local active = require 'seam.review.active'
local changed = require 'seam.views.changed'
local changes = require 'seam.changes'
local draw = require 'seam.draw'
local folds = require 'seam.review.folds'
local index = require 'seam.index'
local rdoc = require 'seam.review.doc'
local rdraw = require 'seam.review.draw'
local rindex = require 'seam.review.index'
local st = require 'seam.state'
local story = require 'seam.review.story'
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

-- a group's words over its chunks, a bar down their left: markdown, its fenced code as written
local function add_group_body(out, body, pw)
  rdraw.add_markdown(out, body, pw, '  ', nil, { prefix = '▎ ', hl = 'SeamTitle' })
end

-- a listed file with no code to show, said after its path: deleted by the range, not found,
-- a folder, binary
local function add_gone(r, chunk)
  local why = not chunk.lines and rdoc.unread(st.root, active.doc(), chunk)
  if why then
    r:add('  ' .. why, why == 'deleted' and 'SeamSignDelete' or 'SeamLabel')
  end
end

local function keep_lines_for(doc, chunk, said, skip_threads, highlight_range, sec_id)
  local keep = {}
  require('seam.review.said').keep(said, keep)
  if highlight_range then
    for l = highlight_range[1], highlight_range[2] do
      keep[l] = true
    end
  end
  if not skip_threads then
    local by_line, ranges = rdoc.threads_for_file(doc, chunk.file, chunk.lines, rdoc.key(doc, chunk), sec_id)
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

local function add_folded_chunk_bar(out, doc, ch, ci, total, key, default_folded, extra_meta, hint)
  local add, del = rdoc.chunk_stats(st.root, doc, ch)
  local range_str = ch.lines and (':' .. ch.lines[1] .. (ch.lines[2] and ('-' .. ch.lines[2]) or '')) or ''
  local fm = vim.tbl_extend('force', {
    kind = 'msg_chunk_fold',
    chunk_key = key,
    default_folded = default_folded == true,
    chunk = ch,
    at = rdoc.at(st.root, doc, ch),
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
  add_gone(r, ch)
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

-- A place to look, a chunk a thread's message brings, folded: one line, its number, its label
-- in full, wrapped, then its file and lines dim. `za` opens its code here, `J` the code screen
-- on it; with seam's pane beside the thread the pane is on its lines, its notes under them.
local function add_place(out, doc, ch, ci, key, meta, pw, bar)
  local fm = vim.tbl_extend('force', {
    kind = 'msg_chunk_fold',
    place = true,
    chunk_key = key,
    default_folded = true,
    chunk = ch,
    at = rdoc.at(st.root, doc, ch),
  }, meta)
  local num = ('%d  '):format(ci)
  -- the file by its name, as a thread's place is said; an `index` file with its folder
  local name = rdoc.basename(ch.file)
  if name:match '^index%.' then
    name = ch.file:match '([^/]+/[^/]+)$' or name
  end
  local lines = ch.lines and (':' .. ch.lines[1] .. (ch.lines[2] and ch.lines[2] ~= ch.lines[1] and ('-' .. ch.lines[2]) or '')) or ''
  local loc = name .. lines
  local w = math.min(math.max(32, pw - 12), 120) - #num
  local label = rdraw.wrap_text(ch.label or rdoc.basename(ch.file), w)
  for i, line in ipairs(label) do
    local r = row(i == 1 and fm or vim.tbl_extend('force', {}, fm, { kind = 'msg_chunk_more' }))
    r:add('  '):add(bar.prefix, bar.hl)
    r:add(i == 1 and '▸ ' or '  ', 'SeamTitle')
    r:add(i == 1 and num or string.rep(' ', #num), 'SeamTitle')
    rdraw.add_inline(r, line, 'SeamText')
    out[#out + 1] = r
  end
  -- where it is, after the label when the row has room, else under it
  local last = out[#out]
  if ch.label and last.w + 2 + api.nvim_strwidth(loc) > 6 + #num + w then
    last = row(vim.tbl_extend('force', {}, fm, { kind = 'msg_chunk_more' }))
    last:add('  '):add(bar.prefix, bar.hl):add(string.rep(' ', 2 + #num))
    out[#out + 1] = last
  elseif ch.label then
    last:add '  '
  end
  if ch.label then
    last:add(loc, 'SeamLabel')
    local why = rdoc.unread(st.root, doc, ch)
    if why then
      last:add('  ' .. why, why == 'deleted' and 'SeamSignDelete' or 'SeamLabel')
    end
  elseif lines ~= '' then
    last:add(lines, 'SeamLabel')
  end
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
  local fo = folds.opts()
  local said = require 'seam.review.said'
  -- the group's words and the chunk's summary over its code hidden: `s` shows its group's.
  -- On the group's own row they are shown, until `s` hides them (`opts.quiet`)
  local quiet = opts.quiet
  if quiet == nil then
    quiet = folds.quiet(grp and grp.id)
  end
  local body = opts.show_group_body and grp and grp.body and grp.body ~= '' and grp.body or nil
  local summary = chunk.summary and chunk.summary ~= '' and chunk.summary ~= (grp and grp.body) and chunk.summary or nil
  local add, del = rdoc.chunk_stats(st.root, doc, chunk)
  local range_str = chunk.lines and (':' .. chunk.lines[1] .. (chunk.lines[2] and ('-' .. chunk.lines[2]) or '')) or ''
  local h = row {
    kind = 'chunk_head',
    sec_id = sec and sec.id or nil,
    group_id = grp and grp.id or nil,
    chunk = chunk,
    chunk_key = opts.chunk_key,
    default_folded = opts.default_folded,
    at = rdoc.at(st.root, doc, chunk),
  }
  h:add('  ▾ ', 'SeamLabel')
  if total and total > 1 then
    h:add(idx .. '/' .. total .. '  ', 'SeamDim')
  end
  draw.path(h, chunk.file)
  if range_str ~= '' then
    h:add(range_str, 'SeamLabel')
  end
  add_gone(h, chunk)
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
  -- the head tells only what is not on the screen: the words `s` shows, the notes `zn` hid
  local list = said.on() and said.of_chunk(chunk) or {}
  if quiet and (body or summary) then
    h:add('  explained (s)', 'SeamDim')
  end
  if not said.on() and #(chunk.notes or {}) > 0 then
    h:add(('  %s (zn)'):format(plural(#chunk.notes, 'note')), 'SeamDim')
  end

  if not quiet and (body or summary) then
    if body then
      add_group_body(out, body, pw)
    end
    if summary then
      rdraw.add_prose(out, summary, pw, 'SeamRange', 'SeamText')
    end
    out[#out + 1] = row()
  end

  local keep = keep_lines_for(doc, chunk, list, opts.skip_threads, opts.highlight_range, sec and sec.id)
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
      said = list,
      all_open = fo.all_open,
      folded = fo.folded,
      skip_threads = opts.skip_threads,
      highlight_range = opts.highlight_range,
      width = pw,
      indent = '       ',
      range = (not opts.whole_file) and chunk.lines or nil,
      key = kb,
      sec_id = sec and sec.id or nil,
    })
  end
end

-- a section's range at the end of its head, when it is its own
local function add_own_range(h, doc, sec)
  local r = rdoc.range(doc, sec)
  if r.own then
    M.add_range(h, r)
  end
end

--- What a range is from and to, at the end of a head; nothing for HEAD to the working tree.
---@param h table a row
---@param r seam.ReviewRange
function M.add_range(h, r)
  if not changes.is_default(r) then
    h:add('   ', 'SeamLabel'):add(changes.short(r.from), 'SeamRange'):add(' → ', 'SeamLabel')
    h:add(changes.end_name(r), r.to and 'SeamRange' or 'SeamLabel')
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
  M.add_range(h, rdoc.range(doc))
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
    M.restore_view()
    return
  end

  local glyph, badge_hl, mv_word = rdraw.move_badge(th)
  local lbl = th.label or 'note'
  local lbl_hl = rdraw.LABEL_HL[lbl] or 'SeamRange'
  local s, e = rdoc.thread_range(th)
  local ds, de = rdoc.thread_range(th, th.file)
  local at = th.file and { path = th.file, line = de or ds or e or s or 1 } or nil
  -- its chunks: the anchor's lines when no message brings them, and each message's places to
  -- look (`place`), a line each until opened
  local tkeys = folds.thread_keys(th)
  local n_chunks, n_folded, n_places, n_shut = #tkeys, 0, 0, 0
  for _, tk in ipairs(tkeys) do
    local folded = folds.chunk_folded(tk.key, tk.default_folded)
    n_folded = n_folded + (folded and 1 or 0)
    if tk.place then
      n_places = n_places + 1
      n_shut = n_shut + (folded and 1 or 0)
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
    if rdoc.adrift(th) then
      tab:add('   the code it was on has changed', 'SeamFilterHidden')
    end
    local si = rdoc.section_of_thread(doc, th)
    local sec = si and doc.sections[si] or nil
    if sec then
      tab:add('   ·   ' .. trunc(sec.title, 36), 'SeamLabel')
    end
  else
    tab:add('   general', 'SeamPath')
  end
  if n_places > 0 then
    if n_shut == n_places then
      tab:add(('   ·   %s (<S-Tab> open)'):format(plural(n_places, 'place')), 'SeamDim')
    else
      tab:add(('   ·   %d/%d places open (<S-Tab> %s)'):format(n_places - n_shut, n_places, n_folded > 0 and 'open' or 'fold'), 'SeamRange')
    end
  elseif n_chunks > 0 then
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
    local anchor_chunk = rdoc.within(doc, {
      file = th.file,
      lines = { math.max(1, s - ctx_pad), (e or s) + ctx_pad },
      label = e and e > s and ('anchored L' .. s .. '-' .. e) or ('anchored L' .. s),
    }, th)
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

  -- Conversation turns: each message its markdown (a Mermaid fence a diagram), then the places
  -- to look it brings, its chunks, a line each until opened (`za`, `zR`)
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

    -- The places to look the message brings, its chunks: a line each, folded, under the
    -- message's own bar; one opened (`za`) is its code here, as a section's chunk is drawn
    if msg.chunks and #msg.chunks > 0 then
      local bar = { prefix = '▎ ', hl = bar_hl }
      out[#out + 1] = row(head_meta):add('  '):add(bar.prefix, bar.hl)
      out[#out + 1] = row(head_meta):add('  '):add(bar.prefix, bar.hl):add('Places to look', 'SeamSection')
      local was_open = false
      for ci, ch in ipairs(msg.chunks) do
        local ckey = ('%d:%d:%d'):format(th.id, mi, ci)
        if folds.chunk_folded(ckey, true) then
          if was_open then
            out[#out + 1] = row(head_meta)
          end
          was_open = false
          add_place(out, doc, ch, ci, ckey, { thread_id = th.id, msg_idx = mi, thread_page = true }, pw, bar)
        else
          out[#out + 1] = row(head_meta)
          was_open = true
          local start_idx = #out + 1
          local hl_range = (ch.file == th.file and s) and { s, e or s } or nil
          add_chunk_block(out, doc, nil, nil, ch, ci, #msg.chunks, {
            pane_w = pw,
            whole_file = b.whole_file,
            skip_threads = true,
            highlight_range = hl_range,
            chunk_key = ckey,
            default_folded = true,
          })
          for k = start_idx, #out do
            local m = out[k].meta
            if m then
              m.thread_id = th.id
              m.msg_idx = mi
              m.thread_page = true
              m.chunk_key = ckey
              m.default_folded = true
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
  if fo.all_open then
    t:add('   ·   threads open (zM)', 'SeamRange')
  end
  if st.review and st.review.marks_off then
    t:add('   ·   notes hidden (zn)', 'SeamRange')
  end
  if st.review and #(st.review.nav_stack or {}) > 0 then
    t:add('   ·   gb back', 'SeamTitle')
  end
end

--- The pane of a section that tells how something happens, or of one group of its steps: its
--- words, the shapes, the steps in order; then the groups of files it has beside them, by title.
---@param sec table
---@param grp table|nil
---@param keep_view boolean|nil
function M.told(sec, grp, keep_view)
  local doc = st.review.doc
  local pw = api.nvim_win_get_width(st.rwin.pane)
  local saved_view = keep_view and api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview) or nil
  local stats = rdoc.section_stats(st.root, doc, sec)
  local h = row():add(' ' .. ((grp or sec).title or ''), 'SeamBold')
  if not grp then
    rdraw.add_open(h, stats.moves, '   ')
  end
  add_own_range(h, doc, sec)
  local t = row():add(' '):add(' Overview ', 'SeamTab')
  local steps = rdoc.steps(sec, grp)
  t:add(('   ·   %s   ·   J on a row goes to it'):format(plural(#steps, 'step')), 'SeamLabel')
  if #(st.review.nav_stack or {}) > 0 then
    t:add('   ·   gb back', 'SeamTitle')
  end
  draw.put(st.rbuf.phead, { h, row(), t })
  local out = {}
  story.told(out, sec, grp, pw)
  for _, g in ipairs(sec.groups or {}) do
    if not grp and #rdoc.steps(sec, g) == 0 then
      local r = row({ goto_key = 'grp:' .. g.id, at = false }):add '  '
      rdraw.add_inline(r, g.title or '', 'SeamSection')
      out[#out + 1] = r:add(#(g.chunks or {}) > 0 and ('   ' .. rdoc.members_text(g.chunks)) or '', 'SeamLabel')
    end
  end
  out[#out + 1] = row()
  draw.put(st.rbuf.pane, out)
  vim.wo[st.rwin.pane].wrap = true
  M.restore_view(saved_view)
  S().paint()
end

--- The pane of one shape of a section.
---@param sec table
---@param data seam.Data
---@param keep_view boolean|nil
function M.data(sec, data, keep_view)
  local pw = api.nvim_win_get_width(st.rwin.pane)
  local saved_view = keep_view and api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview) or nil
  local head, out = story.data(sec, data, pw)
  if #(st.review.nav_stack or {}) > 0 then
    head[3]:add('   ·   gb back', 'SeamTitle')
  end
  draw.put(st.rbuf.phead, head)
  draw.put(st.rbuf.pane, out)
  vim.wo[st.rwin.pane].wrap = true
  M.restore_view(saved_view)
  S().paint()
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

  if rdoc.is_told(sec) then
    return M.told(sec, nil, keep_view)
  end

  local chunks = rdoc.section_chunks(sec)
  local n_folded = 0
  for _, entry in ipairs(chunks) do
    if folds.chunk_folded(folds.sec_key(sec, entry.group, entry.ci), false) then
      n_folded = n_folded + 1
    end
  end
  local h = row():add(' ' .. sec.title, 'SeamBold')
  h:add('   ' .. rdoc.counts_text(stats), 'SeamLabel')
  if stats.add > 0 then
    h:add('  +' .. stats.add, 'SeamSignAdd')
  end
  if stats.del > 0 then
    h:add(' -' .. stats.del, 'SeamSignDelete')
  end
  rdraw.add_open(h, stats.moves, '   ')
  add_own_range(h, doc, sec)

  local t = row():add ' '
  t:add(stats.lined > 0 and ' All Chunks ' or ' All Files ', 'SeamTab')
  if n_folded > 0 then
    t:add(('   ·   %d/%d folded (<S-Tab> expand)'):format(n_folded, #chunks), 'SeamRange')
  else
    t:add(stats.lined > 0 and '   ·   <S-Tab> fold chunks' or '   ·   <S-Tab> fold files', 'SeamDim')
  end
  add_fold_hints(t)
  draw.put(st.rbuf.phead, { h, row(), t })

  local out = { row() }
  if folds.quiet('sec:' .. sec.id) then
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
  local multi_group = #(sec.groups or {}) > 1
  local first_block = true
  for _, grp in ipairs(sec.groups or {}) do
    if not rdoc.is_prose_group(grp) then
      code_group_n = code_group_n + 1
    end
    if rdoc.is_prose_group(grp) then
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
        -- its words hidden: `s` shows them under it
        if grp.body and grp.body ~= '' and folds.quiet(grp.id) then
          gh:add('  explained (s)', 'SeamDim')
        end
        out[#out + 1] = gh
        out[#out + 1] = row()
      end
      if grp.body and grp.body ~= '' and not folds.quiet(grp.id) then
        add_group_body(out, grp.body, pw)
        out[#out + 1] = row()
      end
      for ci, chunk in ipairs(grp.chunks) do
        if ci > 1 then
          out[#out + 1] = row()
        end
        chunk_idx = chunk_idx + 1
        local ckey = folds.sec_key(sec, grp, ci)
        if folds.chunk_folded(ckey, false) then
          add_folded_chunk_bar(out, doc, chunk, chunk_idx, #chunks, ckey, false, {
            sec_id = sec.id,
            group_id = grp.id,
          }, '(za)')
        else
          add_chunk_block(out, doc, sec, grp, chunk, chunk_idx, #chunks, {
            pane_w = pw,
            whole_file = b.whole_file,
            show_group_body = false,
            chunk_key = ckey,
            default_folded = false,
          })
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

-- Which seam views (`Types`, `Map`) apply to `orow`; before them, for a step whose code was
-- there before the range or lost lines to it, its diff, which its own view does not draw.
function M.chunk_modes(orow, chunk)
  local modes = { 'Explain' }
  if chunk and chunk.step and chunk.lines then
    local a, d = rdoc.chunk_stats(st.root, st.review.doc, chunk)
    if a + d > 0 then
      modes[2] = 'Diff'
    end
  end
  for _, v in ipairs(views.of(orow)) do
    if v.name == 'Types' or v.name == 'Outline' and (orow.kind == 'file' or orow.kind == 'dir') or v.name == 'Map' then
      modes[#modes + 1] = v.name
    end
  end
  return modes
end

-- The pane for a row of a section: the section's own head, a prose group, a group (its words
-- first, shown until `s` hides them, then each of its members), or one member alone (Explain /
-- Types / Map). The Changes list's rows of a group and of a member are drawn here too.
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
  elseif item.kind == 'data' then
    return M.data(sec, item.data, keep_view)
  elseif item.kind == 'group' and #rdoc.steps(sec, item.group) > 0 then
    return M.told(sec, item.group, keep_view)
  end

  local saved_view = keep_view and api.nvim_win_call(st.rwin.pane, vim.fn.winsaveview) or nil

  if item.kind == 'group' then
    local grp = item.group
    if rdoc.is_prose_group(grp) then
      local h = row():add(' ¶ ', 'SeamTitle'):add(grp.title, 'SeamBold')
      local t = row():add(' '):add(' Prose ', 'SeamTab')
      t:add(b.level == 'section' and '   j / k move   <M-j> <M-k> scroll   K changes' or '   J full-screen   j / k next row   <M-j> <M-k> scroll', 'SeamLabel')
      draw.put(st.rbuf.phead, { h, row(), t })
      local out = { row() }
      rdraw.add_markdown(out, grp.body or '', pw, '  ')
      draw.put(st.rbuf.pane, out)
      vim.wo[st.rwin.pane].wrap = true
      M.restore_view(saved_view)
      S().paint()
      return
    end

    -- the row is the group: its words are what it shows first, until `s` hides them
    local quiet = folds.hushed(grp.id)
    local body = grp.body and grp.body ~= '' and grp.body or nil
    local ga, gd = 0, 0
    for _, chunk in ipairs(grp.chunks) do
      local a, d = rdoc.chunk_stats(st.root, doc, chunk)
      ga, gd = ga + a, gd + d
    end
    local h = row():add(' ' .. (item.code_gi and ('%d. '):format(item.code_gi) or '') .. (grp.title or ''), 'SeamBold')
    h:add('   ' .. rdoc.members_text(grp.chunks), 'SeamLabel')
    if ga > 0 then
      h:add('  +' .. ga, 'SeamSignAdd')
    end
    if gd > 0 then
      h:add(' -' .. gd, 'SeamSignDelete')
    end
    if body and quiet then
      h:add('   explained (s)', 'SeamDim')
    end
    local t = row():add(' '):add(' Group ', 'SeamTab')
    add_fold_hints(t)
    draw.put(st.rbuf.phead, { h, row(), t })

    local out = { row() }
    if body and not quiet then
      rdraw.add_markdown(out, body, pw, '  ')
      out[#out + 1] = row()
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
          whole_file = b.whole_file,
          show_group_body = false,
          quiet = quiet,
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

  -- One member's row: a chunk, or a file
  local grp, chunk = item.group, item.chunk
  local m = index.model()
  local orow = rindex.chunk_row(m, chunk)
  local modes = M.chunk_modes(orow, chunk)
  if not vim.tbl_contains(modes, b.pane_mode) then
    b.pane_mode = 'Explain'
  end

  local h = row():add ' '
  if chunk.step then
    h:add(chunk.n .. '  ', 'SeamTitle')
  end
  h:add(chunk.label or rdoc.basename(chunk.file), 'SeamBold')
  if chunk.label or chunk.lines then
    h:add('   in ', 'SeamLabel')
    draw.path(h, chunk.file, chunk.lines and chunk.lines[1] or nil)
  elseif chunk.file:find('/', 1, true) then
    -- a file named by its own name: its folder
    h:add('   in ', 'SeamLabel')
    draw.path(h, chunk.file:match '^(.*/)')
  end
  add_gone(h, chunk)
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
  if chunk.step and (b.pane_mode == 'Explain' or b.pane_mode == 'Diff') then
    add_fold_hints(t)
    t:add(('   ·   step %d of %d'):format(chunk.n, #rdoc.steps(sec)), 'SeamLabel')
    if chunk.step.runs then
      t:add('   ·   ' .. chunk.step.runs, 'SeamRange')
    end
    local hint = b.whole_file and '   ·   D only this' or '   ·   D whole file'
    if t.w + api.nvim_strwidth(hint) < pw then
      t:add(hint, 'SeamDim')
    end
  elseif b.pane_mode == 'Explain' then
    add_fold_hints(t)
    -- a chunk's own lines or its file's diff; a file's changed lines or every line of it
    local shown = chunk.lines and (b.whole_file and 'whole file' or 'chunk only') or (b.whole_file and 'every line' or 'changed lines')
    t:add('   ·   ' .. shown .. ' (D)', 'SeamLabel')
  else
    t:add('   (<Tab> back to Explain · J code)', 'SeamDim')
  end
  draw.put(st.rbuf.phead, { h, row(), t })

  local out = {}
  local top
  if chunk.step and b.pane_mode == 'Explain' then
    top = story.step(out, sec, grp, chunk, pw, b.whole_file)
    draw.put(st.rbuf.pane, out)
    vim.wo[st.rwin.pane].wrap = true
  elseif b.pane_mode == 'Explain' or b.pane_mode == 'Diff' then
    out[#out + 1] = row()
    add_chunk_block(out, doc, sec, grp, chunk, nil, nil, {
      pane_w = pw,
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
  -- a step in its whole file opens on the step
  M.restore_view(saved_view or top and { topline = math.max(1, top - 3), lnum = top, col = 0 } or nil)
  S().paint()
end

return M
