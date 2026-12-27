-- :checkhealth vai
local M = {}

function M.check()
  local h, vai = vim.health, require("vai")
  h.start("vai")
  if vim.fn.has("nvim-0.11") == 1 then h.ok("Neovim " .. tostring(vim.version())) else h.error("Neovim 0.11 or newer is needed") end
  for name, p in vim.spairs(vai.config.providers) do
    local active = name == vai.config.provider
    local exe = vim.fn.exepath(p.bin)
    if exe == "" then
      (active and h.error or h.info)(("%s: '%s' was not found in PATH"):format(name, p.bin))
    else
      local ok, r = pcall(function() return vim.system({ exe, "--version" }, { text = true, timeout = 10000 }):wait() end)
      if ok and r.code == 0 then
        h.ok(("%s%s: %s"):format(name, active and " (active)" or "", vim.trim(r.stdout):match("[^\n]*")))
      else
        (active and h.error or h.warn)(("%s: %s does not start"):format(name, exe))
      end
    end
  end
  local cmd, why = require("vai.clip").command("x.png")
  if not cmd then
    h.info(why .. ". Everything else works without it.")
  elseif vim.fn.executable(cmd[1]) == 1 then
    h.ok("#clip (attach the clipboard image): " .. cmd[1])
  else
    h.info(("#clip needs %s. Everything else works without it."):format(cmd[1]))
  end
  h.info("Login is not checked. Test it in a terminal: \"say hi\" | claude --print   or   \"say hi\" | copilot --silent")
end

return M
