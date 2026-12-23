-- The Outline: what a file declares at its top, its types, constants and
-- functions, as code without the insides of functions; a folder's file by
-- file. `f` `t` `v` `e` of the tree's bar say which of them, as for the tree's
-- rows. With the diff on, only those that changed so far as that shows, folded
-- to what changed; then, by name, what changed only inside and what is gone,
-- so that no change goes unsaid; `D` again, all of them, what changed lit. Who
-- uses each is over it.
local changed = require 'seam.views.changed'
local changes = require 'seam.changes'
local code = require 'seam.code'
local diff = require 'seam.diff'
local draw = require 'seam.draw'
local graph = require 'seam.graph'
local index = require 'seam.index'
local outline = require 'seam.outline'
local st = require 'seam.state'
local used = require 'seam.used'
local written = require 'seam.written'
local M = {}

local row, plural = draw.row, draw.plural

-- a constant with more lines than this is a table of data: its first few say what it holds
local LONG, FIRST = 14, 8

-- the kinds, by their keys on the tree's bar (seam.outline.SHOWS), in the order they are drawn
local ORDER = { 't', 'v', 'f' }
local LIT = { f = 'SeamShowF', t = 'SeamShowT', v = 'SeamShowV' }

local FN = { arrow_function = true, function_expression = true, ['function'] = true, generator_function = true, method_definition = true }

-- the lines strictly inside the functions written in lines s..e of the version `key`
local function insides(key, s, e)
  local out, root = {}, code.tree(key)
  local function into(n)
    for c in n:iter_children() do
      local sr, _, er = c:range()
      if er + 1 >= s and sr + 1 <= e then
        local b = FN[c:type()] and c:field('body')[1]
        if b and b:type() == 'statement_block' then
          local bs, _, be = b:range()
          for l = bs + 2, be do
            out[l] = true
          end
        else
          into(c)
        end
      end
    end
  end
  if root then
    into(root)
  end
  return out
end

---@class seam.Outside
---@field at integer[] the lines shown, by number
---@field text string[] the same, as written
---@field after table<integer, integer> how many are left out after the one there, by its number

-- the lines of `d` seen from outside: a function's as far as its body, else
-- all but the insides of the functions in it; its doc comment is left out
---@return seam.Outside
local function outside(key, d)
  local o = { at = {}, text = {}, after = {} }
  if not (key and d) then
    return o
  end
  local lines = changes.lines(key)
  local e = d.kind == 'fn' and (written.sig_end(key, d.line) or d.line) or d.e
  local hid = (d.kind == 'value' or d.kind == 'class') and insides(key, d.line, e) or {}
  for l = d.line, e do
    local last = o.at[#o.at]
    if not hid[l] then
      o.at[#o.at + 1], o.text[#o.text + 1] = l, lines[l] or ''
    elseif last then
      o.after[last] = (o.after[last] or 0) + 1
    end
  end
  return o
end

-- without the lines that are only comments: what they say is not of the declaration
local function code_only(lines)
  return vim.tbl_filter(function(l)
    return not (l:find '^%s*//' or l:find '^%s*/%*' or l:find '^%s*%*')
  end, lines)
end

--- How a declaration changed: `outside`, in what the Outline shows of it;
--- `inside`, only in a function's body or a comment; `gone`; nil, not at all.
---@param C seam.Changes
---@param path string
---@param d seam.DeclChange
---@return 'outside'|'inside'|'gone'|nil
function M.how(C, path, d)
  if not d.state or d.state == 'gone' then
    return d.state
  elseif not d.from then
    return 'outside'
  end
  local ka, kb = changes.key(C, path, 'from'), changes.key(C, path, 'to')
  local function whole(key, x)
    return vim.list_slice(changes.lines(key), x.s, x.e)
  end
  if not diff.differs(whole(ka, d.from), whole(kb, d.to)) then
    -- only moved left or right, or broken into lines elsewhere
    return nil
  elseif d.kind == 'fn' and d.state ~= 'signature' then
    return 'inside'
  end
  return diff.differs(code_only(outside(ka, d.from).text), code_only(outside(kb, d.to).text)) and 'outside' or 'inside'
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

-- one declaration's rows; with `C` as the range changed it, `how` (M.how)
local function declaration(out, C, path, d, how)
  local ka = C and changes.key(C, path, 'from') or nil
  local kb = C and changes.key(C, path, 'to') or path
  local now, items = outside(kb, d.to), {}
  if C and how then
    local was = outside(ka, d.from)
    items = vim.list_slice((diff.items(was.text, now.text)))
    if not changed.whole() or #items > LONG and d.kind == 'value' and d.from then
      items = M.fold(items)
    end
    for i, it in ipairs(items) do
      -- from lines of what is shown to lines of the files
      items[i] = vim.tbl_extend('force', it, {
        a = it.a and was.at[it.a],
        b = it.b and (now.at[it.b] or now.at[#now.at] + 1),
      })
    end
  else
    for _, l in ipairs(now.at) do
      items[#items + 1] = { kind = 'same', b = l }
    end
  end
  if d.kind == 'value' and not (how and d.from) and #items > LONG then
    items[FIRST + 1] = { kind = 'fold', said = plural(#items - FIRST, 'more line') }
    items = vim.list_slice(items, 1, FIRST + 1)
  end
  local list = {}
  for _, it in ipairs(items) do
    list[#list + 1] = it
    local n = it.kind ~= 'del' and it.b and now.after[it.b]
    if n then
      list[#list + 1] = { kind = 'fold', said = plural(n, 'line') .. ' inside' }
    end
  end
  local first = #out + 1
  local indent = changed.lines(out, list, ka, kb, path, 0, 0)
  used.lift(out, first)
  -- in a new file all of them are, and the file says so
  if C and d.state == 'new' and C.files[path] ~= 'new' then
    used.word(out[first], 'new', 'SeamDiffAddNr', indent)
  elseif how == 'inside' then
    used.word(out[first], 'changed inside', 'SeamDiffAddNr', indent)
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

local EVERY = { f = true, t = true, v = true }
-- the kinds drawn for the row `x`
local function kinds(x)
  return not x.whole and st.outline and st.outline.shows or EVERY
end

---@class seam.Declared
---@field shown integer how many declarations have rows
---@field inside string[] the names of those changed only inside
---@field gone string[]

-- the rows of what `path` declares, with `C` what the range changed of it; `here` the name of the one the
-- tree's cursor is on, `sh` the kinds
---@return seam.Declared
local function file(out, C, path, here, sh)
  local res = { shown = 0, inside = {}, gone = {} }
  local list
  if C then
    list = (changes.file(C, path) or { list = {} }).list
  else
    list = vim.tbl_map(function(d)
      return { name = d.name, kind = d.kind, to = d }
    end, changes.decls_of(path))
  end
  local by, lines = { t = {}, v = {}, f = {} }, changes.lines(C and changes.key(C, path, 'to') or path)
  for _, d in ipairs(list) do
    local k = outline.DECL_KEY[d.kind]
    if d.to and outline.takes(sh, d.kind, lines[d.to.line]) or not d.to and sh[k] then
      local how = C and M.how(C, path, d)
      if not C or how == 'outside' or (how ~= 'gone' and changed.whole()) then
        table.insert(by[k], { d, how or nil })
      elseif how then
        table.insert(res[how], d.name)
      end
    end
  end
  local tall = false
  for _, k in ipairs(ORDER) do
    for i, it in ipairs(by[k]) do
      local d, rows = it[1], {}
      declaration(rows, C, path, d, it[2])
      -- those of one line each stand together, the longer ones apart, and those with something over them
      local long = #rows > 1 or rows[1].over ~= nil
      if res.shown > 0 and (i == 1 or tall or long) then
        gap(out)
      end
      tall = long
      if d.name == here then
        rows[1].meta.here = true
        rows[1].line_hl = 'SeamLit'
      end
      vim.list_extend(out, rows)
      res.shown = res.shown + 1
    end
  end
  return res
end

--- The first row: which kinds are drawn, by the keys that say so, and what `D` narrows it to. On the
--- code screen those keys are Vim's own, so they are not offered there: a kind left out on the tree
--- is said in words.
---@param out table[]
---@param x seam.ORow
---@param said string|nil
function M.bar(out, x, said)
  local sh = kinds(x)
  if st.screen == 'code' then
    if sh.e or not (sh.f and sh.t and sh.v) then
      local on = (sh.f or sh.t or sh.v) and 'only ' .. outline.kinds_said(sh) or 'nothing'
      said = on .. ', as chosen on the tree' .. (said and '   ' .. said or '')
    end
    if said then
      out[#out + 1] = row():add(' ' .. said, 'SeamLabel')
      out[#out + 1] = row()
    end
    return
  end
  local r = row():add ' '
  for i, k in ipairs(outline.SHOWS) do
    r:add(i == 1 and '' or k.key == 'e' and '     ' or '   ')
    r:add(k.key, sh[k.key] and (LIT[k.key] or 'SeamKey') or 'SeamDim'):add(' ' .. k.word, sh[k.key] and 'SeamText' or 'SeamDim')
  end
  if said then
    r:add('     ' .. said, 'SeamLabel')
  end
  out[#out + 1] = r
  out[#out + 1] = row()
end

-- what `D` narrowed it to, said on the first row
local function only()
  return not changed.whole() and 'only what changed, D for all' or nil
end

local function one_file(out, C, x, path, here, width)
  local on = C and C.files[path] and C or nil
  M.bar(out, x, on and only() or not on and C and 'nothing in this file changed' or nil)
  local res = file(out, on, path, here, kinds(x))
  if res.shown == 0 then
    out[#out + 1] = row():add(on and ' no declaration changed on the outside' or ' none declared at the top of this file', 'SeamLabel')
  end
  if #res.inside + #res.gone > 0 then
    gap(out)
  end
  named(out, 'changed only inside', res.inside, 'SeamText', width)
  named(out, 'gone', res.gone, 'SeamGone', width)
end

-- a folder's files one after another, the ones past what the pane shows drawn as they are come to (seam.tail)
local function folder(out, C, m, x, ctx)
  local dir = outline.full(x.item)
  local pre, top = dir .. '/', graph.visible(m, 'top')
  local function under(p)
    return p:sub(1, #pre) == pre and top(p) and not index.is_test(p)
  end
  -- a folder of the reading list has the files of its part, its tests where that is what they are
  local list = C and (x.files and vim.tbl_filter(function(p)
    return C.files[p] ~= nil
  end, x.files) or vim.tbl_filter(under, C.list)) or {}
  local on = #list > 0 and C or nil
  if not on then
    list = vim.tbl_filter(under, vim.tbl_keys(outline.files(m)))
    table.sort(list)
  end
  M.bar(out, x, on and only() or not on and C and 'nothing in this folder changed' or nil)
  local at, quiet, gone = 0, {}, {}
  local rest = {
    word = 'file',
    left = function()
      return #list - at
    end,
    next = function(to)
      at = at + 1
      local p = list[at]
      local short = p:sub(#pre + 1)
      if on and on.files[p] == 'gone' then
        gone[#gone + 1] = short
      else
        local rows = {}
        local res = file(rows, on, p, nil, kinds(x))
        if res.shown > 0 or #res.gone > 0 then
          gap(to)
          to[#to + 1] = row({ at = { path = p, line = 1 } }):add(' ' .. short, 'SeamBold'):add(on and on.files[p] == 'new' and '   new file' or '', 'SeamLabel')
          vim.list_extend(to, rows)
          named(to, 'gone', res.gone, 'SeamGone', ctx.width)
          to[#to + 1] = row()
        elseif #res.inside > 0 then
          quiet[#quiet + 1] = short
        end
      end
      if at == #list then
        gap(to)
        named(to, plural(#quiet, 'file') .. ' changed only inside', quiet, 'SeamText', ctx.width)
        named(to, plural(#gone, 'file') .. ' gone', gone, 'SeamGone', ctx.width)
      end
    end,
  }
  while rest.left() > 0 and not (ctx.want and #out >= ctx.want) do
    rest.next(out)
  end
  ctx.rest = rest
end

--- The Outline of row `x`: of a file, of a folder's files, of the file a
--- function or a type is in, that one lit.
---@param out table[]
---@param x seam.ORow
---@param m table
---@param _ string
---@param ctx seam.ViewCtx
function M.draw(out, x, m, _, ctx)
  local C = changed.on() and changes.get() or nil
  if x.kind == 'dir' then
    return folder(out, C, m, x, ctx)
  end
  local n = x.kind == 'fn' and m.graph.nodes[x.id]
  one_file(out, C, x, n and n.path or x.path, n and n.name or x.name, ctx.width)
end

--- The row of the declaration the tree's cursor is on, for the pane to rest on.
---@param rows table[]
---@return integer|nil
function M.cursor(rows)
  for i, r in ipairs(rows) do
    if r.meta.here then
      return i
    end
  end
end

return M
