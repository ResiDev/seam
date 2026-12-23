-- Where a range of changes can start, git's say. The range always ends at the
-- working tree, so what a branch adds to the choice is the commit where the one
-- checked out left it: branches left at the same commit are one place, and one
-- left at HEAD is none. The places come in the order their branches were last
-- worked on, each with the first-parent commits made here since, the newest first.
local picker = require 'seam.picker'
local draw = require 'seam.draw'
local api = vim.api
local M = {}

-- the tree with nothing in it, which the first commit is compared with
M.EMPTY = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
-- how far back the commits go, and how many branches are asked where they were left
local COMMITS, BRANCHES = 3000, 300

local function start(root, args)
  return vim.system(vim.list_extend({ 'git', '-C', root }, args), { text = true, env = require('seam.changes').env })
end

local function said(proc)
  local r = proc:wait(3000)
  -- the last newline alone: a line may end in an empty field
  local out = r.code == 0 and r.stdout or ''
  return (out:gsub('\n$', ''))
end

local function git(root, args)
  return said(start(root, args))
end

--- Does git know `ref` as a commit?
---@param root string
---@param ref string
---@return boolean
function M.known(root, ref)
  return git(root, { 'rev-parse', '--verify', '--quiet', '--end-of-options', ref .. '^{commit}' }) ~= ''
end

--- Is `a` a commit `b` comes after?
---@param root string
---@param a string
---@param b string
---@return boolean
function M.is_before(root, a, b)
  local from, to = git(root, { 'rev-parse', '--verify', '--quiet', a .. '^{commit}' }), git(root, { 'rev-parse', '--verify', '--quiet', b .. '^{commit}' })
  return from ~= to and start(root, { 'merge-base', '--is-ancestor', a, b }):wait(3000).code == 0
end

---@class seam.Commit
---@field hash string
---@field from string its parent: the range that starts with this commit
---@field subject string
---@field when string
---@field n integer how many commits that range holds

---@class seam.Place
---@field from string the commit the branches were left at
---@field names string[] those branches, the last worked on first
---@field tip string|nil the last commit of the first of them
---@field when string the last commit of the first of them
---@field n integer how many commits since
---@field commits seam.Commit[] those commits

---@class seam.RefBranch
---@field name string
---@field main boolean
---@field remote boolean
---@field at string its tip
---@field at_time integer its last commit
---@field when string the same, as `3 days ago`
---@field from string|nil where it was left; nil when that was not asked

---@class seam.Timeline
---@field commits seam.Commit[]
---@field places seam.Place[] the last worked on first
---@field branches seam.RefBranch[] the same
---@field tags { name: string, at: string }[]
---@field head string

-- the last worked on first; between equals the main one, those here before a remote's,
-- and a plain name before a `kind/name`
local function by_work(a, b)
  if a.at_time ~= b.at_time then
    return a.at_time > b.at_time
  end
  for _, f in ipairs {
    function(x)
      return x.main and 0 or 1
    end,
    function(x)
      return x.remote and 1 or 0
    end,
    function(x)
      return x.name:find '/' and 1 or 0
    end,
  } do
    if f(a) ~= f(b) then
      return f(a) < f(b)
    end
  end
  return a.name < b.name
end

-- the branches but the one checked out, and the tags
local function refs(root)
  local main = git(root, { 'symbolic-ref', '--quiet', '--short', 'refs/remotes/origin/HEAD' }):gsub('^origin/', '')
  local current = git(root, { 'symbolic-ref', '--quiet', 'HEAD' })
  local branches, tags = {}, {}
  local out = git(root, {
    'for-each-ref',
    '--sort=-committerdate',
    '--format=%(refname)%09%(objectname)%09%(*objectname)%09%(committerdate:unix)%09%(committerdate:relative)%09%(symref)',
    'refs/heads',
    'refs/remotes',
    'refs/tags',
  })
  local locals = {}
  for line in out:gmatch '[^\n]+' do
    local full, at, peeled, time, when, symref = line:match '^(.-)\t(.-)\t(.-)\t(.-)\t(.-)\t(.*)$'
    if full and full:match '^refs/tags/' then
      tags[#tags + 1] = { name = full:sub(11), at = peeled ~= '' and peeled or at }
    elseif full and symref == '' and full ~= current then
      local remote = full:match '^refs/remotes/' ~= nil
      local name = full:gsub('^refs/%a+/', '')
      locals[name] = locals[name] or not remote
      branches[#branches + 1] = { name = name, remote = remote, at = at, at_time = tonumber(time) or 0, when = when }
    end
  end
  if main == '' or not (locals[main] or git(root, { 'rev-parse', '--verify', '--quiet', 'refs/remotes/origin/' .. main }) ~= '') then
    main = locals.main and 'main' or 'master'
  end
  for _, b in ipairs(branches) do
    b.main = b.name == main or (b.remote and b.name == 'origin/' .. main)
  end
  table.sort(branches, by_work)
  return branches, tags
end

-- where each branch was left: one question a tip, all asked at once
local function ask_left(root, branches)
  local asked = {}
  for _, b in ipairs(branches) do
    if not asked[b.at] and vim.tbl_count(asked) < BRANCHES then
      asked[b.at] = start(root, { 'merge-base', 'HEAD', b.at })
    end
  end
  local left = {}
  for at, proc in pairs(asked) do
    left[at] = said(proc)
  end
  for _, b in ipairs(branches) do
    local at = left[b.at]
    b.from = at ~= '' and at or nil
  end
end

--- Every place and commit a range can start from. Nil with no commit to start from.
---@param root string
---@return seam.Timeline|nil
function M.timeline(root)
  local commits = {}
  for line in git(root, { 'log', '--first-parent', '-n', tostring(COMMITS), '--format=%H%x09%P%x09%cr%x09%s' }):gmatch '[^\n]+' do
    local hash, parents, when, subject = line:match '^(.-)\t(.-)\t(.-)\t(.*)$'
    if hash then
      commits[#commits + 1] = { hash = hash, from = parents:match '^%x+' or M.EMPTY, when = when, subject = subject, n = #commits + 1 }
    end
  end
  if #commits == 0 then
    return nil
  end
  local head = commits[1].hash
  local branches, tags = refs(root)
  ask_left(root, branches)

  local places, at = {}, {}
  for _, b in ipairs(branches) do
    if b.from and b.from ~= head then
      local p = at[b.from]
      if not p then
        p = { from = b.from, names = {}, tip = b.at, when = b.when, commits = {} }
        at[b.from], places[#places + 1] = p, p
      end
      -- a remote's branch is not named again beside the one here
      if not (b.remote and vim.list_contains(p.names, (b.name:gsub('^[^/]+/', '')))) then
        p.names[#p.names + 1] = b.name
      end
    end
  end
  -- a branch merged in was left at a commit that is none of these: git counts for every place
  local counts, most = {}, 0
  for i, p in ipairs(places) do
    counts[i] = start(root, { 'rev-list', '--first-parent', '--count', p.from .. '..HEAD' })
  end
  for i, p in ipairs(places) do
    p.n = tonumber(said(counts[i])) or 0
    p.commits = vim.list_slice(commits, 1, p.n)
    most = math.max(most, p.n)
  end
  if #commits < COMMITS and most < #commits then
    places[#places + 1] = { from = M.EMPTY, names = {}, commits = commits, n = #commits, when = '' }
  end
  return { commits = commits, places = places, branches = branches, tags = tags, head = head }
end

--- What a screen calls the range that starts with the commit `n` back.
---@param n integer
---@return string
function M.last(n)
  return n == 1 and 'the last commit' or ('the last %d commits'):format(n)
end

---@param p seam.Place
---@return string
function M.place_name(p)
  return p.names[1] or 'the first commit'
end

---@class seam.Ref: seam.Pick
---@field range seam.Range the range that starts there
---@field to string the commit a range that ends there ends at, a branch's its tip
---@field to_name string|nil
---@field left string|nil of a branch, where it was left
---@field what string where it is
---@field when string|nil its last commit, or when it was made
---@field note string its subject

--- Every branch, tag and commit by name, for typing one.
---@param T seam.Timeline
---@return seam.Ref[]
function M.list(T)
  local n_at = {}
  for _, c in ipairs(T.commits) do
    n_at[c.hash] = c.n - 1
  end
  for _, p in ipairs(T.places) do
    n_at[p.from] = p.n
  end
  local out = {
    {
      id = 'HEAD',
      name = 'HEAD',
      used_by = 0,
      range = { from = 'HEAD' },
      to = T.head,
      to_name = 'HEAD',
      what = 'the last commit',
      note = T.commits[1].subject,
    },
  }
  for _, b in ipairs(T.branches) do
    if b.from then
      local n = n_at[b.from] or 0
      out[#out + 1] = {
        id = b.name,
        name = b.name,
        used_by = 0,
        range = b.from == T.head and { from = 'HEAD' } or { from = b.from, name = b.name },
        to = b.at,
        to_name = b.name,
        left = b.from,
        what = n == 0 and 'no commit since' or draw.plural(n, 'commit') .. ' since',
        when = b.when,
        note = '',
      }
    end
  end
  for _, t in ipairs(T.tags) do
    local n = n_at[t.at]
    out[#out + 1] = {
      id = t.name,
      name = t.name,
      used_by = 0,
      range = { from = t.at, name = t.name },
      to = t.at,
      to_name = t.name,
      what = n and ('tag, %s since'):format(draw.plural(n, 'commit')) or 'tag',
      note = '',
    }
  end
  for _, c in ipairs(T.commits) do
    out[#out + 1] = {
      id = c.hash,
      name = c.hash:sub(1, 9) .. ' ' .. c.subject,
      used_by = 0,
      range = { from = c.from, name = M.last(c.n) },
      to = c.hash,
      what = '',
      when = c.when,
      note = c.subject,
      commit = true,
    }
  end
  return out
end

-- a ref's row: its name, where it is, when
local function ref_row(p, W)
  local r = draw.row():add '  '
  if p.commit then
    r:add(p.id:sub(1, 9), 'SeamLabel'):add '  '
    r:add(draw.trunc(p.note, W - 35), 'SeamText')
  else
    r:add(draw.trunc(p.name, W - 52), 'SeamRange'):to(W - 48):add(draw.trunc(p.what, 25), 'SeamLabel')
  end
  return r:to(W - 21):add(draw.trunc(p.when or '', 20), 'SeamLabel')
end

--- One typed: a branch, a tag or a commit of the list, or any ref git knows, taken as it is.
---@param root string
---@param T seam.Timeline
---@param over integer the window it sits over
---@param ending boolean is it where the range ends
---@param done fun(x: { range: seam.Range, to: string, to_name?: string })
---@param closed fun()
function M.type(root, T, over, ending, done, closed)
  picker.open {
    title = ending and 'changes up to' or 'changes from',
    noun = 'branches, tags and commits',
    keys = '<CR> pick it, or the ref typed   <Down> <Up> move   <Esc> back',
    over = over,
    col = -1,
    width = api.nvim_win_get_width(over),
    rows = math.min(24, vim.o.lines - 8),
    items = M.list(T),
    node = function()
      return {}
    end,
    row = ref_row,
    zindex = 60,
    pick = function(p, query)
      local q = vim.trim(query or '')
      -- a ref typed that git knows, unless what is picked is that ref
      if q ~= '' and not (p and p.id:sub(1, #q) == q) and M.known(root, q) then
        -- the end is kept as the commit it is now, for a range is of what does not move
        return done { range = { from = q }, to = git(root, { 'rev-parse', '--verify', q .. '^{commit}' }), to_name = q }
      end
      if p then
        done(p)
      end
    end,
    closed = closed,
  }
end

return M
