-- What the tree asks of a review: its goals (a goal is a section with chunks, numbered as the
-- review numbers them; its groups are its claims), its chunks by file, by folder and by the lines
-- of a function, and its open threads counted the same ways. A chunk with no lines, a file a
-- group lists, is its whole file: every function and type in it.
local outline = require 'seam.outline'
local rdoc = require 'seam.review.doc'
local st = require 'seam.state'
local M = {}

local cache

--- The goals of `doc` and its chunks by file and by folder, built once for a review and a graph.
---@param doc table|nil
---@param m table|nil the model
function M.get(doc, m)
  if not (doc and doc.sections and m) then
    return nil
  end
  if cache and cache.doc == doc and cache.rev == doc._rev and cache.graph == m.graph then
    return cache
  end
  local G = { doc = doc, rev = doc._rev, graph = m.graph, goals = {}, byfile = {}, bydir = {} }
  for si, sec in ipairs(doc.sections) do
    local goal
    for _, grp in ipairs(sec.groups or {}) do
      local group
      for ci, ch in ipairs(grp.chunks or {}) do
        if ch.file then
          if not goal then
            goal = { n = #G.goals + 1, si = si, title = sec.title or '?', groups = {} }
            G.goals[goal.n] = goal
          end
          if not group then
            group = { g = #goal.groups + 1, title = grp.title or '?', entries = {} }
            goal.groups[group.g] = group
          end
          local s, e = 1, nil
          if ch.lines then
            s, e = rdoc.lines_now(st.root, doc, ch)
          end
          local en = {
            n = goal.n,
            g = group.g,
            si = si,
            file = ch.file,
            s = s,
            e = ch.lines and (e or s) or math.huge,
            whole = not ch.lines,
            title = group.title,
            goal = goal.title,
            key = ('chunk:%s:%d:%s'):format(grp.id, ci, ch.file),
          }
          table.insert(group.entries, en)
          G.byfile[ch.file] = G.byfile[ch.file] or {}
          table.insert(G.byfile[ch.file], en)
          local dir = ch.file:match '^(.+)/[^/]+$'
          while dir and dir ~= '' do
            G.bydir[dir] = G.bydir[dir] or {}
            table.insert(G.bydir[dir], en)
            dir = dir:match '^(.+)/[^/]+$'
          end
        end
      end
    end
  end
  cache = G
  return G
end

local function over(list, s, e)
  local out = {}
  s = s or 1
  e = e or s
  for _, en in ipairs(list or {}) do
    if en.e >= s and en.s <= e then
      out[#out + 1] = en
    end
  end
  return #out > 0 and out or nil
end

--- Those of the active review.
function M.active(m)
  return M.get(st.review and st.review.doc, m)
end

--- The chunks row `x` holds: a folder's, a file's, a function's or type's by its lines.
function M.chunks(G, m, x)
  if not (G and x) then
    return nil
  end
  if x.kind == 'dir' then
    return x.item and G.bydir[outline.full(x.item)]
  elseif x.kind == 'file' or x.kind == 'other' then
    return G.byfile[x.path]
  elseif x.kind == 'type' or (x.kind == 'test' and x.line) then
    return over(G.byfile[x.path], x.line, x.end_line)
  elseif x.kind == 'fn' then
    local id = x.id
    if x.key then
      id = x.key:match '^f:[^\n]*\n([^\n]*)$'
    end
    local n = id and m.graph and m.graph.nodes[id]
    return n and over(G.byfile[n.path], n.line, n.end_line)
  end
end

--- Count open threads in `doc` per file, folder prefix, and graph function node (for Seam Tree
--- badges), each by whose move it is: `{ you = n, waiting = n }`.
---@param doc table|nil
---@param m table|nil
---@return { files: table<string, table>, dirs: table<string, table>, fns: table<string, table> }
function M.open_threads(doc, m)
  local res = { files = {}, dirs = {}, fns = {} }
  if not (doc and doc.threads) then
    return res
  end
  local by_file_nodes = {}
  if m and m.graph and m.graph.nodes then
    for _, n in pairs(m.graph.nodes) do
      if n.path and n.kind ~= 'module' and not n.test then
        by_file_nodes[n.path] = by_file_nodes[n.path] or {}
        by_file_nodes[n.path][#by_file_nodes[n.path] + 1] = n
      end
    end
  end
  for _, t in ipairs(doc.threads) do
    if (t.status or 'open') == 'open' and t.file then
      local mv = rdoc.whose_move(t)
      local function count(of, k)
        of[k] = of[k] or { you = 0, waiting = 0 }
        of[k][mv] = (of[k][mv] or 0) + 1
      end
      count(res.files, t.file)
      -- Propagate to every ancestor directory
      local dir = t.file:match '^(.+)/[^/]+$'
      while dir and dir ~= '' do
        count(res.dirs, dir)
        dir = dir:match '^(.+)/[^/]+$'
      end
      -- Match smallest enclosing function/component node if anchored to lines
      local s, e = rdoc.thread_range(t, t.file)
      if s and by_file_nodes[t.file] then
        local best = nil
        for _, n in ipairs(by_file_nodes[t.file]) do
          local ns = n.line or 1
          local ne = n.end_line or ns
          if (e or s) >= ns and s <= ne then
            if not best or (ne - ns) < ((best.end_line or best.line) - best.line) then
              best = n
            end
          end
        end
        if best then
          count(res.fns, best.id)
        end
      end
    end
  end
  return res
end

-- Resolve a file + line (or chunk range [s, e] with optional label) to a seam ORow.
-- For a chunk range, prefers a symbol matching `label`, or a single node covering the chunk,
-- rather than grabbing an incidental 1-line `const` that happens to sit on `s`.
function M.row(m, path, line, end_line, label)
  local g = m and m.graph
  local s = line or 1
  local e = (end_line and end_line >= s) and end_line or s
  local is_range = end_line ~= nil and e > s
  local want_name = label and (label:match '^<([%a_$][%w_$]*)' or label:match '^([%a_$][%w_$]*)') or nil

  local best = nil
  if g and g.nodes then
    local file_nodes = {}
    for _, n in pairs(g.nodes) do
      if n.path == path and n.kind ~= 'module' and not n.test then
        file_nodes[#file_nodes + 1] = n
      end
    end

    -- 1. If a chunk label names a symbol whose span overlaps [s, e], prefer it
    if want_name then
      for _, n in ipairs(file_nodes) do
        local ns = n.line or 1
        local ne = n.end_line or ns
        if n.name == want_name and ne >= s and ns <= e then
          best = n
          break
        end
      end
    end

    -- 2. Otherwise match by span
    if not best then
      if is_range then
        -- Prefer the tightest node that fully encloses [s, e]
        for _, n in ipairs(file_nodes) do
          local ns = n.line or 1
          local ne = n.end_line or ns
          if ns <= s and ne >= e then
            if not best or (ne - ns) < ((best.end_line or best.line) - best.line) then
              best = n
            end
          end
        end
        -- Or a primary function/component covering most (>= 60%) of the chunk
        if not best then
          local chunk_len = e - s + 1
          local best_ov = 0
          for _, n in ipairs(file_nodes) do
            local ns = n.line or 1
            local ne = n.end_line or ns
            local ov = math.min(ne, e) - math.max(ns, s) + 1
            if ov > best_ov and ov >= chunk_len * 0.6 then
              best, best_ov = n, ov
            end
          end
        end
      else
        for _, n in ipairs(file_nodes) do
          local ns = n.line or 1
          local ne = n.end_line or ns
          if s >= ns and s <= ne then
            if not best or (ne - ns) < ((best.end_line or best.line) - best.line) then
              best = n
            end
          end
        end
      end
    end
  end
  if best then
    return { kind = 'fn', id = best.id, path = best.path, key = 'f:' .. best.path .. '\n' .. best.id }
  end
  return { kind = 'file', path = path, key = 'f:' .. path }
end

--- The seam ORow a chunk is about: the function its lines sit in, as M.row finds it; its file
--- when it has no lines, being all of it.
---@param m table|nil the model
---@param chunk table
function M.chunk_row(m, chunk)
  if not chunk.lines then
    return { kind = 'file', path = chunk.file, key = 'f:' .. chunk.file }
  end
  local s, e = rdoc.lines_now(st.root, st.review and st.review.doc, chunk)
  return M.row(m, chunk.file, s, e, chunk.label)
end

return M
