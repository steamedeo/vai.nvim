if vim.g.loaded_vai then return end
vim.g.loaded_vai = true

-- :Vai task   replace the current line or the selected lines
-- :Vai ?text  ask about the project: places in the code or an explanation
-- :Vai +goal   plan a change across files (:Vai + reopens the plan)
-- :Vai @name  switch CLI
-- :Vai!       stop running requests
vim.api.nvim_create_user_command("Vai", function(o)
  local vai = require("vai")
  local first, rest = o.args:sub(1, 1), vim.trim(o.args:sub(2))
  if o.bang then
    vai.stop()
  elseif first == "?" then
    vai.search(rest)
  elseif first == "+" then
    vai.plan(rest)
  elseif first == "@" then
    vai.set_provider(rest)
  else
    vai.replace(o.line1, o.line2, o.args)
  end
end, {
  range = true,
  bang = true,
  nargs = "*",
  desc = "AI: replace lines, ?question, +plan, @provider, ! to stop",
  complete = function(lead)
    local names = vim.tbl_map(function(n) return "@" .. n end, vim.tbl_keys(require("vai").config.providers))
    return vim.tbl_filter(function(n) return vim.startswith(n, lead) end, names)
  end,
})

-- Lowercase :vai works too (Neovim only allows user commands with a capital letter),
-- after any line range, with or without a space: :'<,'> vai, :10,20vai, :%vai.
local range_then_vai = vim.regex([[^\s*\%(\d\|[.,;$%+-]\|'[a-zA-Z<>]\)*\s*vai$]])
vim.keymap.set("ca", "vai", function()
  local ok = vim.fn.getcmdtype() == ":" and range_then_vai:match_str(vim.fn.getcmdline())
  return ok and "Vai" or "vai"
end, { expr = true, desc = "vai: lowercase :vai" })

-- Do not leave a CLI running (and using tokens) after Neovim is closed.
vim.api.nvim_create_autocmd("VimLeavePre", {
  callback = function()
    if package.loaded["vai.runner"] then require("vai.runner").stop_all() end
  end,
})
