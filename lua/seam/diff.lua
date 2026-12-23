-- Two versions of some lines, compared: the hunks between them, with the
-- bytes that changed on each line of a hunk, from codediff.nvim's
-- compute_diff when it is there, else Vim's own vim.text.diff and a word
-- diff of each pair of lines; and the hunks laid out as the diff
-- reads them, removed lines where they were, the unchanged runs folded.
local M = {}

---@class seam.Hunk
---@field a integer the first line of `a` it takes, or the one it is inserted before
---@field na integer
---@field b integer the first line of `b` it gives, or the one it was removed before
---@field nb integer
---@field del table<integer, integer[][]> by line of `a`, the changed bytes { s, e } (0-based, e past)
---@field add table<integer, integer[][]> by line of `b`, the same

-- `false` to leave codediff out, for the specs
M.codediff = true
-- how long codediff may take over one diff before it gives what it has
M.CODEDIFF_MS = 75

local function codediff()
  if not M.codediff then
    return nil
  end
  local ok, d = pcall(require, 'codediff.core.diff')
  return ok and d or nil
end

-- a line's words, its runs of spaces and each other character, with where they start
local function tokens(s)
  local out, i = {}, 1
  while i <= #s do
    local a, b = s:find('^[%w_$]+', i)
    if not a then
      a, b = s:find('^%s+', i)
    end
    if not a then
      a, b = i, i
      -- a whole UTF-8 character
      while b < #s and s:byte(b + 1) >= 0x80 and s:byte(b + 1) < 0xC0 do
        b = b + 1
      end
    end
    out[#out + 1] = { t = s:sub(a, b), s = a - 1, e = b }
    i = b + 1
  end
  return out
end

-- the spans of tokens i..j, the blanks at either end left out
local function span(toks, i, j, out)
  while i <= j and not toks[i].t:find '%S' do
    i = i + 1
  end
  while j >= i and not toks[j].t:find '%S' do
    j = j - 1
  end
  if j >= i then
    local last = out[#out]
    if last and last[2] == toks[i].s then
      last[2] = toks[j].e
    else
      out[#out + 1] = { toks[i].s, toks[j].e }
    end
  end
end

--- The bytes of `a` and of `b` that differ, word by word.
---@param a string
---@param b string
---@return integer[][] sa, integer[][] sb
function M.words(a, b)
  local ta, tb = tokens(a), tokens(b)
  local la, lb = {}, {}
  for i, t in ipairs(ta) do
    la[i] = t.t
  end
  for i, t in ipairs(tb) do
    lb[i] = t.t
  end
  local sa, sb = {}, {}
  if #la == 0 or #lb == 0 then
    span(ta, 1, #ta, sa)
    span(tb, 1, #tb, sb)
    return sa, sb
  end
  local idx = vim.text.diff(table.concat(la, '\n') .. '\n', table.concat(lb, '\n') .. '\n', { result_type = 'indices', algorithm = 'histogram' })
  ---@cast idx integer[][]
  for _, h in ipairs(idx) do
    local a0, na, b0, nb = h[1], h[2], h[3], h[4]
    if na > 0 then
      span(ta, a0, a0 + na - 1, sa)
    end
    if nb > 0 then
      span(tb, b0, b0 + nb - 1, sb)
    end
  end
  return sa, sb
end

-- a UTF-16 column of codediff's, 1-based, as a byte of `line`, 0-based
local function byte(line, col)
  if col <= 1 then
    return 0
  end
  local ok, b = pcall(vim.str_byteindex, line, 'utf-16', col - 1, false)
  return ok and b or math.min(col - 1, #line)
end

-- codediff's inner changes as the bytes they cover on each line of one side
local function inner(changes, side, lines, s, n)
  local out = {}
  for _, c in ipairs(changes or {}) do
    local r = c[side]
    for l = math.max(r.start_line, s), math.min(r.end_line, s + n - 1) do
      local text = lines[l] or ''
      local from = l == r.start_line and byte(text, r.start_col) or 0
      local to = l == r.end_line and byte(text, r.end_col) or #text
      if to > from then
        out[l] = out[l] or {}
        table.insert(out[l], { from, to })
      end
    end
  end
  return out
end

-- the words of each pair of lines in a hunk that takes and gives lines
local function pair_words(h, a, b)
  for i = 0, math.min(h.na, h.nb) - 1 do
    local sa, sb = M.words(a[h.a + i] or '', b[h.b + i] or '')
    h.del[h.a + i], h.add[h.b + i] = sa, sb
  end
end

--- The hunks between `a` and `b`, in order.
---@param a string[]
---@param b string[]
---@return seam.Hunk[]
local function hunks(a, b)
  local out = {}
  -- one side empty: all of the other, which codediff does not say
  if #a == 0 or #b == 0 then
    if #a + #b > 0 then
      out[1] = { a = 1, na = #a, b = 1, nb = #b, del = {}, add = {} }
    end
    return out
  end
  local cd = codediff()
  if cd then
    -- past its time it says what it found so far, coarser; a cursor move waits on this
    local ok, r = pcall(cd.compute_diff, a, b, { max_computation_time_ms = M.CODEDIFF_MS })
    if ok and r then
      for _, c in ipairs(r.changes) do
        local h = {
          a = c.original.start_line,
          na = c.original.end_line - c.original.start_line,
          b = c.modified.start_line,
          nb = c.modified.end_line - c.modified.start_line,
          del = {},
          add = {},
        }
        -- words lit only where lines were changed, not wholly added or removed
        if h.na > 0 and h.nb > 0 then
          h.del = inner(c.inner_changes, 'original', a, h.a, h.na)
          h.add = inner(c.inner_changes, 'modified', b, h.b, h.nb)
        end
        out[#out + 1] = h
      end
      return out
    end
  end
  local ta = #a > 0 and table.concat(a, '\n') .. '\n' or ''
  local tb = #b > 0 and table.concat(b, '\n') .. '\n' or ''
  local idx = vim.text.diff(ta, tb, { result_type = 'indices', algorithm = 'histogram' })
  ---@cast idx integer[][]
  for _, x in ipairs(idx) do
    local h = { a = x[2] > 0 and x[1] or x[1] + 1, na = x[2], b = x[4] > 0 and x[3] or x[3] + 1, nb = x[4], del = {}, add = {} }
    if h.na > 0 and h.nb > 0 then
      pair_words(h, a, b)
    end
    out[#out + 1] = h
  end
  return out
end

---@class seam.DiffItem
---@field kind 'same'|'del'|'add'|'fold'
---@field a integer|nil the line of `a`, of a removed line
---@field b integer|nil the line of `b`: an added line, an unchanged one; a removed line, the one it was before
---@field spans integer[][]|nil the bytes that changed on it
---@field n integer|nil how many lines a fold holds
---@field said string|nil what a fold says, when it is not that its lines are unchanged
---@field start boolean|nil the first line of a change, where ]c goes

--- The hunks between `a` and `b` laid out a line a row: each unchanged line,
--- each removed line above what took its place, each added line; with
--- `fold`, every run of unchanged lines longer than `context` (3) lines on
--- each side of a change and one more is one fold.
---@param hunks seam.Hunk[]
---@param nb integer how many lines `b` has
---@param opts? { fold?: boolean, context?: integer }
---@return seam.DiffItem[]
function M.layout(hunks, nb, opts)
  opts = opts or {}
  local ctx = opts.context or 3
  local out = {}
  -- unchanged lines b0..b1
  local function same(b0, b1, before, after)
    local n = b1 - b0 + 1
    if n <= 0 then
      return
    end
    local function line(b)
      out[#out + 1] = { kind = 'same', b = b }
    end
    if opts.fold then
      local head = before and math.min(ctx, n) or 0
      local tail = after and math.min(ctx, n - head) or 0
      if n > head + tail + 1 then
        for b = b0, b0 + head - 1 do
          line(b)
        end
        out[#out + 1] = { kind = 'fold', n = n - head - tail }
        for b = b1 - tail + 1, b1 do
          line(b)
        end
        return
      end
    end
    for b = b0, b1 do
      line(b)
    end
  end
  local nextb = 1
  for i, h in ipairs(hunks) do
    same(nextb, h.b - 1, i > 1, true)
    local first = #out + 1
    for k = h.a, h.a + h.na - 1 do
      out[#out + 1] = { kind = 'del', a = k, b = h.b, spans = h.del[k] }
    end
    for k = h.b, h.b + h.nb - 1 do
      out[#out + 1] = { kind = 'add', b = k, spans = h.add[k] }
    end
    if out[first] then
      out[first].start = true
    end
    nextb = h.b + h.nb
  end
  same(nextb, nb, #hunks > 0, false)
  return out
end

-- each pair of versions diffed once: moving the cursor back over a row asks for the
-- same diff again, and codediff can take a good part of a second on a big file
local memo, memo_n = {}, 0

--- The hunks between lines `a` and `b`, from codediff when it is there, else
--- Vim's own diff and a word pass; each pair of versions diffed once, so what
--- is given is for reading only.
---@param a string[]
---@param b string[]
---@return seam.Hunk[]
function M.hunks(a, b)
  local k = table.concat(a, '\n') .. '\0\0' .. table.concat(b, '\n')
  local got = memo[k]
  if not got then
    if memo_n >= 4096 then
      memo, memo_n = {}, 0
    end
    got = hunks(a, b)
    memo[k], memo_n = got, memo_n + 1
  end
  return got
end

-- A hunk without the lines whose text is in both and only moved left or right: they are
-- unchanged, and the hunk is what is left around them. Runs of nothing but brackets and blanks
-- are in both by chance, so they stay part of it.
---@param h seam.Hunk
---@param a string[]
---@param b string[]
---@param out seam.Hunk[]
local function split(h, a, b, out)
  local function side(lines, s, n)
    local t = {}
    for i = s, s + n - 1 do
      t[#t + 1] = vim.trim(lines[i] or '')
    end
    return t
  end
  local ta, tb = side(a, h.a, h.na), side(b, h.b, h.nb)
  local idx = vim.text.diff(table.concat(ta, '\n') .. '\n', table.concat(tb, '\n') .. '\n', { result_type = 'indices', algorithm = 'histogram' })
  ---@cast idx integer[][]
  -- what is before the next run in both, from line `pa` of `ta` and `pb` of `tb`
  local pa, pb, ka, kb = 1, 1, 1, 1
  local function piece(na, nb)
    if na + nb == 0 then
      return
    end
    local p = { a = h.a + pa - 1, na = na, b = h.b + pb - 1, nb = nb, del = {}, add = {} }
    for i = p.a, na > 0 and nb > 0 and p.a + na - 1 or 0 do
      p.del[i] = h.del[i]
    end
    for i = p.b, na > 0 and nb > 0 and p.b + nb - 1 or 0 do
      p.add[i] = h.add[i]
    end
    out[#out + 1] = p
  end
  local function kept(n)
    if n > 0 and table.concat(ta, '\n', ka, ka + n - 1):find '%w' then
      piece(ka - pa, kb - pb)
      pa, pb = ka + n, kb + n
    end
  end
  for _, x in ipairs(idx) do
    -- a side with no lines says the one before
    local sa = x[2] > 0 and x[1] or x[1] + 1
    kept(sa - ka)
    kb = kb + (sa - ka) + x[4]
    ka = sa + x[2]
  end
  kept(#ta - ka + 1)
  piece(#ta - pa + 1, #tb - pb + 1)
end

-- after these a line's end is the end of the statement, so the same words on one line say another thing
local ENDS = { ['return'] = true, ['throw'] = true, ['yield'] = true, ['break'] = true, ['continue'] = true }

--- The words of `lines` in order, and the number each line starts at; nil where breaking a line
--- elsewhere can change what it says: in a template string, and round a `//` with code beside it.
---@param lines string[]
---@return string[]|nil, string|nil
local function flow(lines)
  local words, starts, comment = {}, {}, nil
  for _, l in ipairs(lines) do
    local mark = l:match '^%s*(//)' or l:match '^%s*/?(%*)' and '*' or ''
    comment = comment or mark
    if mark ~= comment or (mark == '' and (l:find('`', 1, true) or l:find('//', 1, true))) then
      return nil
    end
    -- what opens a comment's line is written again on each line it is broken into
    l = mark == '//' and l:gsub('^%s*//+', '') or mark == '*' and l:gsub('^%s*%*%f[^*/]', '') or l
    starts[#starts + 1] = #words + 1
    for w, sign in l:gmatch '([%w_$\128-\255]*)([^%w_$%s\128-\255]?)' do
      if w ~= '' then
        words[#words + 1] = w
      end
      if sign ~= '' then
        -- the comma a formatter leaves after the last of a list broken over lines
        if sign:find '[%)%]}]' and words[#words] == ',' then
          words[#words] = nil
        end
        words[#words + 1] = sign
      end
    end
    if mark == '' and ENDS[words[#words]] then
      return nil
    end
  end
  return words, comment .. ' ' .. table.concat(starts, ' ')
end

-- Is the hunk the same words, only broken into lines at other places?
---@param h seam.Hunk
---@param a string[]
---@param b string[]
---@return boolean
local function wrapped(h, a, b)
  if h.na == 0 or h.nb == 0 then
    return false
  end
  local wa, sa = flow(vim.list_slice(a, h.a, h.a + h.na - 1))
  local wb, sb = flow(vim.list_slice(b, h.b, h.b + h.nb - 1))
  return wa ~= nil and wb ~= nil and sa:match '^%S*' == sb:match '^%S*' and sa ~= sb and vim.deep_equal(wa, wb)
end

-- the hunks of `all` with something changed in them but where a line starts or is broken
local function said(all, a, b)
  local out = {}
  for _, h in ipairs(all) do
    if h.na > 0 and h.nb > 0 then
      if not wrapped(h, a, b) then
        split(h, a, b, out)
      end
    else
      out[#out + 1] = h
    end
  end
  return out
end

--- Do `a` and `b` say different things, lines moved left or right or broken elsewhere aside?
---@param a string[]
---@param b string[]
---@return boolean
function M.differs(a, b)
  return #said(M.hunks(a, b), a, b) > 0
end

--- The hunks between `a` and `b` where the text changed: lines that only moved left or right, or
--- were only broken at other places, are in none, unless that is all that changed.
---@param a string[]
---@param b string[]
---@return seam.Hunk[]
function M.text_hunks(a, b)
  local all = M.hunks(a, b)
  local out = said(all, a, b)
  return #out > 0 and out or all
end

-- the bytes before a comment's words on its line: its blanks and what opens it, `/**`, ` * `, `//`, `--`, `# `
local function comment_opens(text)
  for _, mark in ipairs { '/%*+', '%*+/?', '//+', '%-%-+', '#+' } do
    local _, e = text:find('^%s*' .. mark .. '%f[%s%z]')
    if e then
      return e
    end
  end
  return 0
end

--- The changed bytes of a line as they are lit: whole names, no blanks at either end, no bracket
--- or comma alone, nor what opens a comment, those with only blanks between them as one. None where that is most of the
--- line: it is then a line of its own rather than one with something changed on it.
---@param text string
---@param spans integer[][]|nil
---@return integer[][]
function M.tidy(text, spans)
  local out = {}
  if not spans or #spans == 0 then
    return out
  end
  local function word(i)
    return text:sub(i, i):find '[%w_$]' ~= nil
  end
  local sorted, opens = vim.list_slice(spans), comment_opens(text)
  table.sort(sorted, function(x, y)
    return x[1] < y[1]
  end)
  for _, sp in ipairs(sorted) do
    local s, e = math.max(sp[1], opens) + 1, math.min(sp[2], #text)
    while s <= e and text:sub(s, s):find '%s' do
      s = s + 1
    end
    while e >= s and text:sub(e, e):find '%s' do
      e = e - 1
    end
    if s <= e and not text:sub(s, e):find '^[%s%[%](){},;]+$' then
      while s > 1 and word(s) and word(s - 1) do
        s = s - 1
      end
      while e < #text and word(e) and word(e + 1) do
        e = e + 1
      end
      local last = out[#out]
      if last and not text:sub(last[2] + 1, s - 1):find '%S' then
        last[2] = math.max(last[2], e)
      else
        out[#out + 1] = { s - 1, e }
      end
    end
  end
  local lit = 0
  for _, sp in ipairs(out) do
    lit = lit + #text:sub(sp[1] + 1, sp[2]):gsub('%s', '')
  end
  return lit * 3 <= #text:gsub('%s', '') * 2 and out or {}
end

local parts = setmetatable({}, { __mode = 'k' })

--- Lines `d.s` to `d.e` of `lines`, none without `d`; the same table each time while `lines` is, so
--- a declaration's diff is known again as a file's is (M.items). For reading only.
---@param lines string[]
---@param d { s: integer, e: integer }|nil
---@return string[]
function M.part(lines, d)
  local of = parts[lines] or {}
  parts[lines] = of
  local k = d and d.s .. ':' .. d.e or ''
  of[k] = of[k] or d and vim.list_slice(lines, d.s, d.e) or {}
  return of[k]
end

-- What two versions came to, `a` -> `b` -> how it was laid out -> items and hunks, by the tables that
-- hold their lines: a file read again has another table, so nothing here can be of a text there was,
-- and what is of a table goes when it does.
local laid = setmetatable({}, { __mode = 'k' })

--- Lines `a` and `b` laid out (seam.diff.layout), the hunks of text between them; both for reading
--- only, worked out once for the two tables `a` and `b`.
---@param a string[]
---@param b string[]
---@param opts? { fold?: boolean, context?: integer }
---@return seam.DiffItem[], seam.Hunk[]
function M.items(a, b, opts)
  local by = laid[a] or setmetatable({}, { __mode = 'k' })
  laid[a] = by
  local got = by[b] or {}
  by[b] = got
  got.hunks = got.hunks or M.text_hunks(a, b)
  local way = (opts and opts.fold and 'fold ' or 'all ') .. (opts and opts.context or '')
  got[way] = got[way] or M.layout(got.hunks, #b, opts)
  return got[way], got.hunks
end

return M
