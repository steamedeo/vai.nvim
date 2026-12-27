local prompt = require("vai.prompt")
local runner = require("vai.runner")
local clip = require("vai.clip")

local M = {}
local ns = vim.api.nvim_create_namespace("vai")

M.config = {
  provider = "claude",      -- "claude" or "copilot"
  models = {},              -- e.g. { claude = "sonnet" }; empty means the CLI's own default
  key = nil,                -- e.g. "<leader>v": replace in visual mode, ask in normal mode
  timeout = 180000,         -- ms
  max_parallel = 4,         -- steps of a plan that run at the same time
  context_lines = 100,      -- buffer lines sent above and below the selection
  providers = require("vai.providers"),
}

local function notify(msg, level)
  vim.notify("vai: " .. msg, level or vim.log.levels.INFO)
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  if not M.config.providers[M.config.provider] then
    error("vai: unknown provider " .. tostring(M.config.provider))
  end
  local key = M.config.key
  if key then
    vim.keymap.set("x", key, ":Vai<CR>", { silent = true, desc = "AI replace" })
    vim.keymap.set("n", key, "<cmd>Vai ?<CR>", { desc = "AI question" })
  end
end

function M.set_provider(name)
  if not M.config.providers[name] then
    return notify("unknown provider " .. name, vim.log.levels.ERROR)
  end
  M.config.provider = name
  notify("using " .. name)
end

local function ask(text, label, cb)
  if text and text ~= "" then return cb(text) end
  vim.ui.input({ prompt = label }, function(input)
    vim.cmd("redraw") -- clear the typed prompt before showing messages
    if input and vim.trim(input) ~= "" then cb(input) end
  end)
end

function M._run(text, cb, cwd)
  local c = M.config
  return runner.run(c.providers[c.provider], text, { model = c.models[c.provider], timeout = c.timeout, cwd = cwd }, cb)
end

--- Row (0-based) where `lines` sits in buf: at `hint`, or anywhere if there is exactly one match.
local function locate(buf, lines, hint)
  local all, found = vim.api.nvim_buf_get_lines(buf, 0, -1, false), nil
  local function at(row) return vim.deep_equal(vim.list_slice(all, row + 1, row + #lines), lines) end
  if at(hint) then return hint end
  for row = 0, #all - #lines do
    if at(row) then
      if found then return end
      found = row
    end
  end
  return found
end

--- The buffer to write to. Loads the file again in the background if it was closed.
local function reopen(buf, file)
  if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf) then return buf end
  if file == "" or not vim.uv.fs_stat(file) then return end
  buf = vim.fn.bufadd(file)
  if not pcall(vim.fn.bufload, buf) then return end
  vim.bo[buf].buflisted = true
  return buf
end

--- Go to a normal window first: file explorers may close or take over a split made from their floating window.
local function leave_float()
  local function floating(win) return vim.api.nvim_win_get_config(win).relative ~= "" end
  if not floating(0) then return end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not floating(win) then return vim.api.nvim_set_current_win(win) end
  end
end

--- Show an explanation in a floating window, centered, that closes when you leave it.
local function show_answer(question, lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "markdown"
  vim.bo[buf].modifiable = false
  for _, key in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", key, "<cmd>close<CR>", { buffer = buf, nowait = true, desc = "vai: close" })
  end
  leave_float()
  local width = math.max(20, math.min(100, vim.o.columns - 6))
  local rows = 0
  for _, l in ipairs(lines) do rows = rows + math.max(1, math.ceil(vim.fn.strdisplaywidth(l) / width)) end
  local height = math.max(3, math.min(rows, vim.o.lines - vim.o.cmdheight - 6))
  local title = " " .. question:gsub("%s+", " ") .. " "
  if vim.fn.strchars(title) > width - 4 then title = vim.fn.strcharpart(title, 0, width - 5) .. "… " end
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor", style = "minimal", border = "rounded",
    width = width, height = height,
    row = math.floor((vim.o.lines - vim.o.cmdheight - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    title = title, title_pos = "left", footer = " q close ", footer_pos = "right",
  })
  local wo = vim.wo[win][0]
  wo.wrap, wo.linebreak, wo.breakindent = true, true, true
  -- a popover: going to another window (or :copen) closes it
  vim.api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = function()
    vim.schedule(function() if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end end)
  end })
end

--- Tell how a request ended, with the AI's note: short notes in the message, longer ones in a window.
function M.tell(msg, note, title, level)
  if not note then return notify(msg, level) end
  if not note:find("\n") and #note <= 120 then return notify(msg .. ": " .. note, level) end
  show_answer("vai: " .. title, vim.split(note, "\n", { plain = true }))
  notify(msg .. ", see the note (q closes it)", level)
end

--- Replace whole lines first..last (1-based, inclusive) with the AI's answer.
function M.replace(first, last, task)
  local buf = vim.api.nvim_get_current_buf()
  if not vim.bo[buf].modifiable then return notify("buffer is not modifiable", vim.log.levels.ERROR) end
  local n = last - first + 1
  local label = ("What should vai do with %s? "):format(n == 1 and "this line" or ("these %d lines"):format(n))
  ask(task, label, function(t)
    local function get(a, b) return vim.api.nvim_buf_get_lines(buf, a, b, false) end
    local n = M.config.context_lines
    local original = get(first - 1, last)
    local file = vim.api.nvim_buf_get_name(buf)
    local ctx = {
      task = t,
      path = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":."),
      filetype = vim.bo[buf].filetype,
      first = first,
      last = last,
      before = table.concat(get(math.max(0, first - 1 - n), first - 1), "\n"),
      selection = table.concat(original, "\n"),
      after = table.concat(get(last, last + n), "\n"),
    }
    local from = math.max(0, first - 1 - n) -- where <before> starts: send the top too, where imports live
    if from > 0 then ctx.top = table.concat(get(0, math.min(from, 50)), "\n") end
    -- The marks follow the selection if you keep editing above or below it.
    local top = vim.api.nvim_buf_set_extmark(buf, ns, first - 1, 0, {
      virt_text = { { " vai is working...", "Comment" } },
    })
    local bottom = vim.api.nvim_buf_set_extmark(buf, ns, last - 1, 0, {})

    clip.attach(t, function(task, clip_err)
    if task then ctx.task = task end
    t = (clip.strip(t)) -- for titles
    local function done(err, out)
      local a, b
      if vim.api.nvim_buf_is_valid(buf) then
        a = vim.api.nvim_buf_get_extmark_by_id(buf, ns, top, {})[1]
        b = vim.api.nvim_buf_get_extmark_by_id(buf, ns, bottom, {})[1]
        vim.api.nvim_buf_del_extmark(buf, ns, top)
        vim.api.nvim_buf_del_extmark(buf, ns, bottom)
      end
      if err == "stopped" then return end -- :Vai! already said so
      if err then return notify(err, vim.log.levels.ERROR) end
      local lines = prompt.parse_replacement(out)
      if not lines then
        return notify("no replacement in the answer:\n" .. vim.trim(out), vim.log.levels.WARN)
      end
      local note = prompt.note(out, "replacement", "edit")
      local extra, why = prompt.edits(out)
      if vim.deep_equal(lines, original) and not (extra and #extra > 0) then
        return M.tell("left unchanged", note, t, note and vim.log.levels.WARN)
      end
      local target = reopen(buf, file)
      if target and not (a and b) then -- the file was closed, so the marks are gone
        a = locate(target, original, first - 1)
        b = a and a + #original - 1
      end
      buf = target
      if not (buf and a and b) or not vim.deep_equal(get(a, b + 1), original) then
        vim.fn.setreg('"', lines, "l")
        -- with 'clipboard' set, p reads the system clipboard instead
        local cb = vim.o.clipboard
        if cb:find("unnamedplus") then vim.fn.setreg("+", lines, "l") elseif cb:find("unnamed") then vim.fn.setreg("*", lines, "l") end
        return notify(ctx.path .. " changed meanwhile, answer yanked instead (press p)", vim.log.levels.WARN)
      end
      -- the selection, plus edits elsewhere such as imports: bottom up, so rows stay valid
      local ops, left = { { a, b + 1, lines } }, {}
      local all = get(0, -1)
      for _, e in ipairs(extra or {}) do
        local at = prompt.find(all, e.old)
        local s = at and at - 1
        for _, op in ipairs(ops) do
          if s and s < op[2] and op[1] < s + #e.old then s = nil end -- overlaps the selection or another edit
        end
        if s then ops[#ops + 1] = { s, s + #e.old, e.new } else vim.list_extend(left, e.new) end
      end
      table.sort(ops, function(x, y) return x[1] > y[1] end)
      for _, op in ipairs(ops) do vim.api.nvim_buf_set_lines(buf, op[1], op[2], false, op[3]) end
      local here = buf == vim.api.nvim_get_current_buf()
      local msg = (here and "done" or ("done in %s"):format(ctx.path))
        .. (#ops > 1 and (", plus %d edit(s) elsewhere in the file"):format(#ops - 1) or "")
        .. (here and ", press u to undo" or ", not saved yet")
      M.tell(msg, note, t)
      if #left > 0 or why then
        notify("could not add this outside the selection, add it by hand:\n" .. (why or table.concat(left, "\n")), vim.log.levels.WARN)
      end
    end
    if clip_err then return done(clip_err) end
    M._run(prompt.replace(ctx), done)
    end)
  end)
end

--- The file in the current window, for questions and plans. nil for scratch windows, help, file explorers.
function M._here()
  local buf = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  if vim.bo[buf].buftype ~= "" or name == "" then return end
  return { path = vim.fn.fnamemodify(name, ":."), line = vim.api.nvim_win_get_cursor(0)[1], modified = vim.bo[buf].modified }
end

--- Ask a question about the project. Locations go to the quickfix list, an explanation opens in a window.
function M.search(task)
  local at = M._here()
  ask(task, "Ask about the project: ", function(t)
    local cwd = vim.fn.getcwd()
    notify("searching...")
    clip.attach(t, function(question, clip_err)
    if clip_err then return notify(clip_err, vim.log.levels.ERROR) end
    t = (clip.strip(t)) -- for titles
    M._run(prompt.search(question, at), function(err, out)
      if err == "stopped" then return end -- :Vai! already said so
      if err then return notify(err, vim.log.levels.ERROR) end
      local results, answer = prompt.parse_results(out), prompt.parse_answer(out)
      if not (results or answer) then
        return notify("no results block in the answer:\n" .. vim.trim(out), vim.log.levels.WARN)
      end
      local items = {}
      for _, r in ipairs(results or {}) do
        local abs = (r.path:match("^/") or r.path:match("^%a:[/\\]")) and r.path or (cwd .. "/" .. r.path)
        if vim.uv.fs_stat(abs) then -- drop invented paths
          items[#items + 1] = { filename = abs, lnum = r.lnum, text = r.note }
        end
      end
      if #items > 0 then
        vim.fn.setqflist({}, " ", { title = "vai: " .. t, items = items })
      end
      if answer then
        show_answer(t, answer)
        return notify(#items > 0 and "press q to close, :copen for the places in the code" or "press q to close")
      end
      if #items == 0 then return notify("nothing found") end
      leave_float()
      vim.cmd("botright copen " .. math.min(10, math.max(3, #items)))
    end)
    end)
  end)
end

--- Plan a change across several files, see plan.lua.
function M.plan(goal)
  require("vai.plan").start(goal)
end

function M.stop()
  require("vai.plan").stop()
  notify(("stopped %d request(s)"):format(runner.stop_all()))
end

return M
