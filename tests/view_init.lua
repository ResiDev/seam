-- seam.nvim alone, as `make view` drives it with CONFIG=clean: from this
-- checkout, with the treesitter parsers and queries your config installed
-- (in stdpath('data')/site, which --clean leaves out), and your leader.
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(here)
vim.opt.runtimepath:append(vim.fn.stdpath 'data' .. '/site')
-- what a drive ticks off as read is not read by you
vim.env.XDG_STATE_HOME = vim.fn.tempname()
vim.g.mapleader = ' '
vim.o.termguicolors = true
vim.cmd 'filetype plugin indent on'
vim.cmd 'syntax on'
-- COLORS=<name>: a colorscheme lazy.nvim installed, from its directory
-- alone, so the pictures have your colours and no other plugin.
if vim.env.COLORS then
  local found = vim.fn.glob(vim.fn.stdpath 'data' .. '/lazy/*/colors/' .. vim.env.COLORS .. '.*', false, true)[1]
  if found then
    vim.opt.runtimepath:append(vim.fn.fnamemodify(found, ':h:h'))
    vim.cmd.colorscheme(vim.env.COLORS)
  end
end
-- codediff.nvim, when lazy.nvim installed it, for the diff on D
local codediff = vim.fn.stdpath 'data' .. '/lazy/codediff.nvim'
if vim.fn.isdirectory(codediff) == 1 then
  vim.opt.runtimepath:append(codediff)
end
-- dia.nvim, which draws a review's Mermaid fences: at $DIA, beside this checkout or the one a
-- worktree is of, or where lazy.nvim keeps it. Without it a fence is drawn as written
local dias, up = { vim.env.DIA or '' }, here
for _ = 1, 4 do
  up = vim.fn.fnamemodify(up, ':h')
  dias[#dias + 1] = up .. '/dia.nvim'
end
dias[#dias + 1] = vim.fn.stdpath 'data' .. '/lazy/dia.nvim'
for _, d in ipairs(dias) do
  if d ~= '' and vim.uv.fs_stat(d .. '/lua/dia/init.lua') then
    vim.opt.runtimepath:append(d)
    break
  end
end
vim.cmd 'runtime plugin/seam.lua'
