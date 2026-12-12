-- What home-manager knows about this host, and the paths that follow from it.
-- The values come from lua/nix-host.lua, which default.nix generates next to
-- this config. Without it (nvim started from a plain copy of this directory)
-- everything behaves like the full profile on a host with ~/NixConfig.
local ok, generated = pcall(require, "nix-host")
if not ok then
  generated = {}
end

local obsidian_vault = generated.obsidian_vault
if not ok then
  obsidian_vault = "Marius' Remote Vault"
end

local M = {
  -- "full" on dev hosts, "base" on servers, ISOs and non-developer machines
  profile = generated.profile or "full",
  -- Where the host's flake is checked out; downstream hosts check out their
  -- own repository there, which does not contain this directory
  flake_path = generated.flake_path or vim.fn.expand("~/NixConfig"),
  is_wsl = generated.is_wsl or false,
  -- Name of the Obsidian vault directory under ~/Documents, or nil if unset
  obsidian_vault = obsidian_vault,
}

-- Personal and development plugins only load on the full profile
M.full = M.profile == "full"

-- This directory inside a checkout of this flake, or nil without one. Files
-- written there (lockfile, snippets) end up in git; the deployed copy under
-- stdpath("config") is a read-only store path.
local checkout = M.flake_path .. "/home-manager/modules/neovim/nvim"
if vim.uv.fs_stat(checkout .. "/lazy-lock.json") then
  M.checkout = checkout
end

M.snippets = (M.checkout or vim.fn.stdpath("config")) .. "/snippets"

local function read(path)
  local f = io.open(path, "r")
  if not f then
    return nil
  end
  local content = f:read("*a")
  f:close()
  return content
end

local function write(path, content)
  local f = assert(io.open(path, "w"))
  f:write(content)
  f:close()
end

-- lazy.nvim rewrites its lockfile after every install and update, so it has
-- to be writable. Without a checkout, copy the deployed lockfile to the state
-- directory whenever a rebuild deploys a different one, so fresh installs
-- still get the pinned commits.
function M.lockfile()
  if M.checkout then
    return M.checkout .. "/lazy-lock.json"
  end
  local state = vim.fn.stdpath("state")
  local lockfile = state .. "/lazy-lock.json"
  local deployed = vim.fn.stdpath("config") .. "/lazy-lock.json"
  local source = vim.uv.fs_realpath(deployed)
  local marker = lockfile .. ".source"
  if source and (read(marker) ~= source or not vim.uv.fs_stat(lockfile)) then
    vim.fn.mkdir(state, "p")
    write(lockfile, read(source))
    write(marker, source)
  end
  return lockfile
end

return M
