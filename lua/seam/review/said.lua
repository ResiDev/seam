-- What a review says of lines of code, as marks by their numbers: a note on one line `•`, a
-- note on several a bracket down them `╭ │ ╰`, the prose of a function `¶` on its first line,
-- said of its head, from its doc comment to where its body opens.
-- The code's text is left as it is. Each code row drawn carries what is said of it (its
-- `meta.said`), so what rests on a row is read off the row itself (seam.review.beside). `zn`
-- hides the marks for a bare read, or shows them again.
local api = vim.api
local draw = require 'seam.draw'
local st = require 'seam.state'
local M = {}

---@class seam.Said what a review says of some lines of code
---@field kind 'note'|'prose'
---@field path string
---@field s integer its first line
---@field e integer its last; `s` for one line
---@field at? integer prose: the function's first line, where its `¶` is
---@field text? string a note's words
---@field name? string a note on a name: the name
---@field margin? boolean its words are in the margin right of its line (seam.review.margin), so not shown beside the code too
---@field open? boolean a note of the place to look the cursor is on in a thread: its words shown under its lines, not waited for
---@field parts? { title?: string, body?: string, sums: string[] }[] prose: each group's words on the function

--- Are the marks shown: a review chosen, and `zn` not hiding them?
---@return boolean
function M.on()
  local b = st.review
  return b ~= nil and b.doc ~= nil and not b.marks_off
end

--- `zn`: the marks hidden, or shown again.
function M.toggle()
  local b = st.review
  if not (b and b.doc) then
    return
  end
  b.marks_off = not b.marks_off or nil
  require('seam.review.beside').hide()
  vim.notify('seam: notes ' .. (b.marks_off and 'hidden (zn shows them)' or 'marked'), vim.log.levels.INFO)
  require('seam.review.active').refresh()
end

-- a note's lines: `lines` when it has them, else its `line`
local function note_of(n, path)
  if type(n) ~= 'table' or type(n.text) ~= 'string' or vim.trim(n.text) == '' then
    return nil
  end
  local s = type(n.lines) == 'table' and tonumber(n.lines[1]) or tonumber(n.line)
  if not s then
    return nil
  end
  local e = type(n.lines) == 'table' and tonumber(n.lines[2] or n.lines[1]) or s
  if e < s then
    s, e = e, s
  end
  return { kind = 'note', path = path, s = s, e = e, text = n.text, name = n.name }
end

local function by_line(a, b)
  if a.s ~= b.s then
    return a.s < b.s
  end
  if a.kind ~= b.kind then
    return a.kind == 'prose'
  end
  return a.e < b.e
end

--- The notes of one chunk, as it is drawn in a review's pane.
---@param chunk table
---@return seam.Said[]
function M.of_chunk(chunk)
  local out = {}
  for _, n in ipairs(chunk.notes or {}) do
    out[#out + 1] = note_of(n, chunk.file)
  end
  table.sort(out, by_line)
  return out
end

--- The function a chunk's lines `s`..`e` are about, from the index: the smallest that holds
--- them all, else the first that starts among them; nil when there is none.
---@param m table|nil the model
---@param path string
---@param s integer
---@param e integer
---@return table|nil node
function M.fn_of(m, path, s, e)
  local g = m and m.graph
  if not g then
    return nil
  end
  local holds, span, first
  for _, n in ipairs(require('seam.outline').by_file(g)[path] or {}) do
    local ne = math.max(n.end_line or n.line, n.line)
    if n.kind ~= 'module' and n.line >= 1 then
      if n.line <= s and ne >= e then
        if not holds or ne - n.line < span then
          holds, span = n, ne - n.line
        end
      elseif n.line >= s and n.line <= e and not first then
        -- by_file is in line order: the first to start is the outermost there
        first = n
      end
    end
  end
  return holds or first
end

-- a note of `chunk` on the file on disk; nil where its lines are not there, the chunk being of a
-- commit whose lines have changed since
local function on_disk(doc, chunk, it)
  local key = require('seam.review.doc').key(doc, chunk)
  if not it or key == it.path then
    return it
  end
  local version = require 'seam.version'
  local s, e = version.now(it.path, key, it.s), version.now(it.path, key, it.e)
  return s and e and vim.tbl_extend('force', it, { s = s, e = e }) or nil
end

--- Everything the review says of `path` and where: every note on it, and the prose of each
--- chunk on it, marked on the first line of the function the chunk is about and said of its
--- head, its doc comment to where its body opens. Those that reach `range`, when given; in the
--- order of their lines, which are those of the file on disk.
---@param doc table|nil
---@param path string
---@param range? integer[]
---@return seam.Said[]
function M.of_file(doc, path, range)
  local out = {}
  if not (doc and path) then
    return out
  end
  local m = require('seam.index').model()
  local seen, prose = {}, {}
  -- the place to look the cursor is on in a thread (seam.review.side): its notes, shown in place
  local look = st.review and st.review.doc == doc and st.review.look or nil
  if look and look.file == path then
    for _, n in ipairs(look.notes or {}) do
      local it = on_disk(doc, look, note_of(n, path))
      local k = it and (it.s .. ':' .. it.e .. '\0' .. it.text)
      if k and not seen[k] then
        seen[k] = true
        it.open = true
        out[#out + 1] = it
      end
    end
  end
  for _, sec in ipairs(doc.sections or {}) do
    for _, grp in ipairs(sec.groups or {}) do
      for _, ch in ipairs(grp.chunks or {}) do
        if ch.file == path then
          for _, n in ipairs(ch.notes or {}) do
            local it = on_disk(doc, ch, note_of(n, path))
            local k = it and (it.s .. ':' .. it.e .. '\0' .. it.text)
            if k and not seen[k] then
              seen[k] = true
              out[#out + 1] = it
            end
          end
          local body = type(grp.body) == 'string' and vim.trim(grp.body) ~= '' and grp.body or nil
          local sum = type(ch.summary) == 'string' and vim.trim(ch.summary) ~= '' and ch.summary ~= grp.body and ch.summary or nil
          -- a file its group lists is about no function: its group's words are on the group's
          -- row of the review, and marked nowhere in the file
          if (body or sum) and ch.lines ~= nil then
            local cs, ce = require('seam.review.doc').lines_now(st.root, doc, ch)
            ce = ce or cs
            local fn = M.fn_of(m, path, cs, ce)
            local at = fn and fn.line or cs
            local it = prose[at]
            if not it then
              local s = fn and require('seam.code').doc_start(path, at) or at
              local e = fn and require('seam.written').sig_end(path, at) or at
              it = { kind = 'prose', path = path, s = math.min(s, at), e = math.max(at, e), at = at, parts = {} }
              prose[at] = it
              out[#out + 1] = it
            end
            local part
            for _, p in ipairs(it.parts) do
              if p.grp == grp then
                part = p
              end
            end
            if not part then
              part = { grp = grp, title = grp.title, body = body, sums = {} }
              it.parts[#it.parts + 1] = part
            end
            if sum and not vim.tbl_contains(part.sums, sum) then
              part.sums[#part.sums + 1] = sum
            end
          end
        end
      end
    end
  end
  local kept = {}
  for _, it in ipairs(out) do
    if not range or (it.e >= range[1] and it.s <= (range[2] or range[1])) then
      kept[#kept + 1] = it
    end
  end
  table.sort(kept, by_line)
  return kept
end

--- Does the review say anything of `path`, a note or prose? For the key that shows the marks.
---@param doc table|nil
---@param path string|nil
---@return boolean
function M.any(doc, path)
  for _, sec in ipairs(doc and path and doc.sections or {}) do
    for _, grp in ipairs(sec.groups or {}) do
      for _, ch in ipairs(grp.chunks or {}) do
        if ch.file == path and ch.lines ~= nil and (#(ch.notes or {}) > 0 or (ch.summary and ch.summary ~= '') or (grp.body and grp.body ~= '')) then
          return true
        end
      end
    end
  end
  return false
end

--- The lines a chunk keeps in its diff for its notes, so that each mark is drawn whole.
---@param list seam.Said[]
---@param keep table<integer, true>
function M.keep(list, keep)
  for _, it in ipairs(list) do
    for l = it.s, it.e do
      keep[l] = true
    end
  end
end

-- the mark of `it` on row `i`, of line `lnum`: `first` and `last` its first and last rows; prose
-- on its function's first line alone
local function piece(it, i, lnum, first, last)
  if it.kind == 'prose' then
    return lnum == (it.at or it.s) and '¶' or nil
  elseif first == last then
    return '•'
  elseif i == first then
    return '╭'
  elseif i == last then
    return '╰'
  end
  return '│'
end

-- which mark wins on a row that has several
local RANK = { ['¶'] = 4, ['•'] = 3, ['╭'] = 2, ['╰'] = 2, ['│'] = 1 }

-- a drawn row as the chunks of a virtual line, each on `base`'s background
local function chunks_of(r, base)
  local hl_at = {}
  for _, h in ipairs(r.h) do
    hl_at[h[1]] = h[3]
  end
  local out, b = {}, 0
  for _, t in ipairs(r.t) do
    out[#out + 1] = { t, hl_at[b] and { base, hl_at[b] } or base }
    b = b + #t
  end
  return out
end

-- a note shown in place: its words under row `r`, the last of its lines, as rows that are no
-- line of the buffer, so the code's rows stay the code's. `at` the column its code starts at
local function open_under(r, it, at, width)
  local w = math.max(24, math.min(64, (width or 80) - at - 4))
  r.virt_lines = r.virt_lines or {}
  for _, nr in ipairs(require('seam.review.beside').rows({ it }, w)) do
    local line = { { string.rep(' ', at) }, { '▎', 'SeamNoteMark' } }
    vim.list_extend(line, chunks_of(nr, 'SeamNote'))
    line[#line + 1] = { string.rep(' ', math.max(1, w + 2 - nr.w)), 'SeamNote' }
    r.virt_lines[#r.virt_lines + 1] = line
  end
end

--- What is said of the code rows `out[start_idx..]` put on them: each row its `meta.said`, the
--- items covering its line, and its mark right of its number. A removed line inside a note's
--- lines is part of it. A note that is `open` has its words under its last line too, wrapped
--- for `width` columns.
---@param out table[]
---@param start_idx integer
---@param list seam.Said[]
---@param width? integer
function M.mark(out, start_idx, list, width)
  if #list == 0 then
    return
  end
  local first, last, col = {}, {}, {}
  for i = start_idx, #out do
    local m = out[i].meta
    if m.kind == 'code' and m.lnum then
      for _, it in ipairs(list) do
        if m.lnum >= it.s and m.lnum <= it.e then
          m.said = m.said or {}
          m.said[#m.said + 1] = it
          first[it] = first[it] or i
          last[it] = i
        end
      end
    end
  end
  for _, it in ipairs(list) do
    for i = (first[it] or 0) + 1, (last[it] or 0) - 1 do
      local m = out[i].meta
      if m.removed then
        m.said = m.said or {}
        m.said[#m.said + 1] = it
      end
    end
  end
  for i = start_idx, #out do
    local r = out[i]
    local said = r.meta.said
    if said then
      -- right of the number, on the space there; a removed line has none, its mark under the others
      local _, b = r:text():find '^%s*%d+'
      local g
      for _, it in ipairs(said) do
        col[it] = col[it] or b
        local p = piece(it, i, r.meta.lnum, first[it], last[it])
        if p and (not g or RANK[p] > RANK[g]) then
          g = p
        end
      end
      b = b or col[said[1]]
      if b and g then
        r.virt = r.virt or {}
        r.virt[#r.virt + 1] = { b, g, 'SeamNoteMark', 'overlay', 220 }
      end
    end
  end
  for _, it in ipairs(list) do
    if it.open and last[it] then
      open_under(out[last[it]], it, (col[it] or 4) + 2, width)
    end
  end
end

--- The rows of `buf` where `]n` `[n` stop, in order: where each note begins, each prose's `¶`.
---@param buf integer
---@return integer[]
function M.stops(buf)
  local out, seen = {}, {}
  if not (buf and api.nvim_buf_is_valid(buf)) then
    return out
  end
  for i = 1, api.nvim_buf_line_count(buf) do
    local m = draw.meta(buf, i)
    for _, it in ipairs(m.said or {}) do
      if not seen[it] and (it.kind ~= 'prose' or m.lnum == (it.at or it.s)) then
        seen[it] = true
        if out[#out] ~= i then
          out[#out + 1] = i
        end
      end
    end
  end
  return out
end

--- The rows of `buf` that carry `it`.
---@param buf integer
---@param it seam.Said
---@return integer[]
function M.rows(buf, it)
  local out = {}
  for i = 1, api.nvim_buf_line_count(buf) do
    for _, x in ipairs(draw.meta(buf, i).said or {}) do
      if x == it then
        out[#out + 1] = i
        break
      end
    end
  end
  return out
end

return M
