-- What is folded in a review: a chunk (in a section, or attached to a thread's message), a thread
-- under its line, on every screen that shows them; and the words `s` shows over a group's chunks.
-- The state is st.review's (`chunk_folds` by key, `folded` by thread, `fold_level`, `told`, and
-- `hushed` for a group's words on its own row, which are shown until `s` hides them).
local api = vim.api
local active = require 'seam.review.active'
local draw = require 'seam.draw'
local rdoc = require 'seam.review.doc'
local rdraw = require 'seam.review.draw'
local st = require 'seam.state'
local M = {}

--- Current fold options for `rdraw.splice_code_rows` (shared by the review's pane, screen_code, and tree views).
function M.opts()
  local b = st.review
  local folded = b and b.folded or {}
  -- with seam's pane beside a thread, the thread read on the left is one line in the pane's code
  if b and b.level == 'thread' and b.thread_id and st.screen == 'review' and st.rwin and st.rwin.mode == 'side' then
    folded = setmetatable({ [b.thread_id] = true }, { __index = folded })
  end
  return {
    fold_level = b and b.fold_level or 0,
    folded = folded,
  }
end

--- Are the words over the chunks of the group or section `id` hidden, its prose and each chunk's
--- summary: until `s` shows them; on a thread never, its words being asked for.
---@param id string|nil
---@return boolean
function M.quiet(id)
  local b = st.review
  if not b or (st.screen == 'review' and active.on_thread()) then
    return false
  end
  return not (id and b.told and b.told[id])
end

--- Are the words of the group `id` hidden on its own row of the list: there they are what the
--- row is, shown until `s` hides them.
---@param id string|nil
---@return boolean
function M.hushed(id)
  local b = st.review
  return b ~= nil and id ~= nil and b.hushed ~= nil and b.hushed[id] == true
end

--- `s` on a group's own row: its words hidden, or shown again.
---@param id string
function M.hush(id)
  local b = st.review
  if not b then
    return
  end
  b.hushed = b.hushed or {}
  b.hushed[id] = not b.hushed[id] or nil
  b.told_n = (b.told_n or 0) + 1
  active.refresh()
end

--- `s`: the words on the group `id` shown, or hidden again; `also` go the same way (a section's groups).
---@param id string
---@param also? string[]
function M.tell(id, also)
  local b = st.review
  if not b then
    return
  end
  b.told = b.told or {}
  local on = not b.told[id]
  b.told[id] = on or nil
  for _, x in ipairs(also or {}) do
    b.told[x] = on or nil
  end
  b.told_n = (b.told_n or 0) + 1
  active.refresh()
end

--- Is the chunk with `key` folded: as it was set, else `default_folded`.
---@param key string|nil
---@param default_folded boolean|nil
---@return boolean
function M.chunk_folded(key, default_folded)
  local b = st.review
  if not (b and key) then
    return default_folded == true
  end
  b.chunk_folds = b.chunk_folds or {}
  if b.chunk_folds[key] ~= nil then
    return b.chunk_folds[key]
  end
  return default_folded == true
end

--- The fold key of a section's chunk, the `ci`th of its group.
---@return string
function M.sec_key(sec, grp, ci)
  return ('sec:%s:%s:%d'):format(sec and sec.id or '_', grp and grp.id or '_', ci or 1)
end

-- Check if any message in thread `th` already attaches a chunk covering `th.file` + `th.lines`.
function M.covers_anchor(th)
  if not th.file then
    return true
  end
  local s, e = rdoc.thread_range(th)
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
function M.thread_keys(th)
  local keys = {}
  if not th then
    return keys
  end
  local s = rdoc.thread_range(th)
  if th.file and s and not M.covers_anchor(th) then
    keys[#keys + 1] = { key = th.id .. ':anchor', default_folded = false }
  end
  -- a message's chunks are its places to look: a line each until opened
  for mi, msg in ipairs(th.messages or {}) do
    for ci = 1, #(msg.chunks or {}) do
      keys[#keys + 1] = { key = ('%d:%d:%d'):format(th.id, mi, ci), default_folded = true, place = true }
    end
  end
  return keys
end

--- Fold or unfold the chunk or thread under the cursor (`want_folded`: true=close, false=open, nil=toggle).
function M.set_at(win, buf, want_folded, fallback_file)
  local b = st.review
  if not (b and b.doc) then
    return false
  end
  local cur = api.nvim_win_get_cursor(win)[1]
  local m = draw.meta(buf, cur)
  if m.chunk_key and (m.kind == 'msg_chunk_fold' or m.kind == 'chunk_head' or m.thread_page) then
    b.chunk_folds = b.chunk_folds or {}
    local cur_folded = M.chunk_folded(m.chunk_key, m.default_folded)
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
    active.refresh()
    return true
  end
  if m.thread_page then
    return false
  end
  -- the threads meant: the one the cursor is in, those whose envelope the line has, else the first on it
  local ids = {}
  if m.kind == 'thread' and m.thread_id then
    ids = { m.thread_id }
  elseif m.envelope then
    ids = m.envelope
  elseif m.kind == 'code' and m.lnum then
    local p = (m.at and m.at.path) or fallback_file
    local c = not st.threads_hidden and p and rdoc.threads_at_line(b.doc, p, m.lnum)[1] or nil
    ids = { c and c.id }
  end
  local c = ids[1] and rdoc.thread_by_id(b.doc, ids[1])
  if not c then
    return false
  end
  b.folded = b.folded or {}
  local fold = want_folded
  if fold == nil then
    fold = rdraw.thread_state(c, M.opts()) == 'expanded'
  end
  for _, id in ipairs(ids) do
    b.folded[id] = fold
  end
  active.refresh()
  M.show(win, buf, c.id, m.kind == 'thread')
  return true
end

--- After thread `id` was opened or folded: its first row in sight. A thread opens under its last
--- line, which can be below the window, and folds to its first, which can be above.
---@param win integer
---@param buf integer
---@param id integer
---@param from_it boolean the cursor was in it, so it goes along
function M.show(win, buf, id, from_it)
  if not (api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf) then
    return
  end
  for i = 1, api.nvim_buf_line_count(buf) do
    local m = draw.meta(buf, i)
    if (m.kind == 'thread' and m.thread_id == id) or vim.list_contains(m.envelope or {}, id) then
      local out = i < vim.fn.line('w0', win) or i > vim.fn.line('w$', win)
      if out or (from_it and m.kind ~= 'thread') then
        api.nvim_win_set_cursor(win, { i, 0 })
      end
      if out then
        api.nvim_win_call(win, function()
          vim.cmd 'normal! zz'
        end)
      end
      return
    end
  end
end

--- Toggle fold on the thread or message chunk under the cursor in `win` / `buf`.
function M.toggle_at(win, buf, fallback_file)
  return M.set_at(win, buf, nil, fallback_file)
end

--- Expand or collapse all chunks in the current thread OR current Changes section.
function M.all_chunks(folded)
  local b = st.review
  if not (b and b.doc) then
    return false
  end
  b.chunk_folds = b.chunk_folds or {}
  if active.on_thread() then
    local th = b.thread_id and rdoc.thread_by_id(b.doc, b.thread_id) or nil
    local keys = M.thread_keys(th)
    for _, tk in ipairs(keys) do
      b.chunk_folds[tk.key] = folded
    end
    active.refresh()
    return true
  end
  local sec = active.section()
  if not sec then
    return false
  end
  for _, entry in ipairs(rdoc.section_chunks(sec)) do
    b.chunk_folds[M.sec_key(sec, entry.group, entry.ci)] = folded
  end
  active.refresh()
  return true
end

--- Toggle fold all / expand all chunks in the current thread or Changes section (`<S-Tab>`).
--- If any chunk is collapsed, expands all; otherwise collapses all.
function M.toggle_chunks()
  local b = st.review
  if not (b and b.doc) then
    return false
  end
  if active.on_thread() then
    local th = b.thread_id and rdoc.thread_by_id(b.doc, b.thread_id) or nil
    local keys = M.thread_keys(th)
    if #keys == 0 then
      return false
    end
    local any_folded = false
    for _, tk in ipairs(keys) do
      if M.chunk_folded(tk.key, tk.default_folded) then
        any_folded = true
        break
      end
    end
    return M.all_chunks(not any_folded)
  end
  local sec = active.section()
  if not sec then
    return false
  end
  local chunks = rdoc.section_chunks(sec)
  if #chunks == 0 then
    return false
  end
  local any_folded = false
  for _, entry in ipairs(chunks) do
    if M.chunk_folded(M.sec_key(sec, entry.group, entry.ci), false) then
      any_folded = true
      break
    end
  end
  return M.all_chunks(not any_folded)
end

--- `zm` `zr`: every thread folded a level more or less; on a thread, its chunks all folded or open.
---@param delta integer
function M.step_level(delta)
  local b = st.review
  if not b then
    return
  end
  if st.screen == 'review' and active.on_thread() then
    M.all_chunks(delta > 0)
    return
  end
  st.threads_hidden = nil
  local cur = b.fold_level or 0
  local nxt = math.max(0, math.min(3, cur + delta))
  b.fold_level = nxt
  b.folded = {}
  vim.notify('seam: threads -> ' .. (rdraw.FOLD_LABELS[nxt] or tostring(nxt)), vim.log.levels.INFO)
  active.refresh()
end

--- `zT`: every thread out of the code, no mark left, or back as they were folded. For the session,
--- whichever review is chosen; the lists and the Threads tab keep them.
function M.toggle_threads()
  st.threads_hidden = not st.threads_hidden or nil
  vim.notify(st.threads_hidden and 'seam: threads hidden in the code (zT shows them)' or 'seam: threads shown in the code', vim.log.levels.INFO)
  if st.review then
    active.refresh()
  end
end

--- `zM` `zR`: every thread at `level` (0 open); at 0 the section's chunks open too.
---@param level integer
function M.set_level(level)
  local b = st.review
  if not b then
    return
  end
  if st.screen == 'review' and active.on_thread() then
    M.all_chunks(level > 0)
    return
  end
  st.threads_hidden = nil
  b.fold_level = math.max(0, math.min(3, level))
  b.folded = {}
  if level == 0 then
    local sec = active.section()
    if sec and b.chunk_folds then
      for _, entry in ipairs(rdoc.section_chunks(sec)) do
        b.chunk_folds[M.sec_key(sec, entry.group, entry.ci)] = false
      end
    end
  end
  vim.notify('seam: threads -> ' .. (rdraw.FOLD_LABELS[b.fold_level] or tostring(b.fold_level)), vim.log.levels.INFO)
  active.refresh()
end

return M
