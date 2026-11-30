-- The Uses view: while a walk of uses is on the code screen (seam.walk, `gu`), every use it
-- steps through, by folder and file as the Map's used by is, each the file and line, what
-- the use sits in and the line as written; the one the code shows lit. `J` on one, the code
-- on it.
local api = vim.api
local code = require 'seam.code'
local data = require 'seam.map.data'
local draw = require 'seam.draw'
local walk = require 'seam.walk'
local M = {}

local row = draw.row
local trunc = draw.trunc

-- the widest a file with its line, and a name, are written before they are cut
local FILE, NAME = 40, 30
-- the least of the line as written a row keeps beside them; a pane with less has it under
local TEXT = 28

--- Is a walk of uses on the code screen, for the pane to list?
---@return boolean
function M.has()
  return walk.listed() ~= nil
end

-- the line as written, the name the use is of lit on it: from its first word, or where
-- the name is past what the row holds, from a little before the name
local function written(r, p, room)
  local src = code.file(p.path).lines[p.line] or ''
  local from = #src:match '^%s*'
  local name = p.col and src:match('^[%a_$][%w_$]*', p.col + 1)
  if name and p.col + #name - from > room then
    from = math.max(from, p.col - math.floor(room / 3))
    -- not from inside a character
    while from > 0 and src:byte(from + 1) >= 0x80 and src:byte(from + 1) < 0xC0 do
      from = from - 1
    end
    r:add('…', 'SeamLabel')
    room = room - 1
  end
  local at = r.b
  code.add(r, p.path, p.line, from, room)
  if name and p.col >= from and at + p.col - from + #name <= r.b then
    r.h[#r.h + 1] = { at + p.col - from, at + p.col - from + #name, 'SeamUseName', 330 }
  end
end

--- Every use of what the walk is of: a head saying what and how many, then each folder,
--- its files and their lines.
---@param out table[]
---@param _ seam.ORow
---@param m table
---@param _d string
---@param ctx seam.ViewCtx
function M.draw(out, _, m, _d, ctx)
  local w = walk.listed()
  if not w then
    return
  end
  local files, nfiles, fw, nw = {}, 0, 0, 0
  for _, sp in ipairs(w.stops) do
    local p = sp.place
    if not files[p.path] then
      files[p.path] = true
      nfiles = nfiles + 1
    end
    fw = math.max(fw, api.nvim_strwidth(p.path:match '[^/]+$') + #tostring(p.line) + 1)
    nw = math.max(nw, api.nvim_strwidth(sp.label))
  end
  fw, nw = math.min(fw, FILE), math.min(nw, NAME)
  local h = row():add(' uses of ', 'SeamLabel'):add(w.name, 'SeamBold')
  h:add(('   %d in %s'):format(#w.stops, draw.plural(nfiles, 'file')), 'SeamLabel')
  draw.hidden(h, w.hidden or 0)
  out[#out + 1] = h
  local text_at = 3 + fw + 2 + nw + 3
  local beside = ctx.width - text_at >= TEXT
  local folder, file
  for i, sp in ipairs(w.stops) do
    local p = sp.place
    local f = data.where(m, p.path, w.home):gsub(' files$', '')
    if f ~= folder then
      folder, file = f, nil
      out[#out + 1] = row()
      out[#out + 1] = row():add(' ' .. f, sp.dim and 'SeamDim' or 'SeamLabel')
    end
    local meta = { stop = i, at = { path = p.path, line = p.line, col = p.col } }
    local r = row(meta):add '   '
    local name = p.path:match '[^/]+$'
    local line = ':' .. p.line
    -- a file once, its later lines under its first
    if p.path ~= file then
      file = p.path
      r:add(trunc(name, fw - #line), sp.dim and 'SeamLabel' or 'SeamText')
    else
      r:to(3 + math.min(api.nvim_strwidth(name), fw - #line))
    end
    r:add(line, 'SeamLabel')
    r:to(3 + fw + 2):add(trunc(sp.label, nw), sp.dim and 'SeamLabel' or 'SeamMapFn')
    local rows = { r }
    if beside then
      written(r:to(text_at), p, ctx.width - text_at - 1)
    else
      rows[2] = row(meta):add '       '
      written(rows[2], p, ctx.width - 8)
    end
    for _, x in ipairs(rows) do
      -- a background the name lit on the row draws over, as a line's highlight would not let it
      if i == w.at then
        x.bg = 'SeamLit'
      end
      out[#out + 1] = x
    end
  end
end

--- The row the pane's cursor rests on when it is drawn: the stop the code shows.
---@param rows table[]
---@return integer|nil
function M.cursor(rows)
  local w = walk.listed()
  for i, r in ipairs(rows) do
    if w and r.meta.stop == w.at then
      return i
    end
  end
end

return M
