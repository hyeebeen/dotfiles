-- Program Resume trust rules (OSC 7577 + foreground process detect rules).
-- Optimized for Claude Code, Codex CLI, Antigravity (agy), and Amp.
-- Automatically strips dangerous permission-bypass flags upon session recovery.

-- Disable unused built-in agent rules.
for _, unused in ipairs({ "copilot", "crush", "gemini", "opencode", "pi", "vibe" }) do
  rex.set("resume.trust." .. unused, false)
end

-- Restore Claude Code with permission checks re-enabled after a restart.
rex.set("resume.trust.claude.flags.--dangerously-skip-permissions", "drop")

-- Extend built-in Codex rule so interactive flags like --no-alt-screen survive
-- restarts while one-shot subcommands and sandbox-bypass flags do not.
rex.set("resume.trust.codex.except", {
  "a",
  "app",
  "app-server",
  "apply",
  "archive",
  "cloud",
  "completion",
  "debug",
  "delete",
  "doctor",
  "e",
  "exec",
  "exec-server",
  "features",
  "help",
  "login",
  "logout",
  "mcp",
  "mcp-server",
  "migrate-nfs-db",
  "migrate-rollouts",
  "plugin",
  "queue",
  "remote-control",
  "review",
  "sandbox",
  "unarchive",
  "update",
})

local CODEX_FLAGS = {
  ["-a"] = { "keep", values = 1 },
  ["--ask-for-approval"] = { "keep", values = 1 },
  ["--add-dir"] = { "keep", values = 1 },
  ["--all"] = "drop",
  ["--approve-for-me"] = "keep",
  ["-c"] = { "keep", values = 1 },
  ["--config"] = { "keep", values = 1 },
  ["-C"] = { "drop", values = 1 },
  ["--cd"] = { "drop", values = 1 },
  ["--cloud"] = "keep",
  ["--dangerously-bypass-approvals-and-sandbox"] = "drop",
  ["--dangerously-bypass-hook-trust"] = "drop",
  ["--disable"] = { "keep", values = 1 },
  ["--enable"] = { "keep", values = 1 },
  ["--env"] = { "keep", values = 1 },
  ["--full-auto"] = "keep",
  ["-i"] = { "drop", values = "many" },
  ["--image"] = { "drop", values = "many" },
  ["--include-non-interactive"] = "drop",
  ["--last"] = "drop",
  ["--local-provider"] = { "keep", values = 1 },
  ["-m"] = { "keep", values = 1 },
  ["--model"] = { "keep", values = 1 },
  ["--no-alt-screen"] = "keep",
  ["--no-daemon"] = "keep",
  ["--oss"] = "keep",
  ["-p"] = { "keep", values = 1 },
  ["--profile"] = { "keep", values = 1 },
  ["--remote"] = { "keep", values = 1 },
  ["--remote-auth-token-env"] = { "keep", values = 1 },
  ["-s"] = { "keep", values = 1 },
  ["--sandbox"] = { "keep", values = 1 },
  ["--search"] = "keep",
  ["--strict-config"] = "keep",
  ["--worktree"] = "drop",
}
for flag, spec in pairs(CODEX_FLAGS) do
  rex.set("resume.trust.codex.flags." .. flag, spec)
end

-- Antigravity CLI (reported via ~/.gemini/antigravity-cli/statusline.py).
rex.set("resume.trust.agy", {
  command = { "agy", "--resume", rex.match.uuid },
  except = {
    "acp",
    "agent",
    "agents",
    "changelog",
    "conversations",
    "help",
    "install",
    "mcp",
    "mic-serve",
    "models",
    "plugin",
    "plugins",
    "remote-control",
    "update",
    "usage",
  },
  flags = {
    ["--add-dir"] = { "keep", values = 1 },
    ["--agent"] = { "keep", values = 1 },
    ["-c"] = "drop",
    ["--continue"] = "drop",
    ["--conversation"] = { "drop", values = "optional" },
    ["--dangerously-skip-permissions"] = "drop",
    ["--effort"] = { "keep", values = 1 },
    ["-i"] = { "drop", values = 1 },
    ["--log-file"] = { "keep", values = 1 },
    ["--mode"] = { "keep", values = 1 },
    ["--model"] = { "keep", values = 1 },
    ["--new-project"] = "drop",
    ["--project"] = { "keep", values = 1 },
    ["--prompt-interactive"] = { "drop", values = 1 },
    ["-r"] = { "drop", values = "optional" },
    ["--remote-agent"] = "keep",
    ["--remote-control"] = "keep",
    ["--resume"] = { "drop", values = "optional" },
    ["--sandbox"] = "keep",
    ["--settings"] = { "keep", values = 1 },
  },
})

-- Amp CLI (reported via ~/.config/amp/plugins/rex-resume.ts).
rex.set("resume.trust.amp", {
  command = { "amp", "threads", "continue", rex.match.uuid({ prefix = "T-" }) },
})

-- Automatic SSH resume would replay a saved alias without checking its destination.
rex.set("resume.trust.ssh", false)

-- Interactive tools resumed by foreground process detection.
rex.set("resume.trust.yazi", {
  command = { "yazi" },
  flags = {
    ["--cwd-file"] = { "drop", values = 1 },
  },
  detect = true,
})

rex.set("resume.trust.lazygit", {
  command = { "lazygit" },
  detect = true,
})

rex.set("resume.trust.btop", {
  command = { "btop" },
  detect = true,
})
