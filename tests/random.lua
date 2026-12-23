-- Keys nobody chose: those the buffer under the cursor maps, Vim's own motions, a window made
-- smaller, a file written behind seam, pressed at random on a small repository of awkward files
-- (tests/lib/repo.lua) in a Neovim with a screen (tests/lib/child.lua). After each one: no error
-- in Lua or in `:messages`, nothing that stops for <CR>, every window of the screen shown there
-- with its own buffer, no other, your files as they were; and drawn again, the screen is the same.
-- The same seed presses the same keys. The checks run one seed; more of them by hand, after a
-- change to what the screens draw. A row's difference drawn again may be Vim's own scroll and not
-- seam's: SHOW=1 prints the screen it ended on.
--   nvim --headless --clean -l tests/random.lua
--   SEED=7 STEPS=2000 KIND=merge SIZE=120x30 ...   one run: that seed, so many keys, the repository `KIND`
--   SEEDS=50 ...                                   as many runs, from SEED on
--   KEYS='gc J <Tab>' ...                          those alone; SHRINK=1, a run that fails cut to the keys it needs
-- Exits 0 when nothing failed; else says the seed and the keys.
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
local child = dofile(here .. '/lib/child.lua')
local repo = dofile(here .. '/lib/repo.lua')
local env = vim.env

-- as often as they are here
local MOVES = vim.split('j j j j k k G gg <C-d> <C-u> w b e $ 0 5j 3j 12k 9l l h <C-w>l <C-w>l <C-w>h <C-w>k <C-w>w V v % zz <C-e> 4 H M', ' ')
local TYPED = vim.split('s a v e g . t * / ( 日 <Space> <BS> <C-w> <C-u> <CR> <CR> <Esc> <Esc> <C-n> <C-p> <Down> <Tab> <C-s>', ' ')
local SELECTED = vim.split('j k w $ c c <Esc> <Esc> o G', ' ')
-- not keys, what happens around seam: its screen another size, files written, gone or committed
-- behind it, an agent writing in the review, Neovim looked at again
local AROUND = vim.split(
  '@size:150x40 @size:170x45 @size:110x30 @size:80x20 @size:200x50 @edit:src/store.ts @edit:src/review/grade.ts @edit:README.md @rm:src/types.ts @agent @broken @commit @focus',
  ' '
)

-- of its own: math.random is not the same everywhere
local function random(seed)
  local x = (seed * 2654435) % 2147483646 + 1
  return function(n)
    x = x * 48271 % 2147483647
    return x % n + 1
  end
end

local around = {}
function around.size(run, arg)
  local w, h = arg:match '(%d+)x(%d+)'
  run.c:resize(tonumber(w), tonumber(h))
end
function around.edit(run, path)
  run.n = (run.n or 0) + 1
  local file = run.dir .. '/' .. path
  local lines = vim.uv.fs_stat(file) and vim.fn.readfile(file) or {}
  table.insert(lines, math.min(#lines, 3 * run.n) + 1, ('export function added%d(): number {\n  return %d;\n}'):format(run.n, run.n))
  repo.write(run.dir, path, vim.split(table.concat(lines, '\n'), '\n'))
end
function around.rm(run, path)
  os.remove(run.dir .. '/' .. path)
end
function around.agent(run)
  local file = run.dir .. '/.reviews/kept.json'
  local ok, r = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(file), '\n'))
  end)
  if ok and r.threads and r.threads[1] then
    table.insert(r.threads[1].messages, { author = 'agent', text = 'And `grade()` too.' })
    repo.write(run.dir, '.reviews/kept.json', { vim.json.encode(r) })
  end
end
function around.broken(run)
  repo.write(run.dir, '.reviews/broken.json', { '{ "title": "Broken", "sections": [ 1, { } ], "threads": [ {} ] }' })
end
function around.commit(run)
  repo.git(run.dir, 'add', '-A')
  repo.git(run.dir, 'commit', '-qm', 'more', '--allow-empty')
end
function around.focus(run)
  run.c:lua "vim.api.nvim_exec_autocmds('FocusGained', {})"
end

-- a key for what `look` saw
local function choose(rand, look)
  if not look.shown then
    return ':Seam<CR>'
  end
  local mode = look.mode:sub(1, 1)
  if mode == 'i' or mode == 'c' or mode == 'R' then
    return TYPED[rand(#TYPED)]
  elseif mode ~= 'n' then
    local key = SELECTED[rand(#SELECTED)]
    -- Vim's own `c` where seam has none would change the text
    return key == 'c' and not vim.tbl_contains(look.keys, 'c') and '<Esc>' or key
  end
  local n = rand(100)
  if n <= 3 then
    return AROUND[rand(#AROUND)]
  elseif n <= 30 or #look.keys == 0 then
    return MOVES[rand(#MOVES)]
  end
  local key = look.keys[rand(#look.keys)]
  -- closing seam is one key of a hundred
  return key == 'q' and not look.float and n > 40 and 'j' or key
end

-- one run: `steps` keys from `seed`, or `keys` as they are. What went wrong first, nil when
-- nothing did, and the keys up to there. `.` after a key: seam left to finish before the next
local function drive(seed, steps, keys)
  local rand = random(seed)
  local run = { dir = vim.fn.tempname() }
  repo.make(run.dir, env.KIND)
  local cols, rows = (env.SIZE or '170x45'):match '(%d+)x(%d+)'
  run.c = child.new { cwd = run.dir, cols = tonumber(cols), rows = tonumber(rows) }
  local c, pressed, wrong = run.c, {}, nil
  local function one(key)
    pressed[#pressed + 1] = key
    if key == '.' then
      return c:settle()
    end
    local name, arg = key:match '^@(%w+):?(.*)$'
    if name then
      return around[name](run, arg)
    elseif not c:type(key) then
      -- it wants another key: none comes
      c:type '<Esc>'
    end
  end
  local ok, err = pcall(function()
    c:open(run.dir)
    c:settle()
    for i = 1, keys and #keys + 1 or steps + 1 do
      local look = c:look()
      if #look.wrong > 0 then
        wrong = table.concat(look.wrong, '\n')
        return
      elseif i > (keys and #keys or steps) then
        return
      end
      -- what is on the screen is what seam draws from what it knows now: drawn again, the same
      -- (a review's list goes to the first row of what it is on, and scrolls so)
      if look.shown and not look.list and look.columns >= 110 and not look.float and pressed[#pressed] == '.' and look.mode == 'n' then
        -- the rows but the status line and what was said, and the cursor
        local function seen()
          local rows = c:screen()
          rows[#rows] = nil
          rows[#rows] = 'the cursor: '
            .. c:lua [[
            local code = require('seam.state').screen == 'code' and not require('seam.pane').inside()
            return vim.fn.line '.' .. (code and ',' .. vim.fn.col '.' or '')
          ]]
          return rows
        end
        local was = seen()
        c:lua "require('seam.screen').types_landed()"
        c:settle()
        local is = seen()
        for r = 1, #was do
          if was[r] ~= is[r] then
            wrong = ('drawn again the screen is another, row N:\n%d %s\n%d %s'):format(r, was[r], r, is[r])
            return
          end
        end
      end
      if keys then
        -- (`.` with the key before it, as when they were chosen)
        if keys[i] ~= '.' or i == 1 or keys[i - 1] == '.' then
          one(keys[i])
          if keys[i + 1] == '.' then
            one '.'
          end
        end
      else
        one(choose(rand, look))
        if rand(10) <= 6 then
          one '.'
        end
      end
    end
  end)
  if not ok then
    wrong = 'the driver: ' .. tostring(err)
  end
  if env.SHOW then
    pcall(function()
      io.stdout:write(table.concat(c:screen(), '\n') .. '\n')
    end)
  end
  c:close()
  vim.fn.delete(run.dir, 'rf')
  return wrong, pressed
end

-- what went wrong without what differs from run to run: is it the same again?
local function kind_of(wrong)
  return (wrong:gsub('%d+', 'N'):match '[^\n]*')
end

-- the fewest of `keys` that still go wrong the same way, found by leaving out ever smaller runs of them
local function shrink(wrong, keys)
  local want, size = kind_of(wrong), math.floor(#keys / 2)
  while size >= 1 do
    local i, less = 1, false
    while i <= #keys do
      local try = vim.list_slice(keys, 1, i - 1)
      vim.list_extend(try, keys, i + size)
      local w, got = drive(1, 0, try)
      if w and kind_of(w) == want then
        keys, less = got, true
      else
        i = i + size
      end
    end
    size = (size == 1 and less) and 1 or math.floor(size / 2)
  end
  return keys
end

local steps, first = tonumber(env.STEPS) or 300, tonumber(env.SEED) or 1
local failed, seen = 0, {}
for seed = first, first + (tonumber(env.SEEDS) or 1) - 1 do
  local wrong, keys = drive(seed, steps, env.KEYS and vim.split(env.KEYS, '%s+', { trimempty = true }))
  if wrong then
    failed = failed + 1
    local kind = kind_of(wrong)
    if env.SHRINK and not seen[kind] then
      keys = shrink(wrong, keys)
    end
    io.stdout:write(
      ('FAIL SEED=%d STEPS=%d%s after %d keys: %s\n'):format(seed, steps, env.KIND and ' KIND=' .. env.KIND or '', #keys, seen[kind] and kind or wrong)
    )
    if not seen[kind] then
      io.stdout:write("  KEYS='" .. table.concat(keys, ' ') .. "'\n")
    end
    seen[kind] = true
    io.stdout:flush()
  end
end
io.stdout:write(('random: %d keys from seed %d, %d failures\n'):format(steps, first, failed))
vim.cmd(failed == 0 and 'qa!' or 'cquit 1')
