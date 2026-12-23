-- The diff, on D for the session: the Code view of a function's or a
-- type's lines alone, a file whole, a folder's changed files one after
-- another, as the range changed them: added lines on green, the words
-- that changed on a line lit stronger, and where lines were removed how many, at a line's end, so
-- the code reads as it is. `D` says how much of the code that is drawn on: only the changes, the
-- unchanged runs folded three lines from each, or all of it. The old lines, unnumbered on red where
-- they were, are on `o` alone, whether something is in their place or not.
-- A line that only moved left or right is unchanged. For the Types view, a
-- type's own lines and a function's line as it was.
local changes = require 'seam.changes'
local code = require 'seam.code'
local diff = require 'seam.diff'
local draw = require 'seam.draw'
local graph = require 'seam.graph'
local index = require 'seam.index'
local outline = require 'seam.outline'
local st = require 'seam.state'
local tv = require 'seam.typesview'
local version = require 'seam.version'
local written = require 'seam.written'
local M = {}

local row, plural = draw.row, draw.plural

-- the most lines of a file drawn whole, and the most changed in one not TypeScript, a lock file
-- say, that are drawn at all
M.LONG = 4000
-- the file and the declaration a row stands for: nil for a file's own name
local function subject(m, x)
  if x.kind == 'fn' then
    local n = m.graph.nodes[x.id]
    return n.path, n.name
  elseif x.kind == 'type' then
    return x.path, x.name
  elseif x.kind == 'gone' then
    return x.path, not x.file and x.name or nil
  end
  return x.path, nil
end

-- the changed files under the folder row `x`, the filter's leave; of a folder of the reading list
-- those of its part
local function files_under(m, C, x)
  if x.files then
    return x.files
  end
  local dir = outline.full(x.item)
  local pre, top, out = dir .. '/', graph.visible(m, 'top'), {}
  for _, p in ipairs(C.list) do
    if p:sub(1, #pre) == pre and top(p) then
      out[#out + 1] = p
    end
  end
  return out
end

--- The repo types a function's written signature names that changed, by name.
---@param m table
---@param C seam.Changes
---@param node table
---@return string[]
function M.types_changed(m, C, node)
  C.fntypes = C.fntypes or {}
  local got = C.fntypes[node.id]
  if got then
    return got
  end
  got = {}
  local s = written.fn(node.path, node.line)
  local text = {}
  for _, p in ipairs(s and s.params or {}) do
    text[#text + 1] = p.type or ''
  end
  text[#text + 1] = s and s.ret or ''
  local seen = {}
  for _, n in
    ipairs(tv.names(table.concat(text, ' '), function(w)
      return w:match '^%u' ~= nil
    end))
  do
    if not seen[n.name] then
      seen[n.name] = true
      local t = written.type_in(node.path, n.name) or (m.flows and m.flows[n.name] and m.flows[n.name].decls[1])
      if t and changes.decl(C, t.path, n.name) then
        got[#got + 1] = n.name
      end
    end
  end
  C.fntypes[node.id] = got
  return got
end

--- Is the diff on (D), and has git said what changed?
---@return boolean
function M.on()
  return st.diff == true and changes.get() ~= nil
end

--- Does the diff show the old lines of what was replaced, not only how many there were?
---@return boolean
function M.removed()
  return st.removed == true
end

--- The old lines shown with the new ones, or not.
---@param on boolean
function M.show_removed(on)
  st.removed = on or nil
end

--- Is the changed code drawn whole, or only its changes?
---@return boolean
function M.whole()
  return st.whole == true
end

-- Is code of `n` lines shown as its changes only, its unchanged lines folded: unless all of it
-- was asked for, and when it is too long to draw whole.
local function folded(n)
  return not M.whole() or n > M.LONG
end

--- `D`, for the session: only the changes; the whole code with them lit; the diff off. The code
--- screen's code is always whole, so there it is on or off. The old lines go with every press.
function M.toggle()
  st.removed = nil
  if not st.diff then
    st.diff, st.whole = true, nil
  elseif not st.whole and st.screen ~= 'code' then
    st.whole = true
  else
    st.diff, st.whole = nil, nil
  end
end

--- What the diff shows, for the status line, and what `D` does next.
---@return string shows, string next
function M.says()
  if not st.diff then
    return '', 'diff'
  end
  local old = st.removed and ' + old lines' or ''
  if st.screen == 'code' then
    return 'diff on' .. old, 'diff off'
  elseif st.whole then
    return 'whole file, changes lit' .. old, 'diff off'
  end
  return 'only the changes' .. old, 'whole file'
end

--- `items` as the added lines show them: the removed ones left out and counted on the line after
--- them, `gone`, where ]c then stops, or past the last line on that one. All removed, they are what
--- there is.
---@param items seam.DiffItem[]
---@return table[]
function M.added(items)
  local out, gone = {}, 0
  for _, x in ipairs(items) do
    if x.kind == 'del' then
      gone = gone + 1
    else
      out[#out + 1] = gone > 0 and vim.tbl_extend('force', x, { gone = gone, start = true }) or x
      gone = 0
    end
  end
  if #out == 0 then
    return items
  elseif gone > 0 then
    out[#out] = vim.tbl_extend('force', out[#out], { gone = (out[#out].gone or 0) + gone, start = true })
  end
  return out
end

--- `−12` at the end of row `r`: so many lines were removed there.
---@param r table
---@param n integer
function M.add_gone(r, n)
  r.virt = r.virt or {}
  r.virt[#r.virt + 1] = { 0, '  −' .. n, 'SeamDiffGone', 'eol', 160, 'combine' }
end

--- Does the row show anything in the range: changed, new, gone, or (but
--- for `own`, its own lines only) a function a type it names changed in?
---@param m table
---@param x seam.ORow
---@param own? boolean
---@return boolean
function M.has(m, x, own)
  local C = changes.get()
  if not (C and #C.list > 0) or x.kind == 'name' then
    return false
  elseif x.kind == 'dir' then
    return #files_under(m, C, x) > 0
  end
  local path, name = subject(m, x)
  if not name then
    return C.files[path] ~= nil or C.others[path] ~= nil
  end
  return changes.decl(C, path, name) ~= nil or (not own and x.kind == 'fn' and #M.types_changed(m, C, m.graph.nodes[x.id]) > 0)
end

local WORD = { new = 'new', gone = 'gone', signature = 'signature changed', body = 'body changed', changed = 'changed' }

--- What the pane's head says of the row with the diff on.
---@param m table
---@param x seam.ORow
---@return string|nil
function M.count(m, x)
  local C = changes.get()
  if not C then
    return nil
  elseif x.kind == 'test' then
    return x.change.note or x.change.state
  elseif x.kind == 'dir' then
    return plural(#files_under(m, C, x), 'file') .. ' changed'
  end
  local path, name = subject(m, x)
  if not name then
    local s = C.files[path] or (C.others[path] or {}).state
    return s == 'new' and 'new file' or s == 'gone' and 'file gone' or nil
  end
  local d = changes.decl(C, path, name)
  local parts = { d and WORD[d.state] }
  if x.kind == 'fn' then
    local ts = M.types_changed(m, C, m.graph.nodes[x.id])
    if #ts > 0 then
      parts[#parts + 1] = table.concat(ts, ', ') .. ', ' .. (#ts == 1 and 'a type it names,' or 'types it names,') .. ' changed'
    end
  end
  return #parts > 0 and table.concat(parts, '; ') or nil
end

---------------------------------------------------------------- the lines

-- the bytes of `spans` on row `r`, its line starting at byte `start`, lit with `hl`; which they are is
-- worked out as the row is coloured, once it is in view
local function lit(r, start, spans, hl, text)
  if not spans or #spans == 0 then
    return
  end
  r.late = function()
    return vim.tbl_map(function(s)
      return { start + s[1], start + s[2], hl, 200 }
    end, diff.tidy(text, spans))
  end
end

--- A removed line as a row: unnumbered, `indent` columns in, on red, the
--- words that changed on it lit stronger; `at` where gf goes, `change`
--- when a change starts on it.
---@param text string
---@param spans integer[][]|nil
---@param indent integer
---@param at table
---@param change boolean|nil
---@return table
function M.del_row(text, spans, indent, at, change)
  local r = row { at = at, change = change, removed = true }
  r:add(string.rep(' ', indent))
  local start = r.b
  r:add(text, 'SeamDiffDeleteFg')
  r.bg = 'SeamDiffDelete'
  lit(r, start, spans, 'SeamDiffDeleteText', text)
  return r
end

--- An added line's row, its number in the added colour, on green, the words that changed on it lit
--- stronger, its code starting at byte `start`. A comment is lighter on the green:
--- the grey most colour schemes give it is made for the editor's own background.
---@param r table
---@param start integer
---@param spans integer[][]|nil
function M.add_lit(r, start, spans)
  -- over the number's own colour: which of two marks as strong is seen, nothing promises
  r.h[#r.h + 1] = { 0, start, 'SeamDiffAddNr', 160 }
  r.bg = 'SeamDiffAdd'
  code.comments_as(r, 'SeamDiffAddComment')
  lit(r, start, spans, 'SeamDiffAddText', r:text():sub(start + 1))
end

--- Rows of laid-out lines: an added or unchanged line numbered, as code;
--- a removed one unnumbered on red; a fold. Lines a0 + i of the version at
--- `from` (`ka`) and b0 + i of the one at `to` (`kb`), `path` the file gf goes to. Where the one at
--- `to` is not what is on disk, a row's `key` is the version its `lnum` is a line of, and its `at`
--- where that line is on disk, or would be.
---@param out table[]
---@param items seam.DiffItem[]
---@param ka string|nil
---@param kb string|nil
---@param path string
---@param a0 integer
---@param b0 integer
---@return integer the column the code starts at
function M.lines(out, items, ka, kb, path, a0, b0)
  local A = changes.lines(ka)
  local last = 1
  if not M.removed() then
    items = M.added(items)
  end
  for _, it in ipairs(items) do
    last = math.max(last, b0 + (it.b or 0))
  end
  local gw = math.max(4, #tostring(last))
  -- who uses each declaration, over it, as Code says without the diff
  local used = require 'seam.used'
  local m = kb == path and index.model() or nil
  local by = m and used.lines(m, path) or {}
  local other = kb ~= path and kb or nil
  local function at(l)
    return { path = path, line = select(2, version.now(path, other, l)) }
  end
  for _, it in ipairs(items) do
    if it.kind == 'fold' then
      out[#out + 1] = row():add(string.rep(' ', gw - 1) .. '  ⋯ ' .. (it.said or plural(it.n, 'line') .. ' unchanged'), 'SeamLabel')
    elseif it.kind == 'del' then
      out[#out + 1] = M.del_row(A[a0 + it.a] or '', it.spans, gw + 3, at(math.max(1, b0 + it.b - 1)), it.start)
    else
      local l = b0 + it.b
      local r = row { kind = 'code', lnum = l, change = it.start, key = other, at = at(l) }
      r:add(string.format(' %' .. gw .. 'd  ', l), 'SeamGutter')
      local start = r.b
      code.add(r, kb, l)
      used.over(r, by[l], start)
      if it.kind == 'add' then
        M.add_lit(r, start, it.spans)
      end
      out[#out + 1] = r
    end
    if it.gone then
      out[#out].meta.change = true
      M.add_gone(out[#out], it.gone)
    end
  end
  return gw + 3
end

-- the items of the declaration `d` of `path` as the range changed it, and where its lines start at each end
local function items_of(C, path, d, fold)
  local ka, kb = changes.key(C, path, 'from'), changes.key(C, path, 'to')
  local now = diff.part(changes.lines(kb), d.to)
  if fold == nil then
    fold = folded(#now)
  end
  local items = diff.items(diff.part(changes.lines(ka), d.from), now, { fold = fold })
  return items, ka, kb, d.from and d.from.s - 1 or 0, d.to and d.to.s - 1 or (d.from and d.from.s - 1 or 0)
end

--- The items of a declaration's lines at each end, `name` of `path`, and
--- where each starts; nil when it did not change.
---@param C seam.Changes
---@param path string
---@param name string
---@param fold? boolean its unchanged lines folded or not, whatever `D` says
---@return seam.DiffItem[]|nil, string|nil, string|nil, integer, integer
function M.decl_items(C, path, name, fold)
  local d = changes.decl(C, path, name)
  if not d then
    return nil, nil, nil, 0, 0
  end
  return items_of(C, path, d, fold)
end

--- The kinds the code of the file `path` is narrowed to by the tree's `f` `t` `v` `e`, nil when it is
--- shown whole, as one not TypeScript is, which has none of the kinds, and one under a row that is
--- whole.
---@param path string
---@param x seam.ORow the row shown, the file's or a folder's over it
---@return table<string, boolean>|nil
function M.kinds(path, x)
  return not x.whole and changes.is_ts(path) and outline.narrowed() or nil
end

--- Is the code of row `x`, a file's or a folder's, narrowed to the kinds that are on?
---@param m table
---@param x seam.ORow
---@return boolean
function M.narrowed(m, x)
  local C = changes.get()
  if x.kind == 'dir' then
    return C ~= nil and vim.iter(files_under(m, C, x)):any(function(p)
      return M.kinds(p, x) ~= nil
    end)
  end
  return (x.kind == 'file' or x.kind == 'gone' and x.file == true) and M.kinds(x.path, x) ~= nil
end

-- A file's declarations of the kinds `shows` has on: those the range changed, or with the whole code
-- asked for all of them, what changed lit. One gone from a file that is there is its name, but with
-- the old lines on.
local function kind_rows(out, C, path, shows)
  local first, tall, gone = #out + 1, false, {}
  for _, d in ipairs((changes.file(C, path) or { list = {} }).list) do
    local lines = changes.lines(changes.key(C, path, d.to and 'to' or 'from'))
    if (d.state or M.whole()) and outline.takes(shows, d.kind, lines[(d.to or d.from).line]) then
      if d.state == 'gone' and C.files[path] ~= 'gone' and not M.removed() then
        gone[#gone + 1] = d.name
      else
        local rows = {}
        local items, ka, kb, a0, b0 = items_of(C, path, d)
        M.lines(rows, items, ka, kb, path, a0, b0)
        -- those of one line each stand together, the longer ones and those with something over them
        -- apart; one has no lines once its file was removed after the changes were read
        local long = #rows > 1 or rows[1] ~= nil and rows[1].over ~= nil
        if rows[1] and #out >= first and (tall or long) then
          out[#out + 1] = row()
        end
        tall = long
        vim.list_extend(out, rows)
      end
    end
  end
  if #gone > 0 then
    if #out >= first then
      out[#out + 1] = row()
    end
    out[#out + 1] = row({ at = { path = path, line = 1 }, change = true }):add(' gone  ', 'SeamLabel'):add(table.concat(gone, ', '), 'SeamGone')
  end
end

-- a file's lines as the range changed them; one that is no code said to be too long or no text
local function file_rows(out, C, path)
  local other = C.others[path]
  if other and (other.binary or other.add + other.del > M.LONG) then
    out[#out + 1] = row({ at = { path = path, line = 1 } }):add(
      other.binary and ' not text, or too big to show: gf opens it' or (' %d lines changed, too many to show: gf opens it'):format(other.add + other.del),
      'SeamLabel'
    )
    return
  end
  local ka, kb = changes.key(C, path, 'from'), changes.key(C, path, 'to')
  local now = changes.lines(kb)
  M.lines(out, diff.items(changes.lines(ka), now, { fold = folded(#now) }), ka, kb, path, 0, 0)
end

-- rows kept for a range before those kept so far are let go: what some tens of big files come to
local KEPT = 40000

-- The rows of a changed file, its lines or its declarations of the kinds `shows` has on, none when it
-- has none of them; made once for the versions it is of, a way to show it and what the filter lets
-- through, who uses what over its lines being of that. For reading only.
local function rows_of(C, m, p, shows)
  local A, B = changes.lines(changes.key(C, p, 'from')), changes.lines(changes.key(C, p, 'to'))
  local key = (M.removed() and '-' or '+') .. (M.whole() and 'w' or '') .. (shows and outline.kinds_said(shows) or '') .. ' ' .. p
  local got = C.rows and C.rows[key]
  if got and got.A == A and got.B == B and got.m == m and got.visible == m.visible then
    return got.rows
  end
  local rows = {}
  if shows then
    kind_rows(rows, C, p, shows)
  else
    file_rows(rows, C, p)
  end
  C.kept = (C.kept or 0) + #rows
  if not C.rows or C.kept > KEPT then
    C.rows, C.kept = {}, #rows
  end
  C.rows[key] = { A = A, B = B, m = m, visible = m.visible, rows = rows }
  return rows
end

-- a changed file in its folder's diff: its path, then its rows; nothing when `shows` leaves it none
local function folder_file(C, m, p, shows)
  local s = C.files[p] or C.others[p].state
  local brief = s == 'gone' and not M.removed()
  local rows = (shows or not brief) and rows_of(C, m, p, shows) or {}
  if shows and #rows == 0 then
    return {}
  end
  local out = {
    row({ at = { path = p, line = 1 } }):add(' ' .. p, 'SeamBold'):add(s == 'new' and '   new file' or s == 'gone' and '   file gone' or '', 'SeamLabel'),
  }
  if brief then
    M.add_gone(out[1], (select(2, changes.stat(C, p))) or C.others[p].del)
    return out
  end
  return vim.list_extend(out, rows)
end

---------------------------------------------------------------- a type opened

--- A type opened in place with the diff on (seam.views.types' block),
--- its own lines marked: an added one `+`, the removed ones put back where
--- they were, `-`.
---@param d table the declaration: its path, name, line
---@param lines table[] the block's lines, by source line
---@return table[] lines
function M.block_diff(d, lines)
  local C = changes.get()
  local dc = C and changes.decl(C, d.path, d.name)
  if not dc then
    return lines
  end
  local A = changes.lines(changes.key(C, d.path, 'from'))
  local kb = changes.key(C, d.path, 'to')
  local added, before = {}, {}
  local b0 = dc.to and dc.to.s - 1 or 0
  local a0 = dc.from and dc.from.s - 1 or 0
  for _, it in ipairs(diff.items(diff.part(A, dc.from), diff.part(changes.lines(kb), dc.to))) do
    local on, near = version.now(d.path, kb, b0 + it.b)
    if it.kind == 'add' and on then
      added[on] = true
    elseif it.kind == 'del' and M.removed() then
      local at = near
      before[at] = before[at] or {}
      table.insert(before[at], { id = 'd' .. (a0 + it.a), names = {}, kind = 'del', text = A[a0 + it.a] or '' })
    end
  end
  local out, last = {}, nil
  for _, l in ipairs(lines) do
    if type(l.id) == 'number' then
      vim.list_extend(out, before[l.id] or {})
      before[l.id] = nil
      l.mark = added[l.id] and '+' or nil
      last = l.id
    end
    out[#out + 1] = l
  end
  -- removed past its last line
  for at = (last or 0) + 1, (last or 0) + 2 do
    vim.list_extend(out, before[at] or {})
  end
  return out
end

---------------------------------------------------------------- a function as it was

-- a function's line as written in a version: (name: Type, …) → name → gives
local function was_line(r, key, d, name, gives)
  local s = key and written.fn(key, d.line)
  local ps = {}
  for _, p in ipairs(s and s.params or {}) do
    ps[#ps + 1] = p.name .. (p.optional and '?' or '') .. (p.type and (': ' .. tv.simple(p.type)) or '')
  end
  local types_view = require 'seam.views.types'
  local known = function(w)
    return w:match '^%u' ~= nil
  end
  types_view.typed(r, '(' .. table.concat(ps, ', ') .. ')', known, {}, nil)
  r:add(' → ', 'SeamLabel'):add(name, 'SeamName'):add(' → ', 'SeamLabel')
  types_view.typed(r, s and s.ret and tv.simple(s.ret) or gives or '?', known, {}, nil)
end

--- How the function `node` changed, for its line in Types with the diff
--- on: its declaration's change when it is new or its signature changed.
---@param node table
---@return seam.DeclChange|nil
function M.fn_state(node)
  local C = changes.get()
  local d = C and changes.decl(C, node.path, node.name)
  return d and (d.state == 'new' or d.state == 'signature') and d or nil
end

--- Did the range change the type `name` declared in `path`, the range
--- ending at the working tree?
---@param path string
---@param name string
---@return boolean
function M.type_changed(path, name)
  local C = changes.get()
  return C ~= nil and changes.decl(C, path, name) ~= nil
end

--- What a function took and gave at the range's start, as written then.
---@param node table
---@param d seam.DeclChange
---@return seam.TSig|nil
function M.was_sig(node, d)
  local key = changes.key(assert(changes.get()), node.path, 'from')
  local s = key and d.from and written.fn(key, d.from.line)
  return s and tv.sig(s, nil) or nil
end

--- A function's line as it was at the range's start, `-` on red: with
--- `cols` in the Types view's shape and columns, what it takes, its name,
--- what it gives; else as written, its parameters named. `gives` what it
--- gives where that version does not write it.
---@param node table
---@param d seam.DeclChange
---@param gives string|nil
---@param cols? { pw: integer, nw: integer }
---@return table
function M.was_row(node, d, gives, cols)
  local C = assert(changes.get())
  local key = changes.key(C, node.path, 'from')
  local r = row { at = { path = node.path, line = math.max(1, node.line) }, change = true }
  r:add('-', 'SeamSignDelete'):add ' '
  local sig = cols and M.was_sig(node, d)
  if sig then
    local types_view = require 'seam.views.types'
    local known = function(w)
      return w:match '^%u' ~= nil
    end
    types_view.typed(r, tv.cut(tv.takes(sig), cols.pw), known, {}, nil)
    r:to(2 + cols.pw):add(' → ', 'SeamLabel'):add(node.name, 'SeamName')
    r:to(2 + cols.pw + 3 + cols.nw):add(' → ', 'SeamLabel')
    types_view.typed(r, sig.ret and tv.gives(sig) or gives or '?', known, {}, nil)
  else
    was_line(r, key, d.from, node.name, gives)
  end
  r.bg = 'SeamDiffDelete'
  return r
end

---------------------------------------------------------------- the view

--- Code with the diff for row `x`.
---@param out table[]
---@param x seam.ORow
---@param m table
---@param ctx seam.ViewCtx
function M.draw(out, x, m, ctx)
  local C = changes.get()
  if not C then
    out[#out + 1] = row():add(' git has not said yet', 'SeamLabel')
    return
  end
  if x.kind == 'test' then
    local tests = require 'seam.views.tests'
    tests.titles(out, x.change, ctx and ctx.width or 80)
    return tests.diff(out, C, x.change, not M.whole())
  end
  if x.kind == 'dir' then
    -- every changed file under it, each whole: nothing is left out or put behind a key. The
    -- ones past what `ctx.want` rows hold are the rest, drawn as they are come to (seam.tail)
    local list, at = files_under(m, C, x), 0
    local first, without, said = #out + 1, 0, nil
    local rest = {
      word = 'file',
      left = function()
        return #list - at
      end,
      next = function(to)
        at = at + 1
        local shows = M.kinds(list[at], x)
        local rows = folder_file(C, m, list[at], shows)
        if #rows == 0 then
          without, said = without + 1, outline.kinds_said(assert(shows))
        else
          if to ~= out or #to >= first then
            to[#to + 1] = row()
          end
          vim.list_extend(to, rows)
        end
        if at == #list and without > 0 then
          if to ~= out or #to >= first then
            to[#to + 1] = row()
          end
          to[#to + 1] = row():add((' %s with no %s%s'):format(plural(without, 'file'), said, M.whole() and '' or ' changed'), 'SeamLabel')
        end
      end,
    }
    while rest.left() > 0 and not (ctx and ctx.want and #out >= ctx.want) do
      rest.next(out)
    end
    if ctx then
      ctx.rest = rest
    end
    return
  end
  local path, name = subject(m, x)
  -- a review on the lines shown, as Code without the diff has it: its threads among the lines,
  -- what it says of them marked by their numbers
  local doc = st.review and st.review.doc
  local function words(start_idx, range)
    if doc then
      local said = require 'seam.review.said'
      local key = changes.key(C, path, 'to')
      local fo = require('seam.review.folds').opts()
      require('seam.review.draw').splice_code_rows(out, start_idx, path, doc, {
        width = ctx and ctx.width or 80,
        indent = '       ',
        range = range,
        key = key,
        -- what it says is of the lines on disk
        said = key == path and said.on() and said.of_file(doc, path, range) or nil,
        all_open = fo.all_open,
        folded = fo.folded,
      })
    end
  end
  if not name then
    local start_idx = #out + 1
    local shows = M.kinds(path, x)
    -- a review writes on the rows, so those it is on are its own
    if not doc then
      vim.list_extend(out, rows_of(C, m, path, shows))
    elseif shows then
      kind_rows(out, C, path, shows)
    else
      file_rows(out, C, path)
    end
    if shows and #out < start_idx then
      out[#out + 1] = row():add((' no %s %s this file'):format(outline.kinds_said(shows), M.whole() and 'at the top of' or 'changed in'), 'SeamLabel')
    end
    words(start_idx, nil)
    return
  end
  local items, ka, kb, a0, b0 = M.decl_items(C, path, name)
  if not items then
    out[#out + 1] = row():add(' its own lines are the same at both ends', 'SeamLabel')
    return
  end
  -- a declaration's own lines now; one gone has none for a review to speak of
  local d = changes.decl(C, path, name)
  local range = d and d.to and { d.to.s, d.to.e } or nil
  local start_idx = #out + 1
  M.lines(out, items, ka, kb, path, a0, b0)
  if range then
    words(start_idx, range)
  end
end

return M
