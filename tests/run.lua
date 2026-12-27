-- nvim --headless -u NONE -l tests/run.lua
-- Uses `nvim` itself as a fake CLI, so no login or tokens are needed.
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
vim.opt.rtp:prepend(root)
vim.cmd.source(root .. "/plugin/vai.lua")
local t, p, runner = require("vai"), require("vai.prompt"), require("vai.runner")
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
vim.cmd.cd(dir)
local msgs = {}
vim.notify = function(m) msgs[#msgs + 1] = m end

local function fake(name, body)
  local f = dir .. "/" .. name .. ".lua"
  vim.fn.writefile(vim.split(body, "\n"), f)
  return { bin = vim.v.progpath, args = function() return { "-u", "NONE", "-l", f } end }
end
t.setup({ providers = {
  good = fake("good", [[
local i = io.read("*a"); assert(i:find("Task: double it", 1, true) and i:find("  return 1", 1, true))
io.write("Sure!\n<replacement>\n  return 2\n\n  -- è\n</replacement>\n")]]),
  slow = fake("slow", [[vim.uv.sleep(600); io.write("<replacement>\nNEW\n</replacement>")]]),
  bad = fake("bad", [[io.write("I refuse")]]),
  fail = fake("fail", [[io.stderr:write("not logged in"); os.exit(3)]]),
  find = fake("find", [[io.write("<results>\na.txt:2:here: it is\n- ghost.txt:1:no\n</results>")]]),
  explain = fake("explain", [[io.write("<results>\na.txt:1:start\n</results>\n<answer>\nIt **works**.\n\nsee </results>\nb.txt:1:x\n</answer>")]]),
  here = fake("here", [[
local i = io.read("*a"); local at = i:match("The user has this file open: ([^\n]-)%. Words")
io.write("<results>\n</results>\n<answer>\n" .. (at or "no file") .. "\n</answer>")]]),
  imports = fake("imports", [[
local i = io.read("*a"); assert(i:find("<top>\nimport a\nx1", 1, true), "start of the file sent")
io.write("<replacement>\n  slices\n</replacement>\n<edit>\n<old>\nimport a\n</old>\n<new>\nimport a\nimport slices\n</new>\n</edit>")]]),
  lost = fake("lost", [[io.write("<replacement>\n  slices\n</replacement>\n<edit>\n<old>\nimport zzz\n</old>\n<new>\nimport slices\n</new>\n</edit>\n<edit>\n<old>\n  loop\n</old>\n<new>\nx\n</new>\n</edit>")]]),
  refuse = fake("refuse", [[assert(io.read("*a"):find("CLAUDE.md", 1, true)); io.write("No: rule X.\nSee docs.\n<replacement>\nb\n</replacement>")]]),
  noted = fake("noted", [[io.write("<replacement>\nB\n</replacement>\nUsed the helper.")]]),
  only = fake("only", [[io.write("<results>\n</results>\n<answer>\nJust text\n</answer>")]]),
} })

local n = 0
local function eq(got, want, what)
  assert(vim.deep_equal(got, want), what .. "\ngot  " .. vim.inspect(got) .. "\nwant " .. vim.inspect(want))
  n = n + 1
  print("ok " .. what)
end
local function wait() assert(vim.wait(5000, function() return next(runner.jobs) == nil end), "timeout"); vim.wait(30) end
local function buf(lines) vim.cmd("enew!"); vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.bo.undolevels = vim.bo.undolevels -- close the undo step, as a keypress would
end
local function all() return vim.api.nvim_buf_get_lines(0, 0, -1, false) end

eq(p.parse_results("<results>\nC:\\a b\\x.lua:3:n\n</results>")[1], { path = "C:\\a b\\x.lua", lnum = 3, note = "n" }, "windows path")
eq(p.parse_replacement("<replacement>\r\na\r\nb\r\n</replacement>"), { "a", "b" }, "CRLF answer")
eq(p.parse_replacement("<replacement>\n</replacement>"), {}, "empty answer deletes")
eq({ p.note("Hi\r\n<replacement>\nx\n</replacement>\nBye", "replacement"), p.note(" <replacement>\nx\n</replacement>\n", "replacement") },
  { "Hi\n\nBye", nil }, "note is the text around the answer")
for name, text in pairs({ replace = p.replace({ task = "", path = "", filetype = "", first = 1, last = 1, before = "", selection = "", after = "" }),
  search = p.search(""), plan = p.plan(""), step = p.step({ goal = "", plan = {}, step = "", path = "", needs = {} }) }) do
  eq(text:find("CLAUDE.md, AGENTS.md and the documents they point to", 1, true) ~= nil, true, name .. " prompt asks to follow the project's rules")
  eq(text:find("You cannot run commands (git, tests, builds, installs) and there is no follow-up conversation.", 1, true) ~= nil, true, name .. " prompt says what vai cannot do")
end

t.set_provider("good"); buf({ "f()", "  return 1", "end" })
vim.cmd("2Vai double it"); wait()
eq(all(), { "f()", "  return 2", "", "  -- è", "end" }, "replace keeps indentation and blank lines")
vim.cmd("silent undo"); eq(all(), { "f()", "  return 1", "end" }, "single undo")

t.set_provider("slow"); buf({ "a", "b", "c" })
vim.cmd("2Vai x"); vim.api.nvim_buf_set_lines(0, 0, 0, false, { "top" }); wait()
eq(all(), { "top", "a", "NEW", "c" }, "follows edits above")
buf({ "a", "b", "c" }); vim.cmd("2Vai x"); vim.api.nvim_buf_set_lines(0, 1, 2, false, { "mine" }); wait()
eq(all(), { "a", "mine", "c" }, "never overwrites a changed selection")
eq(vim.fn.getreg('"'), "NEW\n", "answer yanked instead")
buf({ "a" }); vim.cmd("1Vai x"); vim.cmd("Vai!"); wait()
eq({ all(), msgs[#msgs] }, { { "a" }, "vai: stopped 1 request(s)" }, "stop")

vim.o.hidden = true; buf({ "a", "b" }); local first = vim.api.nvim_get_current_buf()
vim.cmd("1Vai x"); vim.cmd("enew"); wait()
eq({ all(), vim.api.nvim_buf_get_lines(first, 0, -1, false) }, { { "" }, { "NEW", "b" } }, "lands in the original file after switching")
buf({ "" }); vim.cmd("Vai write it"); wait()
eq(all(), { "NEW" }, "fills a new empty file")

-- #clip: a fake clipboard, so no real image is needed
local clip = require("vai.clip")
eq({ { clip.strip("why #clip") }, { clip.strip("#clip, why") }, { clip.strip("x#clip #clipboard") } },
  { { "why", true }, { ", why", true }, { "x#clip #clipboard", false } }, "#clip found only as a word")
local real_save, saved = clip.save, nil
clip.save = function(path, cb) saved = path; vim.fn.writefile({ "png" }, path); vim.schedule(function() cb() end) end
t.config.providers.seen = fake("seen", [[
local i = io.read("*a"); local p = i:match("Screenshot from the user, part of this request: ([^\n]+)")
local f = p and io.open(p, "rb"); local ok = f and f:read("*a"):find("png") and not i:find("#clip", 1, true)
local word = ok and "SEEN" or "MISSING"
io.write(i:find("<selection>", 1, true) and ("<replacement>\n" .. word .. "\n</replacement>") or ("<results>\n</results>\n<answer>\n" .. word .. "\n</answer>"))]])
t.set_provider("seen"); buf({ "a" }); vim.cmd("1Vai fix #clip"); vim.wait(50); wait()
eq({ all(), saved:match("%.png$") ~= nil }, { { "SEEN" }, true }, "#clip: edit gets the screenshot")
vim.cmd("Vai ?why #clip"); vim.wait(50); wait()
eq({ vim.api.nvim_win_get_config(0).title[1][1], all()[1] }, { " why ", "SEEN" }, "#clip: question gets the screenshot"); vim.cmd("close")
clip.save = function(_, cb) vim.schedule(function() cb("there is no image on the clipboard") end) end
local runs = 0; local real_run = t._run; t._run = function(...) runs = runs + 1; return real_run(...) end
buf({ "a" }); vim.cmd("1Vai fix #clip"); vim.wait(100)
eq({ all(), runs, msgs[#msgs], vim.tbl_count(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, {})) },
  { { "a" }, 0, "vai: there is no image on the clipboard", 0 }, "#clip with no image: nothing sent")
vim.cmd("Vai ?why #clip"); vim.wait(100)
eq({ runs, msgs[#msgs] }, { 0, "vai: there is no image on the clipboard" }, "#clip with no image: no question sent")
t._run, clip.save = real_run, real_save

-- imports: the answer may add what the new text needs elsewhere in the file
t.config.context_lines = 1
local src = { "import a", "x1", "x2", "func f() {", "  loop", "}" }
t.set_provider("imports"); buf(src); vim.cmd("5Vai use slices"); wait()
eq({ all(), msgs[#msgs] }, { { "import a", "import slices", "x1", "x2", "func f() {", "  slices", "}" },
  "vai: done, plus 1 edit(s) elsewhere in the file, press u to undo" }, "import added with the change")
vim.cmd("silent undo"); eq(all(), src, "one undo takes back the change and the import")
t.set_provider("lost"); buf(src); vim.cmd("5Vai use slices"); wait()
eq({ all(), msgs[#msgs - 1], msgs[#msgs] }, { { "import a", "x1", "x2", "func f() {", "  slices", "}" }, "vai: done, press u to undo",
  "vai: could not add this outside the selection, add it by hand:\nimport slices\nx" }, "edits not found or inside the selection: told, not applied")
t.config.context_lines = 100
eq(p.edits("<edit>\n<old>\na\n</old>\n<new>\nb\n</new>\n</edit>"), { { old = { "a" }, new = { "b" } } }, "edit blocks parsed")

t.set_provider("refuse"); buf({ "a", "b", "c" }); local tick = vim.b.changedtick
local wins0 = #vim.api.nvim_list_wins()
vim.cmd("2Vai x"); wait()
eq({ vim.bo.filetype, vim.bo.modifiable, all(), msgs[#msgs] },
  { "markdown", false, { "No: rule X.", "See docs." }, "vai: left unchanged, see the note (q closes it)" }, "refusal: its reason opens in a window")
vim.cmd("close")
eq({ all(), vim.b.changedtick, #vim.api.nvim_list_wins() }, { { "a", "b", "c" }, tick, wins0 }, "refusal leaves the buffer untouched")
t.set_provider("noted"); vim.cmd("2Vai x"); wait()
eq({ all(), msgs[#msgs] }, { { "a", "B", "c" }, "vai: done, press u to undo: Used the helper." }, "short note goes in the message")

for name, want in pairs({ bad = "refuse", fail = "not logged in" }) do
  t.set_provider(name); buf({ "a" }); vim.cmd("1Vai x"); wait()
  eq({ all(), msgs[#msgs]:find(want, 1, true) ~= nil }, { { "a" }, true }, name .. " answer leaves buffer alone")
end

vim.fn.writefile({ "1", "2" }, dir .. "/a.txt")
t.set_provider("find"); vim.cmd("Vai ?where"); wait()
local q = vim.fn.getqflist()
eq({ #q, q[1].lnum, q[1].text }, { 1, 2, "here: it is" }, "search fills quickfix, drops missing files")
eq(vim.bo.buftype, "quickfix", "locations alone open quickfix")
vim.cmd("cclose")
local wins = #vim.api.nvim_list_wins()
t.set_provider("here")
vim.cmd("edit a.txt | 2"); vim.cmd("Vai ?what is this file for"); wait()
eq(all()[1], "a.txt, cursor on line 2", "question knows the open file and line"); vim.cmd("close")
vim.cmd("enew"); vim.cmd("Vai ?what is this"); wait()
eq(all()[1], "no file", "no open file: nothing about it"); vim.cmd("close")
eq(p.plan("g", { path = "x.go", line = 3, modified = true }):find("x.go, cursor on line 3. Words like \"this file\" or \"here\" refer to it. It has unsaved changes", 1, true) ~= nil, true, "plan knows the open file, and that it is unsaved")
vim.cmd("silent! %bwipeout!")
t.set_provider("explain"); vim.cmd("Vai ?how"); wait()
eq({ all(), vim.bo.filetype, vim.bo.modifiable }, { { "It **works**.", "", "see </results>", "b.txt:1:x" }, "markdown", false }, "explanation opens in a window")
eq({ vim.api.nvim_win_get_config(0).relative, vim.api.nvim_win_get_config(0).title[1][1] }, { "editor", " how " }, "as a popover titled with the question")
q = vim.fn.getqflist()
eq({ #q, q[1].text }, { 1, "start" }, "its places go to quickfix")
vim.cmd("copen"); vim.wait(50)
eq({ vim.bo.buftype, #vim.api.nvim_list_wins() }, { "quickfix", wins + 1 }, ":copen from the explanation opens quickfix and closes it")
vim.cmd("cclose")
t.set_provider("explain"); vim.cmd("Vai ?how"); wait()
vim.api.nvim_feedkeys("q", "tx", false)
eq(#vim.api.nvim_list_wins(), wins, "q closes the explanation")
t.set_provider("only"); vim.cmd("Vai ?why"); wait()
eq({ all()[1], #vim.fn.getqflist() }, { "Just text", 1 }, "no places: old quickfix list kept")
vim.cmd("close")
-- like neo-tree: a floating window that closes any split made from it
for name, ft in pairs({ only = "markdown", find = "qf" }) do
  local fbuf = vim.api.nvim_create_buf(false, true)
  local float = vim.api.nvim_open_win(fbuf, true, { relative = "editor", row = 1, col = 1, width = 9, height = 3 })
  local au = vim.api.nvim_create_autocmd("WinEnter", { callback = function()
    local w = vim.api.nvim_get_current_win()
    if w ~= float and vim.api.nvim_win_get_buf(w) == fbuf then vim.api.nvim_win_close(w, true) end
  end })
  t.set_provider(name); vim.cmd("Vai ?x"); wait()
  eq({ vim.bo.filetype, #vim.api.nvim_list_wins() }, { ft, wins + 2 }, ft .. " opens while a floating window has focus")
  vim.api.nvim_del_autocmd(au); vim.cmd("close"); vim.api.nvim_win_close(float, true)
end
local function read(f) vim.cmd("silent buffer " .. vim.fn.bufadd(f)); return all() end
vim.o.hidden = true
for _, how in ipairs({ "edit b.txt", "bdelete", "bwipeout" }) do
  vim.cmd("silent! %bwipeout!")
  vim.fn.writefile({ "a1", "a2", "a3" }, "a.txt"); vim.fn.writefile({ "b1", "b2" }, "b.txt")
  t.set_provider("slow")
  vim.cmd("edit a.txt | 2Vai x"); vim.cmd("3Vai x"); vim.cmd(how); vim.cmd("edit b.txt | 1Vai x")
  eq(vim.tbl_count(runner.jobs), 3, "three at once"); wait()
  eq({ read("b.txt"), read("a.txt"), vim.bo.modified, vim.fn.readfile("a.txt") },
    { { "NEW", "b2" }, { "a1", "NEW", "NEW" }, true, { "a1", "a2", "a3" } }, "all land after :" .. how .. ", unsaved")
end
vim.cmd("silent! %bwipeout!"); vim.cmd("edit b.txt | 1Vai x"); vim.cmd("bwipeout")
vim.fn.writefile({ "other" }, "b.txt"); vim.fn.setreg('"', ""); wait()
eq({ read("b.txt"), vim.fn.getreg('"') }, { { "other" }, "NEW\n" }, "closed file changed on disk: yanked")

vim.cmd("Vai @good"); eq(t.config.provider, "good", "@ switches provider")

local function press(keys) vim.api.nvim_feedkeys(vim.keycode(keys), "tx", false) end
t.setup({ key = "<F2>" })
local real, calls = { t.replace, t.search, t.stop }, {}
t.replace = function(a, b, x) calls[#calls + 1] = { a, b, x } end
t.search = function(x) calls[#calls + 1] = x end
t.stop = function() calls[#calls + 1] = "stop" end
buf({ "a", "b", "c" })
press("gg:vai fix it<CR>"); press("ggVj:vai both<CR>"); press(":vai ?where<CR>"); press(":vai?here<CR>"); press(":vai!<CR>")
press("ggVj: vai spaced<CR>"); press(":2,3 vai range<CR>"); press(":%vai all<CR>")
press(":let g:vai_word = 'e vai'<CR>")
press("ggVj<F2>"); press("<F2>")
eq(calls, { { 1, 1, "fix it" }, { 1, 2, "both" }, "where", "here", "stop", { 1, 2, "spaced" }, { 2, 3, "range" }, { 1, 3, "all" }, { 1, 2, "" }, "" }, "lowercase command and shortcut key")
eq(vim.g.vai_word, "e vai", "vai inside other commands stays lowercase")
t.replace, t.search, t.stop = unpack(real)
dofile(root .. "/tests/plan.lua")({ t = t, p = p, runner = runner, eq = eq, wait = wait, all = all, fake = fake, press = press, msgs = msgs })
print(n .. " checks passed")
