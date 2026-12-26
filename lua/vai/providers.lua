-- One entry per CLI. This is the only file that knows about claude or copilot.
-- The prompt always goes in through stdin: no argument length limit, no shell quoting.
-- Neither CLI may edit files or run commands: they only read, the editor applies changes.
local M = {}

M.claude = {
  bin = "claude",
  args = function(model)
    local a = {
      "--print",
      "--tools", "Read,Grep,Glob",
      "--allowedTools", "Read,Grep,Glob",
      "--permission-mode", "dontAsk",
      "--strict-mcp-config",
      "--no-session-persistence",
    }
    if model then vim.list_extend(a, { "--model", model }) end
    return a
  end,
}

M.copilot = {
  bin = "copilot",
  args = function(model)
    local a = {
      "--silent",
      "--no-ask-user",
      "--no-color",
      "--stream=off",
      "--available-tools=view,grep,rg,glob",
      "--deny-tool=write",
      "--deny-tool=shell",
    }
    if model then table.insert(a, "--model=" .. model) end
    return a
  end,
}

return M
