-- The active review: the one chosen for this session (`gr`), whose notes and threads every screen
-- shows. st.review holds it (`doc`, nil once it is cleared) with where its screen is; here it is
-- made the active one, cleared and made anew, said in the head of the other screens, and every
-- screen drawn again when it changes.
local draw = require 'seam.draw'
local rdoc = require 'seam.review.doc'
local st = require 'seam.state'
local M = {}

M.FILTERS = { 'all', 'you', 'waiting', 'open', 'accepted' }
M.FILTER_LABELS = { all = 'all', you = 'your turn', waiting = 'waiting', open = 'open', accepted = 'accepted' }

local trunc = draw.trunc

local function S()
  return require 'seam.screen'
end

local function R()
  return require 'seam.review.screen'
end

--- Currently active review for this Seam session (nil when none selected).
---@return table|nil
function M.doc()
  return st.review and st.review.doc or nil
end

--- st.review: the active review (`doc`, nil once it is cleared) and where its screen is.
---@param doc table a review, as seam.review.doc loads it
function M.new_state(doc)
  return {
    doc = doc,
    level = 'overview', -- 'overview' | 'section' | 'thread' | 'prose'
    tab = #(doc.sections or {}) > 0 and 'changes' or 'threads',
    thread_filter = 'all',
    thread_id = nil,
    sec_idx = 1,
    sec_cursors = {},
    pane_mode = 'Explain',
    whole_file = false,
    all_open = false,
    folded = {},
    chunk_folds = {},
    nav_stack = {},
    told = {},
    rows = {},
    shown_key = nil,
    rev = 0,
  }
end

--- Is the review on one thread: the Threads tab, or a thread read full-screen?
---@return boolean
function M.on_thread()
  local b = st.review
  return b ~= nil and (b.level == 'thread' or (b.level == 'overview' and b.tab == 'threads'))
end

--- The section the review is on.
---@return table|nil
function M.section()
  local b = st.review
  return b and b.doc and b.doc.sections[b.sec_idx] or nil
end

--- The threads the Threads tab lists, in its order: those the filter keeps, by whose move it is.
---@return table[]
function M.threads()
  local b = st.review
  if not (b and b.doc) then
    return {}
  end
  local flt = b.thread_filter or 'all'
  local order = { you = {}, waiting = {}, accepted = {} }
  for _, th in ipairs(b.doc.threads or {}) do
    local mv = rdoc.whose_move(th)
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

--- The review changed (a thread, a fold, the review itself): the screen shown drawn again.
function M.refresh()
  st.reviews_cache = nil
  if st.review then
    st.review.rev = (st.review.rev or 0) + 1
  end
  if st.screen == 'review' and R().valid() then
    R().redraw(true, true)
  elseif st.screen == 'code' then
    require('seam.screen_code').redraw()
  elseif st.screen == 'tree' then
    require('seam.screen_tree').again()
  end
  -- the note beside the code: on what the cursor rests on now, or gone
  require('seam.review.beside').recheck()
end

--- The review read again when its file changed under seam (an agent answering), and the screen
--- shown drawn again; not under an open composer, which the redraw would close. The same when a
--- file its steps are in changed: their lines are looked up again in the file as it is now.
function M.sync()
  local doc = M.doc()
  if not doc or require('seam.review.compose').is_open() then
    return
  end
  local moved = rdoc.moved(doc)
  if moved then
    require('seam.code').reset()
    rdoc.reset_cache()
    rdoc.anchor(doc)
  end
  if rdoc.sync(doc) or moved then
    M.refresh()
  end
end

--- Cached count of open reviews in `st.root` (refreshes at most every 2s or on mutation).
---@return integer
function M.open_count()
  if not st.root then
    return 0
  end
  local now = vim.uv.now()
  local c = st.reviews_cache
  if c and c.root == st.root and (now - c.ts) < 2000 then
    return c.open
  end
  local open = 0
  for _, e in ipairs(rdoc.list(st.root)) do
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
  local doc = M.doc()
  if doc then
    local mc = rdoc.move_counts(doc.threads)
    r:add('   │   ', 'SeamSep')
    r:add('● ', 'SeamTitle')
    r:add(trunc(doc.title or 'Review', math.max(30, vim.o.columns - r.w - 22)), 'SeamText')
    local rdraw = require 'seam.review.draw'
    if mc.you > 0 then
      r:add('  ' .. rdraw.move_count('you', mc.you), 'SeamUnread')
    end
    if mc.waiting > 0 then
      r:add('  ' .. rdraw.move_count('waiting', mc.waiting), 'SeamRange')
    end
    r:add('  (gr)', 'SeamDim')
    return
  end
  local n = M.open_count()
  if n > 0 then
    r:add('   │   ', 'SeamSep')
    r:add('reviews: ', 'SeamLabel')
    r:add(n .. ' open', 'SeamRange')
    r:add('  (gr)', 'SeamDim')
  end
end

--- Watch the review's file and the files its steps are in from now on: back in the editor, or
--- idle, what an agent wrote meanwhile is shown. For whatever makes a review the active one.
function M.watch()
  vim.api.nvim_create_autocmd({ 'FocusGained', 'CursorHold' }, {
    group = vim.api.nvim_create_augroup('seam.review.sync', { clear = true }),
    callback = function()
      if st.tab and vim.api.nvim_get_current_tabpage() == st.tab then
        M.sync()
      end
    end,
  })
end

--- Make `doc` the active review for this Seam session without changing screens.
---@param doc table
function M.activate(doc)
  if not doc then
    return
  end
  rdoc.reset_cache()
  st.reviews_cache = nil
  local has_sec = #(doc.sections or {}) > 0
  if not st.review then
    st.review = M.new_state(doc)
  else
    st.review.doc = doc
    st.review.tab = has_sec and 'changes' or 'threads'
    st.review.sec_idx = 1
    st.review.goal_key = nil
    st.review.goal_folds = {}
    st.review.thread_id = nil
    st.review.folded = {}
    st.review.chunk_folds = {}
    st.review.shown_key = nil
    -- which words are shown is by group id, and two reviews can share one
    st.review.told = {}
    st.review.hushed = nil
  end
  M.watch()
  M.refresh()
end

--- Clear the active review so normal Seam shows pure code with no review overlays.
function M.deactivate()
  st.reviews_cache = nil
  if st.review then
    st.review.doc = nil
    st.review.level = 'overview'
    st.review.shown_key = nil
  end
  if st.code and st.code.from == 'review' then
    st.code.from = nil
  end
  vim.notify('seam: active review cleared', vim.log.levels.INFO)
  if st.screen == 'review' then
    S().show()
    return
  end
  M.refresh()
end

--- Prompt for a title, create a fresh threads-only `.reviews/<slug>.json`, activate it, and call `cb(doc)`.
---@param cb? fun(doc: table)
function M.prompt_new(cb)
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
    local doc, err = rdoc.create(st.root, input)
    if not doc then
      vim.notify('seam: ' .. (err or 'could not create review'), vim.log.levels.ERROR)
      return
    end
    M.activate(doc)
    vim.notify('seam: created review "' .. doc.title .. '"', vim.log.levels.INFO)
    if cb then
      cb(doc)
    elseif st.screen == 'review' then
      st.review.level = 'overview'
      st.review.tab = 'threads'
      R().redraw(true, false)
    end
  end)
end

--- The range the tree and the code screen show from now on: the review's, or that of what is gone to
--- in it, `of`, a section's own. The diff is on.
---@param doc table
---@param of? table a section, or a chunk, a shape or a thread of one
function M.show_range(doc, of)
  local r, now = rdoc.range(doc, of), st.range
  if of and now and now.from == r.from and now.to == r.to then
    return
  end
  st.range = { from = r.from, to = r.to }
  st.diff = true
  S().ask_changes()
end

--- Ensure an active review exists before creating a thread from normal Seam:
--- if one is active, runs `cb(doc)` immediately; else the reviews float, `cb` once one is chosen.
---@param cb fun(doc: table)
function M.ensure(cb)
  local doc = M.doc()
  if doc then
    cb(doc)
    return
  end
  require('seam.review.picker').open(cb)
end

-- The review at `path` made the active one, the screen staying the one it is.
---@return table|nil doc
function M.choose(path)
  local doc, err = rdoc.load(path)
  if not doc then
    vim.notify('seam: ' .. (err or 'could not load review'), vim.log.levels.ERROR)
    return
  end
  local was = st.review and st.review.doc and st.review.doc._path
  if was ~= doc._path or not st.review then
    M.activate(doc)
    local b = st.review
    b.level = 'overview'
    b.thread_filter = 'all'
    b.sec_cursors = {}
    b.pane_mode = 'Explain'
    b.nav_stack = {}
    M.show_range(doc)
  else
    -- the same review chosen again: what its file says now
    rdoc.sync(st.review.doc)
  end
  if st.screen == 'review' and R().valid() then
    R().redraw(true, false)
  elseif st.screen == 'tree' then
    require('seam.screen_tree').redraw(true)
  elseif st.screen == 'code' then
    require('seam.screen_code').redraw()
  end
  return doc
end

return M
