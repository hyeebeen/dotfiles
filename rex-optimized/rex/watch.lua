-- Long-lived Rex event watcher (optimized with native macOS notifications + single-instance PID guard):
--   rex do ~/.config/rex/watch.lua --all [notify=true] [notify_done=true] [min_seconds=300] [debounce=2]
--
-- 1. Auto-labels panes as <app>@<dir> or <dir> without overwriting manual labels.
-- 2. Sends native macOS Notification Center alerts (via /usr/bin/osascript) or send-brrr
--    when notify=true and an AI agent blocks on approval/question, errors, or finishes a long run.

local TERMINAL = "com.superlogical.terminal"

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

local BLOCKED_KIND_ZH = {
  permission = "等待权限审批",
  question = "等待你的回答",
  auth = "等待登录或鉴权",
}

local function is_truthy(v)
  return v == true or v == 1 or v == "true" or v == "1"
end

local args = rex.args or {}
local NOTIFY_ENABLED = is_truthy(args.notify)
local NOTIFY_DONE = is_truthy(args.notify_done) or args.min_seconds ~= nil
local MIN_DONE_SECONDS = tonumber(args.min_seconds) or 300
local MIN_ERROR_SECONDS = tonumber(args.min_error_seconds) or 5
local BLOCKED_DEBOUNCE = tonumber(args.debounce) or 2

local function file_exists(path)
  local fh = io.open(path, "r")
  if fh then
    fh:close()
    return true
  end
  return false
end

-- Single-instance guard: terminate any stale watch.lua instance recorded in ~/.cache/rex-watch.pid
local function claim_pid_file()
  local home = os.getenv("HOME") or ""
  if home == "" then
    return
  end
  local cache_dir = home .. "/.cache"
  local pid_file = cache_dir .. "/rex-watch.pid"
  rex.exec({
    "/usr/bin/python3",
    "-c",
    [[
import os, signal, sys
pid_file = sys.argv[1]
my_ppid = os.getppid()
os.makedirs(os.path.dirname(pid_file), exist_ok=True)
if os.path.isfile(pid_file):
    try:
        old_pid = int(open(pid_file).read().strip())
        if old_pid > 1 and old_pid != my_ppid:
            os.kill(old_pid, signal.SIGTERM)
    except Exception:
        pass
with open(pid_file, "w") as fh:
    fh.write(str(my_ppid))
]],
    pid_file,
  }, { timeout = 2 })
end

claim_pid_file()

local function detect_host_tag()
  local override = os.getenv("REX_HOST_TAG")
  if type(override) == "string" and override ~= "" then
    return override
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
      return "studio"
    end
    if (lower:find("mac-mini", 1, true) or lower:find("macmini", 1, true)) and not lower:find("justin", 1, true) then
      return "mini"
    end
    if lower:find("macbook-pro", 1, true) or lower:find("mbp", 1, true) then
      return "mbp"
    end
    local clean = lower:gsub("[^a-z0-9_-]", "")
    if clean ~= "" then
      return clean
    end
  end
  return "rex"
end

local function find_notifier()
  if not NOTIFY_ENABLED then
    return nil, nil
  end
  local home = os.getenv("HOME") or ""
  for _, p in ipairs({ args.brrr_bin or "", home .. "/.local/bin/send-brrr", "/usr/local/bin/send-brrr" }) do
    if p ~= "" and file_exists(p) then
      return "brrr", p
    end
  end
  if file_exists("/usr/bin/osascript") then
    return "osascript", "/usr/bin/osascript"
  end
  return nil, nil
end

local HOSTNAME = detect_host_tag()
local HOST_PREFIX = "[" .. HOSTNAME .. "] "
local NOTIFIER_KIND, NOTIFIER_BIN = find_notifier()

local session_labels = {}
local block_session = {}
local known_block_labels = {}
local auto_labels = {}
local block_cwd = {}
local block_app = {}

local working_since = {}
local last_state = {}
local blocked_timers = {}
local pending_blocked_ids = {}
local notified_blocked_ids = {}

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

local function short_dir_name(dir)
  if type(dir) ~= "string" or dir == "" then
    return nil
  end
  local home = os.getenv("HOME")
  if home and dir == home then
    return "~"
  end
  local trimmed = dir:gsub("/+$", "")
  return trimmed:match("([^/]+)$") or "/"
end

local function is_unprefixed_auto_label(block_id, current)
  local dir = short_dir_name(block_cwd[block_id])
  if dir and current == dir then
    return true
  end
  local app, suffix = current:match("^([%w_%-]+)@(.+)$")
  if app and LABELED_APPS[app] and suffix ~= "" then
    return true
  end
  return false
end

local function is_default_or_auto_label(block_id, current)
  if not current or current == "" or current == "shell" then
    return true
  end
  if current:match("^Block ") then
    return true
  end
  if auto_labels[block_id] and current == auto_labels[block_id] then
    return true
  end
  if current:sub(1, #HOST_PREFIX) == HOST_PREFIX then
    return true
  end
  if is_unprefixed_auto_label(block_id, current) then
    return true
  end
  return false
end

local function maybe_update_label(session_id, block_id, known_label)
  block_session[block_id] = session_id
  local dir = short_dir_name(block_cwd[block_id])
  if not dir then
    return
  end
  local app = block_app[block_id]
  local base = (app and LABELED_APPS[app]) and (app .. "@" .. dir) or dir
  local desired = HOST_PREFIX .. base

  if known_label == nil and auto_labels[block_id] == desired then
    return
  end

  local current = known_label
  if current == nil then
    local desc = rex.session.describe_block({
      session_id = session_id,
      block_id = block_id,
    })
    current = desc and desc.block and desc.block.label or known_block_labels[block_id]
  end
  known_block_labels[block_id] = current

  if not is_default_or_auto_label(block_id, current) then
    return
  end
  if desired == current then
    auto_labels[block_id] = desired
    return
  end

  local _, err = rex.session.set_block_label({
    session_id = session_id,
    block_id = block_id,
    label = desired,
  })
  if not err then
    auto_labels[block_id] = desired
    known_block_labels[block_id] = desired
  end
end

local function format_duration_zh(seconds)
  if seconds < 60 then
    return string.format("%d 秒", seconds)
  end
  local mins = math.floor(seconds / 60)
  local rem = seconds % 60
  if mins < 60 then
    return rem > 0 and string.format("%d 分 %d 秒", mins, rem) or string.format("%d 分钟", mins)
  end
  local hours = math.floor(mins / 60)
  local rem_mins = mins % 60
  return rem_mins > 0 and string.format("%d 小时 %d 分", hours, rem_mins) or string.format("%d 小时", hours)
end

local function short_block_id(block_id)
  if type(block_id) ~= "string" then
    return "unknown"
  end
  return block_id:match("([0-9a-f]+)$") or block_id:sub(-8)
end

local function send_alert(title, subtitle, message, thread_id, level)
  if not NOTIFIER_KIND or not NOTIFIER_BIN then
    return
  end
  local argv
  if NOTIFIER_KIND == "brrr" then
    argv = {
      NOTIFIER_BIN,
      "--title",
      title,
      "--subtitle",
      subtitle,
      "--message",
      message,
      "--thread-id",
      thread_id,
      "--source",
      "rex",
      "--host",
      HOSTNAME,
      "--level",
      level or "alert",
    }
  else
    -- Safe argv passing into AppleScript: zero string interpolation / injection risk.
    argv = {
      NOTIFIER_BIN,
      "-e",
      "on run argv\ndisplay notification (item 3 of argv) with title (item 1 of argv) subtitle (item 2 of argv)\nend run",
      title,
      subtitle,
      message,
    }
  end
  local _, err = rex.exec.start(argv, {
    detach = true,
    stdout = false,
    stderr = false,
  })
  if err then
    rex.log("warn", "notification failed to start: " .. tostring(err))
  end
end

local function cancel_blocked_timer(block_id)
  local t = blocked_timers[block_id]
  if t then
    t:cancel()
    blocked_timers[block_id] = nil
  end
end

local function clear_all_blocked(block_id)
  cancel_blocked_timer(block_id)
  pending_blocked_ids[block_id] = nil
  notified_blocked_ids[block_id] = nil
end

local function find_live_blocked_records(session_id, block_id)
  local res, err = rex.block.call(TERMINAL, "program_status", {
    session_id = session_id,
    block_id = block_id,
  })
  if err ~= nil or not res then
    return {}
  end
  local out = {}
  for _, rec in ipairs(res.records or {}) do
    if rec.state == "blocked" then
      out[#out + 1] = rec
    end
  end
  return out
end

local function build_context_labels(session_id, block_id, record)
  local s_label = session_labels[session_id] or "Rex"
  local app = (record and (record.effective_app or record.app)) or block_app[block_id] or "终端"
  local dir = short_dir_name(block_cwd[block_id])
  local subtitle = dir and (app .. " · " .. dir) or app
  local thread_id = "rex-" .. HOSTNAME .. "-" .. short_block_id(block_id)
  return s_label, subtitle, thread_id
end

local function schedule_blocked_check(sid, bid, rec_id, rec)
  local pending = pending_blocked_ids[bid]
  if not pending then
    pending = {}
    pending_blocked_ids[bid] = pending
  end
  pending[rec_id] = rec

  local notified = notified_blocked_ids[bid]
  if notified and notified[rec_id] then
    return
  end
  if blocked_timers[bid] then
    return
  end

  local snap_rec = rec
  blocked_timers[bid] = rex.after(BLOCKED_DEBOUNCE, function()
    blocked_timers[bid] = nil
    local live_list = find_live_blocked_records(sid, bid)
    if #live_list == 0 then
      pending_blocked_ids[bid] = nil
      return
    end
    local next_pending = {}
    local notified_map = notified_blocked_ids[bid] or {}
    local fresh = nil
    for _, live in ipairs(live_list) do
      local lid = live.id or ""
      next_pending[lid] = live
      if not notified_map[lid] and fresh == nil then
        fresh = live
      end
    end
    pending_blocked_ids[bid] = next_pending
    if not fresh then
      return
    end
    for lid in pairs(next_pending) do
      notified_map[lid] = true
    end
    notified_blocked_ids[bid] = notified_map

    local kind_text = BLOCKED_KIND_ZH[fresh.kind or snap_rec.kind] or "等待确认"
    local s_label, subtitle, thread_id = build_context_labels(sid, bid, fresh)
    send_alert(
      HOSTNAME .. " · " .. s_label .. "：" .. kind_text,
      subtitle,
      "当前任务停在人工确认环节，回 Rex 处理后继续。",
      thread_id
    )
  end)
end

local function clear_blocked_id(sid, bid, rec_id)
  local pending = pending_blocked_ids[bid]
  if pending then
    pending[rec_id] = nil
    if next(pending) == nil then
      pending_blocked_ids[bid] = nil
      cancel_blocked_timer(bid)
    end
  end
  local notified = notified_blocked_ids[bid]
  if notified then
    notified[rec_id] = nil
    if next(notified) == nil then
      notified_blocked_ids[bid] = nil
    end
  end
  if pending_blocked_ids[bid] and not blocked_timers[bid] then
    local n_map = notified_blocked_ids[bid]
    for other_id, other_rec in pairs(pending_blocked_ids[bid]) do
      if not (n_map and n_map[other_id]) then
        schedule_blocked_check(sid, bid, other_id, other_rec)
        break
      end
    end
  end
end

local function seed_existing_state()
  local listed = rex.call("session.list")
  if not listed or not listed.sessions then
    return
  end
  for _, s in ipairs(listed.sessions) do
    session_labels[s.session_id] = s.label
    local view = rex.session.view({ session_id = s.session_id })
    if view and view.windows then
      for _, win in ipairs(view.windows) do
        for _, layer in ipairs(win.layers or {}) do
          for _, blk in ipairs(layer.blocks or {}) do
            known_block_labels[blk.block_id] = blk.label
            if blk.creator_name == TERMINAL then
              local proc = rex.block.call(TERMINAL, "process", {
                session_id = s.session_id,
                block_id = blk.block_id,
              })
              if proc and proc.foreground then
                if proc.foreground.cwd and proc.foreground.cwd ~= "" then
                  block_cwd[blk.block_id] = proc.foreground.cwd
                end
                if proc.foreground.name and proc.foreground.name ~= "" then
                  block_app[blk.block_id] = proc.foreground.name
                end
              end
              maybe_update_label(s.session_id, blk.block_id, blk.label)
              if NOTIFIER_KIND then
                for _, rec in ipairs(find_live_blocked_records(s.session_id, blk.block_id)) do
                  schedule_blocked_check(s.session_id, blk.block_id, rec.id or "", rec)
                end
              end
            end
          end
        end
      end
    end
  end
end

rex.on("session_created", function(_, ev)
  if ev.session and ev.session.session_id then
    session_labels[ev.session.session_id] = ev.session.label
  end
end)

rex.on("session_label_changed", function(ctx, ev)
  if ctx.session_id and ev.label then
    session_labels[ctx.session_id] = ev.label
  end
end)

local function clear_block_state(bid)
  clear_all_blocked(bid)
  block_session[bid] = nil
  known_block_labels[bid] = nil
  auto_labels[bid] = nil
  block_cwd[bid] = nil
  block_app[bid] = nil
  working_since[bid] = nil
  last_state[bid] = nil
end

rex.on("session_destroyed", function(_, ev)
  local sid = ev.session_id
  if not sid then
    return
  end
  session_labels[sid] = nil
  local stale = {}
  for bid, owner_sid in pairs(block_session) do
    if owner_sid == sid then
      stale[#stale + 1] = bid
    end
  end
  for _, bid in ipairs(stale) do
    clear_block_state(bid)
  end
end)

rex.on("block_closed", function(_, ev)
  if ev.block_id then
    clear_block_state(ev.block_id)
  end
end)

rex.on("terminal.pwd_changed", function(ctx, ev)
  local path = parse_pwd(ev.pwd)
  if path then
    block_cwd[ctx.block_id] = path
    maybe_update_label(ctx.session_id, ctx.block_id)
  end
end)

rex.on("terminal.process_changed", function(ctx, ev)
  local fg = ev.foreground
  if fg then
    if fg.cwd and fg.cwd ~= "" then
      block_cwd[ctx.block_id] = fg.cwd
    end
    if fg.name and fg.name ~= "" then
      block_app[ctx.block_id] = fg.name
    end
    maybe_update_label(ctx.session_id, ctx.block_id)
  end
end)

if NOTIFIER_KIND then
  rex.on("terminal.program_status_removed", function(ctx, ev)
    local bid = ctx.block_id
    local sid = ctx.session_id
    local ids = ev.ids
    if type(ids) ~= "table" or #ids == 0 then
      clear_all_blocked(bid)
      working_since[bid] = nil
      last_state[bid] = nil
      return
    end
    for _, id in ipairs(ids) do
      if id == "" then
        working_since[bid] = nil
        last_state[bid] = nil
      end
      clear_blocked_id(sid, bid, id)
    end
  end)

  rex.on("terminal.program_status_changed", function(ctx, ev)
    if not ev.record then
      return
    end
    local bid = ctx.block_id
    local sid = ctx.session_id
    local ev_id = ev.id or ""
    block_session[bid] = sid
    local rec = ev.record
    local state = rec.state

    if state == "blocked" then
      if ev_id == "" then
        last_state[bid] = state
      end
      schedule_blocked_check(sid, bid, ev_id, rec)
      return
    end

    if ev_id ~= "" then
      clear_blocked_id(sid, bid, ev_id)
      return
    end

    local prev = last_state[bid]
    last_state[bid] = state

    if state == "working" then
      clear_blocked_id(sid, bid, "")
      if not working_since[bid] then
        working_since[bid] = os.time()
      end
      return
    end

    clear_all_blocked(bid)

    local started = working_since[bid]
    working_since[bid] = nil
    local elapsed = started and (os.time() - started) or 0

    if NOTIFY_DONE and state == "done" and prev == "working" and elapsed >= MIN_DONE_SECONDS then
      local s_label, subtitle, thread_id = build_context_labels(sid, bid, rec)
      send_alert(
        HOSTNAME .. " · " .. s_label .. "：任务已完成",
        subtitle,
        "耗时 " .. format_duration_zh(elapsed) .. "，可以回 Rex 验收结果。",
        thread_id,
        "info"
      )
    elseif state == "error" and elapsed >= MIN_ERROR_SECONDS then
      local s_label, subtitle, thread_id = build_context_labels(sid, bid, rec)
      local duration_note = elapsed > 0 and ("运行 " .. format_duration_zh(elapsed) .. "后失败，") or ""
      send_alert(
        HOSTNAME .. " · " .. s_label .. "：任务出错",
        subtitle,
        duration_note .. "请到 " .. HOSTNAME .. " 的 Rex 窗格查看输出。",
        thread_id
      )
    end
  end)
end

rex.after(0.2, seed_existing_state)
rex.log(
  "info",
  "rex watch ready on "
    .. HOSTNAME
    .. " (notifier="
    .. (NOTIFIER_KIND or "disabled")
    .. ", min_seconds="
    .. tostring(MIN_DONE_SECONDS)
    .. ")"
)
