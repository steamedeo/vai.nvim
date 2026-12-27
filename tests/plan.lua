-- Loaded by run.lua. Covers :Vai +goal from plan to :wa.
return function(h)
  local t, p, eq, press = h.t, h.p, h.eq, h.press
  local plan = require("vai.plan")
  local uses = vim.tbl_map(function(l) return l end, { "a", "b", "a", "c" })
  local function edit(old, new) return "<edit>\n<old>\n" .. old .. "\n</old>\n<new>\n" .. new .. "\n</new>\n</edit>\n" end
  eq(p.parse_step("ok\n" .. edit("c", "C\nD") .. edit("b", "B"), uses), { "a", "B", "a", "C", "D" }, "edits in any order")
  eq({ p.parse_step(edit("a", "x"), uses) }, { nil, "edit 1 matches 2 places in the file" }, "ambiguous edit refused")
  eq({ p.parse_step(edit("b", "x") .. edit("zz", "x"), uses) }, { nil, "edit 2 matches 0 places in the file" }, "all edits or none")
  eq({ p.parse_step(edit("a\nb", "x") .. edit("b\na", "x"), uses) }, { nil, "edits overlap" }, "overlap refused")
  eq({ p.parse_step("<edit>\n<old>\nb\n</old>\n<new>\nx", uses) }, { nil, "the answer was cut off" }, "cut off answer refused")
  eq(p.parse_step("<nochange>", uses), uses, "no change")
  eq(p.parse_step(edit("b  ", "x"), uses), { "a", "x", "a", "c" }, "trailing spaces ignored")

  local cwd = vim.fn.tempname()
  vim.fn.mkdir(cwd .. "/src", "p")
  cwd = vim.fs.normalize(vim.uv.fs_realpath(cwd))
  vim.o.fileformats = "unix,dos" -- same new files on Windows
  vim.cmd("silent! %bwipeout!"); vim.cmd.cd(cwd)
  local function why(...) return select(2, plan.parse({ ... }, cwd)) end
  eq(why("1. ../x: y"), "line 1: ../x is outside the project", "parent path refused")
  eq(why("1. /etc/x: y"), "line 1: /etc/x is outside the project", "absolute path refused")
  -- Windows may not allow links
  if vim.uv.fs_symlink(vim.fn.fnamemodify(cwd, ":h"), cwd .. "/out", { dir = true }) then eq(why("1. out/x: y"), "line 1: out/x is outside the project", "link out of the project refused") end
  eq(why("# c", "hello"), "line 2 should look like: 1. path/file: what to change", "unreadable line")
  eq(why("1. a: y", "2. ./a: z"), "line 2: a is listed twice, use one line per file", "same file twice")
  eq(why("1. a (after 2): y", "2. b (after 1): z"), "steps wait for each other in a circle, check the (after ...) parts", "circle")
  local st = plan.parse({ "3) app/(auth)/p.tsx (after 1, 2): do: it" }, cwd)[1]
  eq({ st.path, st.what, st.after }, { "app/(auth)/p.tsx", "do: it", {} }, "brackets in path, deleted steps ignored")
  local long = plan.parse({ "1. docs/a.md: write it with:", "   1. **One.** x", "", "   2. Two: y", "2. b.md: z" }, cwd)
  eq({ #long, long[1].what, long[2].path }, { 2, "write it with: 1. **One.** x 2. Two: y", "b.md" }, "indented lines belong to the step above")
  eq(p.plan("g"):find("Keep each step on a single line", 1, true) ~= nil, true, "plan prompt asks for one line per step")

  -- fake CLI: answers depend on the step, and it logs when each one runs
  local log = cwd .. "/../log" .. vim.uv.hrtime()
  local cli = h.fake("plan", ([[
local q = io.read("*a")
local log = %q
local function note(s) local f = io.open(log, "a"); f:write(s .. "\n"); f:close() end
if q:find("^Plan a code change") then
  io.write("<plan>\n1. src/new.py: add Item\n2. src/a.py (after 1): use Item\n3. src/b.py: say hello\n4. src/bad.py: break\n</plan>")
  return
end
local path = q:match("Change only this file: (%%S+)")
note("start " .. path); vim.uv.sleep(250); note("end " .. path)
if path == "src/new.py" then io.write("<file>\nclass Item:\n    pass\n</file>")
elseif path == "src/a.py" then
  assert(q:find("class Item:", 1, true), "needs step 1")
  io.write("<edit>\n<old>\nx = 1\n</old>\n<new>\nx = Item()\n</new>\n</edit>")
elseif path == "src/b.py" then io.write("<edit>\n<old>\nhi\n</old>\n<new>\nhello\n</new>\n</edit>")
else io.write("sorry") end]]):format(log))
  t.setup({ provider = "plan", providers = { plan = cli } })
  local function reset_files()
    vim.cmd("silent! tabonly | silent! only"); vim.cmd("silent! %bwipeout!")
    vim.fn.delete(cwd .. "/src", "rf"); vim.fn.mkdir(cwd .. "/src", "p"); vim.fn.delete(log)
    vim.fn.writefile({ "# a", "x = 1" }, "src/a.py")
    vim.uv.fs_open("src/b.py", "w", 420, function(_, fd) vim.uv.fs_write(fd, "hi\r\nbye\r\n"); vim.uv.fs_close(fd) end)
    vim.fn.writefile({ "z" }, "src/bad.py")
    vim.wait(50)
  end
  local function settle() -- wait until no step is running and none was just started
    local quiet = 0
    assert(vim.wait(8000, function() quiet = next(h.runner.jobs) and 0 or quiet + 1; return quiet > 3 end, 20), "plan timeout")
  end
  local function states() return vim.tbl_map(function(s) return s.state end, plan.current.steps) end
  local function go(id) vim.api.nvim_win_set_cursor(0, { id + 3, 0 }) end
  local function draft() reset_files(); vim.cmd("Vai +big goal"); settle() end

  draft()
  eq(vim.list_slice(h.all(), 1, 5), { "# big goal", "# Edit or delete lines, then press Enter to run. Nothing has changed yet.", "", "1. src/new.py: add Item", "2. src/a.py (after 1): use Item" }, "draft shown")
  eq(vim.fn.filereadable(log), 0, "nothing runs before Enter")
  press("<CR>"); eq(states(), { "working", "waiting", "working", "working" }, "independent steps in parallel"); settle()
  eq(states(), { "ready", "ready", "ready", "failed" }, "one bad answer does not stop the rest")
  local l = table.concat(vim.fn.readfile(log), "\n")
  eq(l:find("end src/new.py", 1, true) < l:find("start src/a.py", 1, true), true, "dependent step waits")
  eq({ vim.fn.filereadable("src/new.py"), vim.fn.readfile("src/a.py") }, { 0, { "# a", "x = 1" } }, "no file touched before review")
  go(2); press("a"); eq(states()[2], "ready", "cannot accept before the step it builds on")
  go(1); press("<CR>")
  eq({ #vim.api.nvim_list_tabpages(), h.all(), vim.wo.diff }, { 2, { "class Item:", "    pass" }, true }, "diff tab")
  press("a"); eq({ #vim.api.nvim_list_tabpages(), states()[1], vim.bo.filetype }, { 1, "accepted", "vaiplan" }, "accept from diff returns to plan")
  press("A"); eq(states(), { "accepted", "accepted", "accepted", "failed" }, "accept all")
  eq({ vim.fn.filereadable("src/new.py"), vim.fn.readfile("src/a.py")[2] }, { 0, "x = 1" }, "accepted is still not saved")
  vim.cmd("silent wa")
  eq({ vim.fn.readfile("src/new.py"), vim.fn.readfile("src/a.py"), vim.fn.readfile("src/b.py", "b") },
    { { "class Item:", "    pass" }, { "# a", "x = Item()" }, { "hello\r", "bye\r", "" } }, ":wa saves, CRLF kept")

  draft(); press("<CR>"); settle(); go(1); press("x"); settle()
  eq(states(), { "rejected", "waiting", "ready", "failed" }, "reject takes back what was built on it")
  press("r"); settle(); eq(states(), { "ready", "ready", "ready", "failed" }, "run again brings both back")
  vim.fn.writefile({ "hi", "mine" }, "src/b.py"); go(3); press("a")
  eq({ states()[3], vim.fn.readfile("src/b.py") }, { "failed", { "hi", "mine" } }, "file changed meanwhile: refused")
  press("r"); settle(); press("a")
  eq(vim.api.nvim_buf_get_lines(vim.fn.bufnr("src/b.py"), 0, -1, false), { "hello", "mine" }, "run again uses the new text")

  vim.fn.confirm = function() return 1 end
  local function good() -- a plan without the step that fails
    draft(); vim.api.nvim_buf_set_lines(0, 6, 7, false, {}); press("<CR>"); settle()
  end
  good(); vim.api.nvim_win_set_cursor(0, { 1, 0 })
  press(":wa<CR>"); vim.wait(50)
  eq({ h.msgs[#h.msgs], states()[1], vim.bo.filetype }, { "vai: 3 change(s) not accepted yet, press S to accept and save them", "ready", "vaiplan" }, ":wa before accepting explains")
  press("<CR>"); eq(#vim.api.nvim_list_tabpages(), 2, "Enter in the header opens the first step"); press("q")
  vim.cmd("edit! src/other.py | call setline(1, 'mine') | vsplit"); vim.cmd("Vai +"); press("S"); vim.wait(50)
  eq({ vim.bo.filetype ~= "vaiplan", vim.fn.readfile("src/new.py")[1], vim.fn.readfile("src/b.py", "b")[1], vim.fn.filereadable("src/other.py") },
    { true, "class Item:", "hello\r", 0 }, "S saves the plan's files only, then closes")
  good(); press("A"); eq(vim.bo.filetype, "vaiplan", "stays open until saved")
  press(":wa<CR>"); vim.wait(50); eq({ vim.bo.filetype ~= "vaiplan", h.msgs[#h.msgs] }, { true, "vai: plan finished, all files saved" }, ":wa after accepting closes")
  draft(); press("<CR>"); settle(); press("S"); vim.wait(50)
  eq({ vim.bo.filetype, states()[4] }, { "vaiplan", "failed" }, "stays open while a step has failed")

  draft(); press("<CR>"); settle()
  local before, asked = plan.current, 0
  vim.fn.confirm = function() asked = asked + 1; return 2 end
  vim.cmd("Vai +another goal"); settle()
  eq({ asked, plan.current == before }, { 1, true }, "asks before discarding an unreviewed plan")
  vim.fn.confirm = function() return 1 end

  draft(); press("<CR>"); vim.cmd("Vai!"); settle()
  eq({ states(), vim.fn.filereadable(log) == 0 or not table.concat(vim.fn.readfile(log)):find("src/a.py", 1, true) }, { { "stopped", "stopped", "stopped", "stopped" }, true }, "stop also holds waiting steps")
  go(2); press("r"); settle(); eq({ states()[1], states()[2], states()[3] }, { "ready", "ready", "stopped" }, "run again restarts what it needs")
  draft(); press("<CR>"); go(1); press("x"); settle(); eq({ states()[1], states()[2] }, { "rejected", "waiting" }, "cancel one step")

  draft(); t.setup({ max_parallel = 1 })
  local many = {}; for i = 1, 3 do many[i] = i .. ". src/f" .. i .. ".py: a" end
  vim.api.nvim_buf_set_lines(0, 3, -1, false, many); press("<CR>")
  eq(states(), { "working", "waiting", "waiting" }, "parallel limit"); vim.cmd("Vai!"); settle()
  vim.cmd("close"); vim.cmd("Vai +"); eq(vim.bo.filetype, "vaiplan", ":Vai + reopens the plan")
  vim.cmd("only"); press("q")
  eq({ vim.bo.filetype ~= "vaiplan", #vim.api.nvim_list_wins() }, { true, 1 }, "q leaves the plan when it is the last window")
  vim.cmd("Vai +"); eq(vim.bo.filetype, "vaiplan", "and :Vai + brings it back")
  t.setup({ max_parallel = 4 })

  -- notes: why the plan or a step differs from what was asked
  t.config.providers.plan = h.fake("noted", [[
local q = io.read("*a"); assert(q:find("CLAUDE.md", 1, true))
if q:find("^Plan") then io.write("Rule Y applies.\n<plan>\n1. src/a.py: a\n2. src/b.py: b\n</plan>")
elseif q:find("only this file: src/a.py", 1, true) then io.write("Kept as is:\nrule Y.\n<nochange>")
else io.write("<edit>\n<old>\nhi\n</old>\n<new>\nhey\n</new>\n</edit>\nShort.") end]])
  reset_files(); vim.cmd("Vai +x"); settle()
  eq({ vim.list_slice(h.all(), 3, 5), vim.api.nvim_win_get_cursor(0)[1] }, { { "# Rule Y applies.", "", "1. src/a.py: a" }, 5 }, "plan note shown in the draft")
  press("<CR>"); settle()
  eq({ states(), h.all()[4]:match("Kept as is: rule Y%.$") ~= nil, h.all()[5]:match("b  note: Short%.$") ~= nil }, { { "same", "ready" }, true, true }, "step notes shown in the plan")
  t.config.providers.plan = h.fake("empty", [[io.write("Against rule Y.\n<plan>\n</plan>")]])
  vim.cmd("Vai +y"); settle()
  eq(h.msgs[#h.msgs], "vai: nothing to change for this goal: Against rule Y.", "empty plan says why")

  local clip, real_save = require("vai.clip"), require("vai.clip").save
  clip.save = function(path, cb) vim.fn.writefile({ "png" }, path); vim.schedule(function() cb() end) end
  t.config.providers.plan = h.fake("clip", [[
local q = io.read("*a"); local ok = q:find("Screenshot from the user", 1, true) ~= nil
io.write(q:find("^Plan") and ("<plan>\n1. src/c.py: " .. (ok and "seen" or "missing") .. "\n</plan>")
  or ("<file>\n" .. (ok and "seen" or "missing") .. "\n</file>"))]])
  reset_files(); vim.cmd("Vai +fix it #clip"); settle()
  eq(vim.list_slice(h.all(), 1, 4), { "# fix it (+ screenshot)", "# Edit or delete lines, then press Enter to run. Nothing has changed yet.", "", "1. src/c.py: seen" }, "#clip: plan gets the screenshot")
  press("<CR>"); settle()
  eq({ h.all()[1], plan.current.steps[1].proposed }, { "# fix it (+ screenshot)", { "seen" } }, "#clip: steps get it too")
  clip.save = real_save

  t.config.providers.plan = h.fake("one", [[io.write(io.read("*a"):find("^Plan") and "<plan>\n1. new/dir/x.py: a\n</plan>" or "<file>\nhi\n</file>")]])
  vim.cmd("silent! tabonly | silent! only | silent! %bwipeout!"); vim.cmd("Vai! "); vim.cmd("Vai +x"); settle()
  press("<CR>"); settle(); press("A"); vim.cmd("silent wa")
  eq({ vim.fn.readfile("new/dir/x.py"), vim.fn.getbufvar("new/dir/x.py", "&filetype") }, { { "hi" }, "python" }, "new folder is created on save")
end
