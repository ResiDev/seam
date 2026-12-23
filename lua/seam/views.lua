-- The pane's views: beside the tree every view is a tab; on the code screen
-- two, Code and Types, what is read most there, and the Map aside on its
-- key (on both screens); Uses while a walk of uses is on. Which rows each
-- has something for, the displays it can be shown in, how it draws, and
-- what is under its cursor, for the foot.
-- `st.view` holds the tab chosen, the view aside shown, and each view's
-- display. The diff (D) is no view: Code and Types draw what changed.
local changed_view = require 'seam.views.changed'
local code_view = require 'seam.views.code'
local declared_view = require 'seam.views.declared'
local held = require 'seam.views.held'
local index = require 'seam.index'
local st = require 'seam.state'
local tests_view = require 'seam.views.tests'
local map_view = require 'seam.views.map'
local names_view = require 'seam.views.names'
local types_view = require 'seam.views.types'
local uses_view = require 'seam.views.uses'
local M = {}

---@class seam.View
---@field name string its tab, or its name in the head when aside
---@field tab boolean|nil a tab on every screen; else a tab beside the tree only, aside on its key on the code screen
---@field displays string[] the ways it can be shown, the first by default
---@field displays_of fun(row: seam.ORow): string[]|nil the ways it can be shown for this row, when they depend on it
---@field has fun(row: seam.ORow): boolean
---@field draw fun(out: table[], row: seam.ORow, m: table, display: string, ctx: seam.ViewCtx)
---@field count fun(m: table, row: seam.ORow): string|nil what the pane's head says of the row in this view
---@field nowrap boolean|nil its rows go on right past the pane, scrolled with zl zh, not wrapped
---@field under fun(win: integer, row: seam.ORow, m: table): table|nil what is under the cursor in the pane `win`, for the foot (seam.foot)
---@field label fun(): string|nil its name in the head, when not its name
---@field holds boolean|nil a buffer not seam's, shown itself in the pane (seam.views.held)
---@field cursor (fun(rows: table[]): integer|nil)|nil the row the pane's cursor rests on when it is drawn, in place of its first

---@class seam.ViewCtx
---@field open table<string, boolean> the types opened in place for the row, by key (seam.typesview)
---@field width integer the pane's
---@field height integer|nil the pane's
---@field want integer|nil the rows to draw now, for a view that can go on later; nil for all of them
---@field rest seam.Rest|nil the view's answer: how to draw the rest

---@class seam.ViewState
---@field at string the tab chosen, Code or Types
---@field aside string|nil the view aside shown, by name, until its key again or <Tab>
---@field display table<string, string> each view's display chosen

---@return seam.ViewState
function M.new()
  return { at = 'Code', display = {} }
end

-- the row's own lines changed in the range, with the diff on, or a row gone
local function diffed(row)
  return row.kind == 'gone' or row.kind == 'other' or row.kind == 'test' or (changed_view.on() and changed_view.has(index.model(), row, true))
end

-- a name in the code is seen through its type: its Code is the type's;
-- one with no repo type has only Types
local function as_type(row)
  return row.kind == 'name' and row.as_type or row
end
local function typed(row)
  return row.kind ~= 'name' or row.as_type ~= nil
end

-- a value's row seen as its name where it is declared, as the code screen
-- sees a name: its type as written, else as the TypeScript server says
local function as_name(row, m)
  local node = row.kind == 'fn' and m.graph and m.graph.nodes[row.id]
  if not (node and node.kind == 'value') then
    return row
  end
  local l = require('seam.code').file(node.path).lines[node.line] or ''
  local s = l:find('%f[%w_$]' .. vim.pesc(node.name) .. '%f[^%w_$]')
  local n = s and require('seam.names').at(m, node.path, node.line, s - 1)
  return n and { kind = 'name', key = row.key, n = n, from = node.path, path = node.path } or row
end

-- a row that is a list of declarations, not one of them
local function listed(row)
  return row.kind == 'file' or row.kind == 'dir'
end

---@type seam.View[]
M.list = {
  {
    name = 'Code',
    tab = true,
    gone = true,
    displays = { 'code' },
    has = function(row)
      if row.kind == 'dir' then
        return changed_view.on() and changed_view.has(index.model(), row, true)
      end
      return typed(row)
    end,
    draw = function(out, row, m, _, ctx)
      local x = as_type(row)
      -- a file's or a folder's code, where the tree's keys leave some of it out: which they are, as
      -- the Outline has it
      if changed_view.narrowed(m, x) then
        declared_view.bar(out, x)
      end
      if diffed(x) then
        return changed_view.draw(out, x, m, ctx)
      end
      code_view.draw(out, x, m)
    end,
    -- with the diff on, its first change: all of the code is there, and that may be far down
    cursor = function(out)
      for i, r in ipairs(out) do
        if r.meta and r.meta.change then
          return i
        end
      end
    end,
    count = function(m, row)
      return changed_view.on() and changed_view.count(m, as_type(row)) or nil
    end,
    under = function(win, _, m)
      return code_view.at_cursor(win, m)
    end,
  },
  {
    name = 'Outline',
    tab = true,
    displays = { 'outline' },
    has = function(row)
      if row.rest then
        return false
      elseif row.files then
        return vim.iter(row.files):any(require('seam.changes').is_ts)
      end
      return listed(row) or row.kind == 'fn' or row.kind == 'type'
    end,
    draw = declared_view.draw,
    cursor = declared_view.cursor,
    count = function(m, row)
      return changed_view.on() and changed_view.count(m, row) or nil
    end,
    under = function(win, _, m)
      return code_view.at_cursor(win, m)
    end,
  },
  {
    name = 'Types',
    tab = true,
    displays = { 'types' },
    -- what one function or name takes, gives and is; a file's and a folder's are their Outline
    has = function(row)
      return not listed(row)
    end,
    draw = function(out, row, m, _, ctx)
      ctx.diff = changed_view.on()
      -- on the code screen, what the server says of the name at its level first
      local lead = require('seam.told').rows(row)
      row = as_name(row, m)
      if row.kind == 'name' then
        names_view.draw(out, row, m, ctx)
      else
        types_view.draw(out, row, m, ctx)
      end
      for i = #lead, 1, -1 do
        table.insert(out, 1, lead[i])
      end
    end,
    count = function(m, row)
      return changed_view.on() and changed_view.count(m, as_type(row)) or nil
    end,
    under = function(win, row, m)
      return types_view.at_cursor(win, m, row.from or row.path)
    end,
  },
  {
    name = 'Map',
    displays = map_view.DISPLAYS,
    displays_of = map_view.displays,
    -- the head lists them all, the one shown bold
    list = true,
    -- a drawing: a row past the pane goes on right, not under itself
    nowrap = true,
    has = function(row)
      return map_view.has(index.model(), row)
    end,
    draw = map_view.draw,
    count = map_view.count,
    under = function()
      return require('seam.map.keys').under()
    end,
  },
  {
    name = 'Tests',
    tab = true,
    displays = { 'all' },
    displays_of = tests_view.displays,
    has = tests_view.has,
    draw = tests_view.draw,
  },
  {
    -- there while a walk of uses is on the code screen, whatever the row
    name = 'Uses',
    tab = true,
    displays = { 'uses' },
    nowrap = true,
    has = uses_view.has,
    draw = uses_view.draw,
    cursor = uses_view.cursor,
  },
  {
    name = held.NAME,
    label = held.label,
    tab = true,
    gone = true,
    holds = true,
    displays = { 'buffer' },
    has = function()
      return held.buf() ~= nil
    end,
    draw = function() end,
  },
}

--- `v`'s name in the head and the status line.
---@param v seam.View
---@return string
function M.label(v)
  return v.label and v.label() or v.name
end

M.under = code_view.under

local function find(list, name)
  for _, v in ipairs(list) do
    if v.name == name then
      return v
    end
  end
end

-- a row whose code the left of the code screen is already showing, its changes inline with the
-- diff on: its Map in Code's place, what it is built from and used by, so the pane never says the
-- left over again; one with no Map its other tabs, and Code only when it has nothing else
local function beside_own(row, list)
  if not (row and row.own) then
    return list
  end
  local map = find(list, 'Map')
  local out = { map }
  for _, v in ipairs(list) do
    if v ~= map and v.name ~= 'Code' then
      out[#out + 1] = v
    end
  end
  return #out > 0 and out or list
end

--- The views that have something for `row`, in the tabs' order.
---@param row seam.ORow|nil
---@return seam.View[]
function M.of(row)
  local out = {}
  for _, v in ipairs(M.list) do
    -- a row gone has only what it was, a file not TypeScript and a test only their lines
    if row and ((row.kind ~= 'gone' and row.kind ~= 'other' and row.kind ~= 'test') or v.gone) and v.has(row) then
      out[#out + 1] = v
    end
  end
  return beside_own(row, out)
end

--- The ways `v` can be shown for `row`.
---@param v seam.View
---@param row seam.ORow|nil
---@return string[]
function M.displays(v, row)
  return row and v.displays_of and v.displays_of(row) or v.displays
end

--- Is `v` a tab on the screen shown: every view beside the tree, Code and
--- Types on the code screen.
---@param v seam.View
---@return boolean
function M.is_tab(v)
  -- the Map a tab on the code screen too
  return true
end

--- The view shown for `row` and its display: the view aside when the row
--- has it, else the tab chosen when it is a tab here, else the first tab,
--- else the first view aside the row has.
---@param row seam.ORow|nil
---@param sv seam.ViewState
---@return seam.View|nil, string|nil
function M.shown(row, sv)
  local list = M.of(row)
  local v = sv.aside and find(list, sv.aside)
  if not v then
    -- a file has no Types of its own but its Outline, a name in the code no Outline but its Types
    local at = find(list, sv.at) or sv.at == 'Types' and find(list, 'Outline') or sv.at == 'Outline' and find(list, 'Types')
    v = at and M.is_tab(at) and at or nil
  end
  -- the first tab
  if not v then
    for _, x in ipairs(list) do
      if M.is_tab(x) then
        v = x
        break
      end
    end
  end
  v = v or list[1]
  if not v then
    return nil
  end
  local ds = M.displays(v, row)
  local d = sv.display[v.name]
  return v, vim.tbl_contains(ds, d) and d or ds[1]
end

--- The tabs `row` has on the screen shown.
---@param row seam.ORow|nil
---@return seam.View[]
function M.tabs(row)
  return vim.tbl_filter(M.is_tab, M.of(row))
end

--- Does `<Tab>` act: a view aside shown, or more than one tab?
---@param row seam.ORow|nil
---@param sv seam.ViewState
---@return boolean
function M.can_step(row, sv)
  local v = M.shown(row, sv)
  return v ~= nil and ((not M.is_tab(v) and #M.tabs(row) > 0) or #M.tabs(row) > 1)
end

--- `<Tab>`: from a view aside back to the tab chosen; on a tab,
--- the next one, or with `d` -1 the one before, round the ends. False when
--- nothing changed.
---@param row seam.ORow|nil
---@param sv seam.ViewState
---@param d? integer
---@return boolean
function M.step(row, sv, d)
  local v = M.shown(row, sv)
  if not v then
    return false
  end
  sv.aside = nil
  if not M.is_tab(v) then
    return M.shown(row, sv) ~= v
  end
  local tabs = M.tabs(row)
  if #tabs < 2 then
    return false
  end
  local i = 1
  for k, t in ipairs(tabs) do
    if t == v then
      i = k
    end
  end
  local to = tabs[(i - 1 + (d or 1)) % #tabs + 1].name
  -- the Map in Code's place is Code chosen: the next name the cursor is on shows its code
  sv.at = to == 'Map' and row.own and not find(tabs, 'Code') and 'Code' or to
  return true
end

--- The view aside called `name` on the row, if it has it.
---@param row seam.ORow|nil
---@param name string
---@return seam.View|nil
function M.has(row, name)
  local v = find(M.of(row), name)
  return v and not v.tab and v or nil
end

--- The view's next display, or the one before. False when it has one.
---@param row seam.ORow|nil
---@param sv seam.ViewState
---@param d integer
---@return boolean
function M.step_display(row, sv, d)
  local v, now = M.shown(row, sv)
  local ds = v and M.displays(v, row) or {}
  if #ds < 2 then
    return false
  end
  local i = vim.fn.index(ds, now) + 1
  sv.display[v.name] = ds[(i - 1 + d) % #ds + 1]
  return true
end

return M
