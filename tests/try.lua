-- Practice sandbox with the real CLI. From the plugin folder:
--   nvim --clean -u tests/try.lua
-- Ignores your own config. Uses a small throwaway project, recreated on every start.
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
local dir = vim.fs.normalize(vim.fn.stdpath("cache") .. "/vai-try")
vim.fn.delete(dir, "rf")
vim.fn.mkdir(dir .. "/shop", "p")
vim.fn.writefile(vim.split([[
from shop.pricing import apply_discount


def subtotal(items):
    result = 0
    for item in items:
        result = result + item.price * item.qty
    return result


def checkout(items, code):
    total = subtotal(items)
    return apply_discount(total, code)]], "\n"), dir .. "/shop/cart.py")
vim.fn.writefile(vim.split([[
RATES = {"WELCOME": 0.10, "XMAS": 0.25}


def apply_discount(total, code):
    if code in RATES:
        return total - total * RATES[code]
    else:
        return total


def with_vat(total):
    return round(total * 1.22, 2)]], "\n"), dir .. "/shop/pricing.py")

vim.opt.rtp:prepend(root)
vim.g.mapleader = " "
vim.o.number, vim.o.termguicolors, vim.o.swapfile = true, true, false
vim.cmd.colorscheme("habamax")
vim.cmd.cd(vim.fn.fnameescape(dir))
require("vai").setup({ provider = "claude", key = "<leader>v" })
vim.api.nvim_create_autocmd("VimEnter", {
  callback = function()
    vim.cmd("edit shop/cart.py")
    local missing = vim.fn.exepath("claude") == ""
    vim.notify(missing and "vai: 'claude' was not found in PATH" or "vai sandbox ready",
      missing and vim.log.levels.ERROR or vim.log.levels.INFO)
  end,
})
