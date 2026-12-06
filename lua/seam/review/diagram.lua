-- A ```mermaid fence in a review's markdown drawn as a text diagram by dia (../dia.nvim), when
-- dia is on the runtimepath: fitted to the width it has, each cell in seam's colours by dia's
-- role for it. Without dia, or with a source dia cannot read, or a picture wider than the room,
-- there is no picture and the caller draws the source as written.
local M = {}

-- what each part of a picture is drawn in, by dia's role for it
local ROLE = {
  box = 'SeamLabel',
  region = 'SeamLabel',
  line = 'SeamPath',
  mark = 'SeamPath',
  name = 'SeamName',
  label = 'SeamRange',
  title = 'SeamSection',
  hint = 'SeamLabel',
}

-- the rows a picture may take before it is drawn top to bottom instead of left to right
local TALL = 40

local dia ---@type table|false|nil

--- dia, or nil when it is not installed.
---@return table|nil
function M.dia()
  if dia == nil then
    local ok, m = pcall(require, 'dia')
    dia = ok and type(m) == 'table' and type(m.graph) == 'function' and type(m.draw) == 'function' and m or false
  end
  return dia or nil
end

--- Is `text` markdown with a Mermaid fence in it?
---@param text string|nil
---@return boolean
function M.has(text)
  for _, l in ipairs(vim.split(text or '', '\n', { plain = true })) do
    if l:match '^%s*```%s*mermaid%s*$' then
      return true
    end
  end
  return false
end

--- The rows of a Mermaid source drawn `width` columns wide at most, each started by `mk()`;
--- nil when there is no picture of it to draw.
---@param src string[] the fence's lines
---@param width integer
---@param mk fun(): table a row with its indent
---@return table[]|nil
function M.rows(src, width, mk)
  local D = M.dia()
  if not D or width < 12 then
    return nil
  end
  local ok, pic = pcall(function()
    local g = D.graph(table.concat(src, '\n'))
    if not g then
      return nil
    end
    local p = D.draw(g, { w = width, h = TALL })
    if p.w > width and g.dir then
      -- the direction as written does not fit: whichever does
      local free = vim.tbl_extend('force', {}, g)
      free.dir = nil
      p = D.draw(free, { w = width, h = TALL })
    end
    return p
  end)
  if not ok or type(pic) ~= 'table' or not pic.rows or pic.w > width then
    return nil
  end
  local out = {}
  for _, chunks in ipairs(pic.rows) do
    local r = mk()
    r.meta.diagram = true
    for _, c in ipairs(chunks) do
      r:add(c[1], c[2] and ROLE[c[2]] or nil)
    end
    out[#out + 1] = r
  end
  return out
end

--- For the checks: dia looked for again.
function M.reset()
  dia = nil
end

return M
