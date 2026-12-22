-- The code of a file's version without its comments, by treesitter: to tell
-- a change to the code from a change to what is said of it.
local changes = require 'seam.changes'
local code = require 'seam.code'
local M = {}

-- a comment a tool reads: a change to one is a change to what runs or is checked
local DIRECTIVES = { '@ts%-', 'eslint', 'oxlint', 'biome%-', 'prettier%-', 'fallow%-', '__PURE__', 'istanbul', 'c8 ', 'webpack', '@vite', '@jsx', '^///' }
local function directive(text)
  for _, d in ipairs(DIRECTIVES) do
    if text:find(d) then
      return true
    end
  end
  return false
end

local queries = {}
local function comments(lang)
  if queries[lang] == nil then
    local ok, q = pcall(vim.treesitter.query.parse, lang, '(comment) @c')
    queries[lang] = ok and q or false
  end
  return queries[lang]
end

--- A version's lines, each where it was, with its comments out; as they are
--- when treesitter does not read it.
---@param key string|nil
---@return string[]
function M.lines(key)
  if not key then
    return {}
  end
  local P = code.file(key)
  if P.bare then
    return P.bare
  end
  local lines = vim.list_slice(changes.lines(key))
  P.bare = lines
  local root, text = code.tree(key)
  local q = root and comments(P.lang)
  if not q then
    return lines
  end
  local at = {}
  for _, node in q:iter_captures(root, text) do
    if not directive(vim.treesitter.get_node_text(node, text)) then
      local up = node:parent()
      -- `{/* … */}` in JSX goes with its braces
      node = up and up:type() == 'jsx_expression' and up:named_child_count() == 1 and up or node
      at[#at + 1] = { node:range() }
    end
  end
  -- from the last, so the ones before are where they were
  for i = #at, 1, -1 do
    local sr, sc, er, ec = unpack(at[i])
    if sr == er then
      lines[sr + 1] = lines[sr + 1]:sub(1, sc) .. lines[sr + 1]:sub(ec + 1)
    else
      lines[sr + 1] = lines[sr + 1]:sub(1, sc)
      for l = sr + 2, er do
        lines[l] = ''
      end
      lines[er + 1] = (lines[er + 1] or ''):sub(ec + 1)
    end
  end
  return lines
end

--- Its lines from `s` to `e`, all of them without: the comments out, and the
--- lines blank or then blank.
---@param key string|nil
---@param s? integer
---@param e? integer
---@return string
function M.text(key, s, e)
  local lines, out = M.lines(key), {}
  for i = s or 1, math.min(e or #lines, #lines) do
    local l = lines[i]:gsub('%s+$', '')
    if l ~= '' then
      out[#out + 1] = l
    end
  end
  return table.concat(out, '\n')
end

--- Did only the comments of a declaration, or its blank lines, change?
---@param C seam.Changes
---@param path string
---@param d seam.DeclChange
---@return boolean
function M.only_said(C, path, d)
  if d.said == nil then
    d.said = d.from ~= nil
      and d.to ~= nil
      and d.state ~= nil
      and M.text(changes.key(C, path, 'from'), d.from.s, d.from.e) == M.text(changes.key(C, path, 'to'), d.to.s, d.to.e)
  end
  return d.said
end

return M
