-- What turns a review's data into rows: wrapped text, markdown with its fenced blocks, prose with
-- its `backticked` references, the threads spliced into code and what is said marked on it, and
-- the colours of each.
local api = vim.api
local draw = require 'seam.draw'
local rdoc = require 'seam.review.doc'
local M = {}

local row = draw.row

M.LABEL_HL = {
  bug = 'SeamUnread',
  flaw = 'SeamRange',
  decision = 'SeamTitle',
  question = 'SeamPunct',
  explanation = 'SeamType',
  suggestion = 'SeamSignAdd',
  note = 'SeamPath',
}

-- A label as a shape: Nerd Font, plain. A terminal draws a Nerd Font shape at
-- its own width, over the cell that follows, so every shape here is about a
-- cell and a half wide: with the one space after it, each stands half a cell
-- off its word. Font Awesome's scales and broken link are two cells wide and
-- touch the word, its bulb is one and stands a whole cell off, so those three
-- are Material Design's.
M.LABEL_ICON = {
  bug = { '', 'ж' },
  flaw = { '󰌸', '≠' },
  decision = { '󰗑', '⚖' },
  question = { '', '?' },
  explanation = { '', '¶' },
  suggestion = { '󰛩', '✦' },
  note = { '', '❝' },
}

--- A thread's label as it is drawn wherever a thread is named: its shape,
--- then the word, so the shape needs no legend; in the label's colour.
---@param label string|nil
---@return string text, string hl
function M.label(label)
  label = label or 'note'
  local pair = M.LABEL_ICON[label]
  local icon = pair and pair[vim.g.have_nerd_font ~= false and 1 or 2]
  return (icon and icon .. ' ' or '') .. label, M.LABEL_HL[label] or 'SeamRange'
end

function M.wrap_text(text, width)
  local out = {}
  width = math.max(16, width)
  for _, para in ipairs(vim.split(text or '', '\n', { plain = true })) do
    if para == '' then
      out[#out + 1] = ''
    else
      local line = ''
      for word in para:gmatch '%S+' do
        if line == '' then
          line = word
        elseif #line + 1 + #word <= width then
          line = line .. ' ' .. word
        else
          out[#out + 1] = line
          line = word
        end
      end
      if line ~= '' then
        out[#out + 1] = line
      end
    end
  end
  return out
end

-- Cached lookup tables for resolving `backticked` references in prose against index.model().
local function prose_ref_index(m)
  if not m then
    return nil
  end
  if m._prose_refs then
    return m._prose_refs
  end
  local outline = require 'seam.outline'
  local by_path, all_paths, by_base, by_name = {}, {}, {}, {}
  local function add_file(p)
    if not p or p == '' or by_path[p] then
      return
    end
    by_path[p] = { kind = 'file', path = p, line = 1 }
    all_paths[#all_paths + 1] = p
    local base = rdoc.basename(p)
    by_base[base] = by_base[base] or {}
    by_base[base][#by_base[base] + 1] = p
  end
  for p in pairs(outline.files(m)) do
    add_file(p)
  end
  local seen_sym = {}
  if m.graph and m.graph.nodes then
    for _, n in pairs(m.graph.nodes) do
      if n.path then
        add_file(n.path)
      end
      if n.name and n.name ~= '' and n.kind ~= 'module' and not n.test and n.path then
        local line = math.max(1, n.line or 1)
        local key = n.path .. ':' .. line .. ':' .. n.name
        if not seen_sym[key] then
          seen_sym[key] = true
          by_name[n.name] = by_name[n.name] or {}
          by_name[n.name][#by_name[n.name] + 1] = {
            kind = 'fn',
            id = n.id,
            name = n.name,
            node_kind = n.kind,
            path = n.path,
            line = line,
          }
        end
      end
    end
  end
  local is_test = require('seam.index').is_test
  for _, c in ipairs(m.contracts or {}) do
    if c.name and c.name ~= '' and c.path and not is_test(c.path) then
      add_file(c.path)
      local line = math.max(1, c.line or 1)
      local key = c.path .. ':' .. line .. ':' .. c.name
      if not seen_sym[key] then
        seen_sym[key] = true
        by_name[c.name] = by_name[c.name] or {}
        by_name[c.name][#by_name[c.name] + 1] = {
          kind = 'type',
          name = c.name,
          decl = { name = c.name, path = c.path, line = line, end_line = c.end_line, kind = c.kind or 'type' },
          path = c.path,
          line = line,
        }
      end
    end
  end
  for name, f in pairs(m.flows or {}) do
    local d = f and f.decls and f.decls[1]
    if d and d.path and not is_test(d.path) then
      add_file(d.path)
      local line = math.max(1, d.line or 1)
      local key = d.path .. ':' .. line .. ':' .. name
      if not seen_sym[key] then
        seen_sym[key] = true
        by_name[name] = by_name[name] or {}
        by_name[name][#by_name[name] + 1] = {
          kind = 'type',
          name = name,
          decl = d,
          path = d.path,
          line = line,
        }
      end
    end
  end
  table.sort(all_paths)
  for _, list in pairs(by_base) do
    table.sort(list)
  end
  for _, list in pairs(by_name) do
    table.sort(list, function(a, b)
      if a.path ~= b.path then
        return a.path < b.path
      end
      return (a.line or 1) < (b.line or 1)
    end)
  end
  m._prose_refs = { by_path = by_path, all_paths = all_paths, by_base = by_base, by_name = by_name }
  return m._prose_refs
end

--- Resolve a `backticked` prose token to one or more Seam targets (`fn`, `type`, or `file`).
--- Returns nil when the token does not match any indexed repo file or symbol.
---@param tok string
---@param m? table
---@param doc? table
---@return table[]|nil
function M.resolve_ref(tok, m, doc)
  tok = vim.trim(tok or '')
  if tok == '' or #tok > 140 then
    return nil
  end
  local st = require 'seam.state'
  m = m or (st.cur and st.models and st.models[st.cur]) or nil
  if not m then
    return nil
  end
  doc = doc or (st.review and st.review.doc) or nil
  local idx = prose_ref_index(m)
  if not idx then
    return nil
  end

  local matches = {}

  -- 1. File/path reference with optional :line or :start-end (no whitespace)
  if not tok:find '%s' then
    local raw_path, lstr = tok:match '^([^:]+):(%d+)%-%d+$'
    if not raw_path then
      raw_path, lstr = tok:match '^([^:]+):(%d+)$'
    end
    if not raw_path then
      raw_path = tok
    end
    local line = tonumber(lstr) or 1
    local clean = raw_path:gsub('^%./', ''):gsub('/+$', '')
    if idx.by_path[clean] then
      matches[#matches + 1] = { kind = 'file', path = clean, line = line }
    elseif clean:find('/', 1, true) then
      local tail = '/' .. clean
      for _, p in ipairs(idx.all_paths) do
        if p == clean or p:sub(-#tail) == tail then
          matches[#matches + 1] = { kind = 'file', path = p, line = line }
        end
      end
    elseif idx.by_base[clean] then
      for _, p in ipairs(idx.by_base[clean]) do
        matches[#matches + 1] = { kind = 'file', path = p, line = line }
      end
    elseif st.root and (clean:find('%.', 1, true) or clean:find('/', 1, true)) and not clean:find '^[/%.]' then
      local stat = vim.uv.fs_stat(st.root .. '/' .. clean)
      if stat and stat.type == 'file' then
        matches[#matches + 1] = { kind = 'file', path = clean, line = line }
      end
    end
  end

  -- 2. Symbol / component / type reference: `useShelf()`, `<ScreenLoading>`, `<ScreenLoading />`, `Shelf`
  if #matches == 0 then
    local sym = tok:match '^<([%a_$][%w_$]*)%s*/?>$' or tok:match '^([%a_$][%w_$]*)%(%s*%)$' or tok:match '^([%a_$][%w_$]*)$'
    if sym and #sym >= 2 and idx.by_name[sym] then
      for _, t in ipairs(idx.by_name[sym]) do
        matches[#matches + 1] = t
      end
    end
  end

  if #matches == 0 then
    return nil
  end
  if #matches > 1 and doc then
    local tfiles = rdoc.files(doc)
    if tfiles then
      local in_tour, other = {}, {}
      for _, t in ipairs(matches) do
        if t.path and tfiles[t.path] then
          in_tour[#in_tour + 1] = t
        else
          other[#other + 1] = t
        end
      end
      if #in_tour == 1 then
        return in_tour
      elseif #in_tour > 1 then
        for _, t in ipairs(other) do
          in_tour[#in_tour + 1] = t
        end
        return in_tour
      end
    end
  end
  return matches
end

-- Render text with inline `code` and **bold** spans highlighted (nested supported).
-- Backticked tokens that resolve in the repo index are underlined (`SeamProseRef`) and recorded on `r.meta.refs`.
function M.add_inline(r, s, base_hl)
  local i = 1
  while i <= #s do
    local ca, cb = s:find('`[^`]+`', i)
    local ba, bb = s:find('%*%*[^%*]+%*%*', i)
    if not ca and not ba then
      r:add(s:sub(i), base_hl)
      break
    end
    if ca and (not ba or ca < ba) then
      if ca > i then
        r:add(s:sub(i, ca - 1), base_hl)
      end
      local tok = s:sub(ca + 1, cb - 1)
      local col_s = r.b
      local refs = M.resolve_ref(tok)
      r:add(tok, refs and 'SeamProseRef' or 'SeamPunct')
      if refs then
        r.meta.refs = r.meta.refs or {}
        r.meta.refs[#r.meta.refs + 1] = {
          s = col_s,
          e = r.b,
          text = tok,
          targets = refs,
        }
      end
      i = cb + 1
    else
      if ba > i then
        r:add(s:sub(i, ba - 1), base_hl)
      end
      M.add_inline(r, s:sub(ba + 2, bb - 2), 'SeamBold')
      i = bb + 1
    end
  end
end

function M.add_prose(out, text, width, bar_hl, text_hl, indent)
  local pad = indent or '  '
  local w = math.min(math.max(32, (width or 80) - #pad - 4), 78)
  for _, line in ipairs(M.wrap_text(text, w)) do
    local r = row():add(pad .. '▎ ', bar_hl or 'SeamTitle')
    if line ~= '' then
      M.add_inline(r, line, text_hl or 'SeamText')
    end
    out[#out + 1] = r
  end
end

--- Render rich markdown prose: headings, bullets, blockquotes, bold/inline code,
--- AND fenced code/diagram/diff blocks (``` preserving exact spacing & box-drawing). A
--- ```mermaid fence is drawn as a diagram, as wide as the room it has (seam.review.diagram);
--- as written when there is no picture of it.
---@param out table[]
---@param text string
---@param width integer
---@param indent? string
---@param row_meta? table optional metadata attached to each emitted row
---@param bar? { prefix: string, hl: string } optional left quote bar on every row
function M.add_markdown(out, text, width, indent, row_meta, bar)
  local pad = indent or '  '
  local bar_w = bar and api.nvim_strwidth(bar.prefix) or 0
  local w = math.min(math.max(32, (width or 80) - #pad - bar_w - 4), 78)
  local raw = vim.split((text or ''):gsub('\r\n', '\n'), '\n', { plain = true })

  local function mk()
    local r = row(row_meta and vim.tbl_extend('force', {}, row_meta) or nil)
    r:add(pad)
    if bar then
      r:add(bar.prefix, bar.hl)
    end
    return r
  end

  local in_fence = false
  local fence_lang = ''
  local function fenced(src)
    local r = mk()
    r:add('│ ', 'SeamSep')
    if fence_lang == 'diff' and src:sub(1, 1) == '+' then
      r:add(src, 'SeamSignAdd')
      r.bg = 'SeamDiffAdd'
    elseif fence_lang == 'diff' and src:sub(1, 1) == '-' then
      r:add(src, 'SeamDiffDeleteFg')
      r.bg = 'SeamDiffDelete'
    else
      r:add(src, fence_lang == '' and 'SeamPunct' or 'SeamText')
    end
    out[#out + 1] = r
  end
  -- a Mermaid fence's lines, held until it closes: its picture, else the lines as written
  local held
  local function picture(closed)
    local lines = held
    held = nil
    local room = (width or 80) - api.nvim_strwidth(pad) - bar_w - 1
    local pic = closed and require('seam.review.diagram').rows(lines, room, mk) or nil
    if pic then
      vim.list_extend(out, pic)
    else
      for _, l in ipairs(lines) do
        fenced(l)
      end
    end
  end
  for _, src in ipairs(raw) do
    local fence = src:match '^%s*```(.*)$'
    if fence ~= nil then
      if not in_fence then
        in_fence = true
        fence_lang = vim.trim(fence):lower()
        held = fence_lang == 'mermaid' and {} or nil
      else
        if held then
          picture(true)
        end
        in_fence = false
        fence_lang = ''
      end
    elseif held then
      held[#held + 1] = src
    elseif in_fence then
      fenced(src)
    else
      local h2 = src:match '^##+%s+(.+)$'
      local bullet = src:match '^%s*[-*]%s+(.+)$'
      local quote = src:match '^>%s?(.*)$'
      if vim.trim(src) == '' then
        out[#out + 1] = mk()
      elseif h2 then
        local r = mk()
        M.add_inline(r, h2, 'SeamSection')
        out[#out + 1] = r
      elseif bullet then
        local wrapped = M.wrap_text(bullet, w - 3)
        for i, line in ipairs(wrapped) do
          local r = mk()
          r:add(i == 1 and '• ' or '  ', 'SeamTitle')
          M.add_inline(r, line, 'SeamText')
          out[#out + 1] = r
        end
      elseif quote then
        for _, line in ipairs(M.wrap_text(quote, w - 3)) do
          local r = mk()
          r:add('▎ ', 'SeamRange')
          M.add_inline(r, line, 'SeamText')
          out[#out + 1] = r
        end
      else
        for _, line in ipairs(M.wrap_text(src, w)) do
          local r = mk()
          M.add_inline(r, line, 'SeamText')
          out[#out + 1] = r
        end
      end
    end
  end
  if held then
    picture(false)
  end
end

--- A message's lead: its text above its first `##` heading, the whole of it when it has none
--- or starts with one.
---@param text string|nil
---@return string
function M.lead(text)
  local lines, in_fence = {}, false
  for _, l in ipairs(vim.split((text or ''):gsub('\r\n', '\n'), '\n', { plain = true })) do
    if l:match '^%s*```' then
      in_fence = not in_fence
    elseif not in_fence and l:match '^##+%s+%S' then
      break
    end
    lines[#lines + 1] = l
  end
  while #lines > 0 and vim.trim(lines[#lines]) == '' do
    lines[#lines] = nil
  end
  return #lines > 0 and table.concat(lines, '\n') or (text or '')
end

--- What a thread has past the lead of its first message, counted in a line: each `##` section
--- of that message by its heading (`example`, `the fix` as `fix`; one that holds a Mermaid
--- fence, `diagram`), the places its messages bring, its replies. nil when it has none.
---@param t table a thread
---@return string|nil
function M.more(t)
  local msgs = t.messages or {}
  local parts, in_fence, cur = {}, false, nil
  for _, l in ipairs(vim.split(msgs[1] and msgs[1].text or '', '\n', { plain = true })) do
    local fence = l:match '^%s*```(.*)$'
    if fence then
      if not in_fence and cur and vim.trim(fence):lower() == 'mermaid' then
        parts[cur] = 'diagram'
      end
      in_fence = not in_fence
    elseif not in_fence then
      local h = l:match '^##+%s+(.-)%s*$'
      if h and h ~= '' then
        cur = #parts + 1
        parts[cur] = draw.trunc((h:lower():gsub('^the%s+', '')), 24)
      end
    end
  end
  local places = 0
  for _, msg in ipairs(msgs) do
    places = places + #(msg.chunks or {})
  end
  if places > 0 then
    parts[#parts + 1] = draw.plural(places, 'place')
  end
  if #msgs > 1 then
    parts[#parts + 1] = (#msgs - 1) .. (#msgs == 2 and ' reply' or ' replies')
  end
  return #parts > 0 and table.concat(parts, ' · ') or nil
end

--- How far the threads in the code are folded when a review is chosen: each its envelope by its
--- line's number and nothing else, so the code reads as code until one is asked for.
M.FOLDED = 3

--- Effective fold display state for thread `t`: `'expanded' | 'compact' | 'gutter'`.
function M.thread_state(t, fold_opts)
  fold_opts = fold_opts or {}
  local ov = fold_opts.folded and fold_opts.folded[t.id]
  local lv = fold_opts.fold_level or 0
  if ov == false then
    return 'expanded'
  elseif ov == true then
    return lv >= 3 and 'gutter' or 'compact'
  end
  if lv >= 3 then
    return 'gutter'
  elseif lv == 2 then
    return 'compact'
  elseif lv == 1 and (t.status or 'open') == 'resolved' then
    return 'compact'
  end
  return 'expanded'
end

M.FOLD_LABELS = {
  [0] = 'all open',
  [1] = 'open only',
  [2] = 'compact',
  [3] = 'gutter',
}

-- Whose move a thread is, as a shape: thread.nvim's for the same three
-- states (its `draw/labels.lua` `state`), Nerd Font first and the plain
-- one second. Yours is a sealed envelope, an answer come for you; the
-- agent's an envelope on its way; an accepted one a check.
M.MOVE_ICON = {
  you = { '󰇮', '●' },
  waiting = { '󱡯', '◐' },
  accepted = { '󰗡', '✓' },
}
M.MOVE_HL = { you = 'SeamUnread', waiting = 'SeamRange', accepted = 'SeamSignAdd' }
local MOVE_WORD = { you = 'your turn', waiting = 'waiting', accepted = 'accepted' }

--- The shape for a move, `'you'`, `'waiting'` or `'accepted'`, and its highlight.
---@param mv 'you'|'waiting'|'accepted'
---@return string glyph, string hl
function M.move(mv)
  return M.MOVE_ICON[mv][vim.g.have_nerd_font ~= false and 1 or 2], M.MOVE_HL[mv]
end

--- Threads counted in a move, the shape and how many: `󰇮 2`.
---@param mv 'you'|'waiting'|'accepted'
---@param n integer
---@return string text, string hl
function M.move_count(mv, n)
  local g, hl = M.move(mv)
  return g .. ' ' .. n, hl
end

--- A row's open threads as one mark, the move that asks most of you: those yours to answer,
--- their shape and how many; with none of those, the ones waiting on the agent. nil with none open.
---@param mc { you: integer, waiting: integer }|nil
---@return string|nil text, string|nil hl
function M.open_mark(mc)
  if mc and mc.you > 0 then
    return M.move_count('you', mc.you)
  elseif mc and mc.waiting > 0 then
    return M.move_count('waiting', mc.waiting)
  end
end

--- A row's open threads, each move it has: `󰇮 1  󱡯 2` added to row `r` after `gap`.
---@param r table
---@param mc { you: integer, waiting: integer }|nil
---@param gap string
function M.add_open(r, mc, gap)
  for _, mv in ipairs { 'you', 'waiting' } do
    if mc and mc[mv] > 0 then
      r:add(gap .. M.move_count(mv, mc[mv]), M.MOVE_HL[mv])
      gap = '  '
    end
  end
end

--- A thread's move as its shape and a space, its highlight and the word for it.
function M.move_badge(t)
  local mv = rdoc.whose_move(t)
  local g, hl = M.move(mv)
  return g .. ' ', hl, MOVE_WORD[mv]
end

--- Render one inline thread bubble (expanded or 1-line compact, sits BELOW its anchored line/range).
function M.thread_rows(t, width, indent, state)
  local pad = indent or '      '
  local open = (t.status or 'open') == 'open'
  local glyph, badge_hl = M.move_badge(t)
  local bar_hl = open and 'SeamRange' or 'SeamLabel'
  local lbl = t.label or 'note'
  local lbl_hl = M.LABEL_HL[lbl] or 'SeamRange'
  local s, e = rdoc.thread_range(t)
  local at = t.file and { path = t.file, line = e or s or 1 } or nil
  local first_msg = t.messages and t.messages[1] and t.messages[1].text or ''
  local has_title = t.title and t.title ~= '' and t.title ~= first_msg
  local loc = rdoc.thread_loc(t, false)
  local nmsg = #(t.messages or {})

  local hmeta = {
    kind = 'thread',
    thread_id = t.id,
    compact = state == 'compact',
    at = at,
  }

  if state == 'compact' then
    local h = row(hmeta)
    h:add(pad)
    h:add('╰─ ', bar_hl)
    h:add(glyph, badge_hl)
    h:add('#' .. tostring(t.id), 'SeamLabel')
    if lbl ~= 'note' then
      h:add(' ' .. M.label(lbl), lbl_hl)
    end
    local preview = has_title and t.title or rdoc.thread_title(t)
    local room = math.max(16, (width or 80) - h.w - 22)
    h:add(' ' .. draw.trunc(preview, room), open and 'SeamText' or 'SeamPath')
    h:add(('  (%s · <Tab>)'):format(draw.plural(nmsg, 'msg')), 'SeamDim')
    return { h }
  end

  local rows = {}
  local h = row(hmeta)
  h:add(pad)
  h:add('╰─ ', bar_hl)
  h:add(glyph, badge_hl)
  h:add('#' .. tostring(t.id), 'SeamLabel')
  h:add(' ' .. M.label(lbl), lbl_hl)
  if has_title then
    h:add ' '
    M.add_inline(h, t.title, open and 'SeamBold' or 'SeamText')
    if s and e and e > s then
      h:add(('  L%d-%d'):format(s, e), 'SeamPath')
    end
  elseif t.file then
    h:add(' ' .. loc, 'SeamPath')
  end
  if rdoc.adrift(t) then
    h:add('  the code it was on has changed', 'SeamFilterHidden')
  end
  h:add(open and '   (J open · r reply · a accept)' or '   (accepted · J open · a reopen)', 'SeamDim')
  rows[#rows + 1] = h

  -- under a line of code a thread is its point: the lead of its first message, what more it
  -- has counted in a line, and its last reply, its lead too. `J` reads it whole
  local pad_w = api.nvim_strwidth(pad)
  local msgs = t.messages or {}
  local function message(mi)
    local msg = msgs[mi]
    local who = msg.author or 'you'
    local prefix_w = pad_w + 5 + #who + 2
    local w = math.min(math.max(20, (width or 80) - prefix_w - 2), 78)
    -- In inline code bubbles, render concise wrapped prose (strip fence delimiters gracefully)
    local clean_lines = {}
    for _, ln in ipairs(vim.split(M.lead(msg.text), '\n', { plain = true })) do
      if not ln:match '^%s*```' then
        clean_lines[#clean_lines + 1] = ln
      end
    end
    local wrapped = M.wrap_text(table.concat(clean_lines, '\n'), w)
    if #wrapped == 0 then
      wrapped = { '' }
    end
    local mmeta = {
      kind = 'thread',
      thread_id = t.id,
      msg_idx = mi,
      author = who,
      msg_col = #pad + 3 + 2 + #who + 2,
      at = at,
    }
    for idx, line in ipairs(wrapped) do
      local r = row(vim.tbl_extend('force', {}, mmeta))
      r:add(pad .. '   ')
      r:add('│ ', bar_hl)
      if idx == 1 then
        r:add(who .. ': ', who == 'you' and 'SeamTitle' or 'SeamRange')
      else
        r:add(string.rep(' ', #who + 2))
      end
      M.add_inline(r, line, 'SeamText')
      rows[#rows + 1] = r
    end
    return mmeta
  end
  if msgs[1] then
    local mmeta = message(1)
    local more = M.more(t)
    if more then
      local r = row(vim.tbl_extend('force', { more = true }, mmeta))
      r:add(pad .. '   '):add('│ ', bar_hl)
      r:add(more, 'SeamPath')
      rows[#rows + 1] = r
    end
  end
  if #msgs > 1 then
    message(#msgs)
  end
  return rows
end

--- The thread a row of code or of a thread stands for: its own, or the first whose envelope it has.
---@param m table a row's meta
---@return integer|nil
function M.thread_on(m)
  if m.kind == 'thread' then
    return m.thread_id
  end
  return m.envelope and m.envelope[1] or nil
end

--- Splice the threads into code rows `out[start_idx..]`: each open or compact thread under its last
--- line, its range's bracket `┏ ┃ ┗` left of the numbers; a folded one its envelope there, on its
--- first line, that row's `meta.envelope` the threads it stands for; and what the review says of the lines, `opts.said`, as marks by their numbers
--- (seam.review.said), never as rows of their own.
function M.splice_code_rows(out, start_idx, path, doc, opts)
  opts = opts or {}
  local width = opts.width or 80
  local indent = opts.indent or '      '
  require('seam.review.said').mark(out, start_idx, opts.said or {}, width)
  local by_line, ranges = {}, {}
  -- `zT`: the code alone, no thread under a line, no mark of one
  local hidden = require('seam.state').threads_hidden
  if doc and not opts.skip_threads and not hidden then
    by_line, ranges = rdoc.threads_for_file(doc, path, opts.range)
  elseif opts.highlight_range then
    ranges = { { c = { status = 'open' }, s = opts.highlight_range[1], e = opts.highlight_range[2] } }
  end

  if not next(by_line) and #ranges == 0 then
    return
  end

  -- a folded thread is its envelope on the first of its lines that is drawn
  local first, last = {}, 0
  for i = start_idx, #out do
    local m = out[i].meta or {}
    if m.kind == 'code' and m.lnum then
      first[m.lnum] = first[m.lnum] or out[i]
      last = math.max(last, m.lnum)
    end
  end
  local envelopes = {} -- by row: the threads folded there, and the move that asks most among them
  for _, threads in pairs(by_line) do
    for _, c in ipairs(threads) do
      if M.thread_state(c, opts) == 'gutter' then
        local s, e = rdoc.thread_range(c)
        while s < math.min(e, last) and not first[s] do
          s = s + 1
        end
        local r = first[s]
        if r then
          local env = envelopes[r] or { ids = {}, move = 'accepted' }
          envelopes[r] = env
          env.ids[#env.ids + 1] = c.id
          local mv = rdoc.whose_move(c)
          if mv == 'you' or (mv == 'waiting' and env.move == 'accepted') then
            env.move = mv
          end
        end
      end
    end
  end
  for r, env in pairs(envelopes) do
    table.sort(env.ids)
    r.meta.envelope = env.ids
    local g, g_hl = M.move(env.move)
    r.virt = r.virt or {}
    r.virt[#r.virt + 1] = { 0, g, g_hl, 'overlay', 215 }
  end

  local range_glyph = {}
  for _, rg in ipairs(ranges) do
    if rg.c.id and M.thread_state(rg.c, opts) == 'gutter' then
      goto continue
    end
    local hl = (rg.c.status or 'open') == 'open' and 'SeamRangeMark' or 'SeamLabel'
    for l = rg.s, rg.e do
      local g = rg.s == rg.e and '▎' or (l == rg.s and '┏' or (l == rg.e and '┗' or '┃'))
      if not range_glyph[l] or hl == 'SeamRangeMark' then
        range_glyph[l] = { g, hl }
      end
    end
    ::continue::
  end

  local spliced = {}
  local placed_thread = {}

  local function push_blank()
    if #spliced > 0 and spliced[#spliced].w > 0 then
      spliced[#spliced + 1] = row()
    end
  end

  for i = start_idx, #out do
    local r = out[i]
    local m = r.meta or {}
    local lnum = m.kind == 'code' and m.lnum or nil

    if lnum and range_glyph[lnum] and not envelopes[r] then
      r.virt = r.virt or {}
      r.virt[#r.virt + 1] = { 0, range_glyph[lnum][1], range_glyph[lnum][2], 'overlay', 210 }
    end

    spliced[#spliced + 1] = r

    if lnum and by_line[lnum] then
      local drawn_any = false
      for _, c in ipairs(by_line[lnum]) do
        local st_mode = M.thread_state(c, opts)
        if st_mode ~= 'gutter' then
          for _, cr in ipairs(M.thread_rows(c, width, indent, st_mode)) do
            spliced[#spliced + 1] = cr
          end
          drawn_any = true
        end
      end
      if drawn_any and i < #out then
        spliced[#spliced + 1] = row()
      end
      placed_thread[lnum] = true
    end
  end

  local lines = vim.tbl_keys(by_line)
  table.sort(lines)
  for _, l in ipairs(lines) do
    if not placed_thread[l] then
      local added = false
      for _, c in ipairs(by_line[l]) do
        local st_mode = M.thread_state(c, opts)
        if st_mode ~= 'gutter' then
          if not added then
            push_blank()
            added = true
          end
          for _, cr in ipairs(M.thread_rows(c, width, indent, st_mode)) do
            spliced[#spliced + 1] = cr
          end
        end
      end
    end
  end

  for i = #out, start_idx, -1 do
    out[i] = nil
  end
  for _, r in ipairs(spliced) do
    out[#out + 1] = r
  end
end

return M
