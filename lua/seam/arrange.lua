-- The arrangements of the left column: Tree, and the two a review adds, Changes and Threads,
-- the tabs `1` `2` `3` at its head. Each says what its cursor is on (a seam.Place) and can be
-- shown on its best row for one, so switching keeps the cursor on the same thing. Here the
-- list of them, the switch, the tab strip and the keys; what an arrangement's rows are, and
-- which row is best, stays with the module that draws them.
local active = require 'seam.review.active'
local st = require 'seam.state'
local M = {}

---@class seam.Arrangement
---@field name 'tree'|'changes'|'threads'
---@field label string its tab
---@field needs_review boolean dim and inert until a review is chosen
---@field shown fun(): boolean is it the one in the left column now?
---@field place fun(): seam.Place|nil the place of the row under the cursor, when it is the one shown
---@field show fun(place: seam.Place|nil) show it, the cursor on the best row for `place`, else where it was left

-- its rows' module, asked for when called: those modules need this one
local function from(mod, fn)
  return function(...)
    return require(mod)[fn](...)
  end
end

---@type seam.Arrangement[]
M.list = {
  {
    name = 'tree',
    label = 'Tree',
    needs_review = false,
    shown = from('seam.screen_tree', 'shown'),
    place = from('seam.screen_tree', 'place'),
    show = from('seam.screen_tree', 'show_place'),
  },
  {
    name = 'changes',
    label = 'Changes',
    needs_review = true,
    shown = from('seam.review.tabs', 'changes_shown'),
    place = from('seam.review.tabs', 'place'),
    show = from('seam.review.tabs', 'show_changes'),
  },
  {
    name = 'threads',
    label = 'Threads',
    needs_review = true,
    shown = from('seam.review.tabs', 'threads_shown'),
    place = from('seam.review.tabs', 'place'),
    show = from('seam.review.tabs', 'show_threads'),
  },
}

-- a screen over the column has no arrangement shown, and a place all the same
local over = { code = from('seam.screen_code', 'place') }

--- The arrangement in the left column now: none under the code screen.
---@return seam.Arrangement|nil
function M.shown()
  for _, a in ipairs(M.list) do
    if a.shown() then
      return a
    end
  end
end

--- What the cursor is on, on whatever is shown: a row of the arrangement, a line of its pane,
--- the code screen's function or file.
---@return seam.Place|nil
function M.place()
  local a = M.shown()
  if a then
    return a.place()
  end
  return over[st.screen] and over[st.screen]() or nil
end

--- Show the arrangement `name`, the cursor on its best row for what the cursor is on now.
---@param name 'tree'|'changes'|'threads'
function M.switch(name)
  local to
  for _, a in ipairs(M.list) do
    if a.name == name then
      to = a
    end
  end
  if not to or (to.needs_review and not active.doc()) then
    return
  end
  -- off a thread: no place to look is under the cursor (seam.review.side)
  if st.review then
    st.review.look = nil
  end
  local was = M.shown()
  -- the one shown again, or the review's other list: on the row it was left on
  if was and (was == to or (was.needs_review and to.needs_review)) then
    return to.show(nil)
  end
  to.show(M.place())
end

--- The arrangement beside the one shown, `d` tabs to its right; none past either end.
---@param d integer
function M.step(d)
  local was = M.shown()
  for i, a in ipairs(M.list) do
    if a == was and M.list[i + d] then
      return M.switch(M.list[i + d].name)
    end
  end
end

--- The tab strip at the head of the left column, `shown` lit: the string for a winbar, and
--- its width. `compact`, only the tab shown has its name.
---@param shown 'tree'|'changes'|'threads'
---@param compact? boolean
---@return string, integer
function M.strip(shown, compact)
  local reviewing = active.doc() ~= nil
  local s, w = '', 0
  for i, a in ipairs(M.list) do
    local on = a.name == shown
    local usable = reviewing or not a.needs_review
    local key = usable and '%#SeamKey#' or '%#SeamDim#'
    if on or not compact then
      local hl = on and '%#SeamTab#' or (usable and '%#SeamLabel#' or '%#SeamDim#')
      s = s .. ' ' .. key .. i .. hl .. ' ' .. a.label .. ' %#SeamLabel#'
      w = w + 2 + #a.label + 2
    else
      s = s .. ' ' .. key .. i
      w = w + 2
    end
  end
  return s .. '%#SeamLabel#', w
end

--- `1` `2` `3` and `gr` in `buf`. A digit is a count, as ever, while one is being typed and
--- with no review chosen; `tabs = false`, `gr` alone, the digits staying counts.
---@param buf integer
---@param opts? { tabs?: boolean }
function M.keys(buf, opts)
  local o = { buffer = buf, nowait = true, silent = true }
  if not (opts and opts.tabs == false) then
    for i, a in ipairs(M.list) do
      local d = tostring(i)
      vim.keymap.set('n', d, function()
        if vim.v.count == 0 and active.doc() then
          M.switch(a.name)
        else
          -- the count so far too, which this key has used up; before the keys that wait already
          vim.api.nvim_feedkeys((vim.v.count > 0 and vim.v.count or '') .. d, 'ni', false)
        end
      end, o)
    end
  end
  vim.keymap.set('n', 'gr', function()
    require('seam.review.picker').open()
  end, o)
end

return M
