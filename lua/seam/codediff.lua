-- The range's changes on the code shown: the lines it changed numbered in
-- the signs' colours; with the diff on, drawn inline, added lines on green
-- and, when the diff shows them, removed ones where they were on red; ]c [c from change to
-- change, in the code screen's code and its types.
local changed = require 'seam.views.changed'
local changes = require 'seam.changes'
local code = require 'seam.code'
local diff = require 'seam.diff'
local draw = require 'seam.draw'
local M = {}

--- The lines of `path` as it is that the range changed: each `add`, `change` or, the line after lines removed,
--- `delete`; and the lines where each change starts, in order.
---@param path string
---@return table<integer, string>, integer[]
function M.marks(path)
  local C = changes.get()
  if not (C and C.files[path] and C.files[path] ~= 'gone') then
    return {}, {}
  end
  C.marks = C.marks or {}
  local got = C.marks[path]
  if not got then
    local by, starts = {}, {}
    local B = changes.lines(path)
    for _, h in ipairs(diff.text_hunks(changes.lines(changes.key(C, path, 'from')), B)) do
      starts[#starts + 1] = math.min(h.b, math.max(1, #B))
      for l = h.b, h.b + h.nb - 1 do
        by[l] = h.na == 0 and 'add' or 'change'
      end
      if h.nb == 0 then
        by[starts[#starts]] = by[starts[#starts]] or 'delete'
      end
    end
    got = { by, starts }
    C.marks[path] = got
  end
  return got[1], got[2]
end

M.MARK_HL = { add = 'SeamSignAdd', change = 'SeamSignChange', delete = 'SeamSignDelete' }

--- The code rows of `path` in window `win` where a change starts.
---@param win integer
---@param path string
---@return integer[]
function M.line_stops(win, path)
  local _, starts = M.marks(path)
  local at, rows = {}, {}
  if not vim.api.nvim_win_is_valid(win) then
    return rows
  end
  for _, l in ipairs(starts) do
    at[l] = true
  end
  local buf = vim.api.nvim_win_get_buf(win)
  -- with the diff drawn, the rows where each change starts
  for i = 1, vim.api.nvim_buf_line_count(buf) do
    if draw.meta(buf, i).change then
      rows[#rows + 1] = i
    end
  end
  if #rows > 0 then
    return rows
  end
  for i = 1, #starts > 0 and vim.api.nvim_buf_line_count(buf) or 0 do
    if at[draw.meta(buf, i).lnum or -1] then
      rows[#rows + 1] = i
    end
  end
  return rows
end

--- `]c` `[c` on code rows of `path` in window `win`: the cursor on the next
--- row where a change starts, or the one before, round the ends.
---@param win integer
---@param path string
---@param d integer
function M.next_line(win, path, d)
  local rows = M.line_stops(win, path)
  if #rows == 0 then
    return
  end
  local cur = vim.api.nvim_win_get_cursor(win)[1]
  local pick = d > 0 and rows[1] or rows[#rows]
  for k = d > 0 and 1 or #rows, d > 0 and #rows or 1, d do
    if (d > 0 and rows[k] > cur) or (d < 0 and rows[k] < cur) then
      pick = rows[k]
      break
    end
  end
  vim.api.nvim_win_set_cursor(win, { pick, 0 })
end

--- The range's changes to `path` as it is, line by line, when the diff is
--- on: the lines added with the
--- bytes changed on each, the lines removed before each line, and the
--- lines a change starts on. With `name`, the function of that name only,
--- its lines then against its lines now, as the pane's Code diffs it, so
--- code moved elsewhere in the file is not laid inside it; the file's
--- changes when no declaration of that name changed.
---@param path string
---@param name? string
---@return { add: table<integer, integer[][]|true>, del: table<integer, table[]>, start: table<integer, true> }|nil
function M.diff_of(path, name)
  local C = changes.get()
  if not (changed.on() and C.files[path] and C.files[path] ~= 'gone') then
    return nil
  end
  local out = { add = {}, del = {}, start = {} }
  local items, A, a0, b0
  if name then
    local ka
    items, ka, _, a0, b0 = changed.decl_items(C, path, name, false)
    A = items and changes.lines(ka)
  end
  -- no declaration of that name changed (a file's own body, a method, one
  -- the file's hunks reach into): the file's changes, so that every line
  -- the range marks is lit
  if not items then
    A, a0, b0 = changes.lines(changes.key(C, path, 'from')), 0, 0
    items = diff.items(A, changes.lines(path))
  end
  for _, it in ipairs(items) do
    if it.kind == 'del' then
      local b, a = it.b + b0, it.a + a0
      out.del[b] = out.del[b] or {}
      table.insert(out.del[b], { a = a, text = A[a] or '', spans = it.spans, start = it.start })
    elseif it.kind == 'add' then
      local b = it.b + b0
      out.add[b] = it.spans or true
      if it.start then
        out.start[b] = true
      end
    end
  end
  return out
end

--- Code rows out[first..] of lines s..e of `path` with the changes `d`
--- inline: each added line on green, the words changed lit stronger; the
--- lines removed before it unnumbered on red, the first of a change a stop
--- for ]c; those removed before the first line or after the last only
--- from a file's top or at its end, or when they were the function's own,
--- lines `own.s`..`own.e` at the range's start.
---@param out table[]
---@param first integer
---@param d table diff_of's
---@param path string
---@param s integer
---@param e integer
---@param own? { s: integer, e: integer }
function M.inline(out, first, d, path, s, e, own)
  local rows = vim.list_slice(out, first)
  for i = #out, first, -1 do
    out[i] = nil
  end
  local gw = math.max(3, #tostring(e))
  local all = changed.removed()
  -- the lines removed before line `l` drawn, all of them or what the added lines show of them;
  -- how many are left to count at a line's end, and whether any was drawn
  local function dels(l, edge)
    local xs = vim.tbl_filter(function(x)
      return not edge or (own ~= nil and x.a >= own.s and x.a <= own.e)
    end, d.del[l] or {})
    local n = #xs
    if not all then
      n = changed.alone(
        vim.tbl_map(function(x)
          return x.text
        end, xs),
        (d.add[l] or d.add[l - 1]) ~= nil
      )
    end
    local at = { path = path, line = math.max(1, l - 1) }
    for i = 1, n do
      out[#out + 1] = changed.del_row(xs[i].text, xs[i].spans, gw + 3, at, xs[i].start or i == 1)
    end
    if n > 0 and n < #xs then
      out[#out + 1] = changed.cut_row(#xs - n, gw + 3, at)
    end
    return n == 0 and #xs or 0, n > 0
  end
  -- all of it new: numbered as added, on no green (seam.views.changed)
  local all_new = not next(d.del)
  for _, r in ipairs(rows) do
    all_new = all_new and (not r.meta.lnum or d.add[r.meta.lnum] ~= nil)
  end
  for _, r in ipairs(rows) do
    local l = r.meta.lnum
    local gone, drawn = 0, false
    if l then
      gone, drawn = dels(l, l == s and s > 1)
    end
    if l and d.add[l] then
      changed.add_lit(r, r.meta.start, d.add[l] ~= true and d.add[l] or nil, all_new)
      r.meta.change = (d.start[l] and not drawn) or nil
    end
    if gone > 0 then
      changed.add_gone(r, gone)
      r.meta.change = true
    end
    out[#out + 1] = r
  end
  local last = #out
  local gone = dels(e + 1, e < #code.file(path).lines)
  if gone > 0 and last >= first then
    changed.add_gone(out[last], gone)
    out[last].meta.change = true
  end
end

return M
