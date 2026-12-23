-- The highlight groups, and each package's hue: assigned once, stored with the
-- repo's index, so a package keeps its colour between sessions.
local api = vim.api
local st = require 'seam.state'
local M = {}

local HUES = { '#7aa2f7', '#9ece6a', '#ff9e64', '#bb9af7', '#1abc9c', '#7dcfff', '#e0af68', '#f7768e' }
local GREY = { name = 'SeamHueGrey', bar = 'SeamBarGrey', under = 'SeamUnderGrey' }

function M.setup()
  local function s(n, o)
    api.nvim_set_hl(0, n, o)
  end
  s('SeamTitle', { fg = '#7aa2f7', bold = true })
  s('SeamSection', { fg = '#b4bdf0', bold = true })
  s('SeamName', { fg = '#c0caf5' })
  s('SeamBold', { fg = '#c0caf5', bold = true })
  s('SeamText', { fg = '#a9b1d6' })
  s('SeamPunct', { fg = '#89ddff' })
  s('SeamPath', { fg = '#737aa2' })
  -- three steps quieter than the text, 4.1, 3.7 and 2.8 to 1 on the night ground; these are read as
  -- words too, a folder or a count, so the last is no darker than a comment in the code
  s('SeamLabel', { fg = '#69729f' })
  s('SeamDim', { fg = '#565f89' })
  s('SeamLit', { bg = '#2b3a63' })
  -- a goal lit on the tree: its rows lit, the others dim, its number in the bar
  s('SeamGoalLit', { bg = '#25315a' })
  s('SeamGoalLitCur', { bg = '#3a4d8a' })
  s('SeamGoalBold', { bold = true })
  s('SeamGoalDim', { fg = '#565f89' })
  s('SeamGoalNum', { fg = '#7aa2f7', bold = true })
  s('SeamGoalNumOff', { fg = '#737aa2' })
  -- the Changes tab: a goal's title over what changed, the file, the folder, each a step down
  s('SeamGoalTitle', { fg = '#eef1ff', bold = true })
  s('SeamGoalFile', { fg = '#8189b0' })
  s('SeamGoalDir', { fg = '#565f89' })
  -- a value's type after its name, dim and upright; a value's later uses, their lines and the names on them
  s('SeamVirt', { fg = '#737aa2' })
  s('SeamUseLine', { bg = '#222840' })
  s('SeamUseName', { bg = '#33406a' })
  s('SeamUse', { underline = true, sp = '#c0caf5' })
  s('SeamProseRef', { fg = '#89ddff', underline = true, sp = '#7aa2f7' })
  -- what a review says of the code: its mark by the line number, the note beside on a float of
  -- its own colour, the lines it is said of lit faintly while it shows
  s('SeamNoteMark', { fg = '#bb9af7', bold = true })
  -- a step's words in the margin right of its code, the name one is about before it
  s('SeamMargin', { fg = '#9aa5ce' })
  s('SeamMarginName', { fg = '#c0caf5', bold = true })
  s('SeamNote', { fg = '#c0caf5', bg = '#1f2335' })
  s('SeamNoteBorder', { fg = '#565f89', bg = '#1f2335' })
  s('SeamNoteRange', { bg = '#2a2540' })
  s('SeamTab', { fg = '#c0caf5', bg = '#3b4261', bold = true })
  -- the keys: lit, their word dim, a dim bar between groups; the status line's own on its background
  s('SeamKey', { fg = '#7aa2f7', bold = true })
  s('SeamKeyWord', { fg = '#737aa2' })
  s('SeamStatusKey', { fg = '#7aa2f7', bg = '#16161e', bold = true })
  s('SeamStatusKeyWord', { fg = '#737aa2', bg = '#16161e' })
  s('SeamStatusSep', { fg = '#3b4261', bg = '#16161e' })
  -- where a name lives: another file underlined in the text's colour, another package in its hue
  s('SeamUnder', { underline = true })
  s('SeamGutter', { fg = '#4f5679' })
  s('SeamUnread', { fg = '#f7768e' })
  s('SeamMode', { fg = '#1a1b26', bg = '#7aa2f7', bold = true })
  s('SeamStatus', { fg = '#a9b1d6', bg = '#16161e' })
  s('SeamSep', { fg = '#3b4261' })
  -- the filter: what it hides in a muted red, apart from the pink package hue
  s('SeamFilterHidden', { fg = '#c45c5c' })
  s('SeamStatusFilter', { fg = '#c45c5c', bg = '#16161e' })
  -- the status line while git's answer is waited on
  s('SeamStatusWait', { fg = '#e0af68', bg = '#16161e', bold = true })
  -- what changed: gitsigns' colours for the signs when it has them, a ref of the range in the head,
  -- a declaration gone struck through, the diff's lines and the words changed on them lit stronger
  local function sign(n, from, fg)
    local has = next(api.nvim_get_hl(0, { name = from })) ~= nil
    s(n, has and { link = from } or { fg = fg })
  end
  sign('SeamSignAdd', 'GitSignsAdd', '#9ece6a')
  sign('SeamSignChange', 'GitSignsChange', '#e0af68')
  sign('SeamSignDelete', 'GitSignsDelete', '#f7768e')
  s('SeamRange', { fg = '#e0af68' })
  s('SeamRangeMark', { fg = '#e0af68', bold = true })
  s('SeamCompose', { fg = '#c0caf5', bg = '#23283d' })
  s('SeamGone', { fg = '#565f89', strikethrough = true })
  s('SeamDiffAdd', { bg = '#1a3a2a' })
  s('SeamDiffAddText', { bg = '#215c40' })
  s('SeamDiffAddNr', { fg = '#9ece6a' })
  s('SeamDiffAddComment', { fg = '#9ab3a5' })
  s('SeamDiffGone', { fg = '#a8596a' })
  s('SeamDiffDelete', { bg = '#34202d' })
  s('SeamDiffDeleteFg', { fg = '#b8a0a8' })
  s('SeamDiffDeleteText', { bg = '#5c2839', fg = '#e8c8d0' })
  -- a repo type in a signature, coloured as types are in code
  s('SeamType', { link = '@type' })
  local ty = api.nvim_get_hl(0, { name = '@type', link = false }).fg
  s('SeamTypeBold', { fg = ty, bold = true })
  -- the Map: a function's name as declared, its lines and boxes
  s('SeamMapFn', { link = '@function' })
  local fn = api.nvim_get_hl(0, { name = '@function', link = false }).fg
  s('SeamMapFnBold', { fg = fn, bold = true })
  -- the bar over the tree: `f t v` lit in the colour their names have in code
  s('SeamShowF', { fg = fn, bold = true })
  s('SeamShowT', { fg = ty, bold = true })
  s('SeamShowV', { fg = api.nvim_get_hl(0, { name = '@variable', link = false }).fg, bold = true })
  s('SeamMapLine', { fg = '#565f89' })
  s('SeamMapBox', { link = 'SeamSep' })
  for i, h in ipairs(HUES) do
    s('SeamHue' .. i, { fg = h, bold = true })
    s('SeamBar' .. i, { fg = h })
    s('SeamUnder' .. i, { underline = true, sp = h })
  end
  s('SeamHueGrey', { fg = '#737aa2', bold = true })
  s('SeamBarGrey', { fg = '#414868' })
  s('SeamUnderGrey', { underline = true, sp = '#737aa2' })
end

--- Give each package of `m` its hue, from `file` when it was stored there,
--- else most contracts first, then stored.
---@param m table
---@param file string
function M.assign(m, file)
  if st.hues then
    return
  end
  local ok, saved = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(file), '\n'))
  end)
  local order
  if ok and type(saved) == 'table' then
    order = saved
  else
    local count = {}
    for _, e in ipairs(m.contracts) do
      count[e.pkg] = (count[e.pkg] or 0) + 1
    end
    order = {}
    for _, p in ipairs(m.packages) do
      if p ~= '.' then
        order[#order + 1] = p
      end
    end
    table.sort(order, function(a, b)
      if (count[a] or 0) ~= (count[b] or 0) then
        return (count[a] or 0) > (count[b] or 0)
      end
      return a < b
    end)
    pcall(vim.fn.writefile, { vim.json.encode(order) }, file)
  end
  st.hues = {}
  for i, p in ipairs(order) do
    st.hues[p] = i <= #HUES and { name = 'SeamHue' .. i, bar = 'SeamBar' .. i, under = 'SeamUnder' .. i } or GREY
  end
end

--- A package's groups: `name` for its name, `bar` for its bars, `under`
--- for a name from it underlined.
---@param pkg string
---@return { name: string, bar: string, under: string }
function M.hue(pkg)
  return st.hues and st.hues[pkg] or GREY
end

return M
