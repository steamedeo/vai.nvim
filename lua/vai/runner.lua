-- Runs a provider and hands its stdout to a callback on the main loop.
local M = { jobs = {} }

---@param provider { bin: string, args: fun(model?: string): string[] }
---@param opts { model?: string, timeout: integer, cwd?: string }
---@param cb fun(err?: string, out?: string)
---@return table|nil job
function M.run(provider, prompt, opts, cb)
  -- exepath resolves claude.cmd / copilot.cmd on Windows
  local exe = vim.fn.exepath(provider.bin)
  if exe == "" then
    vim.schedule(function() cb(("'%s' was not found in PATH"):format(provider.bin)) end)
    return
  end
  local cmd = { exe }
  vim.list_extend(cmd, provider.args(opts.model))

  local job = {}
  local ok, proc = pcall(vim.system, cmd, {
    stdin = prompt,
    text = true,
    cwd = opts.cwd or vim.fn.getcwd(),
    timeout = opts.timeout,
  }, vim.schedule_wrap(function(res)
    M.jobs[job] = nil
    if job.stopped then return cb("stopped") end
    if res.code == 124 then return cb("timed out") end
    if res.code ~= 0 or res.signal ~= 0 then
      local msg = vim.trim((res.stderr or "") .. "\n" .. (res.stdout or ""))
      return cb(msg ~= "" and msg or ("exit code " .. res.code))
    end
    cb(nil, res.stdout or "")
  end))
  if not ok then
    vim.schedule(function() cb(tostring(proc)) end)
    return
  end
  job.proc = proc
  M.jobs[job] = true
  return job
end

function M.stop(job)
  if not M.jobs[job] then return end
  job.stopped = true
  if vim.fn.has("win32") == 1 then
    -- npm installs the CLIs as .cmd files: end what they started too, not just the wrapper
    pcall(vim.system, { "taskkill", "/PID", tostring(job.proc.pid), "/T", "/F" }, { detach = true })
  else
    job.proc:kill("sigterm")
  end
end

function M.stop_all()
  local n = 0
  for job in pairs(M.jobs) do
    M.stop(job)
    n = n + 1
  end
  return n
end

return M
