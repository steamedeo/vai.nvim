-- #clip in a request attaches the image on the clipboard, such as a screenshot.
-- The image goes to a file in Neovim's temp folder, which Neovim deletes when it quits.
local M = {}

local WINDOWS = [[
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$img = [System.Windows.Forms.Clipboard]::GetImage()
if (-not $img) { exit 3 }
$img.Save($env:VAI_CLIP, [System.Drawing.Imaging.ImageFormat]::Png)
]]

--- How to save the clipboard image to `path` on this system: a command, and whether it writes to stdout.
--- nil and a message when no tool is available.
function M.command(path)
  local has = function(bin) return vim.fn.executable(bin) == 1 end
  if vim.fn.has("win32") == 1 then
    return { "powershell.exe", "-NoProfile", "-NonInteractive", "-STA", "-Command", WINDOWS }
  elseif vim.fn.has("mac") == 1 then
    if has("pngpaste") then return { "pngpaste", path } end
    return { "osascript",
      "-e", "set f to open for access POSIX file " .. ('"%s"'):format(path) .. " with write permission",
      "-e", "write (the clipboard as «class PNGf») to f",
      "-e", "close access f" }
  elseif vim.env.WAYLAND_DISPLAY and has("wl-paste") then
    return { "wl-paste", "--type", "image/png" }, true
  elseif has("xclip") then
    return { "xclip", "-selection", "clipboard", "-target", "image/png", "-out" }, true
  end
  return nil, "#clip needs wl-paste (Wayland) or xclip (X11)"
end

--- Save the clipboard image as a PNG at path. cb(err) on the main loop, err nil when it worked.
function M.save(path, cb)
  local cmd, to_stdout = M.command(path)
  if not cmd then return vim.schedule(function() cb(to_stdout) end) end
  if vim.fn.executable(cmd[1]) == 0 then
    return vim.schedule(function() cb(("#clip needs %s"):format(cmd[1])) end)
  end
  vim.system(cmd, { env = { VAI_CLIP = path }, timeout = 15000 }, vim.schedule_wrap(function(r)
    if to_stdout and r.code == 0 and r.stdout and #r.stdout > 0 then
      local f = io.open(path, "wb")
      if f then f:write(r.stdout); f:close() end
    end
    local size = (vim.uv.fs_stat(path) or {}).size or 0
    cb(size == 0 and "there is no image on the clipboard, copy one first (Win+Shift+S on Windows)" or nil)
  end))
end

--- Text without #clip, and whether it was there.
function M.strip(text)
  local out, n = (" " .. text .. " "):gsub("%s#clip%f[^%w_]", " ")
  return vim.trim(out), n > 0
end

--- Calls cb(text) with #clip turned into a pointer to the saved image, or cb(nil, err).
--- Text without #clip goes straight through.
function M.attach(text, cb)
  local rest, wanted = M.strip(text)
  if not wanted then return cb(text) end
  local path = vim.fs.normalize(vim.fn.tempname() .. ".png")
  if vim.fn.has("win32") == 1 then path = path:gsub("/", "\\") end
  M.save(path, function(err)
    if err then return cb(nil, err) end
    if rest == "" then rest = "see the screenshot" end
    cb(rest .. "\nScreenshot from the user, part of this request: " .. path
      .. "\nOpen this image file with your file reading tool before you answer.")
  end)
end

return M
