-- Optimized Rex configuration for multi-machine + multi-agent workflows
-- (Claude Code, Antigravity/agy, Codex CLI, and Amp over Tailscale).
-- Host-specific private overrides can be placed in ~/.config/rex/local.lua.

require("resume")
require("actions")
require("keys")

pcall(require, "local")
