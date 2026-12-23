-- A file as a commit has it. Code is read by a key (seam.code): the path itself is the file on disk,
-- `git:<blob>:<path>` its text in some commit. Where a commit has the text that is on disk the key
-- is the path, so what is known of the files as they are, who uses what, holds for it too. The
-- texts a review needs are asked of git together, once, as the first of them is.
local code = require 'seam.code'
local M = {}

---@class seam.Version
---@field blob string git's name for the text
---@field lines string[]
---@field why 'a folder'|'binary'|nil why there are no lines to read

local got = {} ---@type table<string, seam.Version|false> by spec; false where the commit has no such file
local with = {} ---@type table<string, string[]> by spec, those to ask for together with it

local function spec_of(root, ref, path)
  return root .. '\n' .. ref .. ':./' .. path
end

--- A text as lines, as a file on disk is read.
---@param text string
---@return string[]
function M.lines_of(text)
  local out = vim.split((text:gsub('\r\n', '\n')), '\n', { plain = true })
  if out[#out] == '' then
    out[#out] = nil
  end
  return out
end

--- The objects `git cat-file --batch` gave, in the order asked; false for one missing.
---@param out string
---@param n integer how many were asked for
---@return ({ id: string, type: string, text: string }|false)[]
function M.objects(out, n)
  local res, i = {}, 1
  for k = 1, n do
    local nl = out:find('\n', i, true)
    if not nl then
      break
    end
    local id, type, size = out:sub(i, nl - 1):match '^(%x+) (%a+) (%d+)$'
    if id then
      res[k] = { id = id, type = type, text = out:sub(nl + 1, nl + tonumber(size)) }
      i = nl + tonumber(size) + 2
    else
      res[k] = false
      i = nl + 1
    end
  end
  return res
end

--- `specs`, each `{ ref, path }`, asked of git in one go once one of them is needed.
---@param root string
---@param specs string[][]
function M.together(root, specs)
  local list, seen = {}, {}
  for _, s in ipairs(specs) do
    local spec = spec_of(root, s[1], s[2])
    -- one a line: a path with a line break in it is asked for alone, and is not there
    if not seen[spec] and not s[2]:find '\n' then
      seen[spec] = true
      list[#list + 1] = spec
      with[spec] = list
    end
  end
end

local function fetch(root, specs)
  local asked = {}
  for i, spec in ipairs(specs) do
    asked[i] = spec:sub(#root + 2)
  end
  local r = vim
    .system({ 'git', '-C', root, 'cat-file', '--batch' }, { stdin = table.concat(asked, '\n') .. '\n', env = require('seam.changes').env, text = false })
    :wait()
  local objects = M.objects(r.stdout or '', #specs)
  for i, spec in ipairs(specs) do
    local o = objects[i]
    if not o then
      got[spec] = false
    elseif o.type ~= 'blob' then
      got[spec] = { blob = o.id, lines = {}, why = 'a folder' }
    elseif o.text:sub(1, 8000):find('\0', 1, true) then
      got[spec] = { blob = o.id, lines = {}, why = 'binary' }
    else
      got[spec] = { blob = o.id, lines = M.lines_of(o.text) }
    end
  end
end

--- `path` as the commit `ref` has it; nil where it has no such file.
---@param root string
---@param ref string
---@param path string
---@return seam.Version|nil
function M.get(root, ref, path)
  local spec = spec_of(root, ref, path)
  if got[spec] == nil then
    fetch(root, with[spec] or { spec })
    got[spec] = got[spec] or false
  end
  return got[spec] or nil
end

--- Forget what the commits had: a ref can name another one by now.
function M.reset()
  got = {}
end

-- each text by its key, and the file on disk it was last held against
local held = {}

-- the file on disk; with no repository opened, a review checked from the outside, none is known
local function disk_of(path)
  return code.root and code.file(path).lines or {}
end

--- The key code reads the text `lines` of `path` by, `blob` git's name for it: the path itself
--- while the file on disk reads the same.
---@param path string
---@param blob string
---@param lines string[]
---@return string
function M.key(path, blob, lines)
  local key = 'git:' .. blob .. ':' .. path
  local disk = disk_of(path)
  local h = held[key]
  if not h or h.disk ~= disk then
    h = { disk = disk, same = #disk == #lines and #lines > 0 and table.concat(disk, '\n') == table.concat(lines, '\n') }
    held[key] = h
  end
  if h.same then
    return path
  end
  if not code.has(key) then
    code.virtual(key, path, lines)
  end
  return key
end

--- Where line `l` of the version of `path` read by `key` is in the file on disk: nil when it is not
--- there any more, or not as it was; and then the line it would be at.
---@param path string
---@param key string|nil
---@param l integer
---@return integer|nil line, integer near
function M.now(path, key, l)
  if not key or key == path then
    return l, l
  end
  local A, B = code.file(key).lines, disk_of(path)
  local h = held[key]
  if not h or h.map_of ~= B then
    h = h or {}
    held[key] = h
    h.map_of = B
    h.hunks = vim.text.diff(table.concat(A, '\n') .. '\n', table.concat(B, '\n') .. '\n', { result_type = 'indices', algorithm = 'histogram' })
  end
  local off = 0
  for _, x in ipairs(h.hunks) do
    -- where a side has no lines, git names the one before
    local a, na, b, nb = x[1], x[2], x[3], x[4]
    a, b = na == 0 and a + 1 or a, nb == 0 and b + 1 or b
    if l < a then
      break
    elseif l < a + na then
      return nil, math.max(1, math.min(b + math.min(l - a, math.max(0, nb - 1)), #B))
    end
    off = b + nb - a - na
  end
  return l + off, l + off
end

return M
