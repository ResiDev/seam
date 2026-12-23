-- The tab page seam lives in: its windows' options, the status line of the
-- screen shown (the tree, seam.screen_tree; the code, seam.screen_code), gf
-- to your own code, the filter, types landing, opening and closing.
local api = vim.api
local code = require 'seam.code'
local draw = require 'seam.draw'
local index = require 'seam.index'
local filter = require 'seam.filter'
local filter_panel = require 'seam.filter_panel'
local picker = require 'seam.picker'
local st = require 'seam.state'
local tree_screen = require 'seam.screen_tree'
local theme = require 'seam.theme'
local M = {}

local aug = api.nvim_create_augroup('seam', { clear = true })
M.aug = aug
local goto_keys

---------------------------------------------------------------- windows

local function winopts(win, cursorline)
  local wo = vim.wo[win]
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = 'no'
  wo.foldcolumn = '0'
  wo.wrap = false
  wo.list = false
  wo.spell = false
  wo.cursorline = cursorline or false
  wo.winfixwidth = true
  wo.statuscolumn = ''
  wo.colorcolumn = ''
  wo.sidescrolloff = 0
  -- a last line that does not fit is drawn as far as it goes, without Vim's @@@
  wo.fillchars = 'eob: ,lastline: ,vert:│,horiz: ,horizup:│,horizdown:│,vertleft:│,vertright:│,verthoriz:│'
  wo.winhighlight = 'WinSeparator:SeamSep'
  wo.statusline = "%!v:lua.require'seam.screen'.status()"
end

-- one window left, the top-left one
local function reset_tab()
  api.nvim_set_current_tabpage(st.tab)
  local wins = api.nvim_tabpage_list_wins(st.tab)
  local keep = wins[1]
  for _, w in ipairs(wins) do
    local pos = api.nvim_win_get_position(w)
    if pos[1] == 0 and pos[2] == 0 then
      keep = w
    end
  end
  api.nvim_set_current_win(keep)
  vim.cmd 'silent! only!'
  return keep
end

-- a pane of code wraps, each wrapped part starting past the line number,
-- under the code it continues
local function wrap(win)
  if not win then
    return
  end
  local wo = vim.wo[win]
  wo.wrap = true
  wo.linebreak = true
  wo.breakindent = true
  wo.breakindentopt = 'list:-1,shift:2'
  vim.bo[api.nvim_win_get_buf(win)].formatlistpat = [[^\s*\d\+\s\+]]
end

local function split(buf, win, dir, enter)
  return api.nvim_open_win(buf, enter or false, { split = dir, win = win })
end

local function paint()
  if not st.tab or not api.nvim_tabpage_is_valid(st.tab) then
    return
  end
  -- first the rows a long view has not drawn yet, scrolled near
  require('seam.tail').near()
  for _, w in ipairs(api.nvim_tabpage_list_wins(st.tab)) do
    code.paint_win(w)
  end
end

-- what seam.screen_tree shares
M.winopts, M.reset_tab, M.wrap, M.split, M.paint = winopts, reset_tab, wrap, split, paint

---------------------------------------------------------------- status

--- The status line: where you are on the left, the keys on the right.
---@return string
function M.status()
  if picker.is_open() then
    local left, right = picker.status()
    return '%#SeamMode# NORMAL %#SeamStatus# ' .. left:gsub('%%', '%%%%') .. '%=' .. right:gsub('%%', '%%%%') .. ' '
  elseif require('seam.since').focused() then
    return require('seam.hints').status(
      'changes',
      { { { 'f', 'from' }, { 't', 'to' }, { '<CR>', 'pick' }, 'l', 'h', { '/', 'type one' }, { 'q', 'back' } } },
      0
    )
  elseif filter_panel.focused() then
    return require('seam.hints').status('filter', { { { 'j k', 'row' }, { 'f', 'from' }, { 't', 'to' }, { 'x', 'reset' }, { 'q', 'close' } } }, 0)
  elseif st.screen == 'code' then
    return require('seam.screen_code').status()
  elseif st.screen == 'review' then
    return require('seam.review.keys').status()
  end
  return tree_screen.status()
end

-- where a contract is in the tree: its function, else its file
local function target_of(c)
  local g = index.model().graph
  return c and (g and g.nodes[c.id] and c.id or c.path) or nil
end

-- the tab page to show code in: the one seam was opened from, else the
-- first that is not seam's
local function code_tab()
  if st.from_tab and st.from_tab ~= st.tab and api.nvim_tabpage_is_valid(st.from_tab) then
    return st.from_tab
  end
  for _, t in ipairs(api.nvim_list_tabpages()) do
    if t ~= st.tab then
      return t
    end
  end
end

-- a window in the current tab page that holds a file: the current one,
-- unless it is a float, a sidebar or a list
local function file_win()
  local function holds(w)
    return api.nvim_win_get_config(w).relative == '' and vim.bo[api.nvim_win_get_buf(w)].buftype == ''
  end
  local cur = api.nvim_get_current_win()
  if holds(cur) then
    return cur
  end
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if holds(w) then
      return w
    end
  end
  return cur
end

--- That place in your own code: the tab page seam was opened from (else the
--- first that is not seam's, else a new one), the file in its window, the
--- cursor on the line, centred, the jump in the jumplist. Seam's tab stays.
---@param t seam.Place|nil
function M.jump(t)
  if not (t and t.path) then
    api.nvim_echo({ { 'nothing here to go to', 'SeamLabel' } }, false, {})
    return
  end
  local file = vim.fs.normalize(st.root .. '/' .. t.path)
  local tab = code_tab()
  if tab then
    api.nvim_set_current_tabpage(tab)
  else
    vim.cmd 'tabnew'
  end
  api.nvim_set_current_win(file_win())
  vim.cmd "normal! m'"
  if vim.fs.normalize(api.nvim_buf_get_name(0)) ~= file then
    if not pcall(vim.cmd.edit, vim.fn.fnameescape(file)) then
      vim.cmd.split(vim.fn.fnameescape(file))
    end
  end
  local line = math.max(1, math.min(t.line or 1, api.nvim_buf_line_count(0)))
  local src = api.nvim_buf_get_lines(0, line - 1, line, false)[1] or ''
  local col = t.col
  if not col and t.name and t.name ~= '' then
    local at = src:find('%f[%w_$]' .. vim.pesc(t.name) .. '%f[^%w_$]')
    col = at and at - 1
  end
  col = math.max(0, math.min(col or #src:match '^%s*', math.max(0, #src - 1)))
  api.nvim_win_set_cursor(0, { line, col })
  vim.cmd 'normal! zvzz'
end

-- what the screen shown is about: the row, the anchor
local function subject()
  if st.screen == 'code' and st.code and st.code.trail[1] then
    local e = st.code.trail[#st.code.trail]
    local node = e.id and index.model().graph.nodes[e.id]
    if e.decl then
      return { path = e.path, line = e.decl.line, name = e.name }
    end
    return node and { path = node.path, line = math.max(1, node.line), name = node.name } or { path = e.path, line = 1 }
  end
  if st.screen == 'tree' then
    local x = tree_screen.at()
    local node = x and x.id and index.model().graph.nodes[x.id]
    if node then
      return { path = node.path, line = math.max(1, node.line), name = node.name }
    end
    if x and x.kind == 'type' then
      return { path = x.path, line = x.line, name = x.name }
    elseif x and x.kind == 'test' then
      return { path = x.path, line = x.line or 1 }
    end
    return x and (x.kind == 'file' or x.kind == 'other') and { path = x.path, line = 1 } or nil
  end
  if st.screen == 'review' then
    return require('seam.review.tabs').place()
  end
end

-- the heads: what is not a row of its own goes to what the screen is about
local function about_subject(buf)
  return buf == (st.obuf and st.obuf.head)
    or buf == (st.obuf and st.obuf.phead)
    or buf == (st.cbuf and st.cbuf.chead)
    or buf == (st.rbuf and st.rbuf.head)
    or buf == (st.rbuf and st.rbuf.phead)
end

--- gf: that place in your own code, from the line under the cursor. A row
--- naming a function or file, its declaration or the file; a line
--- of code, that line; a head, what the screen is about.
function M.gf()
  local buf = api.nvim_get_current_buf()
  local cur = api.nvim_win_get_cursor(0)
  local t = draw.at(buf, cur[1], cur[2])
  if not t and about_subject(buf) then
    t = subject()
  end
  M.jump(t)
end

-- gf and gd, the same jump, in a buffer of seam's
goto_keys = function(buf)
  local o = { buffer = buf, nowait = true, silent = true }
  vim.keymap.set('n', 'gf', M.gf, o)
  vim.keymap.set('n', 'gd', M.gf, o)
end
M.goto_keys = goto_keys

--- The next source, on the same row.
function M.switch()
  index.load()
  if #st.names < 2 then
    vim.notify('seam: only ' .. (st.cur or '?') .. ' is loaded', vim.log.levels.INFO)
    return
  end
  local i = vim.fn.index(st.names, st.cur)
  st.cur = st.names[(i + 1) % #st.names + 1]
  if st.screen == 'tree' then
    tree_screen.redraw(true)
  end
end

--- Start over on the tree, on `c` when given: a contract (its function,
--- else its file), a node id or a path; nothing under it for K.
---@param c? table|string
function M.show(c)
  st.code = nil
  tree_screen.show(type(c) == 'table' and target_of(c) or c)
end

---------------------------------------------------------------- types

--- The types landed while seam was open: the screen shown drawn again with them.
function M.types_landed()
  if not (st.tab and api.nvim_tabpage_is_valid(st.tab)) then
    return
  end
  -- a thread being written sits on rows of the screen shown: drawn again once it is sent or dropped
  local compose = require 'seam.review.compose'
  if compose.is_open() then
    return compose.when_closed(M.types_landed)
  end
  if st.screen == 'tree' then
    tree_screen.again()
  elseif st.screen == 'code' then
    require('seam.screen_code').redraw()
  elseif st.screen == 'review' then
    require('seam.review.screen').redraw(true, true)
  end
  vim.cmd 'redrawstatus'
end

---------------------------------------------------------------- changes

--- Ask git what changed in the range, the screen shown drawn again once it
--- has said: the signs, the diff. Files written since the index was made are
--- not in it as they are, a new one not at all: the index is made again
--- first, behind the screens, and git's answer, the index and its types are
--- shown together, in one drawing; until then the screens are as they were.
--- `vim.g.seam_reindex = false` leaves the index to `:Seam!`.
function M.ask_changes()
  local root = st.root
  local changes = require 'seam.changes'
  changes.ask(root, function()
    if st.root == root then
      M.types_landed()
      -- the diffs made ahead while you are idle
      require('seam.warm').changes(changes.get())
    end
  end, function(C, land)
    local here = {}
    for path, s in pairs(C.files) do
      if s ~= 'gone' then
        here[#here + 1] = path
      end
    end
    local n = vim.g.seam_reindex ~= false and index.newer(root, here) or 0
    if n == 0 then
      return land()
    end
    C.held = ('indexing again, %d file%s newer than the index'):format(n, n == 1 and '' or 's')
    vim.notify('seam: ' .. C.held .. '…')
    -- the status line says it for as long as it lasts
    vim.cmd 'redrawstatus'
    index.refresh(root, function(ok)
      local fine, err = true, nil
      if ok and st.root == root then
        fine, err = xpcall(function()
          -- the pane as the cursor left it, drawn with the index it was asked of
          require('seam.pane').flush()
          -- the files the TypeScript server was shown are older than the index now
          require('seam.lookup').stop()
          local was = index.model()
          index.load()
          code.reset()
          if st.review and st.review.doc then
            require('seam.review.doc').anchor(st.review.doc)
          end
          local now = index.model()
          if was and now and was ~= now then
            -- where you are, in the new index's words
            local same = index.same(was, now)
            if st.outline then
              require('seam.outline').carry(st.outline, same, was)
            end
            require('seam.screen_code').carry(same)
            require('seam.review.side').carry(same)
          end
        end, debug.traceback)
      end
      -- whatever went wrong above, git's answer is not left held
      land()
      if not fine then
        vim.notify('seam: ' .. tostring(err), vim.log.levels.ERROR)
      end
    end)
  end)
  vim.cmd 'redrawstatus'
end

---------------------------------------------------------------- filter

--- The filter changed: save it, filter every source, redraw what is shown.
function M.filter_changed()
  filter.save(st.filter, st.root)
  for _, m in pairs(st.models) do
    filter.apply(st.filter, m)
  end
  if st.screen == 'tree' then
    tree_screen.redraw(true)
  elseif st.screen == 'code' then
    require('seam.screen_code').redraw()
  end
end

--- The range shown from now on, git asked what changed in it.
---@param r seam.Range
function M.set_range(r)
  st.range = r
  M.ask_changes()
  M.types_landed()
end

function M.open_filter()
  filter_panel.open {
    filter = function()
      return st.filter
    end,
    model = index.model,
    root = function()
      return st.root
    end,
    changed = M.filter_changed,
    range = require('seam.changes').range,
    set_range = M.set_range,
  }
end

---------------------------------------------------------------- the tab

function M.close()
  require('seam.lookup').stop()
  if st.tab and api.nvim_tabpage_is_valid(st.tab) then
    if #api.nvim_list_tabpages() > 1 then
      api.nvim_set_current_tabpage(st.tab)
      vim.cmd 'tabclose'
    end
  end
  if st.laststatus then
    vim.o.laststatus = st.laststatus
    vim.o.showtabline = st.showtabline
  end
end

--- Open the tree on the repo at `root`, in a tab page of its own; when
--- seam is open on it already, its tab, as it was.
---@param root string
function M.open(root)
  local from = api.nvim_get_current_tabpage()
  if st.tab and api.nvim_tabpage_is_valid(st.tab) then
    if st.root == root and st.screen then
      if from ~= st.tab then
        st.from_tab = from
      end
      api.nvim_set_current_tabpage(st.tab)
      M.ask_changes()
      return
    end
    M.close()
    if api.nvim_tabpage_is_valid(from) then
      api.nvim_set_current_tabpage(from)
    end
  end
  st.root = root
  local dir = index.dir(root)
  st.filter = filter.load(root)
  if st.loaded_root ~= root then
    st.models, st.names, st.hues, st.cur, st.outline, st.view, st.opens, st.ptype = {}, {}, nil, nil, nil, nil, nil, nil
    st.range, st.changes, st.review = nil, nil, nil
    st.loaded_root = root
  end
  code.root = root
  code.reset()
  theme.setup()
  -- the one shown first, now; the rest once the screen is up
  local first = st.cur or 'treesitter'
  if vim.uv.fs_stat(dir .. '/' .. first .. '.json') then
    index.load(first)
  else
    index.load()
  end
  if #st.names == 0 then
    vim.notify('seam: no JSON in ' .. dir, vim.log.levels.ERROR)
    return
  end
  st.cur = st.cur and st.models[st.cur] and st.cur or (vim.tbl_contains(st.names, 'treesitter') and 'treesitter' or st.names[1])
  theme.assign(index.model(), dir .. '/hues.json')
  -- the tab page gf goes back to, to show the code
  if from ~= st.tab then
    st.from_tab = from
  end
  vim.cmd 'tabnew'
  st.tab = api.nvim_get_current_tabpage()
  local blank = api.nvim_get_current_buf()
  vim.bo[blank].bufhidden = 'wipe'
  tree_screen.init()
  -- what the review says of a line, beside the code as the cursor rests on its mark
  require('seam.review.beside').setup()
  api.nvim_create_autocmd('WinScrolled', {
    group = aug,
    callback = function()
      if api.nvim_get_current_tabpage() == st.tab then
        tree_screen.scrolled()
        paint()
        -- the cursor scrolled under the foot: it moves to the window's top
        require('seam.foot').update()
      end
    end,
  })
  -- seam's tab closed some other way than q: its server goes with it
  api.nvim_create_autocmd('TabClosed', {
    group = aug,
    callback = function()
      if not (st.tab and api.nvim_tabpage_is_valid(st.tab)) then
        require('seam.lookup').stop()
      end
    end,
  })
  -- the terminal another size: what is shown was laid out for the size it had. Seam's tab is drawn
  -- again as it is entered when that was meanwhile
  st.size = vim.o.columns
  api.nvim_create_autocmd({ 'VimResized', 'TabEnter' }, {
    group = aug,
    callback = function()
      if api.nvim_get_current_tabpage() == st.tab and st.size ~= vim.o.columns then
        st.size = vim.o.columns
        require('seam.review.screen').resized()
        M.types_landed()
      end
    end,
  })
  -- one status line and no tab line while seam's tab is the one shown
  api.nvim_create_autocmd('TabEnter', {
    group = aug,
    callback = function()
      if api.nvim_get_current_tabpage() == st.tab then
        st.laststatus = vim.o.laststatus
        st.showtabline = vim.o.showtabline
        vim.o.laststatus = 3
        vim.o.showtabline = 0
      end
    end,
  })
  api.nvim_create_autocmd('TabLeave', {
    group = aug,
    callback = function()
      if api.nvim_get_current_tabpage() == st.tab and st.laststatus then
        vim.o.laststatus = st.laststatus
        vim.o.showtabline = st.showtabline
      end
    end,
  })
  st.laststatus = vim.o.laststatus
  st.showtabline = vim.o.showtabline
  vim.o.laststatus = 3
  vim.o.showtabline = 0
  tree_screen.show()
  M.ask_changes()
  vim.defer_fn(function()
    index.load()
    index.types(root)
    vim.cmd 'redrawstatus'
  end, 30)
end

return M
