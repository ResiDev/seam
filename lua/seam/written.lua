-- What a file has written, asked of its treesitter tree: a function's
-- signature as written, and the types the file declares.
local code = require 'seam.code'
local tv = require 'seam.typesview'
local M = {}

local FN = {
  function_declaration = true,
  generator_function_declaration = true,
  arrow_function = true,
  function_expression = true,
  ['function'] = true,
  method_definition = true,
}

local TYPE = {
  type_alias_declaration = 'type',
  interface_declaration = 'interface',
  class_declaration = 'class',
  abstract_class_declaration = 'class',
  enum_declaration = 'enum',
}

local function text(n, src)
  return vim.treesitter.get_node_text(n, src)
end

local function field(n, f)
  return n and n:field(f)[1]
end

-- the first function at or under `n`, depth first
local function first_fn(n)
  if FN[n:type()] then
    return n
  end
  -- a value is no function, whatever functions it holds: `register({ perform() {} })`
  if n:type() == 'variable_declarator' then
    local v = field(n, 'value')
    return v and FN[v:type()] and v or nil
  end
  for c in n:iter_children() do
    if c:named() then
      local f = first_fn(c)
      if f then
        return f
      end
    end
  end
end

-- a type annotation's text without its colon
local function annotation(n, src)
  return n and vim.trim((text(n, src):gsub('^:%s*', ''))) or nil
end

--- The signature written for the function declared on `line` of `path`:
--- its type parameters, its parameters with their types where written,
--- and its return where written. Nil when no function starts there.
---@param path string
---@param line integer
---@return seam.TSig|nil
-- the function declared on `line` of `path`, its node and the file's text
local function fn_at(path, line)
  local root, src = code.tree(path)
  local l = code.file(path).lines[line]
  if not root or not l then
    return nil
  end
  local c = #l:match '^%s*'
  local n = root:named_descendant_for_range(line - 1, c, line - 1, c)
  while n and n:parent() and n:parent():type() ~= 'program' and n:parent():start() == line - 1 do
    n = n:parent()
  end
  return n and first_fn(n), src
end

--- Where the signature of the function declared on `line` of `path` ends:
--- the line its body starts on and the byte before it, both 1-based.
---@param path string
---@param line integer
---@return integer|nil, integer|nil
function M.sig_end(path, line)
  local f = fn_at(path, line)
  local b = f and field(f, 'body')
  if not b then
    return nil
  end
  local r, c = b:start()
  return r + 1, c
end

function M.fn(path, line)
  local f, src = fn_at(path, line)
  if not f then
    return nil
  end
  local sig = { tparams = {}, params = {} }
  local tps = field(f, 'type_parameters')
  for p in tps and tps:iter_children() or function() end do
    if p:type() == 'type_parameter' then
      sig.tparams[#sig.tparams + 1] = tv.tparam(text(p, src))
    end
  end
  local ps = field(f, 'parameters')
  if ps then
    for p in ps:iter_children() do
      local t = p:type()
      if t == 'required_parameter' or t == 'optional_parameter' then
        local pat = field(p, 'pattern')
        sig.params[#sig.params + 1] = {
          name = pat and text(pat, src):gsub('%s+', ' ') or '?',
          type = annotation(field(p, 'type'), src),
          optional = t == 'optional_parameter' or field(p, 'value') ~= nil,
        }
      end
    end
  elseif field(f, 'parameter') then
    sig.params[1] = { name = text(field(f, 'parameter'), src), optional = false }
  end
  sig.ret = annotation(field(f, 'return_type'), src)
  return sig
end

---@class seam.WType
---@field name string
---@field kind string type, interface, class or enum
---@field path string
---@field line integer where it is declared, `export` and all
---@field end_line integer
---@field exported boolean

--- The types declared at the top of `path`, in its order.
---@param path string
---@return seam.WType[]
function M.types(path)
  local P = code.file(path)
  if P.wtypes then
    return P.wtypes
  end
  local out = {}
  P.wtypes = out
  local root, src = code.tree(path)
  if not root then
    return out
  end
  for c in root:iter_children() do
    local d = c:type() == 'export_statement' and field(c, 'declaration') or c
    local kind = d and TYPE[d:type()]
    local name = kind and field(d, 'name')
    if name then
      local sr, _, er, ec = c:range()
      out[#out + 1] = {
        name = text(name, src),
        kind = kind,
        path = path,
        line = sr + 1,
        end_line = (ec == 0 and er > sr) and er or er + 1,
        exported = d ~= c,
      }
    end
  end
  return out
end

--- The type `name` declared at the top of `path`.
---@param path string
---@param name string
---@return seam.WType|nil
function M.type_in(path, name)
  for _, t in ipairs(M.types(path)) do
    if t.name == name then
      return t
    end
  end
end

-- what names a value or a type where it is used, as the index reads a file's uses
local NAMES = { identifier = true, type_identifier = true, shorthand_property_identifier = true }

-- the declaration or statement at the top of a file that holds `line`
local function top_at(root, line)
  local hit
  for c in root:iter_children() do
    local sr, _, er = c:range()
    if sr <= line - 1 and line - 1 <= er then
      hit = c
    end
  end
  return hit
end

--- Each place `name` is written in the declaration at the top of `path` that holds `line`,
--- in the order written: `col` 0-based.
---@param path string
---@param line integer
---@param name string
---@return { line: integer, col: integer }[]
function M.named(path, line, name)
  local out = {}
  local root, src = code.tree(path)
  local function walk(n)
    if NAMES[n:type()] then
      if text(n, src) == name then
        local r, c = n:start()
        out[#out + 1] = { line = r + 1, col = c }
      end
      return
    end
    for c in n:iter_children() do
      walk(c)
    end
  end
  local decl = root and top_at(root, line)
  if decl then
    walk(decl)
  end
  return out
end

--- The name of the declaration at the top of `path` that holds `line`, a type's or a
--- function's; nil in none, and in a statement that declares no name.
---@param path string
---@param line integer
---@return string|nil
function M.holder(path, line)
  local root, src = code.tree(path)
  local c = root and top_at(root, line)
  local d = c and c:type() == 'export_statement' and field(c, 'declaration') or c
  local name = d and field(d, 'name')
  return name and text(name, src) or nil
end

return M
