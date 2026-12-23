-- Where a range can start, on a repository written here: the commits, the places other branches
-- were left at, and the rows they make.
--   nvim -l tests/refs.lua
-- Exits 0 when nothing failed.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root)
local refs = require 'seam.refs'
local since = require 'seam.since'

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
-- each place: its branches, how many commits since, and the commits under it
local function places()
  return vim.tbl_map(function(p)
    return {
      p.names,
      p.n,
      vim.tbl_map(function(c)
        return c.subject
      end, p.commits),
    }
  end, refs.timeline(repo).places)
end

git('init', '-q')
eq(refs.timeline(repo), nil, 'no commit: nothing to start from')
commit 'one'
local two = commit 'two'
eq(places(), { { {}, 2, { 'two', 'one' } } }, 'one branch: the first commit, and all of them under it')
local first = refs.timeline(repo).commits[2]
eq(
  { first.subject, #first.from, vim.fn.system { 'git', '-C', repo, 'diff', '--name-only', first.from } },
  { 'one', 40, '' },
  'the first commit has something git can compare it with'
)

git('checkout', '-q', '-b', 'work')
for _, b in ipairs { 't3/a', 't3/b', 'old' } do
  git('branch', b)
end
local three = commit 'three'
git('branch', 'stacked')
commit 'four'
for _, b in ipairs { 'here', 't3/here' } do
  git('branch', b)
end
eq(
  places(),
  { { { 'stacked' }, 1, { 'four' } }, { { 'main', 'old', 't3/a', 't3/b' }, 2, { 'four', 'three' } }, { {}, 4, { 'four', 'three', 'two', 'one' } } },
  'branches left at one commit are one place, between equals the main one named first; those at HEAD none; all the commits since under each'
)

-- a branch gone its own way since is where it was left, not its last commit
git('checkout', '-q', 'main')
local five = commit 'five'
git('update-ref', 'refs/remotes/origin/main', five)
git('update-ref', 'refs/remotes/origin/other', two)
git('checkout', '-q', 'work')
eq(
  places()[1],
  { { 'main', 'old', 't3/a', 't3/b', 'origin/other' }, 2, { 'four', 'three' } },
  'the one last worked on first, though left longer ago; a remote’s not named twice'
)
eq(places()[2][1], { 'stacked' }, 'then the one worked on before it')
eq(refs.timeline(repo).places[1].when, git('log', '-1', '--format=%cr', 'main'), 'dated by the last commit in the branch, not the one it was left at')
eq(refs.timeline(repo).places[1].from, two, 'and the range is from the commit it was left at')

-- the names
local T = refs.timeline(repo)
local function named(id)
  for _, r in ipairs(refs.list(T)) do
    if r.id == id then
      return { r.range.from, r.range.name, r.what }
    end
  end
end
eq(refs.list(T)[1].id, 'HEAD', 'HEAD first')
eq(named 't3/b', { two, 't3/b', '2 commits since' }, 'every branch can be typed')
eq(named 't3/here', { 'HEAD', nil, 'no commit since' }, 'one at HEAD too')
eq(named(three), { two, 'the last 2 commits', '' }, 'a commit is picked with what it changed')
eq(refs.known(repo, 'HEAD~2'), true, 'a ref typed that git knows')
eq(refs.known(repo, 'nothing'), false, 'and one it does not')

-- merged in: from where it was last left, only the commits here it has not
git('merge', '-q', '--no-edit', '-m', 'merge main', 'main')
local merged = refs.timeline(repo).places[1]
eq(
  { merged.from, merged.names, merged.n },
  { five, { 'main' }, 3 },
  'the main one merged in: from the commit merged, past the merge and what was here before it'
)

-- the rows
T = { places = T.places, commits = T.commits }
local function kinds(open)
  return vim.tbl_map(function(x)
    return x.kind == 'head' and 'HEAD' or x.kind == 'place' and refs.place_name(x.place) or x.commit.subject
  end, since.rows(T, open))
end
eq(kinds {}, { 'HEAD', 'main', 'stacked', 'the first commit' }, 'closed: a row a place')
eq(kinds { [two] = true }, { 'HEAD', 'main', 'four', 'three', 'stacked', 'the first commit' }, 'open: the commits since under it')
local rows = since.rows(T, { [two] = true })
local four, one = T.commits[1].hash, T.commits[4].hash
eq(since.left_out(T, rows, 2, rows[2].range), {}, 'a place leaves none of its commits out')
eq(since.left_out(T, rows, 3, rows[3].range), { 4 }, 'a commit those before it, and no other place')
eq(since.left_out(T, rows, 4, rows[4].range), {}, 'the last of them none')
eq(since.left_out(T, rows, 4, { from = two, to = three }), { 3 }, 'one that ends at a commit those after it')

-- one end picked, the other as it was
local function joined(now, x, ending)
  local r, turned = since.joined(T, now, x, ending, function(a, b)
    return refs.is_before(repo, a, b)
  end)
  return { r.from, r.to, r.name or false, turned }
end
eq(
  joined({ from = 'HEAD' }, { range = {}, to = five, left = two }, true),
  { two, five, false, 'branch' },
  'a branch gone its own way: all of it since it was left'
)
eq(joined({ from = two, name = 'main' }, { range = {}, to = five, left = two }, true), { two, five, 'main' }, 'or from the start, when it comes after that')
eq({ rows[2].to, rows[2].left }, { five, two }, 'a branch picked for the end ends at its own last commit')
local from_main, to_three = { from = two, name = 'main' }, { from = two, name = 'main', to = three }
eq(joined(from_main, rows[4], true), { two, three, 'main' }, 'an end after the start: the start stays')
eq(joined({ from = two, name = 'the last 2 commits' }, rows[4], true), { two, three, false }, 'the last commits are the last no more')
eq(joined({ from = 'HEAD' }, rows[4], true), { three .. '^', three, false, 'alone' }, 'an end at or before the start: that commit alone')
eq(joined(to_three, rows[1], true), { two, nil, 'main' }, 'the end back at the working tree')
eq(joined(to_three, rows[4], false), { two, three, false }, 'a start before the end: the end stays')
eq(joined(to_three, rows[3], false), { three, nil, 'the last commit', 'open' }, 'one at or after it: the end is let go')
eq(joined(to_three, rows[6], false), { refs.EMPTY, three, 'the first commit' }, 'from the first commit on')
eq(joined({ from = 'HEAD' }, rows[6], true), { refs.EMPTY, one, false, 'alone' }, 'the first commit alone')
eq(joined({ from = 'HEAD~2' }, rows[3], true), { 'HEAD~2', four, false }, 'a start typed: git is asked')
eq(refs.is_before(repo, two, three), true, 'git: before')
eq(refs.is_before(repo, three, three), false, 'git: not before itself')
eq(refs.is_before(repo, four, three), false, 'git: nor after')

vim.fn.delete(repo, 'rf')
io.stdout:write(('refs: %d checks, %d failures\n'):format(checks, #failures))
os.exit(#failures == 0 and 0 or 1)
