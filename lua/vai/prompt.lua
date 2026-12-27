-- Prompt text and answer parsing. No editor state, so it is easy to test or port.
local M = {}

-- The project's own decisions come first, wherever they are written down.
local RULES = "Follow the project's own instructions and decisions, if it has any: CLAUDE.md, AGENTS.md and the documents they point to. Read the ones that matter for this task first. Do not mention them when there are none."
-- The AI runs one-shot and read-only, and does not know it unless told.
local LIMITS = "You are running inside vai, a Neovim plugin: you can read and search files, and vai applies the text you return."
  .. " You cannot run commands (git, tests, builds, installs) and there is no follow-up conversation."
  .. " If part of the request needs that, such as committing or pushing, do the rest and say in one line"
  .. " that the user has to do that part, for example with git in a terminal. Never offer to do it later."
local QUIET = "Write nothing outside the tags, unless the user must know something, such as why you did not do the task as asked."

function M.replace(ctx)
  return table.concat({
    "You are editing one selection of a file inside a text editor.",
    "You may read other project files for context. Do not try to edit any file.",
    LIMITS,
    RULES,
    "",
    "Task: " .. ctx.task,
    "",
    ("File: %s (filetype: %s), selected lines %d-%d"):format(ctx.path, ctx.filetype, ctx.first, ctx.last),
    "The text below is the live buffer and may be newer than the file on disk.",
    "",
    ctx.top and table.concat({ "Start of the file, for imports:", "<top>", ctx.top, "</top>", "" }, "\n") or "",
    "<before>", ctx.before, "</before>",
    "<selection>", ctx.selection, "</selection>",
    "<after>", ctx.after, "</after>",
    "",
    "Answer with the full new text for the selection only, between <replacement> and </replacement>,",
    "each tag on its own line. Keep the original indentation. No markdown fences inside the tags.",
    "If the new text needs something outside the selection, such as an import, add it yourself after the replacement",
    "with one edit per place, each tag on its own line:",
    "<edit>", "<old>", "whole lines copied exactly from the file, outside the selection", "</old>",
    "<new>", "the lines that replace them", "</new>", "</edit>",
    "Use edits only for what the new text needs (imports, includes and similar declarations), never to change other code.",
    "Each <old> must appear exactly once in the file. Edit the file's existing import section when it has one.",
    "If the task goes against the project's instructions, follow the instructions instead: change the text so it",
    "follows them, or give the selection back unchanged, and say why outside the tags.",
    QUIET,
  }, "\n")
end

--- Where the user is, so "this file" and "here" mean something. Empty when no file is open.
---@param at? { path: string, line: integer, modified: boolean }
local function open_file(at)
  if not at then return "" end
  return ("\nThe user has this file open: %s, cursor on line %d. Words like \"this file\" or \"here\" refer to it.%s"
    .. " Use it only when the request refers to it; otherwise answer for the whole project and do not mention it."):format(
    at.path, at.line, at.modified and " It has unsaved changes, so the copy on disk may be older." or "")
end

function M.search(task, at)
  return table.concat({
    "Answer a question about the project in the current directory. Read what you need. Do not edit any file.",
    LIMITS,
    RULES,
    "",
    "Question: " .. task .. open_file(at),
    "",
    "First give the relevant locations, one per line, most relevant first, between <results> and </results>.",
    "Line format: relative/path:line:short note",
    "If there are none, leave the block empty.",
    "",
    "If the question asks where something is, or to find or list places, stop there.",
    "Only if a list of locations does not answer it (how, why, what does it do), add a short explanation",
    "in Markdown between <answer> and </answer>, each tag on its own line.",
  }, "\n")
end

local function block(out, tag)
  out = out:gsub("\r\n", "\n")
  local _, s = out:find("<" .. tag .. ">", 1, true)
  if not s then return end
  -- last closing tag, so the code itself may mention the tag
  local e, from = nil, s + 1
  while true do
    local i = out:find("</" .. tag .. ">", from, true)
    if not i then break end
    e, from = i, i + 1
  end
  if not e then return end
  return (out:sub(s + 1, e - 1):gsub("^[ \t]*\n", "", 1))
end

---@return string[]|nil lines nil when the answer has no replacement block
function M.parse_replacement(out)
  local body = block(out, "replacement")
  if not body then return end
  if body == "" then return {} end
  body = body:gsub("\n[ \t]*$", "", 1)
  return vim.split(body, "\n", { plain = true })
end

---@return { path: string, lnum: integer, note: string }[]|nil
function M.parse_results(out)
  out = out:gsub("<answer>.*</answer>", "") -- the explanation may mention the results tag
  local body = block(out, "results")
  if not body then return end
  local items = {}
  for line in vim.gsplit(body, "\n", { plain = true }) do
    -- the first ":<digits>:" ends the path, so C:\x.lua:3:note works too
    local path, lnum, note = line:match("^%s*[-*]?%s*(.-):(%d+):%s*(.*)$")
    if path and path ~= "" then
      items[#items + 1] = { path = path, lnum = tonumber(lnum), note = note }
    end
  end
  return items
end

--- What the AI wrote outside the answer blocks, such as why it left the text unchanged. nil when nothing.
function M.note(out, ...)
  out = out:gsub("\r\n", "\n")
  for _, tag in ipairs({ ... }) do out = out:gsub("<" .. tag .. ">.*</" .. tag .. ">", "") end
  out = vim.trim((out:gsub("<nochange>", "")))
  return out ~= "" and out or nil
end

---@return string[]|nil lines nil when there is no explanation
function M.parse_answer(out)
  local body = vim.trim(block(out, "answer") or "")
  if body ~= "" then return vim.split(body, "\n", { plain = true }) end
end

---------------------------------------------------------------- plans

function M.plan(goal, at)
  return table.concat({
    "Plan a code change in the project in the current directory. Read what you need. Do not edit any file.",
    LIMITS,
    RULES,
    "",
    "Goal: " .. goal .. open_file(at),
    "",
    "Answer with one line per file to create or change, between <plan> and </plan>, each tag on its own line.",
    "Line format:",
    "1. relative/path: what to change in this file",
    "2. other/path (after 1): what to change in this file",
    "Rules:",
    "- One line per file, never the same file twice. As few files as the goal needs, tests included if the project has tests.",
    "- Use (after N) only when the step needs new code from step N. Other steps run at the same time.",
    "- Each line must be clear on its own: name the functions, types and signatures that other files rely on.",
    "- Keep each step on a single line, a sentence or two. Never write the file's content, outlines or sub-lists in the plan:",
    "  the step writes the file later, with the full goal in front of it.",
    "- Files can only be created or changed, not deleted or renamed.",
    "- If nothing needs to change, leave the block empty.",
    "- If the goal goes against the project's instructions, plan a version that follows them, or leave the block empty,",
    "  and say why outside the tags.",
    QUIET,
  }, "\n")
end

---@param ctx { goal: string, plan: string[], step: string, path: string, base?: string[], needs: { path: string, lines: string[] }[] }
function M.step(ctx)
  local t = {
    "You are doing one step of a planned change. Other steps are done separately, some at the same time.",
    "You may read other project files for context. Do not try to edit any file.",
    LIMITS,
    RULES,
    "If the step goes against them, follow the instructions instead and say why outside the tags. " .. QUIET,
    "",
    "Goal: " .. ctx.goal,
    "",
    "Full plan:",
    table.concat(ctx.plan, "\n"),
    "",
    "Your step: " .. ctx.step,
    "Change only this file: " .. ctx.path,
  }
  local function add(...) vim.list_extend(t, { ... }) end
  for _, n in ipairs(ctx.needs) do
    add("", "New version of " .. n.path .. " (not on disk yet, trust this one):", "<needed>", table.concat(n.lines, "\n"), "</needed>")
  end
  if ctx.base then
    add("", "Current text of " .. ctx.path .. " (may be newer than the file on disk):",
      "<current>", table.concat(ctx.base, "\n"), "</current>", "",
      "Answer with one or more edits, each tag on its own line:",
      "<edit>", "<old>", "whole lines copied exactly from the current text", "</old>",
      "<new>", "the lines that replace them", "</new>", "</edit>",
      "Rules: each <old> must appear exactly once in the file, so include enough lines around the change.",
      "Edits must not overlap. Keep the indentation. No markdown fences.",
      "If this file needs no change, answer only <nochange>.")
  else
    add("", "This file does not exist yet. Answer with its full text between <file> and </file>,",
      "each tag on its own line. No markdown fences.")
  end
  return table.concat(t, "\n")
end

---@return string[]|nil
function M.parse_plan(out)
  local body = block(out, "plan")
  if not body then return end
  return vim.tbl_filter(function(l) return l:match("%S") ~= nil end, vim.split(body, "\n", { plain = true }))
end

--- Find needle in lines. Returns the first line number, or nil and how many matches there were.
local function find(lines, needle)
  for _, clean in ipairs({ function(l) return l end, function(l) return (l:gsub("%s+$", "")) end }) do
    local hits, at = 0, nil
    for i = 1, #lines - #needle + 1 do
      local same = true
      for j = 1, #needle do
        if clean(lines[i + j - 1]) ~= clean(needle[j]) then same = false break end
      end
      if same then hits, at = hits + 1, at or i end
    end
    if hits == 1 then return at end
    if hits > 1 then return nil, hits end
  end
  return nil, 0
end

M.find = find

--- The <edit> blocks of an answer as { old, new } line lists, or nil and the reason.
function M.edits(out)
  local edits, part, cur = {}, nil, nil
  for line in vim.gsplit((out:gsub("\r\n", "\n")), "\n", { plain = true }) do
    local tag = vim.trim(line)
    if not part and tag == "<edit>" then cur = {}
    elseif cur and not part and (tag == "<old>" or tag == "<new>") then part = tag:sub(2, 4); cur[part] = {}
    elseif part and tag == "</" .. part .. ">" then part = nil
    elseif part then table.insert(cur[part], line)
    elseif cur and tag == "</edit>" then edits[#edits + 1], cur = cur, nil end
  end
  if cur then return nil, "the answer was cut off" end
  for i, e in ipairs(edits) do
    if not (e.old and e.new) or #e.old == 0 then return nil, ("edit %d is incomplete"):format(i) end
  end
  return edits
end

--- New text of the file, or nil and the reason. All edits apply or none do.
---@param base string[]|nil nil for a new file
function M.parse_step(out, base)
  if not base then
    local body = block(out, "file")
    if not body then return nil, "no <file> in the answer" end
    return vim.split((body:gsub("\n[ \t]*$", "", 1)), "\n", { plain = true })
  end
  local edits, why = M.edits(out)
  if not edits then return nil, why end
  if #edits == 0 then
    if out:find("<nochange>", 1, true) then return base end
    return nil, "no edits in the answer"
  end
  for i, e in ipairs(edits) do
    local at, hits = find(base, e.old)
    if not at then return nil, ("edit %d matches %d places in the file"):format(i, hits) end
    e.at = at
  end
  table.sort(edits, function(a, b) return a.at < b.at end)
  local new, pos = {}, 1
  for _, e in ipairs(edits) do
    if e.at < pos then return nil, "edits overlap" end
    vim.list_extend(new, base, pos, e.at - 1)
    vim.list_extend(new, e.new)
    pos = e.at + #e.old
  end
  vim.list_extend(new, base, pos)
  return #new > 0 and new or { "" }
end

return M
