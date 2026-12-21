-- What a review says of the line under the cursor, beside the code. The cursor resting on a
-- marked line, or anywhere in the lines a note covers (seam.review.said), shows it once it has
-- rested a moment: at the right of the code, level with the line, its lines lit while it is
-- shown. Where a pane is to the code's right it is over the pane, whose tab and rows are left as
-- they were; else at the code window's own right edge, clear of the lines it is about, or under
-- them, or over them, when their text leaves no room beside. Moving off puts it away. `]n` `[n`
-- go from one marked place to the next, and show it at once.
local api = vim.api
local draw = require 'seam.draw'
local rdraw = require 'seam.review.draw'
local said = require 'seam.review.said'
local st = require 'seam.state'
local M = {}

-- how long the cursor rests before it is shown, in ms; 0 at once, for the checks. Longer than a
-- held key's repeat, so that moving through marked lines shows nothing on the way
M.PAUSE = 250
-- the note's text at its widest and, beside the code's lines, its narrowest; the columns left
-- between the code's text and its border
local WIDE, NARROW, GAP = 64, 34, 2

local ns = api.nvim_create_namespace 'seam.beside'

-- `shown`: what is shown, `{ win, buf, row, said, key }`, and its window `float`; `want`: what
-- waits for the cursor to rest
local S = { shown = nil, float = nil, fbuf = nil, want = nil, timer = nil }

-- the pane at the right of the code in `win`, which the note may lie over: the code screen's,
-- or seam's pane beside a thread read full-screen; nil when the code has none to its right
local function pane_right(win)
  local w
  if st.screen == 'code' and st.cwin and win == st.cwin.code and not st.pane_off then
    w = st.cwin.pane
  elseif st.screen == 'review' and st.rwin and win == st.rwin.pane and st.rwin.mode == 'side' and st.rwin.info then
    w = st.rwin.info.pane
  end
  return w and api.nvim_win_is_valid(w) and w or nil
end

-- what `list` says and where, the same when the code is drawn again
local function key_of(list)
  local k = {}
  for _, it in ipairs(list or {}) do
    k[#k + 1] = table.concat({ it.kind, it.path, it.s, it.e, it.text or '' }, ':')
  end
  return table.concat(k, '\0')
end

-- what is said of row `row` of `buf` that is shown beside it: a note shown in place under its
-- lines (seam.review.said, `open`), or in the margin of a step, is not shown beside them too
local function said_at(buf, row)
  local list = vim.tbl_filter(function(it)
    return not it.open and not it.margin
  end, draw.meta(buf, row).said or {})
  return #list > 0 and list or nil
end

---------------------------------------------------------------- what is said, as rows

local function words(out, text, w)
  for _, line in ipairs(rdraw.wrap_text(text, w)) do
    local r = draw.row():add ' '
    if line ~= '' then
      rdraw.add_inline(r, line, 'SeamText')
    end
    out[#out + 1] = r
  end
end

--- The rows of what is said, its words wrapped at `w`: a note as written; prose, each group's
--- title after `¶`, its words, then the chunks' summaries.
---@param list seam.Said[]
---@param w integer
---@return table[]
function M.rows(list, w)
  local out = {}
  for k, it in ipairs(list) do
    if k > 1 then
      out[#out + 1] = draw.row()
    end
    if it.kind == 'note' then
      words(out, it.name and ('**%s**: %s'):format(it.name, it.text) or it.text, w)
    else
      for pi, p in ipairs(it.parts) do
        if pi > 1 then
          out[#out + 1] = draw.row()
        end
        if p.title and p.title ~= '' then
          for j, line in ipairs(rdraw.wrap_text(p.title, w - 2)) do
            local r = draw.row():add(j == 1 and ' ¶ ' or '   ', 'SeamNoteMark')
            rdraw.add_inline(r, line, 'SeamBold')
            out[#out + 1] = r
          end
        end
        if p.body then
          -- add_markdown wraps at what it is given less its indent and four
          rdraw.add_markdown(out, p.body, w + 5, ' ')
        end
        for si, s in ipairs(p.sums) do
          if p.body or si > 1 then
            out[#out + 1] = draw.row()
          end
          words(out, s, w)
        end
      end
    end
  end
  return out
end

local function widest(rows)
  local w = 0
  for _, r in ipairs(rows) do
    w = math.max(w, r.w)
  end
  return w + 1
end

---------------------------------------------------------------- where it goes

-- the screen rows buffer row `i` of `win` takes, from the window's top: its first and its last;
-- nil when it is out of view
local function screen_rows(win, buf, i)
  local p = vim.fn.screenpos(win, i, 1)
  if p.row == 0 then
    return nil
  end
  local len = #(api.nvim_buf_get_lines(buf, i - 1, i, false)[1] or '')
  local q = len > 1 and vim.fn.screenpos(win, i, len) or p
  local top = api.nvim_win_get_position(win)[1]
  return p.row - 1 - top, (q.row > 0 and q.row or p.row) - 1 - top
end

-- how far right row `i` of `win` reaches, in columns: its text, the types seam writes in it and
-- what it ends with, a thread's mark
local function reach(win, buf, i)
  local w = api.nvim_win_call(win, function()
    return vim.fn.virtcol { i, '$' } - 1
  end)
  for _, x in ipairs(api.nvim_buf_get_extmarks(buf, -1, { i - 1, 0 }, { i - 1, -1 }, { details = true })) do
    local d = x[4]
    if d.virt_text and d.virt_text_pos == 'eol' then
      w = w + 1
      for _, c in ipairs(d.virt_text) do
        w = w + api.nvim_strwidth(c[1])
      end
    end
  end
  return w
end

local function clamp(x, lo, hi)
  return math.max(lo, math.min(x, hi))
end

-- the rows to draw and where, for `want`: over the pane to the code's right, else beside the
-- code's lines at the window's right edge; when they leave no room, under the lines it is
-- about, or over them
local function layout(want)
  local win, buf = want.win, want.buf
  local about = {}
  for _, it in ipairs(want.said) do
    for _, i in ipairs(said.rows(buf, it)) do
      about[i] = true
    end
  end
  local cur = screen_rows(win, buf, want.row)
  if not cur then
    return nil
  end
  local info = vim.fn.getwininfo(win)[1]
  local W, H = info.width - info.textoff, info.height
  local pane = pane_right(win)
  local rows, cfg
  if pane then
    local pw, ph = api.nvim_win_get_width(pane), api.nvim_win_get_height(pane)
    rows = M.rows(want.said, math.min(WIDE, pw - 4))
    local h = math.min(#rows, ph - 2)
    local at = api.nvim_win_get_position(win)[1] + cur - api.nvim_win_get_position(pane)[1] - 1
    cfg = { win = pane, row = clamp(at, 0, ph - h - 2), col = 0, width = math.min(widest(rows), pw - 2), height = h }
  else
    -- each row in view: the screen rows it takes, how far right it reaches, is it what is said of
    local spans = {}
    for i = info.topline, info.botline do
      local a, z = screen_rows(win, buf, i)
      if a then
        spans[#spans + 1] = { a, z, reach(win, buf, i), about[i] }
      end
    end
    local first, last, far = math.huge, -1, 0
    for _, sp in ipairs(spans) do
      if sp[4] then
        first, last, far = math.min(first, sp[1]), math.max(last, sp[2]), math.max(far, sp[3])
      end
    end
    -- how far right the rows on screen rows a..z reach
    local function reach_on(a, z)
      local r = 0
      for _, sp in ipairs(spans) do
        if sp[2] >= a and sp[1] <= z then
          r = math.max(r, sp[3])
        end
      end
      return r
    end
    -- beside, level with the cursor: clear of the text on every row it lies across, narrower
    -- and so taller until it is, or not at all
    for _ = 1, 3 do
      local room = W - far - GAP - 2
      if room < NARROW then
        break
      end
      rows = M.rows(want.said, math.min(WIDE, room - 1))
      local w = math.min(widest(rows), room)
      local h = math.min(#rows, H - 2)
      local row = clamp(cur - 1, 0, H - h - 2)
      local f = reach_on(row, row + h + 1)
      if f <= far then
        cfg = { win = win, row = row, col = info.textoff + W - w - 2, width = w, height = h }
        break
      end
      far = f
    end
    if not cfg then
      rows = M.rows(want.said, math.min(WIDE, W - 6))
      local w = math.min(widest(rows), W - 4)
      local h = math.min(#rows, H - 2)
      local row
      if last + 1 + h + 2 <= H then
        row = last + 1
      elseif first - h - 2 >= 0 then
        row = first - h - 2
      else
        -- the lines fill the window: over them, there being nowhere else
        row = clamp(cur + 1, 0, H - h - 2)
      end
      cfg = { win = win, row = row, col = info.textoff + W - w - 2, width = w, height = h }
    end
  end
  if #rows > cfg.height then
    rows = vim.list_slice(rows, 1, cfg.height - 1)
    rows[#rows + 1] = draw.row():add(' ⋯', 'SeamLabel')
  end
  return rows, cfg
end

---------------------------------------------------------------- shown and put away

local function close_float()
  if S.float and api.nvim_win_is_valid(S.float) then
    pcall(api.nvim_win_close, S.float, true)
  end
  S.float = nil
end

--- What is shown put away, and what waits to be shown.
function M.hide()
  S.want = nil
  if S.timer then
    S.timer:stop()
  end
  local sh = S.shown
  S.shown = nil
  close_float()
  if sh and api.nvim_buf_is_valid(sh.buf) then
    api.nvim_buf_clear_namespace(sh.buf, ns, 0, -1)
  end
end

local function show(want)
  close_float()
  if S.shown and api.nvim_buf_is_valid(S.shown.buf) then
    api.nvim_buf_clear_namespace(S.shown.buf, ns, 0, -1)
  end
  S.shown = nil
  if not (api.nvim_win_is_valid(want.win) and api.nvim_win_get_buf(want.win) == want.buf) then
    return
  end
  local rows, cfg = layout(want)
  if not rows or cfg.height < 1 or cfg.width < 8 then
    return
  end
  if not (S.fbuf and api.nvim_buf_is_valid(S.fbuf)) then
    S.fbuf = draw.scratch 'note'
  end
  draw.put(S.fbuf, rows)
  cfg.relative, cfg.style, cfg.border, cfg.focusable, cfg.noautocmd, cfg.zindex = 'win', 'minimal', 'rounded', false, true, 45
  local ok, w = pcall(api.nvim_open_win, S.fbuf, false, cfg)
  if not ok then
    return
  end
  S.float = w
  vim.wo[w].winhighlight = 'NormalFloat:SeamNote,FloatBorder:SeamNoteBorder'
  vim.wo[w].wrap = false
  S.shown = want
  -- the lines a note is about lit, when they are more than the one; a function's head is not
  for _, it in ipairs(want.said) do
    if it.kind == 'note' and it.e > it.s then
      for _, i in ipairs(said.rows(want.buf, it)) do
        -- over the diff's own colour, back when it goes
        api.nvim_buf_set_extmark(want.buf, ns, i - 1, 0, { end_row = i, end_col = 0, hl_group = 'SeamNoteRange', hl_eol = true, priority = 95 })
      end
    end
  end
end

-- what is said of row `row` of `buf` in `win`, to be shown
local function want_at(win, buf, row)
  local list = said_at(buf, row)
  return list and { win = win, buf = buf, row = row, said = list, key = buf .. ':' .. key_of(list) } or nil
end

--- The cursor moved in `buf`: what is said of its line shown once it rests there, or what was
--- shown put away; left shown while the cursor stays in what it is about.
---@param buf integer
function M.moved(buf)
  local win = api.nvim_get_current_win()
  local want = api.nvim_win_get_buf(win) == buf and want_at(win, buf, api.nvim_win_get_cursor(win)[1]) or nil
  if want and S.shown and S.shown.key == want.key and S.float and api.nvim_win_is_valid(S.float) then
    return
  end
  M.hide()
  if not want then
    return
  end
  if M.PAUSE <= 0 then
    return show(want)
  end
  S.want = want
  S.timer = S.timer or vim.uv.new_timer()
  S.timer:stop()
  S.timer:start(
    M.PAUSE,
    0,
    vim.schedule_wrap(function()
      local w = S.want
      -- a key waiting is the cursor not resting: it moves on, or it acts
      if not w or w ~= want or vim.fn.getchar(1) ~= 0 then
        return
      end
      S.want = nil
      if api.nvim_get_current_win() == w.win and api.nvim_win_get_cursor(w.win)[1] == w.row and key_of(said_at(w.buf, w.row)) == key_of(w.said) then
        show(w)
      end
    end)
  )
end

--- Drawn again where it is, the window scrolled or resized; put away when the row no longer
--- carries what it shows.
function M.replace()
  local sh = S.shown
  if not sh then
    return
  end
  if not (api.nvim_win_is_valid(sh.win) and api.nvim_win_get_buf(sh.win) == sh.buf and key_of(said_at(sh.buf, sh.row)) == key_of(sh.said)) then
    return M.hide()
  end
  show(sh)
end

--- The buffer drawn again under the cursor: what was shown stays where the line says the same,
--- placed again; else it goes, and what is said of the line now is shown once the cursor rests.
function M.recheck()
  local sh, win = S.shown, api.nvim_get_current_win()
  if sh and sh.win == win and api.nvim_win_get_buf(win) == sh.buf then
    local want = want_at(win, sh.buf, api.nvim_win_get_cursor(win)[1])
    if want and want.key == sh.key then
      return show(want)
    end
  end
  M.hide()
  M.moved(api.nvim_get_current_buf())
end

--- `]n` `[n`: the cursor to the next or previous place something said begins, centred, and what
--- is said there shown at once. At the last or the first, nothing.
---@param d integer 1 or -1
function M.step(d)
  local win = api.nvim_get_current_win()
  local buf = api.nvim_win_get_buf(win)
  local cur = api.nvim_win_get_cursor(win)[1]
  local to
  for _, i in ipairs(said.stops(buf)) do
    if d > 0 and i > cur and not to then
      to = i
    elseif d < 0 and i < cur then
      to = i
    end
  end
  if not to then
    return
  end
  local line = api.nvim_buf_get_lines(buf, to - 1, to, false)[1] or ''
  local _, e = line:find '^%s*%d+%s*'
  api.nvim_win_set_cursor(win, { to, e or 0 })
  vim.cmd 'normal! zz'
  M.hide()
  local want = want_at(win, buf, to)
  if want then
    show(want)
  end
end

--- Is something shown: its lines, and where its window is. For the checks.
---@return { lines: string[], config: table, row: integer }|nil
function M.shown()
  if not (S.shown and S.float and api.nvim_win_is_valid(S.float)) then
    return nil
  end
  return { lines = api.nvim_buf_get_lines(S.fbuf, 0, -1, false), config = api.nvim_win_get_config(S.float), row = S.shown.row }
end

--- The autocommands, in a group of their own made anew: the cursor followed in seam's buffers,
--- what is shown put away as the cursor leaves, placed again as windows scroll or change size.
function M.setup()
  local aug = api.nvim_create_augroup('seam.beside', { clear = true })
  api.nvim_create_autocmd('CursorMoved', {
    group = aug,
    pattern = 'seam://*',
    callback = function(a)
      M.moved(a.buf)
    end,
  })
  api.nvim_create_autocmd('WinLeave', { group = aug, callback = M.hide })
  api.nvim_create_autocmd({ 'WinScrolled', 'WinResized', 'VimResized' }, {
    group = aug,
    callback = function()
      if S.shown then
        vim.schedule(M.replace)
      end
    end,
  })
end

return M
