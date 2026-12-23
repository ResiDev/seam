-- Where a review's words are in the code as it is now. A review names a declaration
-- (`sendMessage`, `sendMessage.handler`) and quotes a line of it; the lines are looked up in the
-- file each time it is read, so an edit above them moves nothing. Read off the file on disk, or
-- off the version of it a review's range ends at (seam.version), with treesitter, never off the
-- index, which can be older than the file.
local M = {}

local cache = {}

---@class seam.Where the lines a declaration takes
---@field s integer
---@field e integer

local function stamp_of(full)
  local stat = vim.uv.fs_stat(full)
  return stat and stat.type == 'file' and ('%d.%d:%d'):format(stat.mtime.sec, stat.mtime.nsec, stat.size) or nil
end

--- Did `path` change on disk since something was last looked up in it?
---@param root string
---@param path string
---@return boolean
function M.changed(root, path)
  local full = root .. '/' .. path
  local hit = cache[full]
  return hit ~= nil and hit.stamp ~= stamp_of(full)
end

---@class seam.Text a file to look things up in
---@field path string
---@field lines string[]

--- The text of `path` to look things up in, read again only when it changed on disk; with the
--- `key` of another version of it (seam.version), that one. Nil where there is no file.
---@param root string
---@param path string
---@param key? string
---@return seam.Text|nil
function M.at(root, path, key)
  if key and key ~= path then
    cache[key] = cache[key] or { path = path, lines = require('seam.code').file(key).lines, found = {} }
    return cache[key]
  end
  local full = root .. '/' .. path
  local stamp = stamp_of(full)
  if not stamp then
    return nil
  end
  local hit = cache[full]
  if hit and hit.stamp == stamp then
    return hit
  end
  local ok, lines = pcall(vim.fn.readfile, full)
  if not ok then
    return nil
  end
  hit = { path = path, stamp = stamp, lines = lines, found = {} }
  cache[full] = hit
  return hit
end

local function lang_of(path)
  if path:match '%.[jt]sx$' or path:match '%.[mc]?js$' then
    return 'tsx'
  elseif path:match '%.[mc]?ts$' then
    return 'typescript'
  end
  local ft = vim.filetype.match { filename = path }
  return ft and vim.treesitter.language.get_lang(ft) or ft
end

local function root_of(F)
  if F.root == nil then
    F.root = false
    -- seam.code adds the parsers' folder to the runtimepath as it loads
    require 'seam.code'
    F.text = table.concat(F.lines, '\n')
    local ok, parser = pcall(vim.treesitter.get_string_parser, F.text, lang_of(F.path) or '')
    if ok and parser then
      local okp, trees = pcall(parser.parse, parser)
      F.root = okp and trees and trees[1] and trees[1]:root() or false
    end
  end
  return F.root or nil
end

-- the name a node declares: a declaration's `name`, an object's `key`. A use of a name has
-- neither, so a call or an import never answers for the declaration
local DECLARES = { name = true, key = true }
local NOT = { import_specifier = true, export_specifier = true, jsx_attribute = true, jsx_opening_element = true, jsx_self_closing_element = true }
local function name_of(node, text)
  if NOT[node:type()] then
    return nil
  end
  for field in pairs(DECLARES) do
    local n = node:field(field)[1]
    if n then
      return (vim.treesitter.get_node_text(n, text):gsub('^[\'"](.*)[\'"]$', '%1'))
    end
  end
end

-- the outermost node under `node` that declares `name`, the first of them in the file
local function declared(node, name, text)
  local level = { node }
  while #level > 0 do
    local below = {}
    for _, n in ipairs(level) do
      for child in n:iter_children() do
        if child:named() then
          if name_of(child, text) == name then
            return child
          end
          below[#below + 1] = child
        end
      end
    end
    level = below
  end
end

-- `parts` one inside another. A name can hold dots of its own, Lua's `M.find`, so the most of
-- them that are one name come first
local function named(node, parts, text)
  if not node or #parts == 0 then
    return node
  end
  for n = #parts, 1, -1 do
    local outer = declared(node, table.concat(parts, '.', 1, n), text)
    local found = outer and named(outer, vim.list_slice(parts, n + 1), text)
    if found then
      return found
    end
  end
end

-- the whole statement a declaration is: `export const x = …` from its `export`
local OUTER = { lexical_declaration = true, variable_declaration = true, export_statement = true }
local function whole(node)
  local p = node:parent()
  while p and OUTER[p:type()] do
    node, p = p, p:parent()
  end
  return node
end

--- The lines `at` takes in `F`: a declaration's name, or one inside another,
--- `outer.inner`. Nil when the file has none of that name.
---@param F seam.Text|nil
---@param at string
---@return seam.Where|nil
function M.find(F, at)
  if not F then
    return nil
  end
  if F.found[at] ~= nil then
    return F.found[at] or nil
  end
  F.found[at] = false
  local node = named(root_of(F), vim.split(at, '.', { plain = true }), F.text)
  if node then
    local sr, _, er, ec = whole(node):range()
    F.found[at] = { s = sr + 1, e = ec == 0 and er or er + 1 }
  end
  return F.found[at] or nil
end

--- The name of a declaration in `F` whose last part is that of `at`, for one that is not
--- there as written: `M.thread` for `thread`.
---@param F seam.Text|nil
---@param at string
---@return string|nil
function M.near(F, at)
  local want = at:match '[^.]+$'
  local function look(node, outer)
    for child in node:iter_children() do
      local name = child:named() and name_of(child, F.text)
      local full = name and (outer and outer .. '.' .. name or name) or outer
      if name and full ~= at and name:match '[^.]+$' == want then
        return full
      end
      local found = look(child, full)
      if found then
        return found
      end
    end
  end
  local top = F and want and root_of(F)
  return top and look(top, nil) or nil
end

-- a comment's line, which names a thing without using it
local function comment(line)
  return line:match '^%s*//' or line:match '^%s*/?%*' or line:match '^%s*%-%-'
end

--- The first line from `s` to `e` that holds `text` as written, its blanks aside. A line of code
--- before a comment.
---@param F seam.Text|nil
---@param text string
---@param s? integer
---@param e? integer
---@return integer|nil
function M.line(F, text, s, e)
  text = vim.trim(text or '')
  if not F or text == '' then
    return nil
  end
  local said
  for l = s or 1, math.min(e or #F.lines, #F.lines) do
    if F.lines[l]:find(text, 1, true) then
      if not comment(F.lines[l]) then
        return l
      end
      said = said or l
    end
  end
  return said
end

--- Where lines `s` to `e` are now, `from` and `to` what the first and the last of them read, blanks
--- aside: where they were while they still read so, else the one other place the file has them,
--- as many lines apart, or, the lines between them more or fewer now, the one place each is. Nil
--- when they are nowhere, or in several places and nothing says which.
---@param F seam.Text|nil
---@param s integer
---@param e integer
---@param from string
---@param to string
---@return integer|nil s, integer|nil e
function M.follow(F, s, e, from, to)
  if not F then
    return nil
  end
  F.trimmed = F.trimmed or vim.tbl_map(vim.trim, F.lines)
  local T, n = F.trimmed, e - s
  from, to = vim.trim(from), vim.trim(to)
  if T[s] == from and T[e] == to then
    return s, e
  end
  local whole, first, last = {}, {}, {}
  for l = 1, #T do
    if T[l] == from then
      first[#first + 1] = l
      if T[l + n] == to then
        whole[#whole + 1] = l
      end
    end
    if T[l] == to then
      last[#last + 1] = l
    end
  end
  if #whole == 1 then
    return whole[1], whole[1] + n
  end
  if #whole == 0 and n > 0 and #first == 1 and #last == 1 and first[1] < last[1] then
    return first[1], last[1]
  end
end

--- The first line of code from `s` to `e` that uses the name `name`, a whole word.
---@param F seam.Text|nil
---@param name string
---@param s? integer
---@param e? integer
---@return integer|nil
function M.name(F, name, s, e)
  if not F or name == '' then
    return nil
  end
  local pat = '%f[%w_$]' .. vim.pesc(name) .. '%f[^%w_$]'
  for l = s or 1, math.min(e or #F.lines, #F.lines) do
    if F.lines[l]:find(pat) and not comment(F.lines[l]) then
      return l
    end
  end
end

return M
