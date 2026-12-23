-- Text cut to a width on the screen. A character of Chinese or an emoji is two columns wide, so
-- how many characters fit is not how many columns there are.
local api = vim.api
local M = {}

--- As much of `s`, from its start, as `w` display columns hold.
---@param s string
---@param w integer
---@return string
function M.first(s, w)
  return w > 0 and vim.fn.printf('%.' .. w .. 'S', s) or ''
end

--- As much of `s`, up to its end, as `w` display columns hold.
---@param s string
---@param w integer
---@return string
function M.last(s, w)
  local over = api.nvim_strwidth(s) - w
  while over > 0 do
    -- at least so many characters are too many
    s = vim.fn.strcharpart(s, math.ceil(over / 2))
    over = api.nvim_strwidth(s) - w
  end
  return s
end

return M
