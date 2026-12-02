-- What is folded in a review: a chunk (in a section, or attached to a thread's message), a thread
-- under its line, the inline notes, on every screen that shows them. The state is st.review's
-- (`chunk_folds` by key, `folded` by thread, `fold_level`, `notes_folded`).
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
  -- the words beside the code (seam.review.explain): a thread its mark on its line there unless opened
  local lv = b and b.fold_level or 0
  if require('seam.review.explain').beside() then
    lv = 3
  end
  return {
    fold_level = lv,
    folded = folded,
    notes_folded = M.hidden(),
  }
end

--- Are the review's own words hidden, its prose and its notes: as `zn` last set them, else
--- hidden everywhere but in a thread, whose words were asked for.
---@return boolean
function M.hidden()
  local b = st.review
  if not b then
    return false
  end
  if b.notes_folded ~= nil then
    return b.notes_folded
  end
  return not (st.screen == 'review' and active.on_thread())
end

--- Are the words on the group or section `id` hidden: `s` shows one's while the rest stay hidden.
---@param id string|nil
---@return boolean
function M.quiet(id)
  if not M.hidden() then
    return false
  end
  local b = st.review
  return not (id and b.told and b.told[id])
end

--- `s`: the words on the group `id` shown, or hidden again; `also` go the same way (a section's groups).
---@param id string
---@param also? string[]
function M.tell(id, also)
  local b = st.review
  if not b then
    return
  end
  if not M.hidden() then
    vim.notify('seam: every explanation is shown; zn hides them', vim.log.levels.INFO)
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
  local total_msgs = #(th.messages or {})
  for mi, msg in ipairs(th.messages or {}) do
    local replied = mi < total_msgs
    for ci = 1, #(msg.chunks or {}) do
      keys[#keys + 1] = { key = ('%d:%d:%d'):format(th.id, mi, ci), default_folded = replied }
    end
  end
  return keys
end

--- Fold or unfold the chunk, thread, or inline AI note under cursor (`want_folded`: true=close, false=open, nil=toggle).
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
  if (m.kind == 'annotation' or m.kind == 'review_prose') and require('seam.review.explain').beside() then
    return require('seam.review.explain').toggle_item(m, want_folded)
  end
  if m.kind == 'annotation' or m.kind == 'review_prose' then
    if want_folded == nil or want_folded ~= M.hidden() then
      M.toggle_notes()
    end
    return true
  end
  if m.thread_page then
    return false
  end
  local c = nil
  if m.kind == 'thread' and m.thread_id then
    c = rdoc.thread_by_id(b.doc, m.thread_id)
  elseif m.kind == 'code' and m.lnum then
    local p = (m.at and m.at.path) or fallback_file
    if p then
      local list = rdoc.threads_at_line(b.doc, p, m.lnum)
      c = list[1]
      if not c and M.hidden() and #rdoc.notes_for_file(b.doc, p, { m.lnum, m.lnum }) > 0 then
        if want_folded == nil or want_folded == false then
          M.toggle_notes()
        end
        return true
      end
    end
  end
  if not c then
    return false
  end
  b.folded = b.folded or {}
  local cur_state = rdraw.thread_state(c, M.opts())
  local fold = want_folded
  if fold == nil then
    fold = cur_state == 'expanded'
  end
  local hide = fold and require('seam.review.explain').beside()
  if hide then
    -- beside the code a thread folded is its mark on its line again, not a line of its own
    b.folded[c.id] = nil
  else
    b.folded[c.id] = fold
  end
  active.refresh()
  -- folded from one of its own rows, those are gone: the cursor on the line it is marked on
  if hide and m.kind == 'thread' and api.nvim_win_is_valid(win) then
    local _, last = rdoc.thread_range(c)
    for i = 1, api.nvim_buf_line_count(buf) do
      local rm = draw.meta(buf, i)
      if rm.kind == 'code' and rm.lnum == last then
        api.nvim_win_set_cursor(win, { i, api.nvim_win_get_cursor(win)[2] })
        break
      end
    end
  end
  return true
end

--- Toggle fold on the thread, message chunk, or inline AI note under cursor in `win` / `buf`.
function M.toggle_at(win, buf, fallback_file)
  return M.set_at(win, buf, nil, fallback_file)
end

--- Expand or collapse all chunks in the current thread OR current Changes section.
function M.all_chunks(folded, also_notes)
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
    if also_notes and not folded then
      b.notes_folded = false
    end
    active.refresh()
    return true
  end
  local sec = active.section()
  if not sec then
    return false
  end
  local n = 0
  for _, entry in ipairs(rdoc.section_chunks(sec)) do
    b.chunk_folds[M.sec_key(sec, entry.group, entry.ci)] = folded
    n = n + 1
  end
  if also_notes and not folded then
    b.notes_folded = false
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
    return M.all_chunks(not any_folded, false)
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
  return M.all_chunks(not any_folded, false)
end

--- `zm` `zr`: every thread folded a level more or less; on a thread, its chunks all folded or open.
---@param delta integer
function M.step_level(delta)
  local b = st.review
  if not b then
    return
  end
  if st.screen == 'review' and active.on_thread() then
    M.all_chunks(delta > 0, false)
    return
  end
  local cur = b.fold_level or 0
  local nxt = math.max(0, math.min(3, cur + delta))
  b.fold_level = nxt
  b.folded = {}
  vim.notify('seam: threads -> ' .. (rdraw.FOLD_LABELS[nxt] or tostring(nxt)), vim.log.levels.INFO)
  active.refresh()
end

--- `zM` `zR`: every thread at `level` (0 open); at 0 the notes and the section's chunks open too.
---@param level integer
function M.set_level(level)
  local b = st.review
  if not b then
    return
  end
  if st.screen == 'review' and active.on_thread() then
    M.all_chunks(level > 0, level == 0)
    return
  end
  b.fold_level = math.max(0, math.min(3, level))
  b.folded = {}
  if level == 0 then
    b.notes_folded = false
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

--- `zn`: the inline notes hidden, or shown again.
function M.toggle_notes()
  local b = st.review
  if not b then
    return
  end
  b.notes_folded = not M.hidden()
  b.told = {}
  b.told_n = (b.told_n or 0) + 1
  vim.notify('seam: explanations ' .. (b.notes_folded and 'hidden' or 'shown'), vim.log.levels.INFO)
  active.refresh()
end

return M
