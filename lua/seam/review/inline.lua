-- Threads written from code, on any screen that shows it (the review's pane, the tree's pane, the
-- code screen): which thread and which lines the cursor is on, and a thread started, replied to,
-- edited, deleted, labelled and accepted there, in place (seam.review.compose).
local api = vim.api
local active = require 'seam.review.active'
local code = require 'seam.code'
local compose = require 'seam.review.compose'
local draw = require 'seam.draw'
local folds = require 'seam.review.folds'
local rdoc = require 'seam.review.doc'
local rdraw = require 'seam.review.draw'
local st = require 'seam.state'
local M = {}

local row, trunc = draw.row, draw.trunc

-- is `buf` the review screen's pane, where a thread shown full-screen is the one meant? The tree's
-- pane and the code screen call in here too, and the review screen may never have been opened
local function review_pane(buf)
  return st.rbuf ~= nil and buf == st.rbuf.pane
end

-- line `line` as the file reads by `key`: its path, or the version of it a row is of
local function snippet_at(key, line)
  if not (key and line) then
    return nil
  end
  local f = code.file(key)
  local s = f and f.lines and f.lines[line]
  return s and vim.trim(s) or nil
end

local function thread_last_row(buf, thread_id, hint_row)
  local n = api.nvim_buf_line_count(buf)
  local found = nil
  local start_scan = math.max(1, (hint_row or 1) - 40)
  local end_scan = math.min(n, (hint_row or n) + 80)
  for i = start_scan, end_scan do
    local m = draw.meta(buf, i)
    if m.thread_id == thread_id and m.msg_idx then
      found = i
    end
  end
  if found then
    return found
  end
  for i = 1, n do
    local m = draw.meta(buf, i)
    if m.thread_id == thread_id and (m.msg_idx or not m.thread_page) then
      found = i
    end
  end
  return found
end

local function message_buf_rows(buf, thread_id, msg_idx)
  local n = api.nvim_buf_line_count(buf)
  local s, e = nil, nil
  for i = 1, n do
    local m = draw.meta(buf, i)
    if m.thread_id == thread_id and m.msg_idx == msg_idx and (not m.thread_page or m.msg_body) then
      s = s or i
      e = i
    elseif s then
      break
    end
  end
  return s, e
end

--- No thread to act on where the cursor is: `say`.
---@param say string
function M.none(say)
  vim.notify('seam: ' .. say, vim.log.levels.INFO)
end

-- Resolve thread + anchor at cursor in any seam code/pane buffer (`win`, `buf`).
function M.target_at(win, buf, fallback_file)
  local b = st.review
  if not (b and b.doc) then
    return nil, nil, 1
  end
  local cur = api.nvim_win_get_cursor(win)[1]
  local meta = draw.meta(buf, cur)
  local sec = active.section()

  -- On Threads tab or full-screen Thread view: code lines inside an attached chunk anchor a NEW thread
  -- to that code line, while the active thread itself is returned as `th` for `r`/`a`/`t`!
  if active.on_thread() and review_pane(buf) then
    local active_th = b.thread_id and rdoc.thread_by_id(b.doc, b.thread_id) or nil
    if meta.kind == 'code' and meta.at and meta.at.path and meta.lnum then
      local snip = snippet_at(meta.key or meta.at.path, meta.lnum)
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
          lines = { rdoc.thread_range(active_th) },
          from = active_th.from,
          to = active_th.to,
          section = active_th.section,
          group = active_th.group,
        } or nil,
        cur
    end
  end

  if meta.kind == 'thread' and meta.thread_id then
    local c = rdoc.thread_by_id(b.doc, meta.thread_id)
    if c then
      return c,
        c.file and {
          file = c.file,
          lines = { rdoc.thread_range(c) },
          from = c.from,
          to = c.to,
          section = c.section,
          group = c.group,
        } or nil,
        cur
    end
  end

  local path = (meta.at and meta.at.path) or fallback_file
  local line, key = meta.lnum or (meta.at and meta.at.line), meta.key
  if not meta.lnum and meta.chunk and meta.chunk.file == path then
    line, key = rdoc.first_line(st.root, b.doc, meta.chunk), rdoc.key(b.doc, meta.chunk)
  end
  if path and line then
    local existing = rdoc.threads_at_line(b.doc, path, line, key, meta.sec_id)
    local open_c
    for _, c in ipairs(existing) do
      if (c.status or 'open') == 'open' then
        open_c = c
        break
      end
    end
    local snip = snippet_at(key or path, line)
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
function M.compose(win, buf, opts)
  opts = opts or {}
  local b = st.review
  if not (b and b.doc) then
    return
  end
  local existing = (not opts.force_new) and opts.thread or nil
  local anchor = opts.anchor
  local general = opts.general == true
  if not existing and not general and not (anchor and anchor.file) then
    vim.notify('seam: move cursor onto a code line (l) to start an anchored thread, or press n in Threads', vim.log.levels.INFO)
    return
  end

  local cur = opts.anchor_row or api.nvim_win_get_cursor(win)[1]
  local indent = opts.indent or (review_pane(buf) and '       ' or '      ')

  if existing then
    local on_thread_page = active.on_thread() and review_pane(buf)
    if not rdraw.thread_open(existing, folds.opts()) and not on_thread_page then
      b.folded = b.folded or {}
      b.folded[existing.id] = false
      active.refresh()
    end
    local last_row = thread_last_row(buf, existing.id, cur) or cur
    local use_indent = on_thread_page and '  ' or indent
    local label = ('reply #%d (%s)'):format(existing.id, rdoc.thread_loc(existing, false))
    compose.open {
      win = win,
      buf = buf,
      anchor_row = last_row,
      indent = use_indent,
      header_prefix = on_thread_page and '▎ ' or '   │ ',
      label = label,
      hint = 'send',
      on_save = function(body)
        rdoc.reply_thread(b.doc, existing.id, body)
        vim.notify('seam: replied to #' .. existing.id .. ' (waiting on agent)', vim.log.levels.INFO)
        active.refresh()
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
      labels = rdoc.LABELS,
      label_kind = 'question',
      label = 'new general thread',
      hint = 'send',
      on_save = function(body, label_kind)
        local th = rdoc.add_thread(b.doc, {}, body, { label = label_kind or 'question' })
        b.level = 'overview'
        b.tab = 'threads'
        b.thread_id = th.id
        vim.notify(('seam: started [%s] thread #%d'):format(th.label, th.id), vim.log.levels.INFO)
        active.refresh()
      end,
    }
    return
  end

  local s = anchor.lines and anchor.lines[1] or 1
  local e = anchor.lines and (anchor.lines[2] or s) or s
  local loc = rdoc.basename(anchor.file) .. (e > s and (':' .. s .. '-' .. e) or (':' .. s))
  local compose_lbl = loc
  if st.screen ~= 'review' and b.doc and b.doc.title then
    compose_lbl = loc .. '  ·  ' .. trunc(b.doc.title, 28)
  end
  compose.open {
    win = win,
    buf = buf,
    anchor_row = cur,
    highlight_rows = opts.highlight_rows or { cur, cur },
    indent = indent,
    header_prefix = '╰─ ● ',
    labels = rdoc.LABELS,
    label_kind = 'note',
    label = compose_lbl,
    hint = 'send',
    on_save = function(body, label_kind)
      local th = rdoc.add_thread(b.doc, anchor, body, { label = label_kind or 'note' })
      vim.notify(('seam: started [%s] thread #%d on %s'):format(th.label, th.id, loc), vim.log.levels.INFO)
      active.refresh()
    end,
  }
end

--- `c`: a thread on the code line under the cursor in `win`, a review picked first when none is on.
---@param win integer
---@param buf integer
---@param file string|nil the file of a row that names none
function M.start(win, buf, file)
  active.ensure(function()
    local _, anchor, cur = M.target_at(win, buf, file)
    if not anchor then
      vim.notify('seam: move cursor onto a code line to start a thread', vim.log.levels.INFO)
      return
    end
    M.compose(win, buf, { force_new = true, anchor = anchor, anchor_row = cur })
  end)
end

--- `c` in visual mode: the same on the code lines selected.
---@param win integer
---@param buf integer
---@param fallback_file string|nil the file of a row that names none
function M.visual_compose(win, buf, fallback_file)
  local v1 = vim.fn.line 'v'
  local v2 = vim.fn.line '.'
  local r_start, r_end = math.min(v1, v2), math.max(v1, v2)
  api.nvim_feedkeys(api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
  active.ensure(function()
    local file, key, min_l, max_l, buf_from, buf_to, sec_id, group_id
    for l = r_start, r_end do
      local m = draw.meta(buf, l)
      if m.kind == 'code' and m.lnum then
        local p = (m.at and m.at.path) or fallback_file
        if p and (not file or file == p) then
          file = p
          key = key or m.key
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

    -- off the review's own screen the section last read there says nothing of these lines
    local sec = review_pane(buf) and active.section()
    M.compose(win, buf, {
      force_new = true,
      anchor = {
        file = file,
        lines = { min_l, max_l },
        from = snippet_at(key or file, min_l),
        to = snippet_at(key or file, max_l),
        section = sec_id or (sec and sec.id or nil),
        group = group_id,
      },
      anchor_row = buf_to,
      highlight_rows = { buf_from, buf_to },
    })
  end)
end

--- `]t` `[t` beside code: the cursor on the head of the next thread in `win`, or with `d` -1 the one before.
---@param win integer
---@param buf integer
---@param d integer
function M.step_thread(win, buf, d)
  local n = api.nvim_buf_line_count(buf)
  local cur = api.nvim_win_get_cursor(win)[1]
  local cur_cid = rdraw.thread_on(draw.meta(buf, cur))
  local i = cur + d
  while i >= 1 and i <= n do
    local m = draw.meta(buf, i)
    local id = rdraw.thread_on(m)
    if id and id ~= cur_cid then
      while m.kind == 'thread' and i > 1 and draw.meta(buf, i - 1).thread_id == m.thread_id do
        i = i - 1
      end
      api.nvim_win_set_cursor(win, { i, 0 })
      vim.cmd 'normal! zz'
      return
    end
    i = i + d
  end
end

local function own_message_at(win, buf)
  local b = st.review
  if not (b and b.doc) then
    return nil, nil, 'no review loaded'
  end
  local cur = api.nvim_win_get_cursor(win)[1]
  local m = draw.meta(buf, cur)
  local cid = m.thread_id
  if not cid and active.on_thread() and review_pane(buf) then
    cid = b.thread_id
  end
  if not cid then
    return nil, nil, 'move cursor onto a thread message'
  end
  local c = rdoc.thread_by_id(b.doc, cid)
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
  local b = st.review
  if not rdraw.thread_open(c, folds.opts()) and not (active.on_thread() and review_pane(buf)) then
    b.folded = b.folded or {}
    b.folded[c.id] = false
    active.refresh()
  end
  local sr, er = message_buf_rows(buf, c.id, mi)
  if not sr then
    vim.notify('seam: your last message in #' .. c.id .. ' is not shown here, J opens the thread', vim.log.levels.INFO)
    return
  end
  local meta = draw.meta(buf, sr)
  local indent = meta.thread_page and '  ' or (review_pane(buf) and '       ' or '      ')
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
      rdoc.edit_message(b.doc, c.id, mi, body)
      vim.notify('seam: updated message in #' .. c.id, vim.log.levels.INFO)
      active.refresh()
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
  -- from the thread's heading it is your last message: gone only when it is there to be read
  if not message_buf_rows(buf, c.id, mi) then
    vim.notify('seam: your last message in #' .. c.id .. ' is not shown here, J opens the thread', vim.log.levels.INFO)
    return
  end
  local deleted, removed = rdoc.delete_message(st.review.doc, c.id, mi)
  if deleted then
    vim.fn.setreg('"', deleted)
    if removed then
      vim.notify('seam: deleted thread #' .. c.id .. ' (saved in unnamed register)', vim.log.levels.INFO)
    else
      vim.notify('seam: deleted message in #' .. c.id .. ' (saved in unnamed register)', vim.log.levels.INFO)
    end
    active.refresh()
  end
end

--- Open a compact floating label picker with single-key shortcuts (`b/f/d/q/e/s/n`) and `j/k` + `<CR>`.
function M.pick_label(thread_id)
  local b = st.review
  local th = b and b.doc and thread_id and rdoc.thread_by_id(b.doc, thread_id) or nil
  if not th then
    return
  end
  local back_win = api.nvim_get_current_win()
  local cur_lbl = th.label or 'note'
  local meta_list = rdoc.LABEL_META
  local rows = {}
  local cur_idx = 1
  for i, item in ipairs(meta_list) do
    local on = item.name == cur_lbl
    if on then
      cur_idx = i
    end
    local r = row()
    r:add(on and ' ● ' or '   ', on and 'SeamTitle' or 'SeamLabel')
    r:add(item.key, 'SeamKey')
    r:add '  '
    r:add((rdraw.label(item.name)), rdraw.LABEL_HL[item.name])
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
    local lbl = rdoc.set_label(b.doc, thread_id, name)
    if lbl then
      vim.notify(('seam: thread #%d label -> [%s]'):format(thread_id, lbl), vim.log.levels.INFO)
      active.refresh()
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

-- On the Threads tab or in a thread read full-screen, the thread the cursor moves on to when
-- `thread_id` is accepted: the top of the pile, the first open one the list has, those yours to
-- answer before those waiting on the agent.
local function next_open(thread_id)
  local b = st.review
  if not (st.screen == 'review' and active.on_thread() and b.thread_id == thread_id) then
    return nil
  end
  for _, t in ipairs(active.threads()) do
    if t.id ~= thread_id and rdoc.whose_move(t) ~= 'accepted' then
      return t.id
    end
  end
  return nil
end

--- Toggle accept (resolved) / reopen on `thread_id` and refresh whichever screen is active. On the
--- Threads tab an accepted thread joins the accepted and the cursor moves on to the top of the pile.
function M.resolve(thread_id)
  local b = st.review
  if not (b and b.doc and thread_id) then
    return
  end
  local nxt = next_open(thread_id)
  local status = rdoc.toggle_resolve(b.doc, thread_id)
  if status then
    vim.notify(('seam: thread #%d %s'):format(thread_id, status == 'resolved' and 'accepted' or 'reopened'), vim.log.levels.INFO)
    local moved = status == 'resolved' and nxt ~= nil
    if moved then
      b.thread_id = nxt
    end
    active.refresh()
    -- the thread moved on to is read from its top, not where the accepted one was scrolled
    local rs = require 'seam.review.screen'
    if moved and st.screen == 'review' and rs.valid() then
      api.nvim_win_call(st.rwin.pane, function()
        api.nvim_win_set_cursor(0, { 1, 0 })
        vim.fn.winrestview { topline = 1 }
      end)
      require('seam.screen').paint()
    end
  end
end

return M
