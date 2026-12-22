-- Where a range of changes can start, git's say. The range always ends at the
-- working tree, so what a branch adds to the choice is the commit where the one
-- checked out left it: branches left at the same commit are one place, and one
-- left at HEAD is none. The first-parent commits lie between the places, the
-- newest first, so each row further down the list is a longer range.
local picker = require 'seam.picker'
local draw = require 'seam.draw'
local api = vim.api
local M = {}

-- the tree with nothing in it, which the first commit is compared with
local EMPTY = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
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

---@class seam.Commit
---@field hash string
---@field from string its parent: the range that starts with this commit
---@field subject string
---@field when string
---@field n integer how many commits that range holds

---@class seam.Place
---@field from string the commit the branches were left at
---@field names string[] those branches, the main one first
---@field when string
---@field n integer how many commits since
---@field commits seam.Commit[] those the place before this one does not hold

---@class seam.RefBranch
---@field name string
---@field main boolean
---@field remote boolean
---@field at string its tip
---@field when integer its last commit
---@field from string|nil where it was left; nil when that was not asked

---@class seam.Timeline
---@field commits seam.Commit[]
---@field places seam.Place[] the nearest first
---@field branches seam.RefBranch[]
---@field tags { name: string, at: string }[]
---@field head string

-- the branches in the order a place names them: the main one, those here before a
-- remote's, a plain name before a `kind/name`, the last worked on first
local function by_name(a, b)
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
  if a.when ~= b.when then
    return a.when > b.when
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
    '--format=%(refname)%09%(objectname)%09%(*objectname)%09%(committerdate:unix)%09%(symref)',
    'refs/heads',
    'refs/remotes',
    'refs/tags',
  })
  local locals = {}
  for line in out:gmatch '[^\n]+' do
    local full, at, peeled, when, symref = line:match '^(.-)\t(.-)\t(.-)\t(.-)\t(.*)$'
    if full and full:match '^refs/tags/' then
      tags[#tags + 1] = { name = full:sub(11), at = peeled ~= '' and peeled or at }
    elseif full and symref == '' and full ~= current then
      local remote = full:match '^refs/remotes/' ~= nil
      local name = full:gsub('^refs/%a+/', '')
      locals[name] = locals[name] or not remote
      branches[#branches + 1] = { name = name, remote = remote, at = at, when = tonumber(when) or 0 }
    end
  end
  if main == '' or not (locals[main] or git(root, { 'rev-parse', '--verify', '--quiet', 'refs/remotes/origin/' .. main }) ~= '') then
    main = locals.main and 'main' or 'master'
  end
  for _, b in ipairs(branches) do
    b.main = b.name == main or (b.remote and b.name == 'origin/' .. main)
  end
  table.sort(branches, by_name)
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
      commits[#commits + 1] = { hash = hash, from = parents:match '^%x+' or EMPTY, when = when, subject = subject, n = #commits + 1 }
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
        p = { from = b.from, names = {}, commits = {} }
        at[b.from], places[#places + 1] = p, p
      end
      -- a remote's branch is not named again beside the one here
      if not (b.remote and vim.list_contains(p.names, (b.name:gsub('^[^/]+/', '')))) then
        p.names[#p.names + 1] = b.name
      end
    end
  end
  if #places > 0 then
    -- a branch merged in was left at a commit that is none of these: git counts for every place
    local counts, args = {}, { 'log', '--no-walk=unsorted', '--format=%H%x09%cr' }
    for i, p in ipairs(places) do
      counts[i] = start(root, { 'rev-list', '--first-parent', '--count', p.from .. '..HEAD' })
      args[#args + 1] = p.from
    end
    for line in git(root, args):gmatch '[^\n]+' do
      local hash, when = line:match '^(.-)\t(.*)$'
      if at[hash] then
        at[hash].when = when
      end
    end
    for i, p in ipairs(places) do
      p.n, p.i = tonumber(said(counts[i])) or 0, i
    end
    table.sort(places, function(a, b)
      if a.n ~= b.n then
        return a.n < b.n
      end
      return a.i < b.i
    end)
  end
  local last = places[#places]
  if #commits < COMMITS and (not last or last.n < #commits) then
    places[#places + 1] = { from = EMPTY, names = {}, commits = {}, n = #commits, when = commits[#commits].when }
  end
  local i = 1
  for _, p in ipairs(places) do
    while commits[i] and i <= p.n do
      p.commits[#p.commits + 1] = commits[i]
      i = i + 1
    end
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
---@field range seam.Range what picking it shows
---@field what string where it is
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
  local out = { { id = 'HEAD', name = 'HEAD', used_by = 0, range = { from = 'HEAD' }, what = 'the last commit', note = T.commits[1].subject } }
  for _, b in ipairs(T.branches) do
    if b.from then
      local n = n_at[b.from] or 0
      out[#out + 1] = {
        id = b.name,
        name = b.name,
        used_by = 0,
        range = b.from == T.head and { from = 'HEAD' } or { from = b.from, name = b.name },
        what = n == 0 and 'no commit since' or 'left ' .. draw.plural(n, 'commit') .. ' ago',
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
      what = n and ('tag, %s ago'):format(draw.plural(n, 'commit')) or 'tag',
      note = '',
    }
  end
  for _, c in ipairs(T.commits) do
    out[#out + 1] = {
      id = c.hash,
      name = c.hash:sub(1, 9) .. ' ' .. c.subject,
      used_by = 0,
      range = { from = c.from, name = M.last(c.n) },
      what = c.when,
      note = c.subject,
      commit = true,
    }
  end
  return out
end

-- a ref's row: its name, where it is, its subject
local function ref_row(p, W)
  local r = draw.row():add '  '
  if p.commit then
    r:add(p.id:sub(1, 9), 'SeamLabel'):add '  '
    return r:add(draw.trunc(p.note, W - 34), 'SeamText'):to(W - 20):add(draw.trunc(p.what, 19), 'SeamLabel')
  end
  return r:add(draw.trunc(p.name, W - 34), 'SeamRange'):to(W - 28):add(draw.trunc(p.what, 27), 'SeamLabel')
end

--- One typed: a branch, a tag or a commit of the list, or any ref git knows, taken as it is.
---@param root string
---@param T seam.Timeline
---@param over integer the window it sits over
---@param done fun(r: seam.Range)
---@param closed fun()
function M.type(root, T, over, done, closed)
  picker.open {
    title = 'changes since',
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
        return done { from = q }
      end
      if p then
        done(p.range)
      end
    end,
    closed = closed,
  }
end

return M
