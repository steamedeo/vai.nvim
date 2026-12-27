-- :Vai +goal. Plan the files to change, run the steps in parallel, review a diff per file.
-- Accepted changes go into buffers only. Nothing here writes to disk.
local prompt = require("vai.prompt")
local runner = require("vai.runner")

local M = { current = nil }
local ns = vim.api.nvim_create_namespace("vai_plan")

-- waiting -> working -> ready -> accepted | rejected
--                    -> same (nothing to change) | failed | stopped
local done = { accepted = true, same = true }
local usable = { accepted = true, same = true, ready = true }
local colors = {
  waiting = "Comment", working = "DiagnosticInfo", ready = "DiagnosticWarn", accepted = "DiagnosticOk",
  same = "DiagnosticOk", rejected = "Comment", failed = "DiagnosticError", stopped = "DiagnosticError",
}

--- The goal as one header line. With #clip it has more lines, about the screenshot.
local function title(goal)
  local first = goal:match("[^\n]*")
  return "# " .. first .. (first ~= goal and " (+ screenshot)" or "")
end

local function notify(msg, level) vim.notify("vai: " .. msg, level or vim.log.levels.INFO) end
local function warn(msg) notify(msg, vim.log.levels.WARN) end

---------------------------------------------------------------- files

--- Absolute path, or nil when it would leave the project folder.
local function resolve(cwd, path)
  if path:match("^[/\\~]") or path:match("^%a:") then return end
  for part in path:gmatch("[^/\\]+") do
    if part == ".." then return end
  end
  local root = vim.uv.fs_realpath(cwd) or cwd
  local abs = vim.fs.normalize(cwd .. "/" .. path)
  -- follow links in the part that exists, so a linked folder cannot lead outside either
  local dir = abs
  while not vim.uv.fs_stat(dir) do dir = vim.fs.dirname(dir) end
  local real, top = vim.fs.normalize(vim.uv.fs_realpath(dir)), vim.fs.normalize(root)
  if real ~= top and not vim.startswith(real, top:gsub("/$", "") .. "/") then return end
  return abs
end

--- Text as you see it: the open buffer if there is one, else the disk. nil when there is no such file.
local function read(file)
  local buf = vim.fn.bufnr("^" .. vim.fn.escape(file, "[]*?{},\\") .. "$")
  if buf > 0 and vim.api.nvim_buf_is_loaded(buf) then
    if vim.uv.fs_stat(file) or vim.bo[buf].modified then
      return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    end
  end
  if vim.fn.filereadable(file) == 0 then return end
  local lines = vim.fn.readfile(file)
  if lines[1] then lines[1] = lines[1]:gsub("^\239\187\191", "") end
  local dos = #lines > 0
  for _, l in ipairs(lines) do dos = dos and l:sub(-1) == "\r" end
  if dos then lines = vim.tbl_map(function(l) return l:sub(1, -2) end, lines) end
  return #lines > 0 and lines or { "" }
end

--- Put lines in the file's buffer, touching only the part that differs.
local function write_buffer(file, lines)
  local buf = vim.fn.bufadd(file)
  local ok, err = pcall(vim.fn.bufload, buf)
  if not ok then return tostring(err) end
  if not vim.bo[buf].modifiable then return "buffer is not modifiable" end
  vim.bo[buf].buflisted = true
  if vim.bo[buf].filetype == "" then
    vim.bo[buf].filetype = vim.filetype.match({ filename = file, contents = lines }) or ""
  end
  local old = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local top, tail = 0, 0
  while top < math.min(#old, #lines) and old[top + 1] == lines[top + 1] do top = top + 1 end
  while tail < math.min(#old, #lines) - top and old[#old - tail] == lines[#lines - tail] do tail = tail + 1 end
  vim.api.nvim_buf_set_lines(buf, top, #old - tail, false, vim.list_slice(lines, top + 1, #lines - tail))
  if not vim.uv.fs_stat(vim.fs.dirname(file)) then
    vim.api.nvim_create_autocmd("BufWritePre", {
      buffer = buf, once = true,
      callback = function() vim.fn.mkdir(vim.fs.dirname(file), "p") end,
    })
  end
end

---------------------------------------------------------------- plan window

local function show()
  local p = M.current
  if not (p.buf and vim.api.nvim_buf_is_valid(p.buf)) then
    p.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[p.buf].filetype = "vaiplan"
    M.opened = (M.opened or 0) + 1
    vim.api.nvim_buf_set_name(p.buf, "vai://plan/" .. M.opened)
    local function map(lhs, fn, desc)
      vim.keymap.set("n", lhs, fn, { buffer = p.buf, nowait = true, desc = "vai: " .. desc })
    end
    map("<CR>", function() if p.phase == "draft" then M.run() else M.diff(M.at_cursor()) end end, "run plan / show diff")
    p.map_review = function()
      map("a", function() M.accept(M.at_cursor()) end, "accept")
      map("x", function() M.reject(M.at_cursor()) end, "reject or cancel")
      map("A", M.accept_all, "accept all ready")
      map("S", M.save, "accept all and save")
      map("q", M.close, "close, :vai + reopens")
      map("r", function() M.retry(M.at_cursor()) end, "run again")
    end
    if p.phase == "review" then p.map_review() end
  end
  local win = vim.fn.bufwinid(p.buf)
  if win == -1 then
    vim.cmd("botright 12split")
    vim.api.nvim_win_set_buf(0, p.buf)
    vim.wo.wrap, vim.wo.linebreak, vim.wo.breakindent = true, true, true
  else
    vim.api.nvim_set_current_win(win)
  end
end

local function step_line(s)
  local after = #s.after > 0 and (" (after %s)"):format(table.concat(s.after, ", ")) or ""
  return ("%d. %s%s: %s"):format(s.id, s.path, after, s.what)
end

local function set_text(p, lines)
  if not (p.buf and vim.api.nvim_buf_is_valid(p.buf)) then return end
  vim.bo[p.buf].modifiable = true
  vim.api.nvim_buf_set_lines(p.buf, 0, -1, false, lines)
end

local function render(p)
  if p.phase ~= "review" or not (p.buf and vim.api.nvim_buf_is_valid(p.buf)) then return end
  local lines = {
    title(p.goal),
    "# Enter diff  a accept  A all  S accept all + save  x reject  r redo  q close",
    "",
  }
  local width = 0
  for _, s in ipairs(p.steps) do width = math.max(width, vim.fn.strdisplaywidth(s.path)) end
  for i, s in ipairs(p.steps) do
    local note = s.what
    local said = s.note and ("  note: " .. s.note:gsub("%s+", " ")) or ""
    if s.state == "same" and s.note then
      note = s.note:gsub("%s+", " ")
    elseif s.state == "failed" then
      note = s.err:gsub("%s+", " ")
    elseif s.state == "ready" then
      note = ("%s+%d -%d  %s%s"):format(s.base and "" or "new ", s.added, s.removed, s.what, said)
    elseif s.state == "waiting" and #s.after > 0 then
      note = ("needs %s  %s"):format(table.concat(s.after, ", "), s.what)
    end
    local pad = (" "):rep(width - vim.fn.strdisplaywidth(s.path))
    lines[i + 3] = ("%2d  %-8s  %s%s  %s"):format(s.id, s.state, s.path, pad, note)
  end
  local wins = vim.fn.win_findbuf(p.buf)
  local at = vim.tbl_map(vim.api.nvim_win_get_cursor, wins)
  set_text(p, lines)
  vim.bo[p.buf].modifiable = false
  for i, win in ipairs(wins) do
    vim.api.nvim_win_set_cursor(win, { math.min(math.max(at[i][1], 4), #lines), at[i][2] })
    vim.wo[win].breakindentopt = "shift:" .. (width + 14) -- long notes wrap under themselves
  end
  vim.api.nvim_buf_clear_namespace(p.buf, ns, 0, -1)
  for i = 0, 1 do vim.api.nvim_buf_set_extmark(p.buf, ns, i, 0, { end_col = #lines[i + 1], hl_group = "Comment" }) end
  for i, s in ipairs(p.steps) do
    vim.api.nvim_buf_set_extmark(p.buf, ns, i + 2, 4, { end_col = 12, hl_group = colors[s.state] })
  end
end

function M.at_cursor()
  return M.current.steps[math.max(1, vim.api.nvim_win_get_cursor(0)[1] - 3)]
end

---------------------------------------------------------------- draft

--- Turn the edited plan text into steps. Returns nil and a message when it cannot run.
function M.parse(lines, cwd)
  local steps, by_id, files = {}, {}, {}
  for n, line in ipairs(lines) do
    if line:match("^%s+%S") and #steps > 0 and not line:match("^%s*#") then
      -- an indented line continues the step above, such as an outline of what to write
      steps[#steps].what = steps[#steps].what .. " " .. vim.trim(line)
    elseif line:match("%S") and not line:match("^%s*#") then
      local id, path, what = line:match("^%s*(%d+)[.)]%s+(.-)%s*:%s+(.+)$")
      if not id then return nil, ("line %d should look like: 1. path/file: what to change"):format(n) end
      local after = {}
      local bare, deps = path:match("^(.-)%s*%(after ([%d%s,]+)%)$")
      if bare then
        path = bare
        for d in deps:gmatch("%d+") do after[#after + 1] = tonumber(d) end
      end
      path = path:gsub("^`(.*)`$", "%1"):gsub("^%./", "")
      id = tonumber(id)
      local file = resolve(cwd, path)
      if not file then return nil, ("line %d: %s is outside the project"):format(n, path) end
      if vim.fn.isdirectory(file) == 1 then return nil, ("line %d: %s is a folder"):format(n, path) end
      if by_id[id] then return nil, ("line %d: number %d is used twice"):format(n, id) end
      if files[file] then return nil, ("line %d: %s is listed twice, use one line per file"):format(n, path) end
      local s = { id = id, path = path, file = file, what = what, after = after, state = "waiting", token = 0 }
      steps[#steps + 1], by_id[id], files[file] = s, s, true
    end
  end
  if #steps == 0 then return nil, "the plan is empty" end
  -- a step that was deleted from the plan no longer holds others back
  for _, s in ipairs(steps) do
    s.after = vim.tbl_filter(function(d) return by_id[d] ~= nil end, s.after)
  end
  local mark = {}
  local function loops(s)
    if mark[s] then return mark[s] == "open" end
    mark[s] = "open"
    for _, d in ipairs(s.after) do if loops(by_id[d]) then return true end end
    mark[s] = "closed"
    return false
  end
  for _, s in ipairs(steps) do
    if loops(s) then return nil, "steps wait for each other in a circle, check the (after ...) parts" end
  end
  return steps, by_id
end

local function open_draft(goal, cwd, steps, note)
  M.current = { goal = goal, cwd = cwd, phase = "draft" }
  show()
  local lines = { title(goal), "# Edit or delete lines, then press Enter to run. Nothing has changed yet." }
  for line in vim.gsplit(note or "", "\n", { plain = true }) do
    if note then lines[#lines + 1] = vim.trim("# " .. line) end
  end
  lines[#lines + 1] = ""
  local first = #lines + 1
  vim.list_extend(lines, steps)
  set_text(M.current, lines)
  vim.api.nvim_win_set_cursor(0, { math.min(first, #lines), 0 })
end

--- Ask for a plan. Without a goal, reopen the current one.
function M.start(goal)
  goal = vim.trim(goal:gsub("%s+", " "))
  if goal == "" then
    if M.current then return show() end
    return warn("no plan yet, try :vai +what you want to achieve")
  end
  local p = M.current
  if p and p.phase == "review" then
    for _, s in ipairs(p.steps) do
      if s.state == "working" or s.state == "ready" then
        if vim.fn.confirm("The current plan has unreviewed work. Discard it?", "&Yes\n&No", 2) ~= 1 then return end
        break
      end
    end
    M.stop()
    for _, s in ipairs(p.steps) do if s.job then runner.stop(s.job) end end
  end
  if #vim.fn.getbufinfo({ bufmodified = 1 }) > 0 then
    warn("you have unsaved files, the plan is based on the saved versions")
  end
  local vai, cwd, at = require("vai"), vim.fn.getcwd(), require("vai")._here()
  notify("planning...")
  require("vai.clip").attach(goal, function(full, clip_err)
  if clip_err then return notify(clip_err, vim.log.levels.ERROR) end
  goal = full -- the steps see the screenshot too
  vai._run(prompt.plan(goal, at), function(err, out)
    if err == "stopped" then return end
    if err then return notify(err, vim.log.levels.ERROR) end
    local steps = prompt.parse_plan(out)
    if not steps then return warn("no plan in the answer:\n" .. vim.trim(out)) end
    local note = prompt.note(out, "plan")
    if #steps == 0 then return vai.tell("nothing to change for this goal", note, goal) end
    open_draft(goal, cwd, steps, note)
    notify(("%d step(s) proposed"):format(#steps))
  end, cwd)
  end)
end

---------------------------------------------------------------- run

local function count(p, state)
  return #vim.tbl_filter(function(s) return s.state == state end, p.steps)
end

local function finish(s, err, out)
  if err == "stopped" then s.state = "stopped" return end
  if err then s.state, s.err = "failed", err return end
  local lines, why = prompt.parse_step(out, s.base)
  s.note = prompt.note(out, "edit", "file")
  if not lines then s.state, s.err, s.note = "failed", why .. (s.note and ": " .. s.note or ""), nil return end
  if s.base and vim.deep_equal(lines, s.base) then s.state = "same" return end
  s.state, s.proposed, s.added, s.removed = "ready", lines, 0, 0
  local text = function(l) return l and table.concat(l, "\n") .. "\n" or "" end
  for _, h in ipairs(vim.diff(text(s.base), text(lines), { result_type = "indices" })) do
    s.removed, s.added = s.removed + h[2], s.added + h[4]
  end
end

local function advance(p)
  local vai = require("vai")
  local busy = count(p, "working")
  for _, s in ipairs(p.steps) do
    if busy >= vai.config.max_parallel then break end
    local free = s.state == "waiting"
    for _, d in ipairs(s.after) do free = free and usable[p.by_id[d].state] end
    if free then
      busy = busy + 1
      s.state, s.token, s.base = "working", s.token + 1, read(s.file)
      local needs = {}
      for _, d in ipairs(s.after) do
        local dep = p.by_id[d]
        needs[#needs + 1] = { path = dep.path, lines = dep.state == "ready" and dep.proposed or read(dep.file) or {} }
      end
      local token = s.token
      s.job = vai._run(prompt.step({
        goal = p.goal, plan = vim.tbl_map(step_line, p.steps), step = step_line(s),
        path = s.path, base = s.base, needs = needs,
      }), function(err, out)
        if s.token ~= token then return end -- cancelled or started again meanwhile
        s.job = nil
        finish(s, err, out)
        if M.current == p then advance(p) end
      end, p.cwd)
    end
  end
  render(p)
  if busy == 0 and not p.told then
    p.told = true
    local parts = {}
    for _, state in ipairs({ "ready", "same", "failed", "stopped", "waiting" }) do
      local n = count(p, state)
      if n > 0 then parts[#parts + 1] = n .. " " .. state end
    end
    if #parts > 0 then notify("plan: " .. table.concat(parts, ", ") .. " (:vai + to open)") end
  end
end

function M.run()
  local p = M.current
  local steps, by_id = M.parse(vim.api.nvim_buf_get_lines(p.buf, 0, -1, false), p.cwd)
  if not steps then return warn(by_id) end
  p.steps, p.by_id, p.phase, p.told = steps, by_id, "review", false
  p.map_review()
  advance(p)
  pcall(vim.api.nvim_win_set_cursor, 0, { 4, 0 })
end

--- Back to waiting, together with every step that was built on this one.
local function reset(p, s)
  s.state, s.token, s.proposed, s.note = "waiting", s.token + 1, nil, nil
  if s.job then runner.stop(s.job); s.job = nil end
  for _, other in ipairs(p.steps) do
    if vim.tbl_contains(other.after, s.id) and not done[other.state] and other.state ~= "waiting" then reset(p, other) end
  end
end

--- Called by :Vai! so that waiting steps do not start after a stop.
function M.stop()
  local p = M.current
  if not p or p.phase ~= "review" then return end
  for _, s in ipairs(p.steps) do
    if s.state == "waiting" or s.state == "working" then s.state, s.token = "stopped", s.token + 1 end
  end
  p.told = true
  render(p)
end

---------------------------------------------------------------- review

function M.accept(s, quiet)
  local p = M.current
  if not s or s.state ~= "ready" then return not quiet and notify("nothing to accept here") end
  for _, d in ipairs(s.after) do
    if not done[p.by_id[d].state] then return warn(("%s builds on step %d, accept that first"):format(s.path, d)) end
  end
  if not vim.deep_equal(read(s.file), s.base) then
    s.state, s.err = "failed", "file changed since vai read it, press r to run again"
    render(p)
    return warn(s.path .. ": " .. s.err)
  end
  local err = write_buffer(s.file, s.proposed)
  if err then return notify(s.path .. ": " .. err, vim.log.levels.ERROR) end
  s.state = "accepted"
  render(p)
  if not quiet then notify(s.path .. " updated, not saved yet") end
  return true
end

function M.accept_all(quiet)
  local p, n, moved = M.current, 0, true
  while moved do -- again and again, so steps follow the ones they build on
    moved = false
    for _, s in ipairs(p.steps) do
      local free = s.state == "ready"
      for _, d in ipairs(s.after) do free = free and done[p.by_id[d].state] end
      if free and M.accept(s, true) then n, moved = n + 1, true end
    end
  end
  if not quiet then notify(("%d file(s) updated, S or :wa to save"):format(n)) end
end

function M.close()
  local p = M.current
  for _, win in ipairs(p.buf and vim.fn.win_findbuf(p.buf) or {}) do
    if not pcall(vim.api.nvim_win_close, win, false) then
      -- the last window cannot close: show another buffer in it, the plan stays for :vai +
      vim.api.nvim_win_call(win, function()
        local alt = vim.fn.bufnr("#")
        if alt > 0 and alt ~= p.buf and vim.fn.buflisted(alt) == 1 then vim.cmd("buffer " .. alt) else vim.cmd("enew") end
      end)
    end
  end
end

local function buffer_of(s)
  local buf = vim.fn.bufadd(s.file)
  return vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified and buf or nil
end

--- Accept everything that is ready and write the files of this plan, no others.
function M.save()
  local p = M.current
  M.accept_all(true)
  local n = 0
  for _, s in ipairs(p.steps) do
    local buf = s.state == "accepted" and buffer_of(s)
    if buf then
      local ok, err = pcall(vim.api.nvim_buf_call, buf, function() vim.cmd("silent write") end)
      if ok then n = n + 1 else notify(s.path .. ": " .. tostring(err), vim.log.levels.ERROR) end
    end
  end
  notify(("%d file(s) saved"):format(n))
end

local group = vim.api.nvim_create_augroup("vai_plan", {})

-- Everything reviewed and saved, by S or by :wa: the plan has done its job.
vim.api.nvim_create_autocmd("BufWritePost", {
  group = group,
  callback = vim.schedule_wrap(function()
    local p, any = M.current, false
    if not p or p.phase ~= "review" or p.closed then return end
    for _, s in ipairs(p.steps) do
      if not (done[s.state] or s.state == "rejected") then return end
      if s.state == "accepted" then
        if buffer_of(s) then return end
        any = true
      end
    end
    if any then
      p.closed = true
      M.close()
      notify("plan finished, all files saved")
    end
  end),
})

-- :w or :wa in the plan window looks like "save this", but only accepted changes can be saved.
vim.api.nvim_create_autocmd("CmdlineLeave", {
  group = group,
  pattern = ":",
  callback = function()
    local p = M.current
    if not p or p.phase ~= "review" or vim.api.nvim_get_current_buf() ~= p.buf or vim.v.event.abort then return end
    if not vim.fn.getcmdline():match("^%s*w") then return end
    vim.schedule(function()
      local n = count(p, "ready")
      if n > 0 then warn(("%d change(s) not accepted yet, press S to accept and save them"):format(n)) end
    end)
  end,
})

function M.reject(s)
  local p = M.current
  if not s or not (s.state == "ready" or s.state == "working" or s.state == "waiting") then
    return notify("nothing to reject here")
  end
  reset(p, s)
  s.state = "rejected"
  advance(p)
end

function M.retry(s)
  local p = M.current
  if not s or s.state == "working" or s.state == "accepted" then return notify("nothing to run again here") end
  reset(p, s)
  -- after :vai! the steps behind this one are stopped too
  for _, d in ipairs(s.after) do
    if p.by_id[d].state == "stopped" then reset(p, p.by_id[d]) end
  end
  p.told, p.closed = false, false
  advance(p)
end

--- Current file on the left, proposal on the right, in a new tab.
function M.diff(s)
  if not s or s.state ~= "ready" then return notify("no diff here yet") end
  local ft = vim.filetype.match({ filename = s.file, contents = s.proposed }) or ""
  local function pane(lines, title)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].bufhidden, vim.bo[buf].modifiable = "wipe", false
    if ft ~= "" then vim.bo[buf].syntax = ft end -- colors only, no language server on a draft
    vim.api.nvim_win_set_buf(0, buf)
    vim.wo.winbar = title
    vim.cmd("diffthis")
    return buf
  end
  local home = vim.api.nvim_get_current_win()
  vim.cmd("tabnew")
  local empty = vim.api.nvim_get_current_buf()
  local left = pane(s.base or {}, " now: " .. s.path)
  pcall(vim.api.nvim_buf_delete, empty, {})
  vim.cmd("rightbelow vsplit")
  local right = pane(s.proposed, " proposed   a accept   x reject   q back")
  local tab = vim.api.nvim_get_current_tabpage()
  local token = s.token
  local function close(action)
    return function()
      vim.cmd(vim.api.nvim_tabpage_get_number(tab) .. "tabclose")
      if vim.api.nvim_win_is_valid(home) then vim.api.nvim_set_current_win(home) end
      if action and s.token ~= token then return warn("this proposal is out of date, open the diff again") end
      if action then action(s) end
    end
  end
  for _, buf in ipairs({ left, right }) do
    for lhs, fn in pairs({ a = close(M.accept), x = close(M.reject), q = close() }) do
      vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true })
    end
  end
end

return M
