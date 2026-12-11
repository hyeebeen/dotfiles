-- Optimized Custom Actions and Command Palette UI for multi-agent workspaces
-- (Claude Code, Antigravity/agy, Codex CLI, Amp) & Tailscale remote sessions.

local TERMINAL = "com.superlogical.terminal"
local SHELL_FLAVOR = "com.superlogical.terminal.shell"
local TUNNEL = "com.superlogical.tunnel"

local LABELED_APPS = {
  agy = true,
  amp = true,
  btop = true,
  claude = true,
  codex = true,
  lazygit = true,
  nvim = true,
  ssh = true,
}

local function url_decode(s)
  return (s:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function parse_pwd(raw)
  if type(raw) ~= "string" or raw == "" then
    return nil
  end
  local path = raw:match("^file://[^/]*(/.*)$")
  if path then
    return url_decode(path)
  end
  if raw:sub(1, 1) == "/" then
    return raw
  end
  return nil
end

local function short_dir_name(dir, home)
  if type(dir) ~= "string" or dir == "" then
    return nil
  end
  local effective_home = home or os.getenv("HOME")
  if effective_home and dir == effective_home then
    return "~"
  end
  local trimmed = dir:gsub("/+$", "")
  return trimmed:match("([^/]+)$") or "/"
end

local function resolve_block_info(block_id)
  local proc = rex.block.call(TERMINAL, "process", { block_id = block_id })
  local cwd, app
  if proc then
    if proc.foreground then
      cwd = proc.foreground.cwd
      app = proc.foreground.name
    end
    if (not cwd or cwd == "") and proc.ancestors then
      for _, anc in ipairs(proc.ancestors) do
        if anc.cwd and anc.cwd ~= "" then
          cwd = anc.cwd
          break
        end
      end
    end
  end
  if not cwd or cwd == "" then
    local p = rex.block.call(TERMINAL, "pwd", { block_id = block_id })
    if p and p.pwd then
      cwd = parse_pwd(p.pwd)
    end
  end
  return cwd, app
end

local cached_host_tag = nil

local function detect_host_tag()
  if cached_host_tag then
    return cached_host_tag
  end
  local override = os.getenv("REX_HOST_TAG")
  if type(override) == "string" and override ~= "" then
    cached_host_tag = override
    return cached_host_tag
  end
  local raw
  local r = rex.exec({ "/usr/sbin/scutil", "--get", "LocalHostName" }, { timeout = 2 })
  if r and r.ok and r.stdout then
    raw = r.stdout:gsub("%s+", "")
  end
  if not raw or raw == "" then
    local h = rex.exec({ "hostname", "-s" }, { timeout = 2 })
    if h and h.ok and h.stdout then
      raw = h.stdout:gsub("%s+", "")
    end
  end
  if type(raw) == "string" and raw ~= "" then
    local lower = raw:lower()
    if lower:find("studio", 1, true) then
      cached_host_tag = "studio"
      return cached_host_tag
    end
    if (lower:find("mac-mini", 1, true) or lower:find("macmini", 1, true)) and not lower:find("justin", 1, true) then
      cached_host_tag = "mini"
      return cached_host_tag
    end
    if lower:find("macbook-pro", 1, true) or lower:find("mbp", 1, true) then
      cached_host_tag = "mbp"
      return cached_host_tag
    end
    local clean = lower:gsub("[^a-z0-9_-]", "")
    if clean ~= "" then
      cached_host_tag = clean
      return cached_host_tag
    end
  end
  cached_host_tag = "rex"
  return cached_host_tag
end

local function format_host_prefix()
  return "[" .. detect_host_tag() .. "] "
end

local function format_pane_label(cwd, app)
  local dir = short_dir_name(cwd)
  if not dir then
    return nil
  end
  local prefix = format_host_prefix()
  if app and LABELED_APPS[app] then
    return prefix .. app .. "@" .. dir
  end
  return prefix .. dir
end

local SCAN_PROJECTS_PY = [[
import json, os

home = os.path.expanduser("~")
items = []
seen = set()

def pretty_path(p):
    return "~" + p[len(home):] if p.startswith(home + "/") else p

def add(path, title, subtitle, icon, detail):
    real = os.path.realpath(path)
    if real in seen or not os.path.isdir(path):
        return
    seen.add(real)
    items.append({
        "id": path,
        "title": title,
        "subtitle": subtitle,
        "icon": icon,
        "detail": detail,
    })

def scan_root(root, label):
    if not os.path.isdir(root):
        return
    if os.path.exists(os.path.join(root, ".git")):
        add(root, os.path.basename(root.rstrip("/")), pretty_path(root), "folder", label)
        return
    try:
        entries = sorted(os.listdir(root))
    except OSError:
        return
    for entry in entries:
        if entry.startswith(".") or entry == "outputs":
            continue
        epath = os.path.join(root, entry)
        if not os.path.isdir(epath):
            continue
        if entry == "worktrees" or entry.endswith("-worktrees"):
            prefix = "" if entry == "worktrees" else f"{entry[:-10]}/"
            try:
                wts = sorted(os.listdir(epath))
            except OSError:
                continue
            for wt in wts:
                wpath = os.path.join(epath, wt)
                if not wt.startswith(".") and os.path.isdir(wpath):
                    add(wpath, f"{prefix}{wt}", pretty_path(wpath), "branch", label)
        elif os.path.exists(os.path.join(epath, ".git")):
            add(epath, entry, pretty_path(epath), "folder", label)
        else:
            try:
                subs = sorted(os.listdir(epath))
            except OSError:
                continue
            added_sub = False
            for sub in subs:
                if sub.startswith("."):
                    continue
                spath = os.path.join(epath, sub)
                if not os.path.isdir(spath):
                    continue
                if sub.endswith("-worktrees"):
                    try:
                        wts = sorted(os.listdir(spath))
                    except OSError:
                        continue
                    for wt in wts:
                        wpath = os.path.join(spath, wt)
                        if not wt.startswith(".") and os.path.isdir(wpath):
                            add(wpath, f"{sub[:-10]}/{wt}", pretty_path(wpath), "branch", entry)
                            added_sub = True
                elif os.path.exists(os.path.join(spath, ".git")):
                    add(spath, sub, pretty_path(spath), "folder", entry)
                    added_sub = True
            if not added_sub:
                add(epath, entry, pretty_path(epath), "folder", label)

# 1. Optional user-configured project roots (~/.config/rex/projects.txt or REX_PROJECT_DIRS)
custom_file = os.path.join(home, ".config", "rex", "projects.txt")
if os.path.isfile(custom_file):
    try:
        for line in open(custom_file, encoding="utf-8"):
            raw = line.strip()
            if raw and not raw.startswith("#"):
                p = os.path.expanduser(os.path.expandvars(raw))
                scan_root(p, os.path.basename(p.rstrip("/")) or "custom")
    except OSError:
        pass

for raw in os.environ.get("REX_PROJECT_DIRS", "").split(":"):
    raw = raw.strip()
    if raw:
        p = os.path.expanduser(os.path.expandvars(raw))
        scan_root(p, os.path.basename(p.rstrip("/")) or "env")

# 2. Common local project directories
dotfiles = os.path.join(home, "dotfiles")
if os.path.isdir(dotfiles):
    add(dotfiles, "dotfiles", "~/dotfiles", "gear", "personal")

for rel, tag in [
    ("Desktop/codeforfun", "codeforfun"),
    ("codeforfun", "codeforfun"),
    ("Developer", "Developer"),
    ("Projects", "Projects"),
    ("Code", "Code"),
    ("workspace", "workspace"),
]:
    scan_root(os.path.join(home, rel), tag)

# 3. External Thunderbolt SSDs (/Volumes/<drive>/...)
if os.path.isdir("/Volumes"):
    try:
        vols = sorted(os.listdir("/Volumes"))
    except OSError:
        vols = []
    for vol in vols:
        if vol.startswith(".") or vol == "Macintosh HD":
            continue
        vroot = os.path.join("/Volumes", vol)
        for sub in ("Developer", "Projects", "Code", "codeforfun", "workspace"):
            scan_root(os.path.join(vroot, sub), f"{vol}/{sub}")

print(json.dumps({"home": home, "items": items}))
]]

local function reject_justin(target)
  if type(target) == "string" and target:lower():find("justin", 1, true) then
    error("Justin's Mac mini is excluded", 0)
  end
end

local function server_ref_from_ctx(ctx)
  if not ctx or ctx.server == nil then
    return nil
  end
  if type(ctx.server) == "string" then
    reject_justin(ctx.server)
    return ctx.server ~= "" and ctx.server or nil
  end
  if type(ctx.server) == "table" then
    reject_justin(ctx.server.label)
    reject_justin(ctx.server.endpoint)
    reject_justin(ctx.server.address)
    return ctx.server.label or ctx.server.endpoint or ctx.server.address
  end
  return nil
end

local function exec_in_session(ctx, argv, opts)
  local server_ref = server_ref_from_ctx(ctx)
  local r, err
  if rex.exec.session then
    r, err = rex.exec.session(argv, opts)
  end
  if not r and not server_ref then
    r, err = rex.exec(argv, opts)
  end
  return r, err
end

local function file_exists(path)
  local fh = io.open(path, "r")
  if fh then
    fh:close()
    return true
  end
  return false
end

local function socket_exists(path)
  if type(path) ~= "string" or path == "" then
    return false
  end
  local r = rex.exec({ "/bin/test", "-S", path }, { timeout = 1 })
  return r ~= nil and r.ok == true
end

local function find_rex_bin()
  local home = os.getenv("HOME") or ""
  local bin_dir = os.getenv("REX_BIN_DIR")
  local candidates = {}
  if bin_dir and bin_dir ~= "" then
    candidates[#candidates + 1] = bin_dir .. "/rex"
  end
  if home ~= "" then
    candidates[#candidates + 1] = home
      .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
    candidates[#candidates + 1] = home .. "/.local/bin/rex"
  end
  candidates[#candidates + 1] = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
  candidates[#candidates + 1] = "/usr/local/bin/rex"
  for _, p in ipairs(candidates) do
    if file_exists(p) then
      return p
    end
  end
  return "rex"
end

local function find_available_editors()
  local defs = {
    {
      id = "cursor",
      title = "Cursor",
      kind = "vscode",
      paths = {
        "/Applications/Cursor.app/Contents/Resources/app/bin/cursor",
        "/usr/local/bin/cursor",
        "/opt/homebrew/bin/cursor",
      },
    },
    {
      id = "code",
      title = "VS Code",
      kind = "vscode",
      paths = {
        "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code",
        "/usr/local/bin/code",
        "/opt/homebrew/bin/code",
      },
    },
    {
      id = "zed",
      title = "Zed",
      kind = "zed",
      paths = {
        "/Applications/Zed.app/Contents/MacOS/cli",
        "/opt/homebrew/bin/zed",
        "/usr/local/bin/zed",
      },
    },
  }
  local found = {}
  for _, d in ipairs(defs) do
    for _, p in ipairs(d.paths) do
      if file_exists(p) then
        found[#found + 1] = { id = d.id, title = d.title, kind = d.kind, bin = p }
        break
      end
    end
  end
  return found
end

local function find_ssh_agent_sock()
  local home = os.getenv("HOME") or ""
  if home ~= "" then
    local op_sock = home .. "/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
    if socket_exists(op_sock) then
      return op_sock
    end
  end
  local env_sock = os.getenv("SSH_AUTH_SOCK")
  if env_sock and env_sock ~= "" and not env_sock:find("/rex/agent/", 1, true) and socket_exists(env_sock) then
    return env_sock
  end
  return nil
end

local function ssh_target_from_endpoint(endpoint)
  if type(endpoint) ~= "string" then
    return nil
  end
  local rest = endpoint:match("^ssh://(.+)$")
  if not rest then
    return nil
  end
  return rest:match("^([^/]+)")
end

local function resolve_remote_ssh_target(server_ref)
  local direct = ssh_target_from_endpoint(server_ref)
  if direct then
    return direct
  end

  local r = rex.exec({ find_rex_bin(), "hosts", "list", "--json" }, { timeout = 3 })
  if r and r.ok then
    local decoded = rex.json.decode(r.stdout or "")
    local hosts = type(decoded) == "table" and decoded.hosts or nil
    if type(hosts) == "table" then
      local lower_ref = type(server_ref) == "string" and server_ref:lower() or nil
      local remote_status = rex.call("server.status")
      local remote_host_id = remote_status and remote_status.host_id or nil

      for _, entry in ipairs(hosts) do
        local h = entry.host or entry
        local label_match = lower_ref and type(h.label) == "string" and h.label:lower() == lower_ref
        local id_match = remote_host_id and h.host_id == remote_host_id
        if label_match or id_match then
          reject_justin(h.label)
          for _, ep in ipairs(h.endpoints or {}) do
            reject_justin(ep)
            local target = ssh_target_from_endpoint(ep)
            if target then
              return target
            end
          end
        end
      end
    end
  end

  return server_ref
end

local function checked_ssh_target(server_ref)
  local target = resolve_remote_ssh_target(server_ref)
  reject_justin(target)
  -- The installer links this directory into the checkout.
  local guard = (os.getenv("HOME") or "") .. "/.config/rex/../../mac-studio-optimized/host-guard.sh"
  local result = rex.exec({ "/bin/bash", guard, "ssh://" .. target }, { timeout = 3 })
  if not result or not result.ok then
    error("SSH target could not be verified: " .. target, 0)
  end
  return target
end

local function list_projects(ctx)
  local r, err = exec_in_session(ctx, { "/usr/bin/python3", "-c", SCAN_PROJECTS_PY }, { timeout = 3 })
  if not r or not r.ok then
    return {}, nil, err or "failed to list projects"
  end
  local decoded, dec_err = rex.json.decode(r.output or r.stdout or "")
  if type(decoded) ~= "table" then
    return {}, nil, dec_err or "invalid project list"
  end
  if type(decoded.items) == "table" then
    return decoded.items, decoded.home, nil
  end
  return decoded, nil, nil
end

local INSPECT_GIT_PY = [[
import json, os, subprocess, sys

cwd = sys.argv[1]
def git(*args):
    p = subprocess.run(["git", "-C", cwd, *args], capture_output=True, text=True)
    return p.returncode, p.stdout.strip(), p.stderr.strip()

rc, top, _ = git("rev-parse", "--show-toplevel")
if rc != 0 or not top:
    print(json.dumps({"ok": False, "error": "Current pane is not inside a Git repository"}))
    sys.exit(0)

rc_c, common, _ = git("rev-parse", "--git-common-dir")
if rc_c == 0 and common:
    common_abs = common if os.path.isabs(common) else os.path.abspath(os.path.join(cwd, common))
    main_root = os.path.dirname(common_abs) if os.path.basename(common_abs) == ".git" else top
else:
    main_root = top

repo_name = os.path.basename(main_root.rstrip("/"))
parent_dir = os.path.dirname(main_root.rstrip("/"))
_, branch, _ = git("rev-parse", "--abbrev-ref", "HEAD")

print(json.dumps({
    "ok": True,
    "repo_root": top,
    "main_root": main_root,
    "repo_name": repo_name,
    "worktrees_dir": os.path.join(parent_dir, f"{repo_name}-worktrees"),
    "current_branch": branch,
}))
]]

local CREATE_WORKTREE_PY = [[
import json, os, re, subprocess, sys

repo_root, worktrees_dir, raw_branch = sys.argv[1], sys.argv[2], sys.argv[3].strip()
if not raw_branch or ".." in raw_branch or raw_branch.startswith(("-", "/", ".")):
    print(json.dumps({"ok": False, "error": f"Invalid branch name: {raw_branch!r}"}))
    sys.exit(0)

slug = re.sub(r"[^A-Za-z0-9._-]+", "-", raw_branch.replace("/", "-")).strip(".-")
if not slug:
    print(json.dumps({"ok": False, "error": f"Invalid branch name: {raw_branch!r}"}))
    sys.exit(0)

wt_path = os.path.join(worktrees_dir, slug)

def git(*args):
    p = subprocess.run(["git", "-C", repo_root, *args], capture_output=True, text=True)
    return p.returncode, p.stdout.strip(), p.stderr.strip()

def list_worktrees():
    p = subprocess.run(
        ["git", "-C", repo_root, "worktree", "list", "--porcelain", "-z"],
        capture_output=True,
        text=True,
    )
    if p.returncode != 0:
        return None, p.stderr.strip() or "git worktree list failed"
    entries = []
    cur = {}
    for token in p.stdout.split("\0"):
        if token == "":
            if cur:
                entries.append(cur)
                cur = {}
            continue
        key, _, val = token.partition(" ")
        cur[key] = val
    if cur:
        entries.append(cur)
    return entries, None

if os.path.exists(wt_path) or os.path.islink(wt_path):
    if os.path.islink(wt_path) or not os.path.isdir(wt_path):
        print(json.dumps({"ok": False, "error": f"Path already exists and is not a linked worktree directory: {wt_path}"}))
        sys.exit(0)
    entries, list_err = list_worktrees()
    if entries is None:
        print(json.dumps({"ok": False, "error": list_err}))
        sys.exit(0)
    wt_real = os.path.realpath(wt_path)
    matched_idx = None
    matched_entry = None
    for idx, entry in enumerate(entries):
        if os.path.realpath(entry.get("worktree", "")) == wt_real:
            matched_idx = idx
            matched_entry = entry
            break
    if matched_entry is None:
        print(json.dumps({"ok": False, "error": f"Path is not a registered linked worktree of this repository: {wt_path}"}))
        sys.exit(0)
    if matched_idx == 0:
        print(json.dumps({"ok": False, "error": f"Refusing to reuse main checkout path as a worktree: {wt_path}"}))
        sys.exit(0)
    ref = matched_entry.get("branch", "")
    wt_branch = ref[len("refs/heads/"):] if ref.startswith("refs/heads/") else ""
    if wt_branch != raw_branch:
        print(json.dumps({
            "ok": False,
            "error": f"Worktree path {wt_path} is checked out on {wt_branch or 'detached HEAD'!r}, not {raw_branch!r}",
        }))
        sys.exit(0)
    print(json.dumps({"ok": True, "path": wt_path, "slug": slug, "branch": wt_branch, "reused": True}))
    sys.exit(0)

os.makedirs(worktrees_dir, exist_ok=True)
has_local = git("show-ref", "--verify", "--quiet", f"refs/heads/{raw_branch}")[0] == 0
has_remote = git("show-ref", "--verify", "--quiet", f"refs/remotes/origin/{raw_branch}")[0] == 0

if has_local:
    rc, _, err = git("worktree", "add", wt_path, raw_branch)
elif has_remote:
    rc, _, err = git("worktree", "add", "--track", "-b", raw_branch, wt_path, f"origin/{raw_branch}")
else:
    rc, _, err = git("worktree", "add", "-b", raw_branch, wt_path)

if rc != 0:
    print(json.dumps({"ok": False, "error": err or "git worktree add failed"}))
    sys.exit(0)

print(json.dumps({"ok": True, "path": wt_path, "slug": slug, "branch": raw_branch, "reused": False}))
]]

local function expand_tilde(path, session_home, is_remote)
  local home = session_home or (not is_remote and os.getenv("HOME") or nil)
  if not home then
    return path
  end
  if path == "~" then
    return home
  end
  if path:sub(1, 2) == "~/" then
    return home .. path:sub(2)
  end
  return path
end

-- Tailored to Claude Code + Antigravity (agy) + Codex CLI + Amp multi-agent workflows
local WORKSPACE_PRESETS = {
  {
    id = "claude",
    title = "Claude Code + Shell",
    subtitle = "Left claude (55%) · Right shell",
    icon = "code",
    cmd = "claude\r",
  },
  {
    id = "claude_codex",
    title = "Dual Agent: Claude + Codex",
    subtitle = "Left claude (52%) · Right codex --no-alt-screen (开发 + 审查/测试)",
    icon = "code",
    ratio = 0.52,
    cmd = "claude\r",
    right_cmd = "codex --no-alt-screen\r",
  },
  {
    id = "claude_agy",
    title = "Dual Agent: Claude + Antigravity (agy)",
    subtitle = "Left claude (52%) · Right agy",
    icon = "code",
    ratio = 0.52,
    cmd = "claude\r",
    right_cmd = "agy\r",
  },
  {
    id = "agy",
    title = "Antigravity (agy) + Shell",
    subtitle = "Left agy (55%) · Right shell",
    icon = "code",
    cmd = "agy\r",
  },
  {
    id = "codex",
    title = "Codex + Shell",
    subtitle = "Left codex --no-alt-screen (55%) · Right shell",
    icon = "code",
    cmd = "codex --no-alt-screen\r",
  },
  {
    id = "amp",
    title = "Amp + Shell",
    subtitle = "Left amp (55%) · Right shell",
    icon = "code",
    cmd = "amp\r",
  },
  {
    id = "lazygit",
    title = "Shell + Lazygit",
    subtitle = "Left shell (55%) · Right lazygit",
    icon = "branch",
    right_cmd = "lazygit\r",
  },
  {
    id = "shell",
    title = "Shell Only",
    subtitle = "Single terminal in project directory",
    icon = "terminal",
  },
}

local AGENT_CHOICES = {
  {
    id = "claude",
    title = "Claude Code",
    subtitle = "Interactive claude beside current pane",
    icon = "code",
    cmd = "claude\r",
  },
  {
    id = "agy",
    title = "Antigravity (agy)",
    subtitle = "Interactive agy beside current pane",
    icon = "code",
    cmd = "agy\r",
  },
  {
    id = "codex",
    title = "Codex CLI",
    subtitle = "codex --no-alt-screen beside current pane",
    icon = "code",
    cmd = "codex --no-alt-screen\r",
  },
  {
    id = "amp",
    title = "Amp",
    subtitle = "Interactive amp beside current pane",
    icon = "code",
    cmd = "amp\r",
  },
  {
    id = "lazygit",
    title = "Lazygit",
    subtitle = "Git TUI in current directory",
    icon = "branch",
    cmd = "lazygit\r",
  },
  {
    id = "btop",
    title = "btop",
    subtitle = "System monitor",
    icon = "server",
    cmd = "btop\r",
  },
  {
    id = "shell",
    title = "Shell",
    subtitle = "Plain shell in current directory",
    icon = "terminal",
  },
}

local function index_choices(list)
  local items = {}
  local by_id = {}
  for _, entry in ipairs(list) do
    by_id[entry.id] = entry
    items[#items + 1] = {
      id = entry.id,
      title = entry.title,
      subtitle = entry.subtitle,
      icon = entry.icon,
    }
  end
  return items, by_id
end

local WORKSPACE_PRESET_ITEMS, WORKSPACE_PRESETS_BY_ID = index_choices(WORKSPACE_PRESETS)
local AGENT_CHOICE_ITEMS, AGENT_CHOICES_BY_ID = index_choices(AGENT_CHOICES)

local function pick_workspace_preset(title)
  local choice = rex.ui.pick({
    title = "Layout for " .. title,
    placeholder = "Choose single/dual agent or shell layout…",
    items = WORKSPACE_PRESET_ITEMS,
  })
  if choice == nil then
    return nil, nil
  end
  return choice, WORKSPACE_PRESETS_BY_ID[choice]
end

local function resolve_target_session(ctx, dir, title)
  local fallback = ctx and ctx.session_id or nil
  local ok_list, listed = pcall(rex.call, "session.list")
  if not ok_list or not listed or type(listed.sessions) ~= "table" then
    return fallback
  end

  local candidates = {}
  if type(title) == "string" and title ~= "" then
    candidates[#candidates + 1] = title:lower()
  end
  local parent = dir and dir:match("/([^/]+)/[^/]+/?$")
  if type(parent) == "string" and parent ~= "" then
    candidates[#candidates + 1] = parent:lower()
  end

  for _, want in ipairs(candidates) do
    for _, s in ipairs(listed.sessions) do
      if type(s.label) == "string" and s.label:lower() == want and s.session_id then
        return s.session_id
      end
    end
  end
  return fallback
end

local function open_workspace_window(ctx, dir, title, preset, target_session_id)
  local layout
  if preset.id == "shell" then
    layout = rex.layout.block({
      flavor = SHELL_FLAVOR,
      options = { cwd = dir },
    })
  else
    local left_opts = { cwd = dir }
    local right_opts = { cwd = dir }
    if preset.cmd then
      left_opts.initial_input = preset.cmd
    end
    if preset.right_cmd then
      right_opts.initial_input = preset.right_cmd
    end
    layout = rex.layout.horizontal(
      preset.ratio or 0.55,
      rex.layout.block({ flavor = SHELL_FLAVOR, options = left_opts }),
      rex.layout.block({ flavor = SHELL_FLAVOR, options = right_opts })
    )
  end

  local params = {
    window_label = title,
    focus = true,
    layout = layout,
  }
  local sid = target_session_id or (ctx and ctx.session_id)
  if sid then
    params.session_id = sid
  end

  local win, err = rex.session.new_window(params)
  if err ~= nil then
    error(err, 0)
  end
  if ctx and ctx.client_id and sid and win and win.window_id then
    pcall(rex.client.queue, "session.select", {
      session_id = sid,
      window_id = win.window_id,
    })
  end
  return win
end

rex.action({
  name = "open_project",
  title = "Project: Open Workspace…",
  description = "Pick a repository or worktree and open a single or dual AI workspace tab",
  category = "Workspace",
  keywords = "project repo worktree agent agy claude codex amp",
  run = function(ctx)
    local is_remote = server_ref_from_ctx(ctx) ~= nil
    local projects, session_home = list_projects(ctx)
    local picked = rex.ui.pick({
      title = "Open project",
      placeholder = "Filter repos or worktrees (or type any path)…",
      allow_other = true,
      items = projects,
    })
    if picked == nil then
      return
    end

    local dir = type(picked) == "table" and expand_tilde(picked.text, session_home, is_remote) or picked
    local title = short_dir_name(dir, session_home) or "workspace"

    local choice, preset = pick_workspace_preset(title)
    if not preset then
      return
    end

    local target_sid = resolve_target_session(ctx, dir, title)
    local win = open_workspace_window(ctx, dir, title, preset, target_sid)
    return { window_id = win.window_id, session_id = target_sid, dir = dir, preset = choice }
  end,
})

rex.action({
  name = "open_worktree",
  title = "Worktree: New Git Worktree…",
  description = "Create a Git worktree from the current repository and open an isolated AI workspace tab",
  category = "Workspace",
  keywords = "git worktree branch workspace agent agy claude codex amp",
  run = function(ctx)
    if not ctx or not ctx.block_id then
      error("Focus a terminal pane inside a Git repository first", 0)
    end
    local cwd = resolve_block_info(ctx.block_id)
    if not cwd then
      error("Could not determine current working directory", 0)
    end

    local inspect_res, inspect_err = exec_in_session(
      ctx,
      { "/usr/bin/python3", "-c", INSPECT_GIT_PY, cwd },
      { timeout = 5 }
    )
    if not inspect_res or not inspect_res.ok then
      error(inspect_err or "Failed to inspect Git repository", 0)
    end
    local info = rex.json.decode(inspect_res.output or inspect_res.stdout or "")
    if type(info) ~= "table" or not info.ok then
      error((type(info) == "table" and info.error) or "Current pane is not inside a Git repository", 0)
    end

    local branch = rex.ui.input({
      title = "New worktree (" .. info.repo_name .. ")",
      placeholder = "Branch name (e.g. feat/wave2-orders)…",
    })
    if not branch or branch == "" then
      return
    end

    local choice, preset = pick_workspace_preset(info.repo_name .. "/" .. branch)
    if not preset then
      return
    end

    local create_res, create_err = exec_in_session(
      ctx,
      { "/usr/bin/python3", "-c", CREATE_WORKTREE_PY, info.repo_root, info.worktrees_dir, branch },
      { timeout = 15 }
    )
    if not create_res or not create_res.ok then
      error(create_err or "Failed to create Git worktree", 0)
    end
    local created = rex.json.decode(create_res.output or create_res.stdout or "")
    if type(created) ~= "table" or not created.ok then
      error((type(created) == "table" and created.error) or "Failed to create Git worktree", 0)
    end

    local win_title = info.repo_name .. "/" .. created.slug
    local win = open_workspace_window(ctx, created.path, win_title, preset)
    return {
      window_id = win.window_id,
      dir = created.path,
      branch = created.branch,
      reused = created.reused,
      preset = choice,
    }
  end,
})

rex.action({
  name = "spawn_agent",
  title = "Agent: Split Beside Here…",
  description = "Split a pane to the right in the current directory and launch an AI CLI or TUI",
  category = "Workspace",
  keywords = "agent split agy claude codex amp lazygit btop",
  run = function(ctx)
    if not ctx or not ctx.block_id then
      return
    end
    local cwd = resolve_block_info(ctx.block_id)

    local choice = rex.ui.pick({
      title = "Split beside (" .. (cwd and (short_dir_name(cwd) or cwd) or "~") .. ")",
      placeholder = "Choose agent or tool…",
      items = AGENT_CHOICE_ITEMS,
    })
    if choice == nil then
      return
    end

    local agent = AGENT_CHOICES_BY_ID[choice]
    local opts = {}
    if cwd then
      opts.cwd = cwd
    end
    if agent.cmd then
      opts.initial_input = agent.cmd
    end

    local res, err = rex.session.new_split({
      anchor_id = ctx.block_id,
      direction = "horizontal",
      side = "after",
      ratio = 0.52,
      focus = true,
      layout = rex.layout.block({
        flavor = SHELL_FLAVOR,
        options = opts,
      }),
    })
    if err ~= nil then
      error(err, 0)
    end
    return { block_ids = res.block_ids, cwd = cwd, agent = choice }
  end,
})

rex.action({
  name = "label_from_cwd",
  title = "Pane: Label All From Directory",
  description = "Rename every pane in the current session to [<host>] <app>@<dir> or [<host>] <dir>",
  category = "Workspace",
  keywords = "label rename pane directory cwd",
  run = function()
    local view, err = rex.session.view({})
    if err ~= nil or not view then
      error(err or "failed to read session view", 0)
    end
    local updated = 0
    for _, win in ipairs(view.windows or {}) do
      for _, layer in ipairs(win.layers or {}) do
        for _, blk in ipairs(layer.blocks or {}) do
          if blk.creator_name == TERMINAL then
            local cwd, app = resolve_block_info(blk.block_id)
            local label = format_pane_label(cwd, app)
            if label and label ~= blk.label then
              rex.session.set_block_label({
                block_id = blk.block_id,
                label = label,
              })
              updated = updated + 1
            end
          end
        end
      end
    end
    return { updated = updated }
  end,
})

rex.action({
  name = "cleanup_idle_shells",
  title = "Session: Clean Up Empty Throwaway Shells",
  description = "Close idle single-pane empty shell sessions (e.g. hidden-lagoon, icy-dune) without touching active work",
  category = "Workspace",
  keywords = "clean cleanup close idle empty session shell tidy sidebar",
  run = function(ctx)
    local listed = rex.call("session.list")
    if not listed or not listed.sessions then
      return { closed = 0 }
    end

    local protected = { meta = true, loginexus = true, onboarding = true }
    local idle_shells = { zsh = true, bash = true, fish = true, sh = true }
    local closed = 0

    for _, s in ipairs(listed.sessions) do
      local slabel = type(s.label) == "string" and s.label:lower() or ""
      if s.session_id ~= (ctx and ctx.session_id) and not protected[slabel] then
        local view = rex.session.view({ session_id = s.session_id })
        if view and view.windows and #view.windows == 1 then
          local blocks = {}
          for _, layer in ipairs(view.windows[1].layers or {}) do
            for _, blk in ipairs(layer.blocks or {}) do
              blocks[#blocks + 1] = blk
            end
          end
          if #blocks == 1 and blocks[1].creator_name == TERMINAL then
            local blk = blocks[1]
            local proc = rex.block.call(TERMINAL, "process", {
              session_id = s.session_id,
              block_id = blk.block_id,
            })
            local fg_name = proc and proc.foreground and proc.foreground.name or ""
            if idle_shells[fg_name] then
              local _, cerr = rex.call("block.close", {
                session_id = s.session_id,
                block_id = blk.block_id,
              })
              if cerr == nil then
                closed = closed + 1
              end
            end
          end
        end
      end
    end
    return { closed = closed }
  end,
})

rex.action({
  name = "start_watcher",
  title = "Watch: Start Auto-Label & Mac Alerts",
  description = "Start background Rex watcher (auto-labels panes + native macOS alerts when agents block or error)",
  category = "Workspace",
  keywords = "watch auto label notify alert blocked permission macos",
  run = function()
    local home = os.getenv("HOME") or ""
    local script = home .. "/.config/rex/watch.lua"
    if not file_exists(script) then
      error("watch.lua not found at " .. script, 0)
    end
    local handle, err = rex.exec.start({
      find_rex_bin(),
      "do",
      script,
      "--all",
      "notify=true",
      "notify_done=true",
      "min_seconds=300",
    }, {
      detach = true,
      stdout = false,
      stderr = false,
    })
    if not handle then
      error("Failed to start watcher: " .. tostring(err), 0)
    end
    return { pid = handle.pid, script = script }
  end,
})

rex.action({
  name = "stop_watcher",
  title = "Watch: Stop Background Watcher",
  description = "Stop the background Rex watcher started via watch.lua",
  category = "Workspace",
  keywords = "watch stop kill notify alert",
  run = function()
    local home = os.getenv("HOME") or ""
    local pid_file = home .. "/.cache/rex-watch.pid"
    local r = rex.exec({
      "/usr/bin/python3",
      "-c",
      [[
import os, signal, sys
p = sys.argv[1]
stopped = False
if os.path.isfile(p):
    try:
        pid = int(open(p).read().strip())
        if pid > 1:
            os.kill(pid, signal.SIGTERM)
            stopped = True
    except Exception:
        pass
    try:
        os.remove(p)
    except OSError:
        pass
print("stopped" if stopped else "none")
]],
      pid_file,
    }, { timeout = 2 })
    return { status = r and (r.stdout or ""):gsub("%s+", "") or "unknown" }
  end,
})

rex.action({
  name = "forward_ssh_agent",
  title = "SSH: Forward Local Agent to Session",
  description = "Forward this machine's SSH agent (1Password or SSH_AUTH_SOCK) into every terminal in the current session",
  category = "Remote",
  keywords = "ssh agent 1password forward git push key remote tailscale",
  run = function(ctx)
    if not ctx or not ctx.session_id then
      error("No active session to forward SSH agent into", 0)
    end
    local sock = find_ssh_agent_sock()
    if not sock then
      error("No local SSH agent socket found (1Password or SSH_AUTH_SOCK)", 0)
    end

    local server_ref = server_ref_from_ctx(ctx)
    local argv = { find_rex_bin() }
    if server_ref then
      checked_ssh_target(server_ref)
      argv[#argv + 1] = "-S"
      argv[#argv + 1] = server_ref
    end
    argv[#argv + 1] = "-s"
    argv[#argv + 1] = ctx.session_id
    argv[#argv + 1] = "forward"
    argv[#argv + 1] = "ssh-agent"
    argv[#argv + 1] = "--agent"
    argv[#argv + 1] = sock

    local handle, err = rex.exec.start(argv, {
      detach = true,
      stdout = false,
      stderr = false,
    })
    if not handle then
      error("Failed to start SSH agent forward: " .. tostring(err), 0)
    end
    return {
      session_id = ctx.session_id,
      server = server_ref or "local",
      agent = sock,
      pid = handle.pid,
    }
  end,
})

rex.action({
  name = "stop_ssh_agent",
  title = "SSH: Stop Agent Forward",
  description = "Stop the forwarded SSH agent tunnel in the current session",
  category = "Remote",
  keywords = "ssh agent stop close disconnect forward 1password",
  run = function(ctx)
    if not ctx or not ctx.session_id then
      return { closed = 0 }
    end
    local listed, err = rex.session.list_blocks({})
    if err ~= nil or not listed then
      error(err or "Failed to list session blocks", 0)
    end

    local closed = 0
    for _, blk in ipairs(listed.blocks or {}) do
      if blk.creator_name == TUNNEL then
        local info = rex.block.call(TUNNEL, "info", { block_id = blk.block_id })
        if info and info.ssh_agent then
          local _, cerr = rex.call("block.close", {
            session_id = ctx.session_id,
            block_id = blk.block_id,
          })
          if cerr == nil then
            closed = closed + 1
          end
        end
      end
    end
    return { closed = closed }
  end,
})

local function process_label_for_port(proc_by_pid, pid)
  local proc = pid and proc_by_pid[pid] or nil
  if not proc then
    return nil
  end
  local raw = proc.script or proc.argv0 or proc.name
  if type(raw) ~= "string" or raw == "" then
    return nil
  end
  return raw:match("([^/]+)$") or raw
end

rex.action({
  name = "open_port",
  title = "Port: Forward & Open in Browser…",
  description = "Pick a listening TCP port in the current local or remote Tailscale session and open it in browser",
  category = "Remote",
  keywords = "port forward browser preview localhost http dev server tailscale",
  run = function(ctx)
    local view, err = rex.session.view({})
    if err ~= nil or not view then
      error(err or "Failed to read session view", 0)
    end

    local items = {}
    local by_id = {}
    local seen = {}

    for _, win in ipairs(view.windows or {}) do
      for _, layer in ipairs(win.layers or {}) do
        for _, blk in ipairs(layer.blocks or {}) do
          if blk.creator_name == TERMINAL then
            local res = rex.block.call(TERMINAL, "ports", { block_id = blk.block_id })
            if res and type(res.ports) == "table" then
              local proc_by_pid = {}
              for _, p in ipairs(res.processes or {}) do
                if p.pid then
                  proc_by_pid[p.pid] = p
                end
              end
              for _, entry in ipairs(res.ports) do
                if entry.protocol == "tcp" and entry.port then
                  local raw_addr = (type(entry.address) == "string" and entry.address ~= "") and entry.address
                    or "127.0.0.1"
                  local bare_addr = raw_addr:gsub("^%[", ""):gsub("%]$", "")
                  local host_disp = bare_addr:find(":", 1, true) and ("[" .. bare_addr .. "]") or bare_addr
                  local port_str = tostring(entry.port)
                  local id = host_disp .. ":" .. port_str
                  if not seen[id] then
                    seen[id] = true
                    local proc_name = process_label_for_port(proc_by_pid, entry.pid)
                    local title = ":" .. port_str .. (proc_name and (" — " .. proc_name) or "")
                    local pane_name = (blk.label and blk.label ~= "") and blk.label or "terminal"
                    by_id[id] = { port = entry.port, address = bare_addr, block_id = blk.block_id }
                    items[#items + 1] = {
                      id = id,
                      title = title,
                      subtitle = id .. " · " .. pane_name,
                      icon = "globe",
                    }
                  end
                end
              end
            end
          end
        end
      end
    end

    if #items == 0 then
      error("No listening TCP ports found in this session", 0)
    end

    local choice = rex.ui.pick({
      title = "Open listening port",
      placeholder = "Choose a port to open in browser…",
      items = items,
    })
    if choice == nil then
      return
    end

    local target = by_id[choice]
    local server_ref = server_ref_from_ctx(ctx)
    if server_ref then
      checked_ssh_target(server_ref)
    end
    local bind_addr = target.address or "127.0.0.1"
    local connect_host
    if bind_addr == "" or bind_addr == "0.0.0.0" or bind_addr == "*" then
      connect_host = "127.0.0.1"
    elseif bind_addr == "::" then
      connect_host = "[::1]"
    elseif bind_addr:find(":", 1, true) then
      connect_host = "[" .. bind_addr .. "]"
    else
      connect_host = bind_addr
    end

    local argv
    if server_ref then
      argv = { find_rex_bin(), "-S", server_ref }
      if ctx and ctx.session_id then
        argv[#argv + 1] = "-s"
        argv[#argv + 1] = ctx.session_id
      end
      local fwd_target
      if bind_addr == "" or bind_addr == "0.0.0.0" or bind_addr == "*" or bind_addr == "127.0.0.1" then
        fwd_target = tostring(target.port)
      else
        fwd_target = connect_host .. ":" .. tostring(target.port)
      end
      argv[#argv + 1] = "forward"
      argv[#argv + 1] = "open"
      argv[#argv + 1] = fwd_target
    else
      local url = "http://" .. connect_host .. ":" .. tostring(target.port)
      local opener = file_exists("/usr/bin/open") and "/usr/bin/open" or "xdg-open"
      argv = { opener, url }
    end

    local handle, serr = rex.exec.start(argv, {
      detach = true,
      stdout = false,
      stderr = false,
    })
    if not handle then
      error("Failed to open port: " .. tostring(serr), 0)
    end
    return { port = target.port, address = bind_addr, server = server_ref or "local", pid = handle.pid }
  end,
})

rex.action({
  name = "open_in_editor",
  title = "Editor: Open Current Directory…",
  description = "Open the focused pane's directory in Cursor, VS Code, or Zed (supports remote Tailscale SSH)",
  category = "Workspace",
  keywords = "cursor vscode zed editor open directory ide remote ssh",
  run = function(ctx)
    if not ctx or not ctx.block_id then
      error("Focus a terminal pane first", 0)
    end
    local cwd = resolve_block_info(ctx.block_id)
    if not cwd or cwd == "" then
      error("Could not determine current working directory", 0)
    end

    local editors = find_available_editors()
    if #editors == 0 then
      error("No supported editor CLI found (Cursor, VS Code, or Zed)", 0)
    end

    local chosen = editors[1]
    if #editors > 1 then
      local items = {}
      local by_id = {}
      for _, ed in ipairs(editors) do
        by_id[ed.id] = ed
        items[#items + 1] = { id = ed.id, title = ed.title, subtitle = ed.bin, icon = "code" }
      end
      local pick = rex.ui.pick({
        title = "Open in editor",
        placeholder = "Choose editor…",
        items = items,
      })
      if not pick then
        return
      end
      chosen = by_id[pick]
    end

    local server_ref = server_ref_from_ctx(ctx)
    local argv
    if server_ref then
      local ssh_host = checked_ssh_target(server_ref)
      local norm_cwd = cwd:sub(1, 1) == "/" and cwd or ("/" .. cwd)
      if chosen.kind == "vscode" then
        argv = { chosen.bin, "--folder-uri", "vscode-remote://ssh-remote+" .. ssh_host .. norm_cwd }
      else
        argv = { chosen.bin, "ssh://" .. ssh_host .. norm_cwd }
      end
    else
      argv = { chosen.bin, cwd }
    end

    local handle, err = rex.exec.start(argv, {
      detach = true,
      stdout = false,
      stderr = false,
    })
    if not handle then
      error("Failed to launch editor: " .. tostring(err), 0)
    end
    return { editor = chosen.id, cwd = cwd, pid = handle.pid }
  end,
})
