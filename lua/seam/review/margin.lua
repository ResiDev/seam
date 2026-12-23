-- What is said of lines of code written in the margin right of them, level with the line it is
-- about, so the code reads straight down and the words are there when a line raises a question.
-- For a step of a review, whose code is shown whole. A note there is no room for keeps its mark
-- by the number and is shown beside the code once the cursor rests on it (seam.review.beside).
local draw = require 'seam.draw'
local rdraw = require 'seam.review.draw'
local M = {}

-- the widths a note's text may have, tried in turn for the one that leaves most notes room; the
-- columns between the code and the margin; how many rows under its line a note may start when a
-- longer line or another note is in the way
local WIDTHS, GAP, SLIP = { 44, 36, 30, 26 }, 3, 2

local function words_of(it)
  return (it.name and (it.name .. ': ') or '') .. it.text:gsub('`', ''):gsub('%*%*', '')
end

-- a note's rows, `w` columns wide, the first led by `lead`, which points at its line
local function rows_of(it, w, lead)
  local out = {}
  for i, l in ipairs(rdraw.wrap_text(words_of(it), w)) do
    local chunks = { { i == 1 and lead or '  ', 'SeamNoteMark' } }
    if i == 1 and it.name and vim.startswith(l, it.name .. ':') then
      chunks[2] = { it.name .. ':', 'SeamMarginName' }
      l = l:sub(#it.name + 2)
    end
    chunks[#chunks + 1] = { l, 'SeamMargin' }
    out[i] = chunks
  end
  return out
end

--- The column a row of code ends at, on the last of the rows of the screen it takes in a pane of
--- `width` columns: a long one goes on under its own indent, two columns in, as seam.screen wraps
--- it, broken where 'breakat' says.
---@param text string
---@param width integer
---@return integer
function M.ends(text, width)
  local w = vim.api.nvim_strwidth
  if w(text) <= width then
    return w(text)
  end
  local under = #(text:match '^%s*%d+%s+' or '') + 2
  local at = 0
  for part in text:gmatch '[^ !@%*%-%+;:,%./%?]*[ !@%*%-%+;:,%./%?]*' do
    local n = w(part)
    if at + n > width and at > under then
      at = under
    end
    at = at + n
  end
  return at
end

-- Where each note goes with the margin at `col`, `w` columns of text: on its line when that ends
-- before the margin; at the end of a longer line that has room for all of it, where `ends` says it
-- ends; else a row or two under it, pointing back up.
local function lay(out, row_at, ends, list, col, w, width)
  local taken, placed = {}, {}
  local function free(i)
    local r = out[i]
    return not taken[i] and (r == nil or (r.w < col - 1 and (r.meta.kind == 'code' or r.w == 0)))
  end
  local function fits(start, n)
    for k = 0, n - 1 do
      if not free(start + k) then
        return false
      end
    end
    return true
  end
  for _, it in ipairs(list) do
    local line = it.kind == 'note' and row_at[it.s]
    if line then
      local at, lead, tw, where = nil, '◂ ', w, col
      if fits(line, #rdraw.wrap_text(words_of(it), w)) then
        at = line
      elseif not taken[line] and ends[line] + GAP + vim.api.nvim_strwidth(words_of(it)) + 4 <= width then
        at, tw, where = line, 500, math.max(ends[line] + GAP, out[line].w > width and col or 0)
        if where + vim.api.nvim_strwidth(words_of(it)) + 4 > width then
          where = ends[line] + GAP
        end
      else
        for start = line + 1, line + SLIP do
          if fits(start, #rdraw.wrap_text(words_of(it), w)) then
            at, lead = start, '↖ '
            break
          end
        end
      end
      if at then
        local rows = rows_of(it, tw, lead)
        placed[#placed + 1] = { it = it, at = at, col = where, rows = rows }
        for k = 0, #rows - 1 do
          taken[at + k] = true
        end
      end
    end
  end
  return placed
end

--- Put the notes `list` in the margin of the code rows `out[first..]`, as far as there is room in
--- `width` columns. One that is there has its `margin` set.
---@param out table[]
---@param first integer
---@param list seam.Said[]
---@param width integer
function M.put(out, first, list, width)
  if #list == 0 then
    return
  end
  local row_at, ends, wide = {}, {}, 0
  for i = first, #out do
    local m = out[i].meta
    if m.kind == 'code' and m.lnum then
      row_at[m.lnum] = row_at[m.lnum] or i
      wide = math.max(wide, out[i].w)
      ends[i] = M.ends(table.concat(out[i].t), width)
    end
  end
  local best
  for _, w in ipairs(WIDTHS) do
    local col = math.min(width - w - 4, math.max(wide, 40) + GAP)
    if col >= 40 then
      local placed = lay(out, row_at, ends, list, col, w, width)
      if not best or #placed > #best then
        best = placed
      end
    end
  end
  for _, p in ipairs(best or {}) do
    for k, chunks in ipairs(p.rows) do
      local i = p.at + k - 1
      while #out < i do
        out[#out + 1] = draw.row()
      end
      local r = out[i]
      r.virt = r.virt or {}
      table.insert(chunks, 1, { string.rep(' ', p.col - (ends[i] or r.w)) })
      r.virt[#r.virt + 1] = { r.b, chunks }
    end
    p.it.margin = true
  end
end

return M
