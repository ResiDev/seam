-- The review screen's keys: those of its list and of its pane, every one listed for `?`, and the
-- status line's hints for where the cursor is.
local api = vim.api
local active = require 'seam.review.active'
local arrange = require 'seam.arrange'
local beside = require 'seam.review.beside'
local draw = require 'seam.draw'
local folds = require 'seam.review.folds'
local hints = require 'seam.hints'
local index = require 'seam.index'
local inline = require 'seam.review.inline'
local lists = require 'seam.review.lists'
local nav = require 'seam.review.nav'
local panes = require 'seam.review.panes'
local rdoc = require 'seam.review.doc'
local rdraw = require 'seam.review.draw'
local refs = require 'seam.review.refs'
local rindex = require 'seam.review.index'
local said = require 'seam.review.said'
local screen = require 'seam.review.screen'
local st = require 'seam.state'
local tabs = require 'seam.review.tabs'
local M = {}

local trunc = draw.trunc

local function S()
  return require 'seam.screen'
end

local function toggle_whole_file()
  local b = st.review
  if not b then
    return
  end
  local item = screen.item()
  local on_step = item and item.kind == 'chunk' and item.chunk.step ~= nil
  -- a step's rows are its file's when whole and its own when not, so the line read is kept by its
  -- number, never by the pane's scroll
  local pane = st.rwin.pane
  local at = on_step and draw.meta(st.rbuf.pane, api.nvim_win_get_cursor(pane)[1])
  local lnum = at and at.kind == 'code' and at.lnum
  b.whole_file = not b.whole_file
  b.shown_key = nil
  screen.update_pane(not on_step)
  for i = 1, lnum and api.nvim_buf_line_count(st.rbuf.pane) or 0 do
    local m = draw.meta(st.rbuf.pane, i)
    if m and m.kind == 'code' and m.lnum == lnum then
      api.nvim_win_set_cursor(pane, { i, 0 })
      api.nvim_win_call(pane, function()
        vim.cmd 'normal! zz'
      end)
      break
    end
  end
end

local function step_pane_mode()
  local b = st.review
  local item = screen.item()
  if not (b and (b.level == 'section' or (b.level == 'overview' and b.tab == 'changes')) and item and item.kind == 'chunk') then
    return
  end
  local orow = rindex.chunk_row(index.model(), item.chunk)
  local modes = panes.chunk_modes(orow, item.chunk)
  local idx = vim.fn.index(modes, b.pane_mode) + 1
  b.pane_mode = modes[(idx % #modes) + 1]
  b.shown_key = nil
  screen.update_pane(false)
end

--- `s`: what the review says of the group under the cursor, shown or hidden again; on a section's
--- head, of the section and each of its groups. On a group's own row its words are shown, and
--- `s` hides them or shows them again, from the list and from the pane.
---@param pane boolean  from the pane, else from the list
local function tell(pane)
  local b = st.review
  if not b or active.on_thread() then
    return
  end
  local on = b.level ~= 'prose' and screen.item() or nil
  if on and on.kind == 'group' and not rdoc.is_prose_group(on.group) then
    folds.hush(on.group.id)
    return
  end
  local sec, gid
  if pane then
    local l = api.nvim_win_get_cursor(st.rwin.pane)[1]
    for i = l, 1, -1 do
      local m = draw.meta(st.rbuf.pane, i)
      if m and m.group_id then
        gid = m.group_id
        break
      end
    end
    if not gid then
      sec = active.section()
    end
  else
    local item = screen.item()
    if item and item.group then
      gid = item.group.id
    elseif item and item.sec then
      sec = item.sec
    end
  end
  if gid then
    folds.tell(gid)
  elseif sec then
    local also = {}
    for _, g in ipairs(sec.groups or {}) do
      also[#also + 1] = g.id
    end
    folds.tell('sec:' .. sec.id, also)
  else
    vim.notify('seam: nothing is said here', vim.log.levels.INFO)
  end
end

local function scroll_pane(k)
  return function()
    if not screen.valid() then
      return
    end
    local keys = (vim.v.count > 0 and vim.v.count or '') .. vim.keycode(k)
    api.nvim_win_call(st.rwin.pane, function()
      vim.cmd('normal! ' .. keys)
    end)
    S().paint()
  end
end

local function o(buf)
  return { buffer = buf, nowait = true, silent = true }
end

local function start_general_thread()
  local b = st.review
  if not (b and b.doc) then
    return
  end
  if b.level ~= 'overview' or b.tab ~= 'threads' then
    tabs.show_threads()
  end
  api.nvim_set_current_win(st.rwin.pane)
  inline.compose(st.rwin.pane, st.rbuf.pane, { force_new = true, general = true })
end

local function toggle_goal_fold()
  local b = st.review
  local item = screen.item()
  if not (b and b.level == 'overview' and b.tab == 'changes' and item and item.sec) then
    return
  end
  b.goal_folds = b.goal_folds or {}
  b.goal_folds[item.sec.id] = not b.goal_folds[item.sec.id] or nil
  b.goal_key = 'sec:' .. item.sec.id
  screen.redraw(true, false)
end

--- The keys of the list.
---@param buf integer
function M.left(buf)
  vim.keymap.set('n', 'j', function()
    screen.step(1)
  end, o(buf))
  vim.keymap.set('n', 'k', function()
    screen.step(-1)
  end, o(buf))
  vim.keymap.set('n', '<Down>', function()
    screen.step(1)
  end, o(buf))
  vim.keymap.set('n', '<Up>', function()
    screen.step(-1)
  end, o(buf))
  -- into the pane on its first chunk; on a group's row on its first row, the group's words
  local function into_pane()
    local it = screen.item()
    nav.enter_pane(st.review.tab ~= 'threads' and not (it and it.kind == 'group'))
  end
  vim.keymap.set('n', 'l', into_pane, o(buf))
  vim.keymap.set('n', '<CR>', function()
    local it = screen.item()
    if st.review.level == 'overview' and not (st.review.tab == 'changes' and it and it.kind == 'chunk') then
      into_pane()
    else
      nav.enter()
    end
  end, o(buf))
  arrange.keys(buf)
  vim.keymap.set('n', 'za', toggle_goal_fold, o(buf))
  vim.keymap.set('n', 'J', nav.enter, o(buf))
  vim.keymap.set('n', 'K', nav.up, o(buf))
  vim.keymap.set('n', '<BS>', nav.up, o(buf))
  vim.keymap.set('n', 'L', function()
    nav.step_section(1)
  end, o(buf))
  vim.keymap.set('n', 'H', function()
    nav.step_section(-1)
  end, o(buf))
  vim.keymap.set('n', 'gc', function()
    nav.threads_tab()
  end, o(buf))
  vim.keymap.set('n', 'gb', nav.back, o(buf))
  vim.keymap.set('n', 'f', nav.cycle_filter, o(buf))
  vim.keymap.set('n', 'n', start_general_thread, o(buf))
  vim.keymap.set('n', 'c', function()
    if st.review.level == 'overview' and st.review.tab == 'threads' then
      start_general_thread()
      return
    end
    nav.enter_pane(true)
    vim.notify('seam: pick a code line (or V select a range) and press c to start a thread', vim.log.levels.INFO)
  end, o(buf))
  vim.keymap.set('n', 'r', function()
    local it = screen.item()
    if it and it.kind == 'thread_item' and it.thread then
      api.nvim_set_current_win(st.rwin.pane)
      inline.compose(st.rwin.pane, st.rbuf.pane, { force_new = false, thread = it.thread })
    end
  end, o(buf))
  vim.keymap.set('n', 'a', function()
    local it = screen.item()
    if it and it.kind == 'thread_item' and it.thread then
      inline.resolve(it.thread.id)
    end
  end, o(buf))
  vim.keymap.set('n', 't', function()
    local it = screen.item()
    if it and it.kind == 'thread_item' and it.thread then
      inline.pick_label(it.thread.id)
    end
  end, o(buf))
  vim.keymap.set('n', 'g', function()
    local it = screen.item()
    if it and it.kind == 'thread_item' and it.thread then
      nav.thread_in_changes(it.thread)
    end
  end, o(buf))
  vim.keymap.set('n', 'gp', function()
    require('seam.review.side').toggle()
  end, o(buf))
  vim.keymap.set('n', '}', function()
    screen.jump_left(1, function(it)
      return it.kind == 'group' or it.kind == 'section'
    end)
  end, o(buf))
  vim.keymap.set('n', '{', function()
    screen.jump_left(-1, function(it)
      return it.kind == 'group' or it.kind == 'section'
    end)
  end, o(buf))
  -- a row that shows an open thread's mark: on Changes a group's heading shows none, its members do
  local function marked(it)
    return not (st.review.level == 'overview' and it.kind == 'group') and lists.has_open_thread(it)
  end
  vim.keymap.set('n', ']t', function()
    screen.jump_left(1, marked)
  end, o(buf))
  vim.keymap.set('n', '[t', function()
    screen.jump_left(-1, marked)
  end, o(buf))
  vim.keymap.set('n', 's', function()
    tell(false)
  end, o(buf))
  vim.keymap.set('n', '<Tab>', step_pane_mode, o(buf))
  vim.keymap.set('n', '<S-Tab>', folds.toggle_chunks, o(buf))
  vim.keymap.set('n', 'W', toggle_whole_file, o(buf))
  vim.keymap.set('n', 'zm', function()
    folds.step_level(1)
  end, o(buf))
  vim.keymap.set('n', 'zr', function()
    folds.step_level(-1)
  end, o(buf))
  vim.keymap.set('n', 'zM', function()
    folds.set_level(3)
  end, o(buf))
  vim.keymap.set('n', 'zR', function()
    folds.set_level(0)
  end, o(buf))
  vim.keymap.set('n', 'zC', function()
    folds.all_chunks(true)
  end, o(buf))
  vim.keymap.set('n', 'zO', function()
    folds.all_chunks(false)
  end, o(buf))
  vim.keymap.set('n', 'zn', said.toggle, o(buf))
  vim.keymap.set('n', 'zT', folds.toggle_threads, o(buf))
  for _, k in ipairs { '<C-d>', '<C-u>', '<C-e>', '<C-y>' } do
    vim.keymap.set('n', k, scroll_pane(k), o(buf))
  end
  vim.keymap.set('n', '<M-j>', scroll_pane '<C-d>', o(buf))
  vim.keymap.set('n', '<M-k>', scroll_pane '<C-u>', o(buf))
  vim.keymap.set('n', 'gh', function()
    arrange.switch 'tree'
  end, o(buf))
  vim.keymap.set('n', '?', function()
    hints.open(M.all_keys())
  end, o(buf))
  vim.keymap.set('n', 'q', function()
    S().close()
  end, o(buf))
  S().goto_keys(buf)
end

--- The keys of the pane, and of its head.
---@param buf integer
function M.pane(buf)
  arrange.keys(buf)
  vim.keymap.set('n', '<Esc>', nav.leave_pane, o(buf))
  -- the right side from inside it: seam's pane beside the thread when it is up, else this one
  for k, to in pairs { ['<M-j>'] = '<C-d>', ['<M-k>'] = '<C-u>' } do
    vim.keymap.set('n', k, function()
      if require('seam.review.side').on() then
        require('seam.pane').scroll(to)()
      else
        vim.cmd('normal! ' .. (vim.v.count > 0 and vim.v.count or '') .. vim.keycode(to))
      end
    end, o(buf))
  end
  vim.keymap.set('n', '<BS>', nav.up, o(buf))
  vim.keymap.set('n', 'K', nav.up, o(buf))
  vim.keymap.set('n', 'J', nav.enter_from_pane, o(buf))
  vim.keymap.set('n', '<CR>', nav.enter_from_pane, o(buf))
  vim.keymap.set('n', 'g', function()
    local b = st.review
    if not (b and b.doc) then
      return
    end
    if active.on_thread() then
      local th = b.thread_id and rdoc.thread_by_id(b.doc, b.thread_id) or nil
      if th then
        nav.thread_in_changes(th)
      end
      return
    end
    local th = inline.target_at(st.rwin.pane, st.rbuf.pane)
    if th then
      nav.threads_tab(th.id)
    end
  end, o(buf))
  vim.keymap.set('n', 'gc', function()
    local th = inline.target_at(st.rwin.pane, st.rbuf.pane)
    nav.threads_tab(th and th.id or nil)
  end, o(buf))
  vim.keymap.set('n', 'gb', nav.back, o(buf))
  vim.keymap.set('n', 'gp', function()
    require('seam.review.side').toggle()
  end, o(buf))
  vim.keymap.set('n', '}', function()
    screen.jump_pane(1, function(m)
      return m.kind == 'chunk_head' or m.kind == 'msg_chunk_fold' or m.kind == 'prose_head' or m.kind == 'group_head'
    end)
  end, o(buf))
  vim.keymap.set('n', '{', function()
    screen.jump_pane(-1, function(m)
      return m.kind == 'chunk_head' or m.kind == 'msg_chunk_fold' or m.kind == 'prose_head' or m.kind == 'group_head'
    end)
  end, o(buf))
  vim.keymap.set('n', ']t', function()
    screen.jump_pane(1, function(m, cur_m)
      local id = rdraw.thread_on(m)
      return id ~= nil and id ~= rdraw.thread_on(cur_m)
    end)
  end, o(buf))
  vim.keymap.set('n', '[t', function()
    screen.jump_pane(-1, function(m, cur_m)
      local id = rdraw.thread_on(m)
      return id ~= nil and id ~= rdraw.thread_on(cur_m)
    end)
  end, o(buf))
  vim.keymap.set('n', ']r', function()
    refs.jump(1)
  end, o(buf))
  vim.keymap.set('n', '[r', function()
    refs.jump(-1)
  end, o(buf))
  vim.keymap.set('n', 'L', function()
    nav.step_section(1)
  end, o(buf))
  vim.keymap.set('n', 'H', function()
    nav.step_section(-1)
  end, o(buf))
  vim.keymap.set('n', 's', function()
    tell(true)
  end, o(buf))
  vim.keymap.set('n', '<Tab>', function()
    if not folds.toggle_at(st.rwin.pane, st.rbuf.pane) then
      step_pane_mode()
    end
  end, o(buf))
  vim.keymap.set('n', '<S-Tab>', folds.toggle_chunks, o(buf))
  vim.keymap.set('n', 'W', toggle_whole_file, o(buf))
  vim.keymap.set('n', 'za', function()
    folds.toggle_at(st.rwin.pane, st.rbuf.pane)
  end, o(buf))
  vim.keymap.set('n', 'zc', function()
    folds.set_at(st.rwin.pane, st.rbuf.pane, true)
  end, o(buf))
  vim.keymap.set('n', 'zo', function()
    folds.set_at(st.rwin.pane, st.rbuf.pane, false)
  end, o(buf))
  vim.keymap.set('n', 'zm', function()
    folds.step_level(1)
  end, o(buf))
  vim.keymap.set('n', 'zr', function()
    folds.step_level(-1)
  end, o(buf))
  vim.keymap.set('n', 'zM', function()
    folds.set_level(3)
  end, o(buf))
  vim.keymap.set('n', 'zR', function()
    folds.set_level(0)
  end, o(buf))
  vim.keymap.set('n', 'zC', function()
    folds.all_chunks(true)
  end, o(buf))
  vim.keymap.set('n', 'zO', function()
    folds.all_chunks(false)
  end, o(buf))
  vim.keymap.set('n', 'zn', said.toggle, o(buf))
  vim.keymap.set('n', 'zT', folds.toggle_threads, o(buf))
  vim.keymap.set('n', ']n', function()
    beside.step(1)
  end, o(buf))
  vim.keymap.set('n', '[n', function()
    beside.step(-1)
  end, o(buf))
  vim.keymap.set('n', 'n', start_general_thread, o(buf))
  vim.keymap.set('n', 'c', function()
    local b = st.review
    local cur = api.nvim_win_get_cursor(st.rwin.pane)[1]
    local m = draw.meta(st.rbuf.pane, cur)
    if active.on_thread() and m.kind ~= 'code' then
      start_general_thread()
      return
    end
    local _, anchor, anchor_row = inline.target_at(st.rwin.pane, st.rbuf.pane)
    inline.compose(st.rwin.pane, st.rbuf.pane, { force_new = true, anchor = anchor, anchor_row = anchor_row })
  end, o(buf))
  vim.keymap.set('n', 'r', function()
    local c, anchor, cur = inline.target_at(st.rwin.pane, st.rbuf.pane)
    if not c then
      vim.notify('seam: no thread here to reply to (press c to start one)', vim.log.levels.INFO)
      return
    end
    inline.compose(st.rwin.pane, st.rbuf.pane, { force_new = false, thread = c, anchor = anchor, anchor_row = cur })
  end, o(buf))
  vim.keymap.set('x', 'c', function()
    inline.visual_compose(st.rwin.pane, st.rbuf.pane)
  end, o(buf))
  vim.keymap.set('n', 'e', function()
    inline.edit_at(st.rwin.pane, st.rbuf.pane)
  end, o(buf))
  vim.keymap.set('n', 'd', function()
    inline.delete_at(st.rwin.pane, st.rbuf.pane)
  end, o(buf))
  vim.keymap.set('n', 'a', function()
    local c = inline.target_at(st.rwin.pane, st.rbuf.pane)
    if not c then
      vim.notify('seam: put cursor on a thread or anchored line to accept', vim.log.levels.INFO)
      return
    end
    inline.resolve(c.id)
  end, o(buf))
  vim.keymap.set('n', 't', function()
    local c = inline.target_at(st.rwin.pane, st.rbuf.pane)
    if not c then
      vim.notify('seam: put cursor on a thread or anchored line to pick a label', vim.log.levels.INFO)
      return
    end
    inline.pick_label(c.id)
  end, o(buf))
  -- no `gh` here: on the right it is the user's own window key
  vim.keymap.set('n', '?', function()
    hints.open(M.all_keys())
  end, o(buf))
  vim.keymap.set('n', 'q', function()
    S().close()
  end, o(buf))
  S().goto_keys(buf)
end

--- Every key where the cursor is, grouped, for `?`.
function M.all_keys()
  local b = st.review
  if screen.in_pane() then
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
          { 'za / zc / zo / <Tab>', "toggle / collapse / expand the chunk or thread under the cursor; a thread's place to look, its code here" },
          { '<S-Tab>', 'toggle fold all / expand all chunks in current thread or section' },
          { 'zR / zM / zC / zO', 'expand / collapse all chunks or inline threads' },
          { 'zm / zr', 'step inline thread fold level' },
          { 'zn', "the review's marks by the line numbers hidden, or shown again" },
          { 'zT', 'every thread under the lines of code hidden, or shown again' },
        },
      },
      {
        'Navigation',
        {
          { '} {', 'jump to next / previous chunk, group, or prose block' },
          { ']t [t', 'jump to next / previous inline thread' },
          { ']n [n', 'the next / previous line the review says something of, its note beside it' },
          { 'g', 'in Threads: jump to this thread in Changes; in Changes: open thread in Threads' },
          { 'gb', 'jump back to where you came from (e.g. Changes -> Thread)' },
          { 'gp', 'a thread with the pane beside it, on the name under the cursor; again, gone' },
          { '<M-j> <M-k>', 'scroll the pane beside the thread, the cursor staying in it' },
          { 'J / <CR>', 'on a step or data named in words: the list on it (gb back)' },
          { 'J / <CR>', 'a place to look or a line of code: seam Code on it (K returns); a folded chunk opened; a thread full-screen' },
          { '2 / 3 / gc', 'switch to Changes / Threads tab' },
          { 'W', 'chunk vs whole file' },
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
          { 'gp', 'open it full-screen with the pane beside it, on the name under the cursor' },
          { 'L H', 'next / previous thread by its number, #1 #2 #3, round the ends' },
          { 'l / <CR>', 'enter the thread pane to read chunks, reply, edit or jump to code' },
          { 'n / c', 'start a new general (unanchored) thread (<C-l> picks label)' },
          { 'r', 'reply inline to highlighted thread' },
          { 'a', 'accept (resolve) or reopen highlighted thread' },
          { 't', 'pick label on highlighted thread (b/f/d/q/e/s/n)' },
          { 'g', 'jump to highlighted thread inside Changes (gb returns here)' },
          { '<S-Tab> / zR / zM', 'toggle / expand / collapse all chunks in highlighted thread' },
          { 'f', 'cycle filter: all -> your turn -> waiting -> open -> accepted' },
          { 'H / 2', 'switch back to Changes tab' },
          { 'gr', 'the reviews: choose or clear the active one' },
        },
      },
    }
  end
  if b and b.level == 'overview' then
    return {
      {
        'Changes Tab',
        {
          { 'j k', 'move across sections, their data, their steps and files (the row shows live on right)' },
          { 'l / <CR>', 'enter right pane to read & start/reply to inline threads; <CR> on a file or chunk as J' },
          { 'J', "a step, file or chunk: seam Code on it (K returns); data: its type's declaration; a group: on its first; a section: its Groups & Chunks" },
          { '<Tab> / W', "a step's Explain, its Diff, Types, Map · only its code or its whole file" },
          { '} {', 'next / previous group or section' },
          { '3 / gc', 'switch to Threads tab' },
          { 'L H', 'next / previous section, round the ends' },
          { 'za', 'fold the section the row is in to one line, or open it' },
          { 'gr', 'the reviews: choose or clear the active one' },
          { 's', "a group's explanation: on its own row hidden or shown again, on a file or chunk shown or hidden" },
          { 'zn / zm / zr', 'the marks by the line numbers hidden or shown · fold threads' },
          { ']t [t', 'jump to next / previous row with open threads' },
        },
      },
      {
        'Pane & Seam',
        {
          { '<C-d> <C-u> <M-j> <M-k>', 'scroll the right pane' },
          { '1 / gh', 'switch to seam Tree screen (gb returns here); in the pane gh is left to your own keys' },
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
        { 'j k', 'move across groups & chunks' },
        { '} {', 'jump to next / previous group' },
        { 'l', 'enter right pane to start/reply to inline threads on any line or range' },
        { 'J / <CR>', 'open seam Code screen on this chunk (K returns here)' },
        { 'K / <BS>', 'back to Changes tab' },
        { 'L H', 'next / previous section' },
        { '<Tab>', 'cycle right pane: Explain · Types · Map' },
        { 'gc / 3', 'switch to Threads tab' },
        { 's', "on a group's row its words hidden or shown · on a member's, the group's words over it" },
        { 'zn / zm / zr', 'the marks by the line numbers hidden or shown · fold threads' },
        { '<S-Tab> / W', 'toggle fold all chunks · chunk vs whole-file diff' },
      },
    },
  }
end

--- The status line: where the cursor is on the left, the keys that act there on the right.
---@return string
function M.status()
  local b = st.review
  if not b then
    return ''
  end
  local has_back = #(b.nav_stack or {}) > 0
  -- in seam's pane beside a thread: its own keys, as beside the code
  local side = require 'seam.pane'
  if side.inside() then
    local th = b.thread_id and rdoc.thread_by_id(b.doc, b.thread_id) or nil
    return hints.status(side.said(th and ('thread #%d'):format(th.id) or 'thread'), { side.hints 'thread' }, 0)
  end
  if screen.in_pane() then
    local pref = refs.at(st.rwin.pane, st.rbuf.pane)
    if active.on_thread() then
      local th = b.thread_id and rdoc.thread_by_id(b.doc, b.thread_id) or nil
      local left = th and ('thread #%d %s · %s'):format(th.id, (rdraw.label(th.label)), rdoc.thread_loc(th, false)) or 'thread'
      local g2 = { { 'J', pref and trunc(pref.text, 22) or 'code' }, { ']r [r', 'ref' } }
      -- on a place to look: the code screen on its lines, unless a reference is under the
      -- cursor, and its code opened here
      local cm = draw.meta(st.rbuf.pane, api.nvim_win_get_cursor(st.rwin.pane)[1])
      if cm.place then
        local _, exact = refs.at(st.rwin.pane, st.rbuf.pane)
        g2[1] = { 'J', exact and pref and trunc(pref.text, 22) or 'its code' }
        table.insert(g2, 2, { 'za', 'open here' })
      end
      -- a tour: more than one chunk to step through
      if th and #folds.thread_keys(th) > 1 then
        g2[#g2 + 1] = { '} {', 'step' }
      end
      if b.level == 'thread' then
        g2[#g2 + 1] = { 'H/L', 'thread' }
      end
      g2[#g2 + 1] = { 'gp', 'pane' }
      if has_back then
        g2[#g2 + 1] = { 'gb', 'back' }
      end
      return hints.status(left, {
        { { 'r', 'reply' }, { 'e/d', 'edit/del' }, { 'a', 'accept' }, { 't', 'label' } },
        g2,
        { { b.level == 'thread' and 'K / <Esc>' or '<Esc>', 'threads' }, { '?', 'keys' }, 'q' },
        { { 'g', 'changes' }, { '<S-Tab>', 'places' } },
      }, 0)
    end
    if b.level == 'prose' then
      local sec = active.section()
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
      g1[#g1 + 1] = { '3', 'threads' }
      if has_back then
        g1[#g1 + 1] = { 'gb', 'back' }
      end
      return hints.status(left, {
        g1,
        { { 'K / <Esc>', b.prose_return == 'section' and 'section' or 'changes' }, { '?', 'keys' }, 'q' },
      }, 0)
    end
    local _, anchor = inline.target_at(st.rwin.pane, st.rbuf.pane)
    local loc = anchor and anchor.file and (rdoc.basename(anchor.file) .. (anchor.lines and (':' .. anchor.lines[1]) or '')) or 'prose'
    local fl = rdraw.FOLD_LABELS[b.fold_level or 0] or ''
    local left = ('pane · %s'):format(loc) .. (b.fold_level and b.fold_level ~= rdraw.FOLDED and ('  [threads %s]'):format(fl) or '')
    local g2 = { { '<S-Tab>', 'chunks' }, { ']t [t', 'thread' }, { ']r [r', 'ref' } }
    if #said.stops(st.rbuf.pane) > 0 then
      table.insert(g2, 1, { ']n [n', 'note' })
    elseif b.marks_off then
      table.insert(g2, 1, { 'zn', 'notes' })
    end
    table.insert(g2, 1, { 's', 'explain' })
    if draw.meta(st.rbuf.pane, api.nvim_win_get_cursor(st.rwin.pane)[1]).envelope then
      table.insert(g2, 1, { 'za', 'thread' })
    end
    if has_back then
      g2[#g2 + 1] = { 'gb', 'back' }
    else
      g2[#g2 + 1] = { '3', 'threads' }
    end
    return hints.status(left, {
      { { 'c / V+c', 'new thread' }, { 'r', 'reply' }, { 'a', 'accept' }, { 't', 'label' }, { 'J', pref and trunc(pref.text, 20) or 'code' } },
      g2,
      { { '<Esc>', 'left' }, { '?', 'keys' }, 'q' },
    }, 0)
  end
  if b.level == 'overview' and b.tab == 'threads' then
    local flt = active.FILTER_LABELS[b.thread_filter or 'all'] or 'all'
    local mc = rdoc.move_counts(b.doc.threads)
    local left = ('threads (%s) · %d your turn · %d waiting'):format(flt, mc.you, mc.waiting)
    return hints.status(left, {
      { { 'l / <CR>', 'open' }, { 'n', 'new thread' }, { 'r', 'reply' }, { 'a', 'accept' }, { 't', 'label' }, { 'f', 'filter' } },
      { { '1 2 3', 'tabs' }, { 'gr', 'reviews' } },
      { { '?', 'keys' }, 'q' },
    }, 0)
  end
  if b.level == 'overview' then
    local item = screen.item()
    local title = item and item.sec and item.sec.title or ''
    local is_prose = item and item.sec and rdoc.is_prose_section(item.sec)
    local left = ('changes · %s'):format(trunc(title, 34))
    local on_group = item and item.kind == 'group'
    local on_code = item and (item.kind == 'chunk' or (on_group and not rdoc.is_prose_group(item.group)))
    local on_told = item and item.kind == 'section' and rdoc.is_told(item.sec)
    local g1 = {
      {
        item and item.kind == 'chunk' and 'J / <CR>' or 'J',
        on_code and 'code' or item and item.kind == 'data' and 'its type' or (is_prose or on_group or on_told) and 'read' or 'groups',
      },
      { 'l', 'pane' },
      { 'za', 'fold' },
    }
    return hints.status(left, {
      g1,
      { { '1 2 3', 'tabs' }, { 'gr', 'reviews' } },
      { { 's', 'explain' }, { '?', 'keys' }, 'q' },
    }, 0)
  end
  local item = screen.item()
  local where = item and (item.kind == 'chunk' and rdoc.basename(item.chunk.file) or item.kind == 'group' and item.group.title or 'section') or ''
  local left = ('section %d/%d · %s'):format(b.sec_idx, #b.doc.sections, trunc(where, 30))
  return hints.status(left, {
    { { 'l', 'pane' }, { 'J', 'code' }, { 'K', 'changes' }, { 'L H', 'section' } },
    { { '<Tab>', 'view' }, { '3', 'threads' }, { 'zm/zr', 'fold' } },
    { { 'gh', 'tree' }, { '?', 'keys' }, 'q' },
  }, 0)
end

return M
