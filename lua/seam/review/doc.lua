-- A review: the JSON file an agent writes under `.reviews/` (its sections of groups, a group its
-- files or its chunks, its threads), read into a table and kept in step with the file. Loading,
-- saving, listing, every edit and every question asked of one. Nothing here draws: see
-- seam.review.draw.
--
-- A group's members are its `chunks`, whichever way the file wrote them: a chunk is lines of a
-- file with a label, a summary and notes; a file a group lists under `files` is read as a chunk
-- of that path alone, `{ file = path }`, with no `lines`: the whole file's diff. So a chunk may
-- have no `lines`, and everything that asks for them says what it does without.
--
-- A group may tell how something happens instead: its `steps`, in the order they run. A step is
-- read as a chunk too, `{ file, lines, label, summary, notes, step = … }`, its lines looked up
-- from the declaration it names (`at`) each time the review is read, so an edit above them moves
-- nothing. A section may have `data`: the shapes the steps change, each filled in at a few moments.
--
-- What a review is of is a range, its `diff`: from a commit to the working tree, or with `to` to
-- another commit. A section may have one of its own, so that one review reads a branch commit by
-- commit. The code, the lines and the notes of a section are then those of the commit its range ends
-- at, read by the key of that version (seam.version), whatever is checked out.
local changes = require 'seam.changes'
local code = require 'seam.code'
local diff = require 'seam.diff'
local version = require 'seam.version'
local where = require 'seam.review.where'
local M = {}

local diff_cache = {}
local unread_cache = {}
local stat_cache = {}

M.LABELS = { 'bug', 'flaw', 'decision', 'question', 'explanation', 'suggestion', 'note' }
M.LABEL_META = {
  { name = 'bug', key = 'b', desc = 'broken behavior' },
  { name = 'flaw', key = 'f', desc = 'design or logic gap' },
  { name = 'decision', key = 'd', desc = 'needs a choice' },
  { name = 'question', key = 'q', desc = 'clarification' },
  { name = 'explanation', key = 'e', desc = 'walkthrough / deep dive' },
  { name = 'suggestion', key = 's', desc = 'optional improvement' },
  { name = 'note', key = 'n', desc = 'general remark' },
}

function M.reset_cache()
  version.reset()
  diff_cache = {}
  unread_cache = {}
  stat_cache = {}
end

--- A path's last part.
---@param p string|nil
---@return string
function M.basename(p)
  return p and (p:match '[^/]+$' or p) or ''
end

--- Base git ref of a review (`diff.from`, legacy `base`, or `'HEAD'`).
---@param doc table
---@return string
function M.base_ref(doc)
  if doc and type(doc.diff) == 'table' and doc.diff.from and doc.diff.from ~= '' then
    return doc.diff.from
  end
  if doc and doc.base and doc.base ~= '' then
    return doc.base
  end
  return 'HEAD'
end

---@class seam.ReviewRange what a section of a review, or all of it, is of
---@field from string
---@field to string|nil a commit; nil is the working tree
---@field own string|nil the section's id, when the range is its own

-- by a section and all it has: its chunks, its shapes, its threads and what their messages bring.
-- What is in none has the review's
local ranges = setmetatable({}, { __mode = 'k' })

local function ref(x)
  return type(x) == 'string' and x ~= '' and x or nil
end

--- The range of a section, or of a chunk, a shape or a thread of one; the review's, with none.
---@param doc table|nil
---@param of? table
---@return seam.ReviewRange
function M.range(doc, of)
  if of and ranges[of] then
    return ranges[of]
  end
  return { from = M.base_ref(doc), to = doc and type(doc.diff) == 'table' and ref(doc.diff.to) or nil }
end

-- each section's range given to what it has, and what git is asked of the commits at their ends
-- asked together
local function add_ranges(doc, root)
  local specs, by = {}, {}
  local whole = M.range(doc)
  local function give(x, r, path)
    ranges[x] = r
    if path then
      specs[#specs + 1] = { r.from, path }
      if r.to then
        specs[#specs + 1] = { r.to, path }
      end
    end
  end
  for _, sec in ipairs(doc.sections) do
    local own = type(sec.diff) == 'table' and sec.diff or nil
    local r = own and { from = ref(own.from) or whole.from, to = ref(own.to) or whole.to, own = sec.id } or whole
    by[sec.id] = r
    give(sec, r)
    for _, d in ipairs(type(sec.data) == 'table' and sec.data or {}) do
      if type(d) == 'table' then
        give(d, r, type(d.file) == 'string' and d.file or nil)
      end
    end
    for _, grp in ipairs(sec.groups) do
      for _, chunk in ipairs(grp.chunks) do
        give(chunk, r, chunk.file)
      end
    end
  end
  for _, t in ipairs(doc.threads) do
    local r = t.section and by[t.section] or whole
    give(t, r, t.file)
    for _, msg in ipairs(t.messages) do
      for _, chunk in ipairs(type(msg.chunks) == 'table' and msg.chunks or {}) do
        give(chunk, r, chunk.file)
      end
    end
  end
  if root then
    version.together(root, specs)
  end
end

local function normalize_chunk(chunk)
  chunk.notes = chunk.notes or chunk.annotations or {}
  chunk.annotations = nil
  chunk.summary = chunk.summary or chunk.note
  chunk.note = nil
  return chunk
end

--- Is the chunk a whole file, with no lines of its own: a file a group lists, or a chunk
--- written without `lines`?
---@param chunk table|nil
---@return boolean
function M.whole(chunk)
  return chunk ~= nil and chunk.lines == nil
end

-- a group's `files` as members after its chunks: a chunk of the path alone for each file no
-- chunk of the group names. A step in the file is one part of it told, so the file is a member
-- all the same: its whole diff. `_file` marks the ones made here, which the file does not hold
local function add_files(grp)
  if type(grp.files) ~= 'table' then
    return
  end
  local named = {}
  for _, chunk in ipairs(grp.chunks) do
    if chunk.file and not chunk.step then
      named[chunk.file] = true
    end
  end
  for _, path in ipairs(grp.files) do
    if type(path) == 'string' and path ~= '' and not named[path] then
      named[path] = true
      grp.chunks[#grp.chunks + 1] = { file = path, notes = {}, _file = true }
    end
  end
end

---@class seam.Step one place the code runs through, of a group's `steps`
---@field title string what happens here, in a few words
---@field file string
---@field at? string the declaration it is, `sendMessage` or `outer.inner`; else `lines`
---@field from? string text of the first line of the part of `at` it is, where that is too long to read whole
---@field to? string text of that part's last line
---@field lines? integer[]
---@field runs? string where it runs, said once over the steps that run there
---@field body? string
---@field changes? { data: string, to: string|string[] }[] the moment each shape of `data` is in after it, a list where it is one or another; the same shape twice where it goes through both
---@field names? table<string, string> what a name in its code stands for, shown where it is first used
---@field notes? { on: string, to?: string, text: string }[] said of the first line holding `on`

---@class seam.Data a shape the steps of a section change
---@field id string
---@field name string as the code says it, `chat.reply`
---@field what? string what it is for, in one line
---@field file? string where its type is declared
---@field at? string
---@field moments? { name: string, value?: string, note?: string }[] the shape filled in, in the order it changes

local function root_of(doc)
  local dir = doc._path and vim.fs.dirname(doc._path)
  return dir and vim.fs.dirname(dir) or nil
end

-- the key code reads `path` by at the end of the range `r`; nil where it is not there
local function key_at(root, r, path)
  if not r.to then
    return path
  end
  local v = version.get(root, r.to, path)
  return v and not v.why and version.key(path, v.blob, v.lines) or nil
end

--- The key code reads the file of a chunk, a shape or a thread by (seam.version): the path itself
--- while its range ends at the working tree, or reads the same there. Nil where it is not there.
---@param doc table|nil
---@param of table
---@return string|nil
function M.key(doc, of)
  local root = doc and root_of(doc)
  if not (root and of.file) then
    return of.file
  end
  return key_at(root, M.range(doc, of), of.file)
end

--- `chunk` made here of lines of the thread or shape `of`: of the range that is of, or, where a
--- thread is on the file on disk alone, of the range to there.
---@param doc table
---@param chunk table
---@param of table
---@return table chunk
function M.within(doc, chunk, of)
  local r = M.range(doc, of)
  ranges[chunk] = M.adrift(of) == false and M.key_of(of) == chunk.file and { from = r.from, own = r.own } or r
  return chunk
end

--- The first line of a chunk in the version its range ends at: of its lines, else the first changed.
---@param root string
---@param doc table|nil
---@param chunk table
---@return integer
function M.first_line(root, doc, chunk)
  return chunk.lines and chunk.lines[1] or M.first_change(root, doc, chunk) or 1
end

--- Where a chunk's lines are in the file on disk, for what goes to it, its first line as
--- `first_line` has it. Of lines not there any more, where they would be.
---@param root string
---@param doc table|nil
---@param chunk table
---@return integer line, integer|nil end_line nil for a chunk with no lines
function M.lines_now(root, doc, chunk)
  local key = M.key(doc, chunk)
  local function now(l)
    return (select(2, version.now(chunk.file, key, l)))
  end
  return now(M.first_line(root, doc, chunk)), chunk.lines and chunk.lines[2] and now(chunk.lines[2]) or nil
end

--- A chunk's place on disk, for its row's `at`; false for one with no file.
---@param root string
---@param doc table|nil
---@param chunk table
---@return { path: string, line: integer }|false
function M.at(root, doc, chunk)
  return chunk.file and { path = chunk.file, line = (M.lines_now(root, doc, chunk)) } or false
end

-- where a step's code and what is said of it are in the files as they are now. `missing` lists
-- what is no longer there, as the review wrote it
local function anchor_step(root, chunk)
  local step = chunk.step
  local key = ranges[chunk] and key_at(root, ranges[chunk], step.file) or nil
  local F = key and where.at(root, step.file, key)
  chunk.missing = nil
  local function lost(what)
    chunk.missing = chunk.missing or {}
    table.insert(chunk.missing, what)
  end
  local s, e
  if step.at then
    local found = where.find(F, step.at)
    if found then
      s, e = found.s, found.e
    else
      lost(step.at)
    end
  elseif type(step.lines) == 'table' then
    s = tonumber(step.lines[1])
    e = tonumber(step.lines[2] or step.lines[1])
  end
  if s and type(step.from) == 'string' then
    local first = where.line(F, step.from, s, e)
    local last = first and (type(step.to) ~= 'string' and first or where.line(F, step.to, first, e))
    if last then
      s, e = first, last
    else
      -- the whole of it, rather than nothing
      lost(first and step.to or step.from)
    end
  end
  chunk.lines = s and { s, e } or nil
  chunk.notes = {}
  if not s then
    return
  end
  for _, n in ipairs(type(step.notes) == 'table' and step.notes or {}) do
    local l = type(n.on) == 'string' and where.line(F, n.on, s, e) or nil
    if l and type(n.text) == 'string' then
      local z = type(n.to) == 'string' and where.line(F, n.to, l, e) or l
      table.insert(chunk.notes, { line = l, lines = { l, z }, text = n.text })
    else
      lost(tostring(n.on))
    end
  end
  for name, text in pairs(type(step.names) == 'table' and step.names or {}) do
    local l = where.name(F, name, s, e)
    if l then
      table.insert(chunk.notes, { line = l, text = text, name = name })
    else
      lost(name)
    end
  end
  table.sort(chunk.notes, function(a, b)
    if a.line ~= b.line then
      return a.line < b.line
    end
    return (a.name or '') < (b.name or '')
  end)
end

-- a group's `steps` as its members, before its chunks and files. `step` marks the ones made here,
-- which the file does not hold
local function add_steps(grp)
  local out = {}
  for _, step in ipairs(type(grp.steps) == 'table' and grp.steps or {}) do
    if type(step.file) == 'string' and step.file ~= '' then
      out[#out + 1] = { file = step.file, label = step.title or step.at, summary = step.body, notes = {}, step = step }
    end
  end
  grp.chunks = vim.list_extend(out, grp.chunks)
end

---@class seam.ThreadPlaces where a thread's lines are, looked up by what the first and the last of them
--- read, in each version of its file asked for
---@field root string
---@field key string|nil the version it is of: the one its range ends at
---@field at table<string, integer[]|false> by version; false where the code it was on is not there

local places = setmetatable({}, { __mode = 'k' }) ---@type table<table, seam.ThreadPlaces>

local function place_in(t, key)
  local P = places[t]
  if P.at[key] == nil then
    local s = tonumber(t.lines[1])
    local e = tonumber(t.lines[2]) or s
    local from, to = t.from, t.to or t.from
    if type(from) ~= 'string' or type(to) ~= 'string' or vim.trim(from) == '' then
      -- no words to look for: where it was written
      P.at[key] = { s, e }
    else
      local ns, ne = where.follow(where.at(P.root, t.file, key), s, e, from, to)
      P.at[key] = ns and { ns, ne } or false
    end
  end
  return P.at[key]
end

-- a thread's lines looked up in the version it is of. One started on the code on disk, of lines the
-- version its range ends at has not, is of the file on disk
local function follow_thread(root, t)
  places[t] = nil
  if not (t.file and type(t.lines) == 'table' and tonumber(t.lines[1])) then
    return
  end
  local key = ranges[t] and key_at(root, ranges[t], t.file) or nil
  places[t] = { root = root, key = key, at = {} }
  if key ~= t.file and not (key and place_in(t, key)) and place_in(t, t.file) then
    places[t].key = t.file
  elseif key then
    place_in(t, key)
  end
end

--- The key of the version of its file a thread is of; nil where it is not there, or on no line.
---@param t table
---@return string|nil
function M.key_of(t)
  return places[t] and places[t].key
end

--- Is the code a thread was started on gone, or changed past knowing? Its lines are then where it was.
---@param t table
---@return boolean
function M.adrift(t)
  local P = places[t]
  return P ~= nil and P.key ~= nil and P.at[P.key] == false
end

--- The lines of every step and of every thread looked up in the files as they are now. `_anchored`
--- counts the times, so a pane drawn before the last of them is known to be old.
---@param doc table
function M.anchor(doc)
  local root = root_of(doc)
  if not root then
    return
  end
  doc._anchored = (doc._anchored or 0) + 1
  for _, sec in ipairs(doc.sections or {}) do
    local n = 0
    for _, grp in ipairs(sec.groups or {}) do
      for _, chunk in ipairs(grp.chunks or {}) do
        if chunk.step then
          n = n + 1
          chunk.n = n
          anchor_step(root, chunk)
        end
      end
    end
  end
  for _, t in ipairs(doc.threads or {}) do
    follow_thread(root, t)
  end
end

--- Did a file the review's steps, shapes or threads are in change on disk since they were looked up?
---@param doc table
---@return boolean
function M.moved(doc)
  local root = root_of(doc)
  for _, t in ipairs(root and doc.threads or {}) do
    if t.file and where.changed(root, t.file) then
      return true
    end
  end
  for _, sec in ipairs(root and doc.sections or {}) do
    for _, d in ipairs(type(sec.data) == 'table' and sec.data or {}) do
      if type(d.file) == 'string' and where.changed(root, d.file) then
        return true
      end
    end
    for _, grp in ipairs(sec.groups or {}) do
      for _, chunk in ipairs(grp.chunks or {}) do
        if chunk.step and where.changed(root, chunk.file) then
          return true
        end
      end
    end
  end
  return false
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

--- A thread's first and last line in the version of its file it is of; with `key` in that one, where
--- `t.file` is the file on disk. None for a thread on no line, nor where that version has not its code.
---@param t table|nil
---@param key? string
---@return integer|nil, integer|nil
function M.thread_range(t, key)
  local s = t and type(t.lines) == 'table' and tonumber(t.lines[1])
  if not s then
    return nil, nil
  end
  local e = tonumber(t.lines[2]) or s
  local P = places[t]
  key = key or P and P.key
  local at = P and key and place_in(t, key)
  if at then
    s, e = at[1], at[2]
  elseif P and at == false and key ~= P.key then
    return nil, nil
  end
  return math.min(s, e), math.max(s, e)
end

--- Format `file:s` or `file:s-e` (or `'general'` when unanchored).
---@param t table
---@param full_path? boolean
---@return string
function M.thread_loc(t, full_path)
  if not (t and t.file) then
    return 'general'
  end
  local name = full_path and t.file or M.basename(t.file)
  local s, e = M.thread_range(t)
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
  return M.thread_loc(t, false)
end

-- what the file was when seam last read or wrote it: different now, someone else wrote it
local function stamp(path)
  local s = vim.uv.fs_stat(path)
  return s and ('%d.%d:%d'):format(s.mtime.sec, s.mtime.nsec, s.size) or nil
end

local function normalize(data)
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
      add_steps(grp)
      add_files(grp)
    end
  end
  for i, t in ipairs(data.threads) do
    normalize_thread(t, i)
  end
  add_ranges(data, root_of(data))
  M.anchor(data)
end

--- Load a review JSON file (supports clean `.reviews/*.json` schema and legacy `.batches.json`).
---@param path string
---@return table|nil, string|nil
function M.load(path)
  local ok, raw = pcall(vim.fn.readfile, path)
  if not ok or not raw then
    return nil, 'could not read ' .. path
  end
  -- a `null` an agent wrote is a field left out
  local dok, data = pcall(vim.json.decode, table.concat(raw, '\n'), { luanil = { object = true } })
  if not dok or type(data) ~= 'table' then
    return nil, 'invalid JSON in ' .. path
  end
  data._path = path
  -- every screen counts the reviews there are: one not shaped as a review is not to stop them
  local fine, why = pcall(normalize, data)
  if not fine then
    return nil, ('not shaped as a review: %s (%s)'):format(path, why)
  end
  data._stamp = stamp(path)
  return data, nil
end

--- The file read again into `doc` when it changed on disk since seam read or wrote it (an
--- agent answering a thread), so what seam writes next goes on top of it, never over it.
--- The table stays the one every screen holds.
---@param doc table|nil
---@return boolean changed
function M.sync(doc)
  if not (doc and doc._path) or stamp(doc._path) == doc._stamp then
    return false
  end
  local fresh = M.load(doc._path)
  if not fresh then
    return false
  end
  local rev = (doc._rev or 0) + 1
  for k in pairs(doc) do
    doc[k] = nil
  end
  for k, v in pairs(fresh) do
    doc[k] = v
  end
  doc._rev = rev
  M.reset_cache()
  return true
end

---------------------------------------------------------------- the data and the steps

--- A section's shapes, those with an id or a name.
---@param sec table|nil
---@return seam.Data[]
function M.data(sec)
  local out = {}
  for _, d in ipairs(sec and type(sec.data) == 'table' and sec.data or {}) do
    if type(d) == 'table' and (d.id or d.name) then
      out[#out + 1] = d
    end
  end
  return out
end

--- The shape of a section `id` names, by its id or its name.
---@param sec table|nil
---@param id string
---@return seam.Data|nil
function M.data_of(sec, id)
  for _, d in ipairs(M.data(sec)) do
    if d.id == id or d.name == id then
      return d
    end
  end
end

--- The moment of a shape that `name` names, and its place among them.
---@param data seam.Data|nil
---@param name string
---@return table|nil, integer|nil
function M.moment(data, name)
  for i, m in ipairs(data and data.moments or {}) do
    if m.name == name then
      return m, i
    end
  end
end

--- Where a shape's type is declared: `path` and `line` on disk, for what goes to it, and its lines
--- in the version its section is of, read by `key`.
---@param doc table
---@param data seam.Data
---@return { path: string, line: integer, end_line: integer, lines: integer[], key: string }|nil
function M.data_place(doc, data)
  local root = root_of(doc)
  local key = root and type(data.file) == 'string' and data.at and M.key(doc, data)
  local w = key and where.find(where.at(root, data.file, key), data.at)
  if not w then
    return nil
  end
  local _, line = version.now(data.file, key, w.s)
  local _, last = version.now(data.file, key, w.e)
  return { path = data.file, line = line, end_line = last, lines = { w.s, w.e }, key = key }
end

---@class seam.Change what a step does to one shape
---@field data seam.Data
---@field to string[] what it goes through, `idle or failed` where it ends in one or the other
---@field moments table[] every moment named there

---@class seam.StepAt a step where the review has it
---@field chunk table
---@field group table
---@field ci integer
---@field key string its row's key on the lists

--- A section's steps in the order they run, those of one group when it is given.
---@param sec table|nil
---@param only? table a group
---@return seam.StepAt[]
function M.steps(sec, only)
  local out = {}
  for _, grp in ipairs(sec and sec.groups or {}) do
    if not only or grp == only then
      for ci, chunk in ipairs(grp.chunks or {}) do
        if chunk.step then
          out[#out + 1] = { chunk = chunk, group = grp, ci = ci, key = ('chunk:%s:%d:%s'):format(grp.id, ci, chunk.file) }
        end
      end
    end
  end
  return out
end

--- What a step changes: each shape and the moment it is in after it, those the section has.
---@param sec table|nil
---@param chunk table
---@return seam.Change[]
function M.step_changes(sec, chunk)
  local out, of = {}, {}
  for _, c in ipairs(chunk.step and type(chunk.step.changes) == 'table' and chunk.step.changes or {}) do
    local d = type(c.data) == 'string' and M.data_of(sec, c.data)
    if d then
      local names = type(c.to) == 'table' and c.to or { tostring(c.to or '') }
      if not of[d] then
        of[d] = { data = d, to = {}, moments = {} }
        out[#out + 1] = of[d]
      end
      table.insert(of[d].to, table.concat(names, ' or '))
      for _, name in ipairs(names) do
        table.insert(of[d].moments, (M.moment(d, name)))
      end
    end
  end
  return out
end

--- Does the section explain how something happens, with data or steps?
---@param sec table|nil
---@return boolean
function M.is_told(sec)
  return #M.data(sec) > 0 or #M.steps(sec) > 0
end

--- Everything in the review the code does not bear out, a line each, for whoever writes it.
---@param doc table
---@return string[]
function M.problems(doc)
  local out = {}
  local function say(...)
    out[#out + 1] = string.format(...)
  end
  local root = root_of(doc)
  local function near(of, name)
    local key = root and type(of.file) == 'string' and type(name) == 'string' and M.key(doc, of)
    local found = key and where.near(where.at(root, of.file, key), name)
    return found and (' (there is %s)'):format(found) or ''
  end
  for si, sec in ipairs(doc.sections or {}) do
    local at = 'section ' .. si
    for _, d in ipairs(M.data(sec)) do
      if (d.file or d.at) and not M.data_place(doc, d) then
        say('%s, data %s: no declaration %s in %s%s', at, d.name or d.id, tostring(d.at), tostring(d.file), near(d, d.at))
      end
      if #(d.moments or {}) == 0 then
        say('%s, data %s: no moments, so nothing shows it filled in', at, d.name or d.id)
      end
    end
    for _, s in ipairs(M.steps(sec)) do
      for _, lost in ipairs(s.chunk.missing or {}) do
        local step = s.chunk.step
        say('%s, step %d: not in %s: %s%s', at, s.chunk.n, step.file, lost, lost == step.at and near(s.chunk, step.at) or '')
      end
      for _, c in ipairs(s.chunk.step.changes or {}) do
        local d = type(c.data) == 'string' and M.data_of(sec, c.data)
        if not d then
          say('%s, step %d: changes %s, which the section has no data for (each section has its own)', at, s.chunk.n, tostring(c.data))
        else
          for _, name in ipairs(type(c.to) == 'table' and c.to or { c.to }) do
            if not M.moment(d, name) then
              say('%s, step %d: %s has no moment %s', at, s.chunk.n, d.name or d.id, tostring(name))
            end
          end
        end
      end
    end
  end
  return out
end

--- Save a review JSON back to disk in the clean normalized schema.
---@param doc table
---@return boolean
function M.save(doc)
  if not (doc and doc._path) then
    return false
  end
  local copy = {}
  for k, v in pairs(doc) do
    if k:sub(1, 1) ~= '_' then
      copy[k] = v
    end
  end
  -- a group's files and steps stay as they were written: the chunks read from them are not
  copy.sections = vim.tbl_map(function(sec)
    local s = vim.tbl_extend('force', {}, sec)
    s.groups = vim.tbl_map(function(grp)
      local g = vim.tbl_extend('force', {}, grp)
      g.chunks = vim.tbl_filter(function(chunk)
        return not chunk._file and not chunk.step
      end, grp.chunks or {})
      return g
    end, sec.groups or {})
    return s
  end, doc.sections or {})
  -- someone else wrote it and seam could not read that (M.sync): theirs is not written over
  if stamp(doc._path) and stamp(doc._path) ~= doc._stamp then
    local aside = doc._path .. '.unread'
    if vim.uv.fs_rename(doc._path, aside) then
      vim.notify(
        ('seam: what was written to %s is not JSON seam can read, it is kept in %s'):format(M.basename(doc._path), M.basename(aside)),
        vim.log.levels.WARN
      )
    end
  end
  local encoded = vim.json.encode(copy)
  local ok = pcall(vim.fn.writefile, { encoded }, doc._path)
  doc._stamp = stamp(doc._path)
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
        local doc = M.load(norm)
        if doc then
          local stat = vim.uv.fs_stat(norm)
          local mtime = stat and stat.mtime and stat.mtime.sec or 0
          local mc = M.move_counts(doc.threads)
          entries[#entries + 1] = {
            path = norm,
            title = doc.title or M.basename(norm),
            status = doc.status or 'open',
            counts = mc,
            sections = #(doc.sections or {}),
            mtime = mtime,
            doc = doc,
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

--- Create a new empty (threads-only) review JSON under `<root>/.reviews/<slug>.json` and load it.
---@param root string
---@param title string
---@param base? string
---@return table|nil, string|nil
function M.create(root, title, base)
  title = vim.trim(title or '')
  if title == '' then
    title = 'Review notes'
  end
  local dir = root .. '/.reviews'
  vim.fn.mkdir(dir, 'p')
  local slug = title:lower():gsub('[^a-z0-9]+', '-'):gsub('^%-+', ''):gsub('%-+$', '')
  if slug == '' then
    slug = 'review'
  end
  local path = dir .. '/' .. slug .. '.json'
  local idx = 2
  while vim.uv.fs_stat(path) do
    path = dir .. '/' .. slug .. '-' .. idx .. '.json'
    idx = idx + 1
  end
  local data = {
    title = title,
    status = 'open',
    diff = { from = base or 'HEAD' },
    sections = {},
    threads = {},
  }
  local ok = pcall(vim.fn.writefile, { vim.json.encode(data) }, path)
  if not ok then
    return nil, 'could not write ' .. path
  end
  return M.load(path)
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
  return #M.section_chunks(sec) == 0 and #M.data(sec) == 0
end

function M.is_prose_group(grp)
  return #(grp and grp.chunks or {}) == 0
end

--- Some chunks counted as what they are: `2 chunks · 3 files`, the chunks those with lines, the
--- files every file they touch once a whole file is among them.
---@param chunks table[]
---@return string
function M.members_text(chunks)
  local lined, whole, files, seen = 0, 0, 0, {}
  for _, c in ipairs(chunks or {}) do
    if c.lines then
      lined = lined + 1
    else
      whole = whole + 1
    end
    if c.file and not seen[c.file] then
      seen[c.file] = true
      files = files + 1
    end
  end
  local parts = {}
  if lined > 0 then
    parts[#parts + 1] = ('%d chunk%s'):format(lined, lined == 1 and '' or 's')
  end
  -- with a whole file among them, the files they touch, as a section's head counts them
  if whole > 0 or lined == 0 then
    parts[#parts + 1] = ('%d file%s'):format(files, files == 1 and '' or 's')
  end
  return table.concat(parts, ' · ')
end

-- `path` at the start of the range `r`: its lines, none where it was not there, and their key
local function before(root, r, path)
  local v = version.get(root, r.from, path)
  if not v or v.why then
    return {}, nil
  end
  local key = 'git:' .. v.blob .. ':' .. path
  if not code.has(key) then
    code.virtual(key, path, v.lines)
  end
  return v.lines, key
end

-- why the file on disk has no lines to read; true when there is none
local function disk_why(root, path)
  local stt = vim.uv.fs_stat(root .. '/' .. path)
  if not stt then
    return true
  elseif stt.type == 'directory' then
    return 'a folder'
  end
  local fd = io.open(root .. '/' .. path, 'rb')
  local head = fd and fd:read(8000) or ''
  if fd then
    fd:close()
  end
  return head:find('\0', 1, true) and 'binary' or false
end

local function cache_key(root, r, path)
  return table.concat({ root, r.from, r.to or '', path }, '|')
end

-- Why `path` has no lines to diff, or false: `deleted` by the range, `not found` at either end
-- of it, `a folder`, `binary`. A review's `files` are written by an agent, so any path can be there.
local function unread(root, r, path)
  local ck = cache_key(root, r, path)
  local hit = unread_cache[ck]
  if hit ~= nil then
    return hit
  end
  if r.to then
    local v = version.get(root, r.to, path)
    hit = not v or v.why or false
  else
    hit = disk_why(root, path)
  end
  if hit == true then
    hit = #(before(root, r, path)) > 0 and 'deleted' or 'not found'
  end
  unread_cache[ck] = hit
  return hit
end

--- Why the file of a chunk has no code to show at the end of its range, or nil: `deleted`,
--- `not found`, `a folder`, `binary`.
---@param root string
---@param doc table|nil
---@param chunk table
---@return string|nil
function M.unread(root, doc, chunk)
  return unread(root, M.range(doc, chunk), chunk.file) or nil
end

--- Why the file of a chunk cannot be opened, as `unread` says it, or nil: of the file on disk, which
--- is what opens, whatever commit its range ends at. One that commit has and the disk has not is
--- `not on disk`.
---@param root string
---@param doc table|nil
---@param chunk table
---@return string|nil
function M.unopened(root, doc, chunk)
  local r = M.range(doc, chunk)
  local why = unread(root, { from = r.from }, chunk.file)
  if why and r.to and not vim.uv.fs_stat(root .. '/' .. chunk.file) and version.get(root, r.to, chunk.file) then
    return 'not on disk'
  end
  return why or nil
end

--- Full unfolded diff items for the file of `chunk` over its range (cached), and the keys of the
--- file at either end.
---@param root string
---@param doc table|nil
---@param chunk table
---@return seam.DiffItem[], string|nil, string|nil
function M.file_items(root, doc, chunk)
  local r, path = M.range(doc, chunk), chunk.file
  local ck = cache_key(root, r, path)
  local hit = diff_cache[ck]
  if hit then
    return hit.items, hit.ka, hit.kb
  end
  local why = unread(root, r, path)
  if why and why ~= 'deleted' then
    diff_cache[ck] = { items = {} }
    return {}, nil, nil
  end
  local A, ka = before(root, r, path)
  local kb = key_at(root, r, path)
  local B = changes.lines(kb)
  hit = { items = diff.items(A, B, { fold = false }), ka = ka, kb = #B > 0 and kb or nil }
  diff_cache[ck] = hit
  return hit.items, hit.ka, hit.kb
end

-- A whole file over the range `r`: the lines added and removed, counted as
-- the tree counts a file's (seam.changes), so a file's row says the same on both; and the first
-- line of it that changed. Cheap beside the laid-out diff, which a list of files does not need.
local function file_stat(root, r, path)
  local ck = cache_key(root, r, path)
  local hit = stat_cache[ck]
  if hit then
    return hit
  end
  local why = unread(root, r, path)
  if why and why ~= 'deleted' then
    stat_cache[ck] = { add = 0, del = 0 }
    return stat_cache[ck]
  end
  local B = changes.lines(key_at(root, r, path))
  local a, b = table.concat((before(root, r, path)), '\n'), table.concat(B, '\n')
  hit = { add = 0, del = 0 }
  if a ~= b then
    local function text(t)
      return t == '' and '' or t .. '\n'
    end
    for _, h in ipairs(vim.text.diff(text(a), text(b), { result_type = 'indices', algorithm = 'histogram' })) do
      hit.del, hit.add = hit.del + h[2], hit.add + h[4]
      if not hit.first and #B > 0 then
        hit.first = math.max(1, math.min(h[4] > 0 and h[3] or h[3] + 1, #B))
      end
    end
  end
  stat_cache[ck] = hit
  return hit
end

--- The first line of a chunk's file that its range changed, as the file is at the end of it: where
--- the cursor goes in a whole file. Nil where nothing changed, or the file is gone.
---@param root string
---@param doc table
---@param chunk table
---@return integer|nil
function M.first_change(root, doc, chunk)
  return file_stat(root, M.range(doc, chunk), chunk.file).first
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

--- Diff items for a chunk: sliced to `chunk.lines` with small context, or with `whole_file` the
--- file's whole diff, its unchanged runs folded. A chunk with no lines is the file's diff folded,
--- and with `whole_file` every line of the file.
function M.chunk_items(root, doc, chunk, whole_file, keep_lines)
  local all, ka, kb = M.file_items(root, doc, chunk)
  if not chunk.lines then
    if whole_file then
      return all, ka, kb
    end
    local folded = fold_items(all, 3, keep_lines)
    -- nothing changed and nothing kept: no lines, where a chunk's own would be shown as they are
    return folded == all and {} or folded, ka, kb
  end
  if whole_file then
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
    local B = changes.lines(kb)
    for l = math.max(1, s), math.min(#B, e) do
      sliced[#sliced + 1] = { kind = 'same', b = l }
    end
  end
  return fold_items(sliced, 3, keep_lines), ka, kb
end

--- The lines a chunk added and removed: those its diff draws; with no lines, its whole file's.
function M.chunk_stats(root, doc, chunk)
  if not chunk.lines then
    local s = file_stat(root, M.range(doc, chunk), chunk.file)
    return s.add, s.del
  end
  local items = M.chunk_items(root, doc, chunk, false)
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

function M.thread_by_id(doc, id)
  for _, t in ipairs(doc and doc.threads or {}) do
    if t.id == id then
      return t
    end
  end
  return nil
end

-- Is a thread another section's than `sec_id`, whose range is its own? The same file is then in
-- many sections, a commit each, and a thread said of one of them is not said again in the rest.
local function elsewhere(t, sec_id)
  local r = ranges[t]
  return sec_id ~= nil and t.section ~= nil and t.section ~= sec_id and r ~= nil and r.own ~= nil
end

--- Threads matching a file (and optional chunk line range), indexed by `end_line` (`by_line[e]`),
--- plus multi-line `ranges` (`{ c, s, e }`) and `unlined`.
---@param doc table|nil
---@param path string
---@param range? integer[]
---@param key? string the version of the file whose lines they are; the file on disk with none
---@param sec_id? string the section they are asked for in
function M.threads_for_file(doc, path, range, key, sec_id)
  local by_line, spans, unlined = {}, {}, {}
  local rs = range and range[1] or nil
  local re = range and (range[2] or range[1]) or nil
  for _, t in ipairs(doc and doc.threads or {}) do
    if t.file == path and not elsewhere(t, sec_id) then
      local s, e = M.thread_range(t, key or path)
      if s and e then
        local overlaps = not rs or (e >= math.max(1, rs - 2) and s <= re + 2)
        if overlaps then
          by_line[e] = by_line[e] or {}
          by_line[e][#by_line[e] + 1] = t
          if e > s then
            spans[#spans + 1] = { c = t, s = s, e = e }
          end
        end
      elseif not rs and not t.lines then
        unlined[#unlined + 1] = t
      end
    end
  end
  return by_line, spans, unlined
end

--- Threads covering `path:line` (exact line or range `[s, e]` containing `line`), `key` and `sec_id`
--- as for `threads_for_file`.
function M.threads_at_line(doc, path, line, key, sec_id)
  local out = {}
  for _, t in ipairs(doc and doc.threads or {}) do
    if t.file == path and not elsewhere(t, sec_id) then
      local s, e = M.thread_range(t, key or path)
      if s and e and line >= s and line <= e then
        out[#out + 1] = t
      end
    end
  end
  return out
end

-- does the chunk hold the thread's lines, or lines near them? One with no lines holds its whole file
local function holds(doc, chunk, t)
  if not t.file or chunk.file ~= t.file then
    return false
  elseif not t.lines then
    return true
  end
  local s, e = M.thread_range(t, M.key(doc, chunk) or t.file)
  local l = chunk.lines
  return s ~= nil and (not l or (e >= math.max(1, l[1] - 2) and s <= (l[2] or l[1]) + 2))
end
M.holds = holds

--- Threads belonging to any file/range in `sec` (or explicitly tagged `t.section == sec.id`).
function M.section_threads(doc, sec)
  local out = {}
  local chunks = M.section_chunks(sec)
  for _, t in ipairs(doc and doc.threads or {}) do
    if t.section == sec.id then
      out[#out + 1] = t
    elseif t.file and not elsewhere(t, sec.id) then
      for _, entry in ipairs(chunks) do
        if holds(doc, entry.chunk, t) then
          out[#out + 1] = t
          break
        end
      end
    end
  end
  return out
end

--- Find which section index a thread belongs to (1-based, or nil).
function M.section_of_thread(doc, t)
  if not (doc and t) then
    return nil
  end
  if t.section then
    for si, sec in ipairs(doc.sections or {}) do
      if sec.id == t.section then
        return si
      end
    end
  end
  for si, sec in ipairs(doc.sections or {}) do
    for _, entry in ipairs(M.section_chunks(sec)) do
      if holds(doc, entry.chunk, t) then
        return si
      end
    end
  end
  return nil
end

--- The threads on a chunk: those on its lines, or near them; with no lines, every thread on a
--- line of its file. A thread on the file and no line is drawn nowhere in its diff, so not here.
---@param doc table
---@param chunk table
---@return table[]
function M.chunk_threads(doc, chunk)
  local out = {}
  local by_line = M.threads_for_file(doc, chunk.file, chunk.lines, M.key(doc, chunk), M.range(doc, chunk).own)
  local lines = vim.tbl_keys(by_line)
  table.sort(lines)
  for _, l in ipairs(lines) do
    vim.list_extend(out, by_line[l])
  end
  return out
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

--- A section's chunks and files counted, from its stats: `5 chunks · 4 files`, the chunks
--- those with lines; `4 files` where every member is a whole file.
---@param stats table section_stats'
---@return string
function M.counts_text(stats)
  local files = ('%d file%s'):format(#stats.files, #stats.files == 1 and '' or 's')
  if stats.lined == 0 then
    return files
  end
  return ('%d chunk%s · %s'):format(stats.lined, stats.lined == 1 and '' or 's', files)
end

function M.section_stats(root, doc, sec)
  local seen, whole, files = {}, {}, {}
  local add, del, chunks, lined = 0, 0, 0, 0
  for _, g in ipairs(sec.groups or {}) do
    for _, c in ipairs(g.chunks or {}) do
      whole[c.file] = whole[c.file] or not c.lines
    end
  end
  for _, g in ipairs(sec.groups or {}) do
    for _, c in ipairs(g.chunks or {}) do
      chunks = chunks + 1
      lined = lined + (c.lines and 1 or 0)
      if not seen[c.file] then
        seen[c.file] = true
        files[#files + 1] = c.file
      end
      -- a file some group lists whole is counted once, its chunks' lines being among its own
      if whole[c.file] == true then
        whole[c.file] = 'counted'
        local s = file_stat(root, M.range(doc, c), c.file)
        add, del = add + s.add, del + s.del
      elseif not whole[c.file] then
        local a, d = M.chunk_stats(root, doc, c)
        add, del = add + a, del + d
      end
    end
  end
  local ts = M.section_threads(doc, sec)
  return {
    chunks = chunks,
    lined = lined,
    groups = #(sec.groups or {}),
    files = files,
    add = add,
    del = del,
    open_threads = M.open_count(ts),
    moves = M.move_counts(ts),
    prose_only = chunks == 0 and #M.data(sec) == 0,
  }
end

---------------------------------------------------------------- mutations

--- Create a new thread (line/range-anchored OR general when `anchor` is nil/has no file) and save.
---@param doc table
---@param anchor? { file?: string, lines?: integer[], line?: integer, from?: string, to?: string, section?: string, group?: string }
---@param text string
---@param opts? { title?: string, label?: string }
---@return table
function M.add_thread(doc, anchor, text, opts)
  M.sync(doc)
  opts = opts or {}
  anchor = anchor or {}
  doc.threads = doc.threads or {}
  local max_id = 0
  for _, t in ipairs(doc.threads) do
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
  doc.threads[#doc.threads + 1] = t
  for _, sec in ipairs(doc.sections or {}) do
    if t.section and sec.id == t.section then
      ranges[t] = ranges[sec]
    end
  end
  ranges[t] = ranges[t] or M.range(doc)
  local root = root_of(doc)
  if root then
    -- its file read now, so that it changing is seen
    follow_thread(root, t)
  end
  M.save(doc)
  return t
end

--- Append a reply to an existing thread and save.
function M.reply_thread(doc, thread_id, text)
  M.sync(doc)
  for _, t in ipairs(doc.threads or {}) do
    if t.id == thread_id then
      t.messages = t.messages or {}
      t.messages[#t.messages + 1] = { author = 'you', text = text }
      if t.status == 'resolved' then
        t.status = 'open'
      end
      M.save(doc)
      return true
    end
  end
  return false
end

--- Edit an existing message inside a thread and save.
function M.edit_message(doc, thread_id, msg_idx, text)
  M.sync(doc)
  local t = M.thread_by_id(doc, thread_id)
  if not (t and t.messages and t.messages[msg_idx]) then
    return false
  end
  t.messages[msg_idx].text = text
  M.save(doc)
  return true
end

--- Delete a message inside a thread; if it was the last message, delete the whole thread.
function M.delete_message(doc, thread_id, msg_idx)
  M.sync(doc)
  for ti, t in ipairs(doc.threads or {}) do
    if t.id == thread_id and t.messages and t.messages[msg_idx] then
      local deleted = t.messages[msg_idx].text or ''
      table.remove(t.messages, msg_idx)
      local removed = false
      if #t.messages == 0 then
        table.remove(doc.threads, ti)
        removed = true
      end
      M.save(doc)
      return deleted, removed
    end
  end
  return nil, false
end

--- Set a thread's label directly and save.
function M.set_label(doc, thread_id, label)
  M.sync(doc)
  local t = M.thread_by_id(doc, thread_id)
  if not (t and label and label ~= '') then
    return nil
  end
  t.label = label
  M.save(doc)
  return t.label
end

--- Toggle open/resolved (accepted) on a thread and save.
function M.toggle_resolve(doc, thread_id)
  M.sync(doc)
  for _, t in ipairs(doc.threads or {}) do
    if t.id == thread_id then
      t.status = (t.status == 'resolved') and 'open' or 'resolved'
      M.save(doc)
      return t.status
    end
  end
  return nil
end

--- Toggle open/closed on the review itself and save.
function M.toggle_status(doc)
  M.sync(doc)
  if not doc then
    return nil
  end
  doc.status = (doc.status == 'closed') and 'open' or 'closed'
  M.save(doc)
  return doc.status
end

--- Every file the review speaks of: its chunks', its threads' and the chunks attached to their messages.
---@param doc table|nil
---@return table<string, true>|nil
function M.files(doc)
  if not doc then
    return nil
  end
  local set = {}
  for _, sec in ipairs(doc.sections or {}) do
    for _, grp in ipairs(sec.groups or {}) do
      for _, ch in ipairs(grp.chunks or {}) do
        if ch.file then
          set[ch.file] = true
        end
      end
    end
  end
  for _, th in ipairs(doc.threads or {}) do
    if th.file then
      set[th.file] = true
    end
    for _, msg in ipairs(th.messages or {}) do
      for _, ch in ipairs(msg.chunks or {}) do
        if ch.file then
          set[ch.file] = true
        end
      end
    end
  end
  return set
end

return M
