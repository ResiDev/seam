-- nvim --headless --clean -l scan.lua <repo> <files> <out>, or its value: the
-- function that scans one file.
-- What one TypeScript file says, from its text alone: its exports, its
-- imports, and every place it names something it imports or declares at its
-- top. extract.lua puts the files together; with many to read it runs this
-- script in a few processes, each with its share, `<files>` a line a path.
local site = vim.fn.stdpath 'data' .. '/site/parser/'
local function add_lang(lang)
  local ok, found = pcall(vim.treesitter.language.add, lang)
  if not (ok and found) then
    vim.treesitter.language.add(lang, { path = site .. lang .. '.so' })
  end
end
add_lang 'typescript'
add_lang 'tsx'

local function text_of(node, src)
  return vim.treesitter.get_node_text(node, src)
end
local function line_of(node)
  return (node:start()) + 1
end

local KIND = {
  function_declaration = 'function',
  generator_function_declaration = 'function',
  class_declaration = 'class',
  abstract_class_declaration = 'class',
  interface_declaration = 'interface',
  type_alias_declaration = 'type',
  enum_declaration = 'enum',
}

local function members_of(decl, src)
  local out = {}
  local body = decl:field('body')[1] or decl:field('value')[1]
  if not body then
    return out
  end
  for child in body:iter_children() do
    local t = child:type()
    local name
    if t == 'property_signature' or t == 'method_signature' or t == 'public_field_definition' or t == 'method_definition' then
      local acc = false
      for c in child:iter_children() do
        if c:type() == 'accessibility_modifier' and text_of(c, src) ~= 'public' then
          acc = true
        end
      end
      local n = child:field('name')[1]
      if n and not acc then
        name = text_of(n, src)
      end
    elseif t == 'enum_assignment' then
      local n = child:field('name')[1]
      name = n and text_of(n, src)
    elseif t == 'property_identifier' and body:type() == 'enum_body' then
      name = text_of(child, src)
    end
    if name and name:sub(1, 1) ~= '#' then
      out[#out + 1] = { name = name, line = line_of(child) }
    end
  end
  return out
end

local Q = {}
for _, lang in ipairs { 'typescript', 'tsx' } do
  Q[lang] = vim.treesitter.query.parse(
    lang,
    [[
    [(identifier) (type_identifier) (shorthand_property_identifier)] @id
    (member_expression object: (identifier) @ns property: (property_identifier) @prop)
    (nested_type_identifier module: (identifier) @ns name: (type_identifier) @prop)
  ]]
  )
end
local function excluded(node)
  local p = node:parent()
  while p do
    local ty = p:type()
    if ty == 'import_statement' or ty == 'export_clause' or (ty == 'export_statement' and p:field('source')[1]) then
      return true
    end
    if ty == 'program' then
      return false
    end
    p = p:parent()
  end
end
local function role(node)
  if node:type() == 'type_identifier' then
    return 'type'
  end
  local p = node:parent()
  if not p then
    return 'read'
  end
  local pt = p:type()
  if pt == 'member_expression' and p:field('property')[1] and p:field('property')[1]:id() == node:id() then
    node = p
    p = p:parent()
    pt = p and p:type() or ''
  elseif pt == 'nested_type_identifier' then
    return 'type'
  end
  if
    (pt == 'call_expression' and p:field('function')[1] and p:field('function')[1]:id() == node:id())
    or pt == 'new_expression'
    or pt == 'jsx_opening_element'
    or pt == 'jsx_self_closing_element'
  then
    return 'call'
  end
  if pt == 'assignment_expression' and p:field('left')[1] and p:field('left')[1]:id() == node:id() then
    return 'set'
  end
  if pt == 'member_expression' then
    return 'read'
  end
  if pt == 'arguments' or pt == 'jsx_expression' then
    return 'pass'
  end
  return 'read'
end

-- an identifier that declares a name, or sits in `typeof`, names no call
local function declares(node)
  local p = node:parent()
  if not p then
    return false
  end
  local pt = p:type()
  if pt == 'jsx_closing_element' or pt == 'required_parameter' or pt == 'optional_parameter' then
    return true
  end
  local nm = p:field('name')[1]
  if nm and nm:id() == node:id() and pt ~= 'jsx_opening_element' and pt ~= 'jsx_self_closing_element' then
    return true
  end
  while p do
    pt = p:type()
    if pt == 'type_query' then
      return true
    elseif pt:match '_statement$' or pt:match '_declaration$' or pt == 'program' then
      return false
    end
    p = p:parent()
  end
  return false
end
-- a test's call: `it`, `test`, `describe` and the like, `it.only`,
-- `test.each(rows)`
local TESTS = { it = true, test = true, describe = true, bench = true, suite = true }
local function test_callee(fn, src)
  if fn and fn:type() == 'call_expression' then
    fn = fn:field('function')[1]
  end
  while fn and fn:type() == 'member_expression' do
    fn = fn:field('object')[1]
  end
  return fn and fn:type() == 'identifier' and text_of(fn, src) or nil
end

---@class seam.Scan what one file says, from its text alone
---@field exports { as: string, name: string, kind: string, line: integer, end_line: integer, members: table[], range: integer[] }[]
---@field imports table<string, { spec: string|nil, name: string }> by the local name
---@field reexports table[]
---@field top table<string, { line: integer, kind: string, span: integer[], end_line: integer }>
---@field refs table[] each place it names an import or a name of its top, in order: { name, row, col, role, declares, is_type, ns, lib_name, lib_top }, `ns` the namespace import before the dot, or for a function named through an object of modules `convex:<import path>\n<module path>` or `object:<import>\n<module>`
---@field loads integer[][] the ranges outside every callable and value, which run when it loads
---@field last integer

---@param repo string
---@param path string
---@return seam.Scan
local function scan(repo, path)
  local src = table.concat(vim.fn.readfile(repo .. '/' .. path), '\n')
  local lang = path:match '%.tsx$' and 'tsx' or 'typescript'
  local root = vim.treesitter.get_string_parser(src, lang):parse()[1]:root()
  local f = { imports = {}, reexports = {}, top = {} }
  local exports, local_exports = {}, {}

  local function add_export(name_node, decl, kind, as)
    local name = text_of(name_node, src)
    if kind == 'function' and lang == 'tsx' and name:match '^%u' then
      kind = 'component'
    end
    as = as or name
    exports[as] = {
      as = as,
      name = name,
      kind = kind,
      line = line_of(name_node),
      end_line = (select(1, decl:end_())) + 1,
      members = members_of(decl, src),
      range = { decl:range() },
    }
  end

  local function remember(n, decl, kind, span)
    local name = text_of(n, src)
    if kind == 'function' and lang == 'tsx' and name:match '^%u' then
      kind = 'component'
    end
    -- `const Status = {…}; type Status = …`: the value keeps the name, its calls its own
    if f.top[name] and (kind == 'type' or kind == 'interface') then
      return
    end
    f.top[name] = { node = n, decl = decl, kind = kind, span = span or decl }
  end

  local function declare(decl, exported)
    if decl:type() == 'ambient_declaration' then
      decl = decl:named_child(0) or decl
    end
    local kind = KIND[decl:type()]
    if kind then
      local n = decl:field('name')[1]
      if n then
        remember(n, decl, kind)
        if exported then
          add_export(n, decl, kind)
        end
      end
    elseif decl:type() == 'lexical_declaration' or decl:type() == 'variable_declaration' then
      for d in decl:iter_children() do
        if d:type() == 'variable_declarator' then
          local n, v = d:field('name')[1], d:field('value')[1]
          if n and n:type() == 'identifier' then
            local k = (v and (v:type() == 'arrow_function' or v:type() == 'function_expression' or v:type() == 'function')) and 'function' or 'const'
            remember(n, decl, k, d)
            if exported then
              add_export(n, decl, k)
            end
          end
        end
      end
    end
  end

  for node in root:iter_children() do
    local ty = node:type()
    if ty == 'import_statement' then
      local s = node:field('source')[1]
      local spec = s and text_of(s, src):sub(2, -2)
      for clause in node:iter_children() do
        if clause:type() == 'import_clause' then
          for c in clause:iter_children() do
            if c:type() == 'identifier' then
              f.imports[text_of(c, src)] = { spec = spec, name = 'default' }
            elseif c:type() == 'namespace_import' then
              local id = c:named_child(0)
              if id then
                f.imports[text_of(id, src)] = { spec = spec, name = '*' }
              end
            elseif c:type() == 'named_imports' then
              for sp in c:iter_children() do
                if sp:type() == 'import_specifier' then
                  local n, a = sp:field('name')[1], sp:field('alias')[1]
                  f.imports[text_of(a or n, src)] = { spec = spec, name = text_of(n, src) }
                end
              end
            end
          end
        end
      end
    elseif ty == 'export_statement' then
      local s = node:field('source')[1]
      local decl = node:field('declaration')[1]
      local is_default = false
      for c in node:iter_children() do
        if c:type() == 'default' then
          is_default = true
        end
      end
      if s then
        local spec = text_of(s, src):sub(2, -2)
        local clause
        for c in node:iter_children() do
          if c:type() == 'export_clause' then
            clause = c
          end
        end
        if clause then
          for sp in clause:iter_children() do
            if sp:type() == 'export_specifier' then
              local n, a = sp:field('name')[1], sp:field('alias')[1]
              f.reexports[#f.reexports + 1] = { spec = spec, as = text_of(a or n, src), name = text_of(n, src) }
            end
          end
        else
          f.reexports[#f.reexports + 1] = { spec = spec, star = true }
        end
      elseif decl and not is_default then
        declare(decl, true)
      elseif is_default then
        -- `export default function App` and `export default App`: App, exported as default
        local n = decl and decl:field('name')[1] or node:field('value')[1]
        if decl then
          declare(decl, false)
        end
        if n and (n:type() == 'identifier' or n:type() == 'type_identifier') then
          local_exports[#local_exports + 1] = { name = text_of(n, src), as = 'default' }
        end
      else
        for c in node:iter_children() do
          if c:type() == 'export_clause' then
            for sp in c:iter_children() do
              if sp:type() == 'export_specifier' then
                local n, a = sp:field('name')[1], sp:field('alias')[1]
                local_exports[#local_exports + 1] = { name = text_of(n, src), as = text_of(a or n, src) }
              end
            end
          end
        end
      end
    else
      declare(node, false)
    end
  end
  for _, le in ipairs(local_exports) do
    local top = f.top[le.name]
    if top and not exports[le.as] then
      add_export(top.node, top.decl, top.kind, le.as)
    elseif f.imports[le.name] then
      local im = f.imports[le.name]
      f.reexports[#f.reexports + 1] = { spec = im.spec, as = le.as, name = im.name }
    end
  end
  f.exports = vim.tbl_values(exports)
  table.sort(f.exports, function(a, b)
    return a.as < b.as
  end)
  for k, v in pairs(f.top) do
    f.top[k] = { line = line_of(v.node), kind = v.kind, span = { v.span:range() }, end_line = (select(1, v.decl:end_())) + 1 }
  end

  -- what holds a library's use outside a function: the top-level
  -- declaration, `export const list = query({ ... })` or `interface Props`,
  -- else the title of the test it is in, `'counts each day'`
  local held = {}
  for name, t in pairs(f.top) do
    for r = t.span[1], t.span[3] do
      -- two on one line: the first by name, the same one every time
      held[r] = held[r] and held[r] < name and held[r] or name
    end
  end
  local function top_at(node, r)
    if held[r] then
      return held[r]
    end
    local p = node:parent()
    while p do
      if p:type() == 'call_expression' and TESTS[test_callee(p:field('function')[1], src) or ''] then
        local a = p:field('arguments')[1]
        local title = a and a:named_child(0)
        if title and (title:type() == 'string' or title:type() == 'template_string') then
          return (text_of(title, src):gsub('%s+', ' '))
        end
      end
      p = p:parent()
    end
  end

  -- a namespace or default import's use of a library is named by what comes after the dot
  local function lib_name(node, im, txt)
    if im.name ~= '*' and im.name ~= 'default' then
      return im.name
    end
    local p = node:parent()
    local prop = p
      and (
        (p:type() == 'member_expression' and p:field('object')[1] == node and p:field('property')[1])
        or (p:type() == 'nested_type_identifier' and p:field('module')[1] == node and p:field('name')[1])
      )
    return prop and text_of(prop, src) or txt
  end

  -- the names after an import's, `library` and `list` of `api.library.list`
  local function after(node)
    local out = {}
    local p = node:parent()
    while p and p:type() == 'member_expression' and p:field('object')[1]:id() == node:id() do
      out[#out + 1] = p:field('property')[1]
      node, p = p, p:parent()
    end
    return out
  end
  -- a function named through an object of modules, and what says which one.
  -- `api.decks.mutations.create`, where `api` is Convex's own list of a
  -- backend's functions, made by a tool and often not in git: the module by
  -- its path, `create` the last. `api.library.list` of any other import: the
  -- module by the name the import's own file has it by
  local function in_modules(node, im)
    local names = im and im.spec and after(node) or {}
    if #names < 2 then
      return nil
    end
    if (im.name == 'api' or im.name == 'internal') and im.spec:find '_generated/api' then
      local last, parts = table.remove(names), {}
      for i, n in ipairs(names) do
        parts[i] = text_of(n, src)
      end
      return last, 'convex:' .. im.spec .. '\n' .. table.concat(parts, '/')
    end
    return names[2], 'object:' .. text_of(node, src) .. '\n' .. text_of(names[1], src)
  end

  local refs, q, ns = {}, Q[lang], nil
  f.refs = refs
  for cid, node in q:iter_captures(root, src) do
    local cap, txt = q.captures[cid], text_of(node, src)
    if cap == 'ns' then
      ns = f.imports[txt] and f.imports[txt].name == '*' and txt or nil
    elseif cap == 'prop' then
      if ns and not excluded(node) then
        local r, c = node:start()
        refs[#refs + 1] = { txt, r, c, role(node), declares(node), node:type() == 'type_identifier', ns }
      end
      ns = nil
    elseif (f.imports[txt] or f.top[txt]) and not excluded(node) then
      local im = f.imports[txt]
      local r, c = node:start()
      local ref = { txt, r, c, role(node), declares(node), node:type() == 'type_identifier' }
      if im and im.spec and not im.spec:match '^[./]' then
        ref[7], ref[8], ref[9] = false, lib_name(node, im, txt), top_at(node, r)
      end
      refs[#refs + 1] = ref
      local last, module = in_modules(node, im)
      if last then
        local lr, lc = last:start()
        refs[#refs + 1] = { text_of(last, src), lr, lc, role(last), false, false, module }
      end
    end
  end

  -- the file's top: what runs when it loads, outside every callable and
  -- every value; a destructuring's calls are its own
  f.loads = {}
  local function load(node)
    f.loads[#f.loads + 1] = { node:range() }
  end
  local function owns(decl)
    if decl:type() == 'lexical_declaration' or decl:type() == 'variable_declaration' then
      for d in decl:iter_children() do
        local n = d:type() == 'variable_declarator' and d:field('name')[1]
        local v = n and n:type() ~= 'identifier' and d:field('value')[1]
        if v then
          load(v)
        end
      end
    end
  end
  for node in root:iter_children() do
    local ty = node:type()
    if ty == 'export_statement' then
      local decl, v = node:field('declaration')[1], node:field('value')[1]
      if decl then
        owns(decl)
      elseif v and v:type() ~= 'identifier' then
        load(v)
      end
    elseif ty == 'lexical_declaration' or ty == 'variable_declaration' then
      owns(node)
    elseif not (KIND[ty] or ty == 'import_statement' or ty == 'ambient_declaration' or ty == 'comment') then
      load(node)
    end
  end
  f.last = (select(1, root:end_())) + 1
  return f
end

if not (arg and (arg[0] or ''):match 'scan%.lua$') then
  return scan
end
local repo, list, out = arg[1], arg[2], arg[3]
local scans = {}
for path in io.lines(list) do
  scans[path] = scan(repo, path)
end
local fh = assert(io.open(out, 'wb'))
fh:write(vim.mpack.encode(scans))
fh:close()
