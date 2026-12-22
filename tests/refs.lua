-- What a range can start from, on a repository written here: HEAD, where the branch left the main
-- one, the commits, then the branches, those here before a remote's.
--   nvim -l tests/refs.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
local refs = require 'seam.refs'

local failures, checks = {}, 0
local function eq(got, want, what)
  checks = checks + 1
  if not vim.deep_equal(got, want) then
    failures[#failures + 1] = what
    io.stdout:write('FAIL ' .. what .. ': want ' .. vim.inspect(want):gsub('%s+', ' ') .. '  (got ' .. vim.inspect(got):gsub('%s+', ' ') .. ')\n')
  end
end

local repo = vim.fn.tempname()
vim.fn.mkdir(repo, 'p')
-- a day a commit, so the newest is never a tie
local day = 0
local function git(...)
  local r = vim
    .system({ 'git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'init.defaultBranch=main', ... }, {
      text = true,
      env = { GIT_COMMITTER_DATE = ('2026-01-%02dT12:00:00Z'):format(day + 1) },
    })
    :wait()
  assert(r.code == 0, r.stderr)
  return vim.trim(r.stdout)
end
local function commit(what)
  day = day + 1
  git('commit', '-q', '--allow-empty', '-m', what)
  return git('rev-parse', 'HEAD')
end
local function list()
  return vim.tbl_map(function(r)
    return { r.what:match '^commit' or r.what, r.what:match '^commit' and r.note or r.name:match '^%S+' }
  end, refs.list(repo))
end

git('init', '-q')
commit 'one'
local two = commit 'two'
eq(refs.base(repo), nil, 'on the main branch there is no place it left it')
eq(list(), { { 'the last commit', 'HEAD' }, { 'commit', 'one' }, { 'branch', 'main' } }, 'on main: HEAD, the commits before it, the branches')

git('checkout', '-q', '-b', 'work')
commit 'three'
commit 'four'
git('update-ref', 'refs/remotes/origin/other', two)
eq({ refs.base(repo) }, { two:sub(1, 9), 'main' }, 'on a branch: the commit it left main at')
eq(list(), {
  { 'the last commit', 'HEAD' },
  { 'where it left main', 'main' },
  { 'commit', 'three' },
  { 'commit', 'two' },
  { 'commit', 'one' },
  { 'branch', 'work' },
  { 'branch', 'main' },
  { 'branch', 'origin/other' },
}, 'the commits before the branches, those here before a remote’s')
eq(refs.known(repo, 'HEAD~2'), true, 'a ref typed that git knows')
eq(refs.known(repo, 'nothing'), false, 'and one it does not')

vim.fn.delete(repo, 'rf')
io.stdout:write(('refs: %d checks, %d failures\n'):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
