-- In-place inline thread composer: opens a borderless markdown buffer directly below
-- the anchored code line (or over an existing message when editing), growing as you type.
-- Supports cycling thread labels inline with `<C-l>` when creating a new thread.
-- Drafts dropped with `q` or double-<Esc> are kept in register `"`.
local api = vim.api
local rdraw = require 'seam.review.draw'
local M = {}

local ns = api.nvim_create_namespace 'seam.review.compose'
local active = nil
-- what waits for the composer to close (M.when_closed)
local waiting = {}

local function trim_buf(buf)
  if not api.nvim_buf_is_valid(buf) then
    return ''
  end
  return vim.trim(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), '\n'))
end

--- Compute the 0-based screen row of the first or last visual row of 1-based `lnum` in `win`.
local function line_screen_pos(win, buf, lnum, last)
  if not (api.nvim_win_is_valid(win) and api.nvim_buf_is_valid(buf)) then
    return nil, 0, 80, 0, 24
  end
  local wpos = api.nvim_win_get_position(win)
  local ww = api.nvim_win_get_width(win)
  local wh = api.nvim_win_get_height(win)
  local count = api.nvim_buf_line_count(buf)
  lnum = math.max(1, math.min(lnum, count))
  local line = api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ''
  local col = last and math.max(1, #line) or 1
  local sp = vim.fn.screenpos(win, lnum, col)
  if not sp or sp.row == 0 then
    return nil, wpos[2], ww, wpos[1], wh
  end
  return sp.row - 1, wpos[2], ww, wpos[1], wh
end

--- Open an inline composer in `opts.win` / `opts.buf`.
---@param opts {
---  win: integer,
---  buf: integer,
---  anchor_row: integer,
---  edit_rows?: { [1]: integer, [2]: integer },
---  highlight_rows?: { [1]: integer, [2]: integer },
---  indent?: string,
---  col_offset?: integer,
---  header_prefix?: string,
---  label?: string,
---  labels?: string[],
---  label_kind?: string,
---  text?: string,
---  hint?: string,
---  on_save: fun(text: string, label_kind?: string),
---  on_cancel?: fun(),
---}
function M.open(opts)
  if active and not active.done then
    return
  end
  -- a thread being written is one you want to see: `zT`'s hiding ends here, unless it is dropped
  local S = require 'seam.state'
  local were_hidden = S.threads_hidden
  S.threads_hidden = nil
  local win, buf = opts.win, opts.buf
  if not (api.nvim_win_is_valid(win) and api.nvim_buf_is_valid(buf)) then
    return
  end

  local is_edit = opts.edit_rows ~= nil
  local indent = opts.indent or '       '
  local bar_col = #indent + 3
  local text_col = opts.col_offset or (bar_col + 2)
  local verb = opts.hint or (is_edit and 'save' or 'send')
  local labels = opts.labels
  local cur_label = opts.label_kind or (labels and labels[1]) or nil
  local hint_str = '<C-s> / <CR> ' .. verb .. (labels and ' · <C-l> label' or '') .. ' · q / <Esc> cancel'
  local target_row = is_edit and opts.edit_rows[2] or opts.anchor_row

  local row0, _, ww, wrow, wh = line_screen_pos(win, buf, target_row, true)
  if not row0 or (row0 + 6 > wrow + wh) then
    api.nvim_win_call(win, function()
      api.nvim_win_set_cursor(win, { math.max(1, math.min(target_row, api.nvim_buf_line_count(buf))), 0 })
      vim.cmd 'normal! zz'
    end)
    _, _, ww = line_screen_pos(win, buf, target_row, true)
  end

  local cbuf = api.nvim_create_buf(false, true)
  vim.bo[cbuf].bufhidden = 'wipe'
  vim.bo[cbuf].filetype = 'markdown'
  if opts.text and opts.text ~= '' then
    api.nvim_buf_set_lines(cbuf, 0, -1, false, vim.split(opts.text, '\n', { plain = true }))
  end

  local width = math.max(24, math.min(78, ww - text_col - 2))
  local covers = 1
  if is_edit then
    local sr = line_screen_pos(win, buf, opts.edit_rows[1], false)
    local er = line_screen_pos(win, buf, opts.edit_rows[2], true)
    if sr and er and er >= sr then
      covers = er - sr + 1
    end
  end

  local state = {
    opts = opts,
    win = win,
    buf = buf,
    cbuf = cbuf,
    cwin = 0,
    shown = 1,
    covers = covers,
    label_kind = cur_label,
    done = false,
    asked = nil,
    mark_id = nil,
    hl_ids = {},
  }
  active = state

  if opts.highlight_rows then
    local f = math.max(1, opts.highlight_rows[1])
    local t = math.min(api.nvim_buf_line_count(buf), opts.highlight_rows[2])
    for l = f, t do
      state.hl_ids[#state.hl_ids + 1] = api.nvim_buf_set_extmark(buf, ns, l - 1, 0, {
        line_hl_group = 'SeamLit',
        priority = 110,
      })
    end
  end

  local function place(height)
    state.shown = height
    if not (api.nvim_win_is_valid(win) and api.nvim_buf_is_valid(buf)) then
      return nil
    end
    if state.mark_id then
      pcall(api.nvim_buf_del_extmark, buf, ns, state.mark_id)
      state.mark_id = nil
    end

    local vlines = {}
    if is_edit then
      for _ = 1, math.max(0, height - state.covers) do
        vlines[#vlines + 1] = { { indent .. '   ' }, { '│ ', 'SeamRange' } }
      end
      vlines[#vlines + 1] = { { indent .. '   ' }, { '╰─ ' .. hint_str, 'SeamDim' } }
    else
      local head_prefix = opts.header_prefix or '╰─ ● '
      local head = { { indent }, { head_prefix, 'SeamRange' } }
      if state.label_kind then
        local lhl = rdraw.LABEL_HL[state.label_kind] or 'SeamRange'
        head[#head + 1] = { rdraw.label(state.label_kind) .. '  ', lhl }
      end
      head[#head + 1] = { 'you', 'SeamTitle' }
      if opts.label and opts.label ~= '' then
        head[#head + 1] = { '  ' .. opts.label, 'SeamPath' }
      end
      vlines[#vlines + 1] = head
      for _ = 1, height do
        vlines[#vlines + 1] = { { indent .. '   ' }, { '│ ', 'SeamRange' } }
      end
      vlines[#vlines + 1] = { { indent .. '   ' }, { '╰─ ' .. hint_str, 'SeamDim' } }
    end

    local attach = math.max(1, math.min(target_row, api.nvim_buf_line_count(buf)))
    state.mark_id = api.nvim_buf_set_extmark(buf, ns, attach - 1, 0, {
      virt_lines = vlines,
      priority = 120,
    })

    vim.cmd 'redraw'

    local cfg
    if is_edit then
      local sr, wc, w_w, wr, w_h = line_screen_pos(win, buf, opts.edit_rows[1], false)
      if sr then
        local max_h = math.max(1, wr + w_h - sr - 1)
        cfg = {
          relative = 'editor',
          row = sr,
          col = wc + text_col,
          width = math.max(20, math.min(width, w_w - text_col - 1)),
          height = math.min(math.max(height, state.covers), max_h),
        }
      end
    else
      local er, wc, w_w, wr, w_h = line_screen_pos(win, buf, attach, true)
      if er then
        local edit_row = er + 2
        local max_h = math.max(1, wr + w_h - edit_row - 1)
        cfg = {
          relative = 'editor',
          row = math.min(edit_row, wr + w_h - 2),
          col = wc + text_col,
          width = math.max(20, math.min(width, w_w - text_col - 1)),
          height = math.min(height, max_h),
        }
      end
    end

    if not cfg then
      cfg = {
        relative = 'win',
        win = win,
        row = 2,
        col = math.min(text_col, math.max(0, ww - 24)),
        width = width,
        height = math.max(1, height),
      }
    end
    return cfg
  end

  local initial_h = opts.text and math.max(1, math.min(12, #vim.split(opts.text, '\n', { plain = true }))) or 1
  local cfg = place(initial_h)
  local cwin = api.nvim_open_win(
    cbuf,
    true,
    vim.tbl_extend('force', cfg, {
      style = 'minimal',
      zindex = 60,
    })
  )
  state.cwin = cwin
  vim.wo[cwin].wrap = true
  vim.wo[cwin].linebreak = true
  vim.wo[cwin].winhighlight = 'NormalFloat:SeamCompose,EndOfBuffer:SeamCompose'

  if opts.text and opts.text ~= '' then
    local th = api.nvim_win_text_height(cwin, {}).all
    local h = math.max(1, math.min(12, th))
    if h ~= state.shown then
      local next_cfg = place(h)
      if next_cfg and api.nvim_win_is_valid(cwin) then
        api.nvim_win_set_config(cwin, next_cfg)
      end
    end
  end

  local function close(save, body)
    if state.done then
      return
    end
    state.done = true
    if active == state then
      active = nil
    end
    body = body ~= nil and body or trim_buf(cbuf)
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    end
    if api.nvim_win_is_valid(cwin) then
      api.nvim_win_close(cwin, true)
    end
    vim.cmd 'stopinsert'
    if api.nvim_win_is_valid(win) then
      api.nvim_set_current_win(win)
    end
    if not (save and body ~= '') then
      S.threads_hidden = were_hidden
    end
    if save then
      if body ~= '' then
        opts.on_save(body, state.label_kind)
      elseif opts.on_cancel then
        opts.on_cancel()
      end
    else
      if body ~= '' then
        vim.fn.setreg('"', body)
        vim.notify('seam: draft cancelled (saved in unnamed register)', vim.log.levels.INFO)
      end
      if opts.on_cancel then
        opts.on_cancel()
      end
    end
    local due = waiting
    waiting = {}
    for _, fn in ipairs(due) do
      fn()
    end
  end

  local ko = { buffer = cbuf, nowait = true, silent = true }
  vim.keymap.set({ 'n', 'i' }, '<C-s>', function()
    close(true)
  end, ko)
  vim.keymap.set('n', '<CR>', function()
    close(true)
  end, ko)
  if labels and #labels > 1 then
    vim.keymap.set({ 'n', 'i' }, '<C-l>', function()
      local idx = vim.fn.index(labels, state.label_kind) + 1
      state.label_kind = labels[(idx % #labels) + 1]
      local next_cfg = place(state.shown)
      if next_cfg and api.nvim_win_is_valid(cwin) then
        api.nvim_win_set_config(cwin, next_cfg)
      end
    end, ko)
  end
  vim.keymap.set('n', 'q', function()
    close(false)
  end, ko)
  vim.keymap.set('n', '<Esc>', function()
    local body = trim_buf(cbuf)
    if body == '' or state.asked == body then
      close(false, body)
      return
    end
    state.asked = body
    vim.notify('seam: press <Esc> again to drop draft, or <C-s> / <CR> to ' .. verb, vim.log.levels.INFO)
  end, ko)

  api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    buffer = cbuf,
    callback = function()
      if state.done or not api.nvim_win_is_valid(cwin) then
        return
      end
      local h = math.max(1, math.min(12, api.nvim_win_text_height(cwin, {}).all))
      if h ~= state.shown then
        local next_cfg = place(h)
        if next_cfg and api.nvim_win_is_valid(cwin) then
          api.nvim_win_set_config(cwin, next_cfg)
        end
      end
    end,
  })

  api.nvim_create_autocmd('WinLeave', {
    buffer = cbuf,
    once = true,
    callback = function()
      local body = trim_buf(cbuf)
      vim.schedule(function()
        close(true, body)
      end)
    end,
  })

  if opts.text and opts.text ~= '' then
    api.nvim_win_set_cursor(cwin, { api.nvim_buf_line_count(cbuf), 0 })
    vim.cmd 'startinsert!'
  else
    vim.cmd 'startinsert'
  end
  return cwin, cbuf
end

--- Is a message being written?
---@return boolean
function M.is_open()
  return active ~= nil and not active.done
end

--- Run `fn` once no message is being written: now, or when the one open is sent or dropped. A
--- screen drawn again under the composer would take its rows and the cursor from it.
---@param fn fun()
function M.when_closed(fn)
  if not M.is_open() then
    return fn()
  end
  if not vim.tbl_contains(waiting, fn) then
    waiting[#waiting + 1] = fn
  end
end

return M
