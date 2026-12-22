-- The keys, said where they act: in the status line each key that acts
-- there with its one word, lit, in three groups always in this order (the
-- row, the pane, seam); and in `?` (seam.keylist) and Neovim's own lists of
-- keys, every key of the screen in the words KEYS.md has.
local api = vim.api
local keylist = require 'seam.keylist'
local M = {}

--- Each key's one word, the same on every screen.
M.WORD = {
  l = 'open',
  h = 'close',
  ['+'] = 'open type',
  ['-'] = 'close type',
  J = 'code',
  K = 'back',
  ['<Tab>'] = 'view',
  o = 'display',
  gs = 'code or types',
  ['<M-j> <M-k>'] = 'scroll',
  s = 'order',
  ['/'] = 'search',
  F = 'filter',
  ['H L'] = 'file',
  q = 'close seam',
  ['<Esc>'] = 'tree',
  ['n N'] = 'place',
  [']c [c'] = 'change',
  gc = 'only changed',
  gx = 'read the diff',
  x = 'read',
  n = 'on',
  T = 'types',
  gu = 'uses',
  gb = 'built from',
  gm = 'map',
  D = 'diff',
}

-- a key and its word: the key's own, or the one given with it
local function said(k)
  if type(k) == 'table' then
    return k[1], k[2]
  end
  return k, M.WORD[k]
end

local GAP, BAR = '   ', '  │  '

local function plain(groups)
  local parts = {}
  for _, g in ipairs(groups) do
    local items = {}
    for _, k in ipairs(g) do
      local key, word = said(k)
      items[#items + 1] = key .. ' ' .. word
    end
    parts[#parts + 1] = table.concat(items, GAP)
  end
  return table.concat(parts, BAR)
end

--- The status line: `left` where you are, then `groups` of keys, those
--- that fit, the last group dropped first; a filter with rules said in its
--- red far right, `F filter 3`, in place of `F filter`.
---@param left string
---@param groups (string|string[])[][] the row's keys, the pane's, seam's: a key, or a key and its word here
---@param rules integer the filter's rules
---@return string
function M.status(left, groups, rules)
  local mark = rules > 0 and ('F filter ' .. rules) or nil
  local gs = {}
  for _, g in ipairs(groups) do
    local keep = vim.tbl_filter(function(k)
      return not (mark and k == 'F')
    end, g)
    if #keep > 0 then
      gs[#gs + 1] = keep
    end
  end
  -- git's answer for the range not there to draw yet: said first, so that a screen with no
  -- changes on it is not read as a range with none
  local wait = require('seam.changes').waiting()
  wait = wait and ('no changes shown yet · ' .. wait .. '…') or nil
  local room = vim.o.columns - 12 - api.nvim_strwidth(left) - (mark and #mark + 3 or 0) - (wait and api.nvim_strwidth(wait) + 3 or 0)
  while #gs > 1 and api.nvim_strwidth(plain(gs)) > room do
    table.remove(gs)
  end
  while #gs == 1 and #gs[1] > 0 and api.nvim_strwidth(plain(gs)) > room do
    table.remove(gs[1])
  end
  local parts = {}
  for _, g in ipairs(gs) do
    local items = {}
    for _, k in ipairs(g) do
      local key, word = said(k)
      items[#items + 1] = '%#SeamStatusKey#' .. key .. '%#SeamStatusKeyWord# ' .. word
    end
    parts[#parts + 1] = table.concat(items, '%#SeamStatus#' .. GAP)
  end
  local right = table.concat(parts, '%#SeamStatusSep#' .. BAR)
  if mark then
    right = right .. '%#SeamStatus#   %#SeamStatusFilter#' .. mark
  end
  local waiting = wait and ('%#SeamStatusWait#' .. wait:gsub('%%', '%%%%') .. '%#SeamStatus#   ') or ''
  return '%#SeamMode# NORMAL %#SeamStatus# ' .. waiting .. left:gsub('%%', '%%%%') .. '%=' .. right .. '%#SeamStatus# '
end

---@alias seam.KeyGroup { [1]: string, [2]: { [1]: string, [2]: string }[] }

--- The float of keys closed, opened on `groups`, or closed when it is open.
function M.close()
  keylist.close()
end

function M.is_open()
  return keylist.is_open()
end

---@param groups seam.KeyGroup[]
function M.open(groups)
  keylist.open(groups)
end

--- The keys mapped in `buf` said in what lists them, `:map` and which-key's
--- popup after `g` `z` `]` `[`, in the words `?` has for them.
---@param buf integer
---@param groups seam.KeyGroup[]
function M.describe(buf, groups)
  local of = {}
  for _, e in ipairs(keylist.entries(groups)) do
    for _, k in ipairs(keylist.split(e.keys)) do
      of[vim.keycode(k)] = of[vim.keycode(k)] or e.text
    end
  end
  for _, mode in ipairs { 'n', 'x' } do
    for _, map in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
      local text = of[vim.keycode(map.lhs)]
      if text and map.desc ~= text and map.callback then
        api.nvim_buf_set_keymap(buf, mode, map.lhs, '', {
          callback = map.callback,
          nowait = map.nowait == 1,
          silent = map.silent == 1,
          expr = map.expr == 1,
          noremap = true,
          desc = text,
        })
      end
    end
  end
end

--- `?` in `buf`: every key there, `groups` said when asked for since they
--- follow the screen; and each described where Neovim lists them.
---@param buf integer
---@param groups fun(): seam.KeyGroup[]
function M.keys(buf, groups)
  vim.keymap.set('n', '?', function()
    M.open(groups())
  end, { buffer = buf, nowait = true, silent = true, desc = 'every key here' })
  api.nvim_create_autocmd('BufEnter', {
    buffer = buf,
    callback = function()
      -- once the screen has settled on what it is
      vim.schedule(function()
        if api.nvim_buf_is_valid(buf) and api.nvim_get_current_buf() == buf then
          M.describe(buf, groups())
        end
      end)
    end,
  })
end

return M
