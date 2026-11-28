-- Reviews (Changes + Threads): grouped diff chunks with inline/top notes, prose & fenced diagrams,
-- labeled threads (anchored to lines/ranges or general, with prose + attached chunk mini-tours),
-- whose-move tracking, folding, and multi-review discovery in `.reviews/*.json`.
local api = vim.api
local changes = require 'seam.changes'
local code = require 'seam.code'
local diff = require 'seam.diff'
local draw = require 'seam.draw'
local M = {}

local row = draw.row
local old_cache = {}
local diff_cache = {}

M.LABELS = { 'bug', 'flaw', 'decision', 'question', 'explanation', 'suggestion', 'note' }
M.LABEL_META = {
  { name = 'bug', key = 'b', desc = 'broken behavior', hl = 'SeamUnread' },
  { name = 'flaw', key = 'f', desc = 'design or logic gap', hl = 'SeamRange' },
  { name = 'decision', key = 'd', desc = 'needs a choice', hl = 'SeamTitle' },
  { name = 'question', key = 'q', desc = 'clarification', hl = 'SeamPunct' },
  { name = 'explanation', key = 'e', desc = 'walkthrough / deep dive', hl = 'SeamType' },
  { name = 'suggestion', key = 's', desc = 'optional improvement', hl = 'SeamSignAdd' },
  { name = 'note', key = 'n', desc = 'general remark', hl = 'SeamPath' },
}
M.LABEL_HL = {
  bug = 'SeamUnread',
  flaw = 'SeamRange',
  decision = 'SeamTitle',
  question = 'SeamPunct',
  explanation = 'SeamType',
  suggestion = 'SeamSignAdd',
  note = 'SeamPath',
}

function M.reset_cache()
  old_cache = {}
  diff_cache = {}
end

local function lines_of(text)
  local out = vim.split((text:gsub('\r\n', '\n')), '\n', { plain = true })
  if out[#out] == '' then
    out[#out] = nil
  end
  return out
end

local function basename(p)
  return p and (p:match '[^/]+$' or p) or ''
end

--- Base git ref of a review (`diff.from`, legacy `base`, or `'HEAD'`).
---@param tour table
---@return string
function M.base_ref(tour)
  if tour and type(tour.diff) == 'table' and tour.diff.from and tour.diff.from ~= '' then
    return tour.diff.from
  end
  if tour and tour.base and tour.base ~= '' then
    return tour.base
  end
  return 'HEAD'
end

local function normalize_chunk(chunk)
  chunk.notes = chunk.notes or chunk.annotations or {}
  chunk.annotations = nil
  chunk.summary = chunk.summary or chunk.note
  chunk.note = nil
  return chunk
end

--- Normalize a thread (canonical `threads`, legacy `comments`) to flat format:
--- `{ id, status, label, title?, file?, lines?: { s, e }, from?, to?, section?, group?, messages }`.
--- Each message may also carry `chunks?: Chunk[]` (mini-tour excerpts with inline notes).
local function normalize_thread(t, fallback_id)
  local a = type(t.anchor) == 'table' and t.anchor or nil
  t.id = tonumber(t.id) or fallback_id
  t.status = t.status or 'open'
  t.label = t.label or t.kind or 'note'
  t.kind = nil
  t.file = t.file or (a and a.file) or nil
  if type(t.lines) == 'table' and t.lines[1] then
    local s = tonumber(t.lines[1])
    local e = tonumber(t.lines[2] or t.lines[1])
    if s and e then
      if e < s then
        s, e = e, s
      end
      t.lines = { s, e }
    end
  elseif a and a.line then
    local l = tonumber(a.line)
    if l then
      t.lines = { l, l }
    end
  end
  t.from = t.from or (a and a.snippet) or nil
  t.to = t.to or t.from
  t.section = t.section or (a and a.section) or nil
  t.group = t.group or (a and (a.group or a.beat)) or nil
  t.messages = t.messages or {}
  for _, msg in ipairs(t.messages) do
    if type(msg.chunks) == 'table' then
      for _, ch in ipairs(msg.chunks) do
        normalize_chunk(ch)
      end
    end
  end
  t.anchor = nil
  return t
end

--- Whose move on a thread: `'you'` (agent spoke last on open thread), `'waiting'` (you spoke last on open thread), or `'accepted'`.
---@param t table
---@return 'you'|'waiting'|'accepted'
function M.whose_move(t)
  if not t then
    return 'you'
  end
  if (t.status or 'open') == 'resolved' then
    return 'accepted'
  end
  local msgs = t.messages or {}
  local last = msgs[#msgs]
  if last and (last.author or 'you') == 'you' then
    return 'waiting'
  end
  return 'you'
end

--- Start/end line numbers of a thread (or nil, nil if unanchored/general).
---@param t table
---@return integer|nil, integer|nil
function M.comment_range(t)
  if not t then
    return nil, nil
  end
  if type(t.lines) == 'table' and t.lines[1] then
    local s = tonumber(t.lines[1])
    local e = tonumber(t.lines[2] or t.lines[1])
    if s and e then
      if e < s then
        s, e = e, s
      end
      return s, e
    end
  end
  return nil, nil
end

--- Format `file:s` or `file:s-e` (or `'general'` when unanchored).
---@param t table
---@param full_path? boolean
---@return string
function M.comment_loc(t, full_path)
  if not (t and t.file) then
    return 'general'
  end
  local name = full_path and t.file or basename(t.file)
  local s, e = M.comment_range(t)
  if not s then
    return name
  end
  if e and e ~= s then
    return ('%s:%d-%d'):format(name, s, e)
  end
  return ('%s:%d'):format(name, s)
end

--- Display title of a thread (explicit title, else first non-empty line of its first message).
---@param t table
---@return string
function M.thread_title(t)
  if t.title and t.title ~= '' then
    return t.title
  end
  local first = t.messages and t.messages[1] and t.messages[1].text or ''
  for _, line in ipairs(vim.split(first, '\n', { plain = true })) do
    local s = vim.trim(line):gsub('^#+%s+', '')
    if s ~= '' and not s:match '^```' then
      return s
    end
  end
  return M.comment_loc(t, false)
end

--- Load a review JSON file (supports clean `.reviews/*.json` schema and legacy `.batches.json`).
---@param path string
---@return table|nil, string|nil
function M.load(path)
  local ok, raw = pcall(vim.fn.readfile, path)
  if not ok or not raw then
    return nil, 'could not read ' .. path
  end
  local dok, data = pcall(vim.json.decode, table.concat(raw, '\n'))
  if not dok or type(data) ~= 'table' then
    return nil, 'invalid JSON in ' .. path
  end
  data._path = path
  data.status = data.status or 'open'
  if not data.diff and data.base then
    data.diff = { from = data.base }
  end
  data.base = nil
  data.sections = data.sections or {}
  data.threads = data.threads or data.comments or {}
  data.comments = nil

  for si, sec in ipairs(data.sections) do
    sec.id = sec.id or ('sec-' .. si)
    sec.groups = sec.groups or sec.beats or {}
    sec.beats = nil
    for gi, grp in ipairs(sec.groups) do
      grp.id = grp.id or (sec.id .. '-g' .. gi)
      grp.body = grp.body or grp.explanation
      grp.explanation = nil
      grp.chunks = grp.chunks or {}
      for _, chunk in ipairs(grp.chunks) do
        normalize_chunk(chunk)
      end
    end
  end

  for i, t in ipairs(data.threads) do
    normalize_thread(t, i)
  end
  return data, nil
end

--- Save a review JSON back to disk in the clean normalized schema.
---@param tour table
---@return boolean
function M.save(tour)
  if not (tour and tour._path) then
    return false
  end
  local copy = {}
  for k, v in pairs(tour) do
    if k:sub(1, 1) ~= '_' then
      copy[k] = v
    end
  end
  local encoded = vim.json.encode(copy)
  local ok = pcall(vim.fn.writefile, { encoded }, tour._path)
  return ok
end

--- Count threads by whose move (`you`, `waiting`, `accepted`, `open`).
---@param list table[]
---@return { you: integer, waiting: integer, accepted: integer, open: integer, total: integer }
function M.move_counts(list)
  local c = { you = 0, waiting = 0, accepted = 0, open = 0, total = 0 }
  for _, t in ipairs(list or {}) do
    c.total = c.total + 1
    local m = M.whose_move(t)
    c[m] = c[m] + 1
    if m ~= 'accepted' then
      c.open = c.open + 1
    end
  end
  return c
end

--- List all review JSON files in `<root>/.reviews/*.json` (plus legacy `.guides/*.batches.json`).
--- Sorted: open first, then newest mtime first, then title.
---@param root string
---@return table[]
function M.list(root)
  local patterns = {
    root .. '/.reviews/*.json',
    root .. '/.guides/*.batches.json',
    root .. '/*.batches.json',
  }
  local seen, entries = {}, {}
  for _, pat in ipairs(patterns) do
    local found = vim.fn.glob(pat, false, true)
    for _, p in ipairs(found or {}) do
      local norm = vim.fs.normalize(p)
      if not seen[norm] then
        seen[norm] = true
        local tour = M.load(norm)
        if tour then
          local stat = vim.uv.fs_stat(norm)
          local mtime = stat and stat.mtime and stat.mtime.sec or 0
          local mc = M.move_counts(tour.threads)
          entries[#entries + 1] = {
            path = norm,
            name = basename(norm),
            title = tour.title or basename(norm),
            status = tour.status or 'open',
            diff = tour.diff,
            base = M.base_ref(tour),
            counts = mc,
            open_comments = mc.open,
            total_comments = mc.total,
            sections = #(tour.sections or {}),
            mtime = mtime,
            tour = tour,
          }
        end
      end
    end
  end
  table.sort(entries, function(a, b)
    local ao = a.status == 'open' and 0 or 1
    local bo = b.status == 'open' and 0 or 1
    if ao ~= bo then
      return ao < bo
    end
    if a.mtime ~= b.mtime then
      return a.mtime > b.mtime
    end
    return a.title < b.title
  end)
  return entries
end

--- Find the default review JSON in `<root>` (newest open review, else newest review).
---@param root string
---@return string|nil
function M.discover(root)
  local entries = M.list(root)
  return entries[1] and entries[1].path or nil
end

--- Flat list of chunks in a section, preserving group metadata.
function M.section_chunks(sec)
  local out = {}
  local idx = 0
  for gi, grp in ipairs(sec and sec.groups or {}) do
    for ci, chunk in ipairs(grp.chunks or {}) do
      idx = idx + 1
      out[idx] = { group = grp, gi = gi, chunk = chunk, ci = ci, idx = idx }
    end
  end
  return out
end

function M.is_prose_section(sec)
  return #M.section_chunks(sec) == 0
end

function M.is_prose_group(grp)
  return #(grp and grp.chunks or {}) == 0
end

--- Lines of `path` at git ref `base` (cached, works for TS and non-TS files).
function M.old_version(root, base, path)
  local key = 'batch:' .. base .. ':' .. path
  local cached = old_cache[key]
  if cached ~= nil then
    return cached.lines, cached.vkey
  end
  local C = changes.get()
  if C and C.root == root and C.range.from == base and C.old[path] then
    local vk = changes.key(C, path, 'from')
    old_cache[key] = { lines = C.old[path], vkey = vk }
    return C.old[path], vk
  end
  local r = vim.system({ 'git', '-C', root, 'show', base .. ':' .. path }, { text = false }):wait()
  local lines = (r.code == 0 and r.stdout) and lines_of(r.stdout) or {}
  local vkey = nil
  if #lines > 0 then
    if not code.has(key) then
      code.virtual(key, path, lines)
    end
    vkey = key
  end
  old_cache[key] = { lines = lines, vkey = vkey }
  return lines, vkey
end

--- Full unfolded diff items for `path` between `base` and working tree (cached).
function M.file_items(root, base, path)
  local ck = root .. '|' .. base .. '|' .. path
  local hit = diff_cache[ck]
  if hit then
    return hit.items, hit.ka, hit.kb
  end
  local A, ka = M.old_version(root, base, path)
  local B = code.file(path).lines
  local kb = #B > 0 and path or nil
  local items = diff.items(A, B, { fold = false })
  hit = { items = items, ka = ka, kb = kb }
  diff_cache[ck] = hit
  return items, ka, kb
end

local function fold_items(items, ctx, keep_lines)
  ctx = ctx or 3
  local important = {}
  for i, it in ipairs(items) do
    if it.kind == 'add' or it.kind == 'del' or (keep_lines and it.b and keep_lines[it.b]) then
      important[i] = true
    end
  end
  if not next(important) then
    return items
  end
  local keep = {}
  for i in pairs(important) do
    for j = math.max(1, i - ctx), math.min(#items, i + ctx) do
      keep[j] = true
    end
  end
  local out = {}
  local i = 1
  while i <= #items do
    if keep[i] then
      out[#out + 1] = items[i]
      i = i + 1
    else
      local j = i
      while j <= #items and not keep[j] do
        j = j + 1
      end
      local n = j - i
      if n <= 2 then
        for k = i, j - 1 do
          out[#out + 1] = items[k]
        end
      else
        out[#out + 1] = { kind = 'fold', n = n }
      end
      i = j
    end
  end
  return out
end

--- Diff items for a chunk (sliced to `chunk.lines` with small context unless `whole_file`).
function M.chunk_items(root, tour, chunk, whole_file, keep_lines)
  local base = M.base_ref(tour)
  local all, ka, kb = M.file_items(root, base, chunk.file)
  if whole_file or not chunk.lines then
    return fold_items(all, 3, keep_lines), ka, kb
  end
  local s, e = chunk.lines[1], chunk.lines[2] or chunk.lines[1]
  local pad = 2
  local sliced = {}
  for _, it in ipairs(all) do
    local b = it.b or 0
    if it.kind == 'del' then
      if b >= s and b <= e + 1 then
        sliced[#sliced + 1] = it
      end
    else
      if b >= math.max(1, s - pad) and b <= e + pad then
        sliced[#sliced + 1] = it
      end
    end
  end
  if #sliced == 0 then
    local B = code.file(chunk.file).lines
    for l = math.max(1, s), math.min(#B, e) do
      sliced[#sliced + 1] = { kind = 'same', b = l }
    end
  end
  return fold_items(sliced, 3, keep_lines), ka, kb
end

function M.chunk_stats(root, tour, chunk)
  local items = M.chunk_items(root, tour, chunk, false)
  local add, del = 0, 0
  for _, it in ipairs(items) do
    if it.kind == 'add' then
      add = add + 1
    elseif it.kind == 'del' then
      del = del + 1
    end
  end
  return add, del
end

---------------------------------------------------------------- threads & queries

function M.comment_by_id(tour, id)
  for _, t in ipairs(tour and tour.threads or {}) do
    if t.id == id then
      return t
    end
  end
  return nil
end
M.thread_by_id = M.comment_by_id

--- Threads matching a file (and optional chunk line range), indexed by `end_line` (`by_line[e]`),
--- plus multi-line `ranges` (`{ c, s, e }`) and `unlined`.
function M.comments_for_file(tour, path, range)
  local by_line, ranges, unlined = {}, {}, {}
  local rs = range and range[1] or nil
  local re = range and (range[2] or range[1]) or nil
  for _, t in ipairs(tour and tour.threads or {}) do
    if t.file == path then
      local s, e = M.comment_range(t)
      if s and e then
        local overlaps = not rs or (e >= math.max(1, rs - 2) and s <= re + 2)
        if overlaps then
          by_line[e] = by_line[e] or {}
          by_line[e][#by_line[e] + 1] = t
          if e > s then
            ranges[#ranges + 1] = { c = t, s = s, e = e }
          end
        end
      elseif not rs then
        unlined[#unlined + 1] = t
      end
    end
  end
  return by_line, ranges, unlined
end

--- Threads covering `path:line` (exact line or range `[s, e]` containing `line`).
function M.comments_at_line(tour, path, line)
  local out = {}
  for _, t in ipairs(tour and tour.threads or {}) do
    if t.file == path then
      local s, e = M.comment_range(t)
      if s and e and line >= s and line <= e then
        out[#out + 1] = t
      end
    end
  end
  return out
end

--- Threads belonging to any file/range in `sec` (or explicitly tagged `t.section == sec.id`).
function M.section_comments(tour, sec)
  local seen, out = {}, {}
  local file_ranges = {}
  for _, entry in ipairs(M.section_chunks(sec)) do
    local ch = entry.chunk
    file_ranges[ch.file] = file_ranges[ch.file] or {}
    file_ranges[ch.file][#file_ranges[ch.file] + 1] = ch.lines
  end
  for _, t in ipairs(tour and tour.threads or {}) do
    local hit = false
    if t.section == sec.id then
      hit = true
    elseif t.file and file_ranges[t.file] then
      local s, e = M.comment_range(t)
      if not s then
        hit = true
      else
        for _, r in ipairs(file_ranges[t.file]) do
          if not r or (e >= math.max(1, r[1] - 2) and s <= (r[2] or r[1]) + 2) then
            hit = true
            break
          end
        end
      end
    end
    if hit and not seen[t.id] then
      seen[t.id] = true
      out[#out + 1] = t
    end
  end
  return out
end

--- Find which section index a thread belongs to (1-based, or nil).
function M.section_of_comment(tour, t)
  if not (tour and t) then
    return nil
  end
  if t.section then
    for si, sec in ipairs(tour.sections or {}) do
      if sec.id == t.section then
        return si
      end
    end
  end
  if t.file then
    local s, e = M.comment_range(t)
    for si, sec in ipairs(tour.sections or {}) do
      for _, entry in ipairs(M.section_chunks(sec)) do
        local ch = entry.chunk
        if ch.file == t.file then
          if not ch.lines or not s or (e >= math.max(1, ch.lines[1] - 2) and s <= (ch.lines[2] or ch.lines[1]) + 2) then
            return si
          end
        end
      end
    end
  end
  return nil
end

function M.open_count(list)
  local n = 0
  for _, t in ipairs(list or {}) do
    if (t.status or 'open') == 'open' then
      n = n + 1
    end
  end
  return n
end

function M.section_stats(root, tour, sec)
  local seen, files = {}, {}
  local add, del, chunks = 0, 0, 0
  for _, g in ipairs(sec.groups or {}) do
    for _, c in ipairs(g.chunks or {}) do
      chunks = chunks + 1
      if not seen[c.file] then
        seen[c.file] = true
        files[#files + 1] = c.file
      end
      local a, d = M.chunk_stats(root, tour, c)
      add, del = add + a, del + d
    end
  end
  local ts = M.section_comments(tour, sec)
  return {
    chunks = chunks,
    groups = #(sec.groups or {}),
    files = files,
    add = add,
    del = del,
    open_comments = M.open_count(ts),
    prose_only = chunks == 0,
  }
end

---------------------------------------------------------------- mutations

--- Create a new thread (line/range-anchored OR general when `anchor` is nil/has no file) and save.
---@param tour table
---@param anchor? { file?: string, lines?: integer[], line?: integer, from?: string, to?: string, section?: string, group?: string }
---@param text string
---@param opts? { title?: string, label?: string }
---@return table
function M.add_comment(tour, anchor, text, opts)
  opts = opts or {}
  anchor = anchor or {}
  tour.threads = tour.threads or {}
  local max_id = 0
  for _, t in ipairs(tour.threads) do
    max_id = math.max(max_id, tonumber(t.id) or 0)
  end
  local s, e
  if type(anchor.lines) == 'table' and anchor.lines[1] then
    s = tonumber(anchor.lines[1])
    e = tonumber(anchor.lines[2] or anchor.lines[1])
  elseif anchor.line then
    s = tonumber(anchor.line)
    e = s
  end
  if s and e and e < s then
    s, e = e, s
  end
  local t = {
    id = max_id + 1,
    status = 'open',
    label = opts.label or (anchor.file and 'note' or 'question'),
    title = opts.title,
    file = anchor.file,
    lines = s and { s, e } or nil,
    from = anchor.from,
    to = anchor.to or anchor.from,
    section = anchor.section,
    group = anchor.group,
    messages = {
      { author = 'you', text = text },
    },
  }
  tour.threads[#tour.threads + 1] = t
  M.save(tour)
  return t
end

--- Append a reply to an existing thread and save.
function M.reply_comment(tour, thread_id, text)
  for _, t in ipairs(tour.threads or {}) do
    if t.id == thread_id then
      t.messages = t.messages or {}
      t.messages[#t.messages + 1] = { author = 'you', text = text }
      if t.status == 'resolved' then
        t.status = 'open'
      end
      M.save(tour)
      return true
    end
  end
  return false
end

--- Edit an existing message inside a thread and save.
function M.edit_message(tour, thread_id, msg_idx, text)
  local t = M.comment_by_id(tour, thread_id)
  if not (t and t.messages and t.messages[msg_idx]) then
    return false
  end
  t.messages[msg_idx].text = text
  M.save(tour)
  return true
end

--- Delete a message inside a thread; if it was the last message, delete the whole thread.
function M.delete_message(tour, thread_id, msg_idx)
  for ti, t in ipairs(tour.threads or {}) do
    if t.id == thread_id and t.messages and t.messages[msg_idx] then
      local deleted = t.messages[msg_idx].text or ''
      table.remove(t.messages, msg_idx)
      local removed = false
      if #t.messages == 0 then
        table.remove(tour.threads, ti)
        removed = true
      end
      M.save(tour)
      return deleted, removed
    end
  end
  return nil, false
end

--- Set a thread's label directly and save.
function M.set_label(tour, thread_id, label)
  local t = M.comment_by_id(tour, thread_id)
  if not (t and label and label ~= '') then
    return nil
  end
  t.label = label
  M.save(tour)
  return t.label
end

--- Cycle a thread's label and save.
function M.cycle_label(tour, thread_id)
  local t = M.comment_by_id(tour, thread_id)
  if not t then
    return nil
  end
  local idx = vim.fn.index(M.LABELS, t.label or 'note') + 1
  return M.set_label(tour, thread_id, M.LABELS[(idx % #M.LABELS) + 1])
end

--- Toggle open/resolved (accepted) on a thread and save.
function M.toggle_resolve(tour, thread_id)
  for _, t in ipairs(tour.threads or {}) do
    if t.id == thread_id then
      t.status = (t.status == 'resolved') and 'open' or 'resolved'
      M.save(tour)
      return t.status
    end
  end
  return nil
end

--- Toggle open/closed on the review itself and save.
function M.toggle_review_status(tour)
  if not tour then
    return nil
  end
  tour.status = (tour.status == 'closed') and 'open' or 'closed'
  M.save(tour)
  return tour.status
end

---------------------------------------------------------------- shared prose, diagrams & inline rendering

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

-- Render text with inline `code` and **bold** spans highlighted (nested supported).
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
      r:add(s:sub(ca + 1, cb - 1), 'SeamPunct')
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
--- AND fenced code/diagram/diff blocks (``` preserving exact spacing & box-drawing).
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
    local r = row(row_meta)
    r:add(pad)
    if bar then
      r:add(bar.prefix, bar.hl)
    end
    return r
  end

  local in_fence = false
  local fence_lang = ''
  for _, src in ipairs(raw) do
    local fence = src:match '^%s*```(.*)$'
    if fence ~= nil then
      if not in_fence then
        in_fence = true
        fence_lang = vim.trim(fence):lower()
      else
        in_fence = false
        fence_lang = ''
      end
    elseif in_fence then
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
end

--- Render one inline AI explanation note (sits ABOVE the line it explains, normal background).
function M.note_rows(note, path, width, indent)
  local pad = indent or '      '
  local w = math.min(math.max(30, (width or 80) - #pad - 5), 82)
  local wrapped = M.wrap_text(note.text or '', w)
  local rows = {}
  local meta = { kind = 'annotation', at = { path = path, line = note.line or 1 } }
  for i, line in ipairs(wrapped) do
    local r = row(meta)
    r:add(pad)
    r:add(i == 1 and '┌─ ' or '│  ', 'SeamTitle')
    if line ~= '' then
      M.add_inline(r, line, 'SeamText')
    end
    rows[#rows + 1] = r
  end
  return rows
end

--- Effective fold display state for thread `t`: `'expanded' | 'compact' | 'gutter'`.
function M.comment_state(t, fold_opts)
  fold_opts = fold_opts or {}
  local ov = fold_opts.folded and fold_opts.folded[t.id]
  if ov == false then
    return 'expanded'
  elseif ov == true then
    return 'compact'
  end
  local lv = fold_opts.fold_level or 0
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

--- Move glyph + highlight for a thread (`●` your turn, `◐` waiting on agent, `✓` accepted).
function M.move_badge(t)
  local mv = M.whose_move(t)
  if mv == 'accepted' then
    return '✓ ', 'SeamSignAdd', 'accepted'
  elseif mv == 'waiting' then
    return '◐ ', 'SeamRange', 'waiting'
  end
  return '● ', 'SeamUnread', 'your turn'
end

--- Render one inline thread bubble (expanded or 1-line compact, sits BELOW its anchored line/range).
function M.comment_rows(t, width, indent, state)
  local pad = indent or '      '
  local open = (t.status or 'open') == 'open'
  local glyph, badge_hl = M.move_badge(t)
  local bar_hl = open and 'SeamRange' or 'SeamLabel'
  local lbl = t.label or 'note'
  local lbl_hl = M.LABEL_HL[lbl] or 'SeamRange'
  local s, e = M.comment_range(t)
  local at = t.file and { path = t.file, line = e or s or 1 } or nil
  local first_msg = t.messages and t.messages[1] and t.messages[1].text or ''
  local has_title = t.title and t.title ~= '' and t.title ~= first_msg
  local loc = M.comment_loc(t, false)
  local nmsg = #(t.messages or {})

  local hmeta = {
    kind = 'thread',
    thread_id = t.id,
    comment_id = t.id,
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
      h:add(' [' .. lbl .. ']', lbl_hl)
    end
    local preview = has_title and t.title or M.thread_title(t)
    local room = math.max(16, (width or 80) - h.w - 22)
    h:add(' ' .. draw.trunc(preview, room), open and 'SeamText' or 'SeamLabel')
    h:add(('  (%s · za)'):format(draw.plural(nmsg, 'msg')), 'SeamDim')
    return { h }
  end

  local rows = {}
  local h = row(hmeta)
  h:add(pad)
  h:add('╰─ ', bar_hl)
  h:add(glyph, badge_hl)
  h:add('#' .. tostring(t.id), 'SeamLabel')
  h:add(' [' .. lbl .. ']', lbl_hl)
  if has_title then
    h:add(' ' .. t.title, open and 'SeamBold' or 'SeamLabel')
    if s and e and e > s then
      h:add(('  L%d-%d'):format(s, e), 'SeamPath')
    end
  elseif t.file then
    h:add(' ' .. loc, 'SeamPath')
  end
  h:add(open and '   (J open · r reply · a accept)' or '   (accepted · J open · a reopen)', 'SeamDim')
  rows[#rows + 1] = h

  local w = math.min(math.max(28, (width or 80) - #pad - 9), 78)
  for mi, msg in ipairs(t.messages or {}) do
    local who = msg.author or 'you'
    -- In inline code bubbles, render concise wrapped prose (strip fence delimiters gracefully)
    local clean_lines = {}
    for _, ln in ipairs(vim.split(msg.text or '', '\n', { plain = true })) do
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
      comment_id = t.id,
      msg_idx = mi,
      author = who,
      msg_col = #pad + 3 + 2 + #who + 2,
      at = at,
    }
    for idx, line in ipairs(wrapped) do
      local r = row(mmeta)
      r:add(pad .. '   ')
      r:add('│ ', bar_hl)
      if idx == 1 then
        r:add(who .. ': ', who == 'you' and 'SeamTitle' or 'SeamRange')
      else
        r:add(string.rep(' ', #who + 2))
      end
      M.add_inline(r, line, open and 'SeamText' or 'SeamLabel')
      rows[#rows + 1] = r
    end
    if msg.chunks and #msg.chunks > 0 then
      local r = row(mmeta)
      r:add(pad .. '   '):add('│ ', bar_hl)
      r:add(('+%s attached (gc to view in Threads)'):format(draw.plural(#msg.chunks, 'chunk')), 'SeamPath')
      rows[#rows + 1] = r
    end
  end
  return rows
end
M.thread_rows = M.comment_rows

--- Splice inline AI notes (above lines, breathing line above), left-margin range brackets (`┏ ┃ ┗`),
--- gutter markers for gutter-folded threads, and expanded/compact threads (below end_line) into `out[start_idx..#out]`.
function M.splice_code_rows(out, start_idx, path, tour, opts)
  opts = opts or {}
  local width = opts.width or 80
  local indent = opts.indent or '      '
  local by_line, ranges = {}, {}
  if tour and not opts.skip_threads then
    by_line, ranges = M.comments_for_file(tour, path, opts.range)
  elseif opts.highlight_range then
    ranges = { { c = { status = 'open' }, s = opts.highlight_range[1], e = opts.highlight_range[2] } }
  end

  local note_by_line = {}
  if opts.show_notes and opts.notes then
    for _, n in ipairs(opts.notes) do
      if n.line and n.text and n.text ~= '' then
        note_by_line[n.line] = note_by_line[n.line] or {}
        note_by_line[n.line][#note_by_line[n.line] + 1] = n
      end
    end
  end

  if not next(by_line) and not next(note_by_line) and #ranges == 0 then
    return
  end

  local range_glyph = {}
  for _, rg in ipairs(ranges) do
    local hl = (rg.c.status or 'open') == 'open' and 'SeamRangeMark' or 'SeamLabel'
    for l = rg.s, rg.e do
      local g = rg.s == rg.e and '▎' or (l == rg.s and '┏' or (l == rg.e and '┗' or '┃'))
      if not range_glyph[l] or hl == 'SeamRangeMark' then
        range_glyph[l] = { g, hl }
      end
    end
  end

  local spliced = {}
  local placed_note, placed_comment = {}, {}
  local first_code_idx = nil

  local function push_blank()
    if #spliced > 0 and spliced[#spliced].w > 0 then
      spliced[#spliced + 1] = row()
    end
  end

  for i = start_idx, #out do
    local r = out[i]
    local m = r.meta or {}
    local lnum = m.kind == 'code' and m.lnum or nil

    if lnum and note_by_line[lnum] then
      if opts.notes_folded then
        r.virt = r.virt or {}
        r.virt[#r.virt + 1] = { 0, '  ┌─ note (zn)', 'SeamDim', 'eol', 160 }
        placed_note[lnum] = true
      else
        push_blank()
        for _, n in ipairs(note_by_line[lnum]) do
          for _, nr in ipairs(M.note_rows(n, path, width, indent)) do
            spliced[#spliced + 1] = nr
          end
        end
        placed_note[lnum] = true
      end
    end

    if lnum and range_glyph[lnum] then
      r.virt = r.virt or {}
      r.virt[#r.virt + 1] = { 0, range_glyph[lnum][1], range_glyph[lnum][2], 'overlay', 210 }
    end

    if lnum and not first_code_idx then
      first_code_idx = #spliced + 1
    end
    spliced[#spliced + 1] = r

    if lnum and by_line[lnum] then
      local drawn_any = false
      local gutter_ids = {}
      local gutter_open = false
      for _, c in ipairs(by_line[lnum]) do
        local st_mode = M.comment_state(c, opts)
        if st_mode == 'gutter' then
          gutter_ids[#gutter_ids + 1] = '#' .. tostring(c.id)
          if (c.status or 'open') == 'open' then
            gutter_open = true
          end
        else
          for _, cr in ipairs(M.comment_rows(c, width, indent, st_mode)) do
            spliced[#spliced + 1] = cr
          end
          drawn_any = true
        end
      end
      if #gutter_ids > 0 then
        r.virt = r.virt or {}
        local g_hl = gutter_open and 'SeamUnread' or 'SeamSignAdd'
        if not range_glyph[lnum] then
          r.virt[#r.virt + 1] = { 0, gutter_open and '●' or '✓', g_hl, 'overlay', 215 }
        end
        r.virt[#r.virt + 1] = { 0, '  ' .. (gutter_open and '● ' or '✓ ') .. table.concat(gutter_ids, ', ') .. ' (za)', g_hl, 'eol', 170 }
      end
      if drawn_any and i < #out then
        spliced[#spliced + 1] = row()
      end
      placed_comment[lnum] = true
    end
  end

  if opts.show_notes and not opts.notes_folded and opts.notes then
    local leftover = {}
    for _, n in ipairs(opts.notes) do
      if n.line and not placed_note[n.line] and n.text and n.text ~= '' then
        for _, nr in ipairs(M.note_rows(n, path, width, indent)) do
          leftover[#leftover + 1] = nr
        end
      end
    end
    if #leftover > 0 then
      local at = first_code_idx or 1
      for i = #leftover, 1, -1 do
        table.insert(spliced, at, leftover[i])
      end
    end
  end

  local lines = vim.tbl_keys(by_line)
  table.sort(lines)
  for _, l in ipairs(lines) do
    if not placed_comment[l] then
      local added = false
      for _, c in ipairs(by_line[l]) do
        local st_mode = M.comment_state(c, opts)
        if st_mode ~= 'gutter' then
          if not added then
            push_blank()
            added = true
          end
          for _, cr in ipairs(M.comment_rows(c, width, indent, st_mode)) do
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
