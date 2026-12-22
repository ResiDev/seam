-- What the range changed of the types and the functions' signatures, and
-- nothing else: Types with the diff on. Each as its own code, a type whole, a
-- function as far as its body, folded to the lines that changed and the first
-- and last of it; who uses it at its end. Then, by name, the functions changed
-- only inside and what is gone, so that nothing changed goes unsaid.
local changed = require 'seam.views.changed'
local changes = require 'seam.changes'
local diff = require 'seam.diff'
local draw = require 'seam.draw'
local graph = require 'seam.graph'
local index = require 'seam.index'
local outline = require 'seam.outline'
local used = require 'seam.used'
local written = require 'seam.written'
local M = {}

local row, plural = draw.row, draw.plural

-- the lines of `d` that are its shape: a function's as far as its body, else all of it but its doc comment
local function span(key, d)
  if not (key and d) then
    return nil
  end
  return { s = d.line, e = d.kind == 'fn' and (written.sig_end(key, d.line)) or d.kind == 'fn' and d.line or d.e }
end

local function lines_of(key, sp)
  return sp and vim.list_slice(changes.lines(key), sp.s, sp.e) or {}
end

-- without the lines that are only comments: what they say is not the shape
local function code_only(lines)
  return vim.tbl_filter(function(l)
    return not (l:find '^%s*//' or l:find '^%s*/%*' or l:find '^%s*%*')
  end, lines)
end

--- How a declaration changed: `shape`, what is said of its type or signature;
--- `inside`, only a function's body, a value or a comment; `gone`; nil, not at all.
---@param C seam.Changes
---@param path string
---@param d seam.DeclChange
---@return 'shape'|'inside'|'gone'|nil
function M.how(C, path, d)
  if not d.state or d.state == 'gone' then
    return d.state
  end
  local ka, kb = changes.key(C, path, 'from'), changes.key(C, path, 'to')
  if d.from and not diff.differs(lines_of(ka, d.from), lines_of(kb, d.to)) then
    -- only moved left or right, or broken into lines elsewhere
    return nil
  elseif d.kind ~= 'type' and d.kind ~= 'fn' then
    return 'inside'
  elseif d.state == 'new' then
    return 'shape'
  elseif d.kind == 'fn' and d.state ~= 'signature' then
    return 'inside'
  end
  local a, b = lines_of(ka, span(ka, d.from)), lines_of(kb, span(kb, d.to))
  return diff.differs(code_only(a), code_only(b)) and 'shape' or 'inside'
end

--- `items` with every run of unchanged lines folded but the first and the last line of all and
--- one beside each change.
---@param items seam.DiffItem[]
---@return seam.DiffItem[]
function M.fold(items)
  local function near(i)
    for k = i - 1, i + 1 do
      if k < 1 or k > #items or items[k].kind ~= 'same' then
        return true
      end
    end
    return false
  end
  local out, i = {}, 1
  while i <= #items do
    local j = i
    while j <= #items and not near(j) do
      j = j + 1
    end
    if j - i > 1 then
      out[#out + 1] = { kind = 'fold', n = j - i }
      i = j
    else
      out[#out + 1] = items[i]
      i = i + 1
    end
  end
  return out
end

-- one declaration's shape, and at its first line that it is new
local function shape(out, C, path, d)
  local ka, kb = changes.key(C, path, 'from'), changes.key(C, path, 'to')
  local sa, sb = span(ka, d.from), assert(span(kb, d.to))
  local items = M.fold((diff.items(lines_of(ka, sa), lines_of(kb, sb))))
  local first = #out + 1
  changed.lines(out, items, ka, kb, path, sa and sa.s - 1 or 0, sb.s - 1)
  -- in a new file all of them are, and the file says so
  if d.state == 'new' and C.files[path] ~= 'new' then
    used.add(out[first], 'new', 'SeamDiffAddNr')
  end
end

-- names after a word, broken to the pane's width
local function named(out, word, names, hl, width)
  if #names == 0 then
    return
  end
  local r = row():add(' ' .. word .. '  ', 'SeamLabel')
  local at = r.w
  for i, n in ipairs(names) do
    if i > 1 and r.w + #n + 2 > width then
      out[#out + 1] = r
      r = row():add(string.rep(' ', at))
    end
    r:add(n, hl)
    if i < #names then
      r:add(', ', 'SeamLabel')
    end
  end
  out[#out + 1] = r
end

local function gap(out)
  if #out > 0 and out[#out].w > 0 then
    out[#out + 1] = row()
  end
end

-- what changed in `path`: the rows of its shapes, the types first; the rest by name
local function file(out, C, path, exported)
  local rest = { inside = {}, gone = {}, n = 0 }
  local f = changes.file(C, path)
  local shapes = { {}, {} }
  for _, d in ipairs(f and f.list or {}) do
    local how = M.how(C, path, d)
    local lines = d.to and changes.lines(path) or {}
    if how == 'shape' and exported and not (lines[d.to.line] or ''):find '^export' then
      how = 'inside'
    end
    if how == 'shape' then
      table.insert(shapes[d.kind == 'type' and 1 or 2], d)
    elseif how then
      table.insert(rest[how], d.name)
    end
  end
  for _, list in ipairs(shapes) do
    for _, d in ipairs(list) do
      gap(out)
      shape(out, C, path, d)
      rest.n = rest.n + 1
    end
  end
  return rest
end

--- The shapes changed in row `x`: a file's, a folder's by file, what each
--- exports; a function's signature and the types it names. False, and
--- nothing drawn, when the range left it alone: its types are then as they are.
---@param out table[]
---@param x seam.ORow
---@param m table
---@param width integer
---@return boolean
function M.draw(out, x, m, width)
  local C = changes.get()
  if not C then
    return false
  elseif x.kind == 'file' then
    if not C.files[x.path] then
      return false
    end
    local rest = file(out, C, x.path, false)
    if rest.n == 0 then
      out[#out + 1] = row():add(' no type or signature changed', 'SeamLabel')
    end
    gap(out)
    named(out, 'changed only inside', rest.inside, 'SeamText', width)
    named(out, 'gone', rest.gone, 'SeamGone', width)
    return true
  elseif x.kind ~= 'dir' then
    return false
  end
  local dir, top = outline.full(x.item), graph.visible(m, 'top')
  local quiet, gone, any = {}, {}, false
  for _, p in ipairs(C.list) do
    if p:sub(1, #dir + 1) == dir .. '/' and top(p) and not index.is_test(p) then
      any = true
      local short = p:sub(#dir + 2)
      if C.files[p] == 'gone' then
        gone[#gone + 1] = short
      else
        local rows = {}
        local rest = file(rows, C, p, true)
        if rest.n == 0 and #rest.gone == 0 then
          quiet[#quiet + 1] = short
        else
          gap(out)
          out[#out + 1] = row({ at = { path = p, line = 1 } }):add(' ' .. short, 'SeamBold'):add(C.files[p] == 'new' and '   new file' or '', 'SeamLabel')
          vim.list_extend(out, rows)
          named(out, 'gone', rest.gone, 'SeamGone', width)
        end
      end
    end
  end
  if any then
    gap(out)
    named(out, plural(#quiet, 'file') .. ' changed only inside', quiet, 'SeamText', width)
    named(out, plural(#gone, 'file') .. ' gone', gone, 'SeamGone', width)
  end
  return any
end

return M
