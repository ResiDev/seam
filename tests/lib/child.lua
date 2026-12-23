-- A Neovim driven as a person drives one, for the checks: seam in it, a screen attached, keys
-- typed at it, so its autocommands, status line and drawing run as they do for them. Its timers
-- and the answers of the processes it starts are held until `settle`, which gives them in order
-- without waiting for the clock, so the same keys come to the same screens and take no longer
-- than the work does.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h')
local M = {}
M.__index = M

-- run in the child before seam is there
local PRELUDE = [[
local root, home, data = ...
vim.opt.runtimepath:prepend(root)
-- the parsers and queries your config installed
vim.opt.runtimepath:append(data .. '/site')
vim.o.timeoutlen, vim.o.more, vim.o.swapfile, vim.o.termguicolors = 1, false, false, true
vim.g.seam_test = true
local T = { now = 0, seq = 0, timers = {}, procs = {} }
_G.T = T
local function at(ms, fn)
  T.seq = T.seq + 1
  local t = { at = T.now + ms, seq = T.seq, fn = fn }
  T.timers[#T.timers + 1] = t
  return t
end
local function gone(t)
  for i, x in ipairs(T.timers) do
    if x == t then
      return table.remove(T.timers, i)
    end
  end
end
vim.defer_fn = function(fn, ms)
  return at(ms, fn)
end
vim.uv.new_timer = function()
  local timer, t = {}, nil
  function timer:start(ms, again, fn)
    self:stop()
    local function run()
      t = again > 0 and at(again, run) or nil
      fn()
    end
    t = at(ms, run)
  end
  function timer:stop()
    if t then
      gone(t)
      t = nil
    end
  end
  function timer:close()
    self:stop()
  end
  function timer:is_active()
    return t ~= nil
  end
  function timer:is_closing()
    return false
  end
  return timer
end
-- 'idle' is measured on this clock: seam.tail and seam.warm wait for no key
vim.uv.now = function()
  return T.now
end
local system = vim.system
vim.system = function(cmd, opts, cb)
  if type(opts) == 'function' then
    opts, cb = nil, opts
  end
  if not cb then
    return system(cmd, opts)
  end
  local p = { cb = cb }
  p.obj = system(cmd, opts, function(res)
    p.res = res
  end)
  T.procs[#T.procs + 1] = p
  return p.obj
end
-- the next thing held, given; false when nothing is. What repeats is given `n` times at most
function T.step()
  vim.wait(0)
  local p = T.procs[1]
  if p then
    vim.wait(20000, function()
      return p.res ~= nil
    end, 1)
    table.remove(T.procs, 1)
    vim.schedule(function()
      p.cb(p.res or { code = 124, signal = 0, stdout = '', stderr = 'no answer' })
    end)
    return true
  end
  table.sort(T.timers, function(a, b)
    return a.at < b.at or (a.at == b.at and a.seq < b.seq)
  end)
  local t = table.remove(T.timers, 1)
  if t then
    T.now = math.max(T.now, t.at)
    vim.schedule(t.fn)
    return true
  end
  return false
end
]]

-- what is there to see, and what is wrong with it, run in the child
local LOOK = [[
local st = require 'seam.state'
local api = vim.api
local out = { wrong = {}, mode = api.nvim_get_mode().mode }
local function wrong(s)
  out.wrong[#out.wrong + 1] = s
end
if vim.v.errmsg ~= '' then
  wrong('errmsg: ' .. vim.v.errmsg)
  vim.v.errmsg = ''
end
local text = api.nvim_exec2('messages', { output = true }).output
out.said = text
if text ~= '' then
  api.nvim_exec2('messages clear', {})
  for line in vim.gsplit(text, '\n') do
    -- (E211, a file you have open is gone: Vim's own to say)
    if line:find '^E%d+:' and not line:find '^E211' or line:find 'Error ' or line:find 'stack traceback' or line:find 'attempt to' then
      wrong('messages: ' .. text)
      break
    end
  end
end
local buf = api.nvim_get_current_buf()
out.shown = st.tab ~= nil and api.nvim_tabpage_is_valid(st.tab) and api.nvim_get_current_tabpage() == st.tab
out.screen = st.screen
if out.shown then
  local wins, bufs
  if st.screen == 'code' then
    wins, bufs = st.cwin, vim.tbl_extend('keep', st.cbuf, { head = st.obuf.head, phead = st.obuf.phead, pane = st.obuf.pane })
  elseif st.screen == 'review' then
    wins, bufs = vim.tbl_extend('force', {}, st.rwin), vim.tbl_extend('keep', st.rbuf, { ahead = st.obuf.phead, aside = st.obuf.pane })
    if wins.info then
      wins.ahead, wins.aside = wins.info.phead, wins.info.pane
    end
  else
    wins, bufs = st.owin, st.obuf
  end
  local known = {}
  for name, w in pairs(wins or {}) do
    if type(w) == 'number' then
      known[w] = true
      if not api.nvim_win_is_valid(w) then
        wrong(('the %s window of the %s is gone'):format(name, st.screen))
      elseif bufs[name] and api.nvim_win_get_buf(w) ~= bufs[name] and not (name == 'pane' and st.held) then
        wrong(('the %s window of the %s shows %s'):format(name, st.screen, api.nvim_buf_get_name(api.nvim_win_get_buf(w))))
      end
    end
  end
  -- a list's rows end in counts, in columns: one wider than its window has lost them
  local list = st.screen == 'review' and wins.left or st.screen == 'tree' and wins.tree
  out.list = st.screen == 'review' and list ~= nil
  if list and vim.o.columns >= 150 then
    for i, l in ipairs(api.nvim_buf_get_lines(api.nvim_win_get_buf(list), 0, -1, false)) do
      if api.nvim_strwidth(l) > api.nvim_win_get_width(list) then
        wrong(('row %d of the %s is wider than its window: %s'):format(i, st.screen, l))
        break
      end
    end
  end
  for _, w in ipairs(api.nvim_tabpage_list_wins(st.tab)) do
    if api.nvim_win_get_config(w).relative == '' and not known[w] then
      wrong(('a window that is not of the %s: %s'):format(tostring(st.screen), api.nvim_buf_get_name(api.nvim_win_get_buf(w))))
    end
  end
end
for _, b in ipairs(api.nvim_list_bufs()) do
  if vim.bo[b].buftype == '' and vim.bo[b].modified and api.nvim_buf_get_name(b) ~= '' then
    wrong('your buffer was changed: ' .. api.nvim_buf_get_name(b))
  end
end
local keys = {}
local mode = out.mode:sub(1, 1)
mode = (mode == 'V' or mode == '\22') and 'x' or mode == 'v' and 'x' or mode
if mode == 'n' or mode == 'i' or mode == 'x' then
  for _, m in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
    keys[#keys + 1] = m.lhs
  end
end
table.sort(keys)
out.keys = keys
out.columns = vim.o.columns
out.float = api.nvim_win_get_config(0).relative ~= ''
return out
]]

--- A child on nothing yet. `opts.cols`, `opts.rows`: its screen, 170 by 45.
---@param opts? { cols?: integer, rows?: integer, cwd?: string, env?: table<string, string> }
function M.new(opts)
  opts = opts or {}
  local self = setmetatable({}, M)
  local home = vim.fn.tempname()
  vim.fn.mkdir(home, 'p')
  local sock = home .. '/sock'
  self.home, self.prompts = home, 0
  vim.fn.mkdir(home .. '/data/nvim', 'p')
  vim.uv.fs_symlink(vim.fn.stdpath 'data' .. '/site', home .. '/data/nvim/site')
  local env = {
    XDG_CACHE_HOME = home .. '/cache',
    XDG_STATE_HOME = home .. '/state',
    XDG_CONFIG_HOME = home .. '/config',
    XDG_DATA_HOME = home .. '/data',
    XDG_CONFIG_DIRS = home,
    -- a TypeScript server takes seconds and gigabytes: none to be found
    SEAM_TS = '',
    PATH = '/usr/bin:/bin',
    GIT_CONFIG_GLOBAL = '/dev/null',
    GIT_CONFIG_NOSYSTEM = '1',
  }
  self.job = vim.fn.jobstart(
    { vim.v.progpath, '--clean', '--headless', '--listen', sock },
    { cwd = opts.cwd, env = vim.tbl_extend('force', env, opts.env or {}) }
  )
  -- its socket is there a moment before it listens on it
  assert(
    vim.wait(5000, function()
      local ok, ch = pcall(vim.fn.sockconnect, 'pipe', sock, { rpc = true })
      self.ch = ok and ch or nil
      return ok
    end, 1),
    'no child'
  )
  -- a screen: what is drawn on it is read and dropped
  self.ui = assert(vim.uv.new_pipe(false))
  self.ui:connect(sock, function()
    self.ui:read_start(function() end)
    self.ui:write(vim.mpack.encode { 0, 1, 'nvim_ui_attach', { opts.cols or 170, opts.rows or 45, { rgb = true, ext_linegrid = true } } })
  end)
  assert(
    vim.wait(5000, function()
      return #self:rpc 'nvim_list_uis' > 0
    end, 1),
    'no screen'
  )
  self:lua(PRELUDE, root, home, vim.fn.stdpath 'data')
  return self
end

function M:rpc(name, ...)
  return vim.rpcrequest(self.ch, name, ...)
end

-- a message too long for the screen's last line holds everything until <CR>: counted, and gone on from
function M:past_prompt()
  for _ = 1, 20 do
    local mode = self:rpc 'nvim_get_mode'
    if not (mode.blocking and mode.mode:sub(1, 1) == 'r') then
      return
    end
    self.prompts = self.prompts + 1
    self:rpc('nvim_input', '<CR>')
  end
end

--- Lua run in it, with `...`; what it returns.
---@param src string
function M:lua(src, ...)
  self:past_prompt()
  return self:rpc('nvim_exec_lua', src, { ... })
end

--- Keys typed, as Vim writes them. True once they are taken; false while it waits for the rest
--- of one, or at a prompt.
---@param keys string
---@return boolean
function M:type(keys)
  self:rpc('nvim_input', keys)
  -- a key that begins a longer one too is waited on for 'timeoutlen'
  local mode
  vim.wait(30, function()
    mode = self:rpc 'nvim_get_mode'
    return not mode.blocking or mode.mode:sub(1, 1) == 'r'
  end, 1)
  return not mode.blocking or mode.mode:sub(1, 1) == 'r'
end

--- Its screen another size.
---@param cols integer
---@param rows integer
function M:resize(cols, rows)
  self.ui:write(vim.mpack.encode { 0, 2, 'nvim_ui_try_resize', { cols, rows } })
  vim.wait(2000, function()
    local ui = self:rpc('nvim_list_uis')[1]
    return ui.width == cols and ui.height == rows
  end, 1)
end

--- Everything held given, until nothing is or `max` things were: what seam does by itself done.
---@param max? integer
function M:settle(max)
  for _ = 1, max or 400 do
    if not self:lua 'return T.step()' then
      return
    end
  end
end

--- seam open on `dir`, settled.
---@param dir string
function M:open(dir)
  self:lua("vim.cmd 'runtime plugin/seam.lua' require('seam').start(...)", dir)
  self:settle()
end

--- What a person was told since last asked, a line each.
---@return string[]
function M:messages()
  self:past_prompt()
  local out = self:rpc('nvim_exec2', 'messages', { output = true }).output
  self:rpc('nvim_exec2', 'messages clear', {})
  return vim.split(out, '\n', { trimempty = true })
end

--- What is wrong, a line each, `wrong`: an error said, a message that stopped for <CR>, a window
--- of the screen gone or with another's buffer or one that is not its, a buffer of yours changed.
--- And `mode`, `keys` the buffer under the cursor maps in it, `float` is that a float, `shown` is
--- it seam's tab, `said` the messages.
---@return { wrong: string[], list: boolean|nil, mode: string, keys: string[], float: boolean, shown: boolean, said: string, columns: integer }
function M:look()
  local look = self:lua(LOOK)
  -- seam's messages are to fit the 150 columns it asks for
  if self.prompts > (self.prompted or 0) and look.columns >= 150 then
    look.wrong[#look.wrong + 1] = 'a message stopped for <CR>: ' .. look.said
  end
  self.prompted = self.prompts
  return look
end

--- The cursor on the first line of its buffer that has `text`; it is an error when none has.
---@param text string
function M:to(text)
  assert(self:lua("return vim.fn.search('\\\\V' .. vim.fn.escape(..., '\\\\'), 'cw')", text) > 0, 'nothing on the screen says ' .. text)
end

--- The screen as it is, a string a row.
---@return string[]
function M:screen()
  return self:lua [[
    vim.cmd 'redraw'
    local out = {}
    for r = 1, vim.o.lines do
      local s = {}
      for c = 1, vim.o.columns do
        s[c] = vim.fn.screenstring(r, c)
      end
      out[r] = (table.concat(s):gsub('%s+$', ''))
    end
    return out
  ]]
end

function M:close()
  pcall(function()
    self.ui:close()
  end)
  vim.fn.jobstop(self.job)
  vim.fn.delete(self.home, 'rf')
end

return M
