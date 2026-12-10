#!/usr/bin/env bash
# aish - turn plain English into a shell command via the status402 MCP tool.
#
# Usage:
#   aish login            sign in (OAuth 2.1 + PKCE, opens your browser)
#   aish logout           forget the stored token
#   aish "<description>"  print a shell command for the description
#   aish query <text>     same as above (use when the text starts with a subcommand name)
#   aish update           download the latest version and reinstall in place
#   aish uninstall        remove aish, its login data and its rc-file lines (-y: no prompt)
#
# Requires: curl, jq, openssl.  Optional: python3 (OAuth localhost callback listener).
# Environment: AISH_TARGET_OS (macos|linux|windows), AISH_MCP_URL, AISH_REF, XDG_CONFIG_HOME.
#
# stdout carries only the command; errors go to stderr.
# Exit codes: 0 ok, 1 error, 2 not logged in / token expired, 3 payment required.

set -u

AISH_VERSION="0.2.2"
MCP_URL="${AISH_MCP_URL:-https://platform.status402.io/mcp/paid/veryliz/scope/dev/gozcu/search_command}"
CALLBACK_PORT=53682
REDIRECT_URI="http://127.0.0.1:${CALLBACK_PORT}/callback"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/aish"
CLIENT_FILE="$CONFIG_DIR/client.json"
TOKEN_FILE="$CONFIG_DIR/token.json"
TOOL_FILE="$CONFIG_DIR/tool_name"

if [[ $MCP_URL =~ ^(https?://[^/]+) ]]; then
  AUTH_BASE="${BASH_REMATCH[1]}"
else
  AUTH_BASE="https://platform.status402.io"
fi
AUTHORIZE_URL="$AUTH_BASE/oauth/authorize"
TOKEN_URL="$AUTH_BASE/api/v1/oauth/token"
REGISTER_URL="$AUTH_BASE/api/v1/oauth/register"

TMPD=""
HTTP_CODE=""
HTTP_BODY=""
HTTP_HDRS=""
PROGRESS_PID=""

die() { # die <exit-code> <message>
  local code=$1
  shift
  progress_stop
  printf 'aish: %s\n' "$*" >&2
  exit "$code"
}

cleanup() {
  progress_stop
  [[ -n $TMPD && -d $TMPD ]] && rm -rf "$TMPD"
  return 0
}

# ---------------------------------------------------------------- progress bar
# An animated bar on stderr while a query runs. Only drawn when stderr is a
# terminal (so the zsh widget, which captures stderr, draws its own), and
# disabled with AISH_PROGRESS=0.

progress_start() { # progress_start <label>
  [[ ${AISH_PROGRESS:-1} != 0 && -t 2 && -n $TMPD ]] || return 0
  printf '%s' "$1" >"$TMPD/progress"
  (
    local parent=$$ w=24 blk=7 pos=0 dir=1 k bar label start=$SECONDS
    trap 'exit 0' TERM
    while kill -0 "$parent" 2>/dev/null; do
      label=""
      read -r label <"$TMPD/progress" 2>/dev/null
      bar=""
      for ((k = 0; k < w; k++)); do
        if ((k >= pos && k < pos + blk)); then bar="${bar}█"; else bar="${bar}░"; fi
      done
      printf '\r\033[K\033[36m%s\033[0m %s \033[2m%ds\033[0m' "$bar" "$label" $((SECONDS - start)) >&2
      pos=$((pos + dir))
      if ((pos <= 0 || pos >= w - blk)); then dir=$((-dir)); fi
      sleep 0.08
    done
  ) &
  PROGRESS_PID=$!
}

progress_step() { # progress_step <label>
  [[ -n $PROGRESS_PID ]] && printf '%s' "$1" >"$TMPD/progress"
  return 0
}

progress_stop() {
  [[ -n $PROGRESS_PID ]] || return 0
  kill "$PROGRESS_PID" 2>/dev/null
  wait "$PROGRESS_PID" 2>/dev/null
  PROGRESS_PID=""
  printf '\r\033[K' >&2
}

usage() {
  cat <<'EOF'
aish - natural language to shell command

  aish login            sign in via your browser (OAuth)
  aish logout           remove the stored token
  aish "<description>"  print a shell command for the description
  aish query <text>     same, for text that starts with a subcommand name
  aish update           download the latest version and reinstall
  aish uninstall        remove aish, its login data and rc-file lines (-y: no prompt)

Environment: AISH_TARGET_OS (macos|linux|windows), AISH_MCP_URL, AISH_REF
Each query is a paid call (about $0.01).
EOF
}

need_deps() {
  local missing="" c
  for c in curl jq openssl; do
    command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
  done
  if [[ -n $missing ]]; then
    die 1 "missing required tool(s):$missing. Install them (macOS: brew install$missing; Debian/Ubuntu: sudo apt install$missing)."
  fi
}

init_tmp() {
  TMPD=$(mktemp -d "${TMPDIR:-/tmp}/aish.XXXXXX") || die 1 "cannot create a temporary directory"
  trap cleanup EXIT
  trap 'exit 130' INT TERM # make Ctrl-C run cleanup (stops the progress bar)
}

ensure_config_dir() {
  if [[ ! -d $CONFIG_DIR ]]; then
    (umask 077 && mkdir -p "$CONFIG_DIR") || die 1 "cannot create $CONFIG_DIR"
  fi
  chmod 700 "$CONFIG_DIR" 2>/dev/null || true
}

# write_private <file> <content>
write_private() {
  ensure_config_dir
  (umask 077 && printf '%s\n' "$2" >"$1") || die 1 "cannot write $1"
  chmod 600 "$1" 2>/dev/null || true
}

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

urlencode() { jq -rn --arg v "$1" '$v|@uri'; }

urldecode() {
  local s=${1//+/ }
  printf '%b' "${s//%/\\x}"
}

# qparam <query-string> <key>
qparam() {
  local parts kv
  IFS='&' read -ra parts <<<"$1"
  for kv in "${parts[@]}"; do
    case $kv in
      "$2="*)
        urldecode "${kv#*=}"
        return 0
        ;;
    esac
  done
  return 0
}

target_os() {
  if [[ -n ${AISH_TARGET_OS:-} ]]; then
    printf '%s' "$AISH_TARGET_OS" | tr '[:upper:]' '[:lower:]'
    return
  fi
  case "$(uname -s)" in
    Darwin) echo macos ;;
    Linux) echo linux ;;
    MINGW* | MSYS* | CYGWIN*) echo windows ;;
    *) echo linux ;;
  esac
}

# http <curl args...>: sets HTTP_CODE, HTTP_BODY, HTTP_HDRS
http() {
  HTTP_CODE=$(curl -sS --max-time 90 -D "$TMPD/resp.h" -o "$TMPD/resp.b" -w '%{http_code}' "$@") ||
    die 1 "network error talking to $AUTH_BASE"
  HTTP_BODY=$(cat "$TMPD/resp.b")
  HTTP_HDRS=$(cat "$TMPD/resp.h")
}

# ---------------------------------------------------------------- login

open_browser() {
  local url=$1
  case "$(uname -s)" in
    Darwin) open "$url" >/dev/null 2>&1 ;;
    MINGW* | MSYS* | CYGWIN*) powershell.exe -NoProfile -Command "Start-Process '$url'" >/dev/null 2>&1 ;;
    *) xdg-open "$url" >/dev/null 2>&1 ;;
  esac
}

register_client() {
  local body
  body=$(jq -nc --arg r "$REDIRECT_URI" '{client_name:"aish",redirect_uris:[$r],grant_types:["authorization_code"],response_types:["code"],token_endpoint_auth_method:"none"}')
  printf '%s' "$body" >"$TMPD/reg.json"
  http -X POST "$REGISTER_URL" -H 'Content-Type: application/json' -H 'Accept: application/json' --data-binary @"$TMPD/reg.json"
  case $HTTP_CODE in 2??) ;; *) die 1 "client registration failed (HTTP $HTTP_CODE): ${HTTP_BODY:0:300}" ;; esac
  local id
  id=$(printf '%s' "$HTTP_BODY" | jq -r '.client_id // empty')
  [[ -n $id ]] || die 1 "client registration returned no client_id"
  write_private "$CLIENT_FILE" "$(jq -nc --arg id "$id" --arg r "$REDIRECT_URI" '{client_id:$id,redirect_uri:$r}')"
}

# Prints the callback query string (without leading "?") on stdout.
capture_callback() {
  local url=$1 pid="" path="" qs=""
  if command -v python3 >/dev/null 2>&1; then
    python3 -I -c '
import sys, time, http.server
port = int(sys.argv[1])
res = {}
PAGE = b"<html><body style=\"font-family:sans-serif\"><h3>aish: login complete.</h3><p>You can close this tab.</p></body></html>"
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if not self.path.startswith("/callback"):
            self.send_response(404); self.end_headers(); return
        res["p"] = self.path
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(PAGE)))
        self.end_headers()
        self.wfile.write(PAGE)
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", port), H)
srv.timeout = 2
end = time.time() + 180
while "p" not in res and time.time() < end:
    srv.handle_request()
print(res.get("p", ""))
' "$CALLBACK_PORT" >"$TMPD/callback.out" 2>/dev/null &
    pid=$!
    sleep 0.5
    if ! kill -0 "$pid" 2>/dev/null; then
      pid="" # could not bind the port; fall back to paste mode
    fi
  fi

  printf 'Opening your browser to sign in. If it does not open, visit:\n%s\n' "$url" >&2
  open_browser "$url" || true

  if [[ -n $pid ]]; then
    printf 'Waiting for the browser (up to 3 minutes)...\n' >&2
    wait "$pid" 2>/dev/null
    path=$(cat "$TMPD/callback.out" 2>/dev/null)
    [[ -n $path ]] || die 1 "timed out waiting for the login callback"
    qs=${path#*\?}
  else
    printf 'After approving, your browser will be sent to a http://127.0.0.1:%s/... address that may fail to load.\n' "$CALLBACK_PORT" >&2
    printf 'Paste that full URL here: ' >&2
    local pasted
    read -r pasted || die 1 "no input"
    [[ $pasted == *\?* ]] || die 1 "that URL has no query string"
    qs=${pasted#*\?}
  fi
  printf '%s' "$qs"
}

cmd_login() {
  need_deps
  init_tmp
  ensure_config_dir
  if [[ ! -f $CLIENT_FILE ]] || [[ $(jq -r '.redirect_uri // empty' "$CLIENT_FILE" 2>/dev/null) != "$REDIRECT_URI" ]]; then
    register_client
  fi
  local client_id verifier challenge state url qs err code
  client_id=$(jq -r '.client_id // empty' "$CLIENT_FILE")
  [[ -n $client_id ]] || die 1 "invalid $CLIENT_FILE; delete it and retry"

  verifier=$(openssl rand 32 | b64url)
  challenge=$(printf '%s' "$verifier" | openssl dgst -sha256 -binary | b64url)
  state=$(openssl rand 16 | b64url)

  url="$AUTHORIZE_URL?response_type=code&client_id=$(urlencode "$client_id")&redirect_uri=$(urlencode "$REDIRECT_URI")&code_challenge=$challenge&code_challenge_method=S256&state=$state&resource=$(urlencode "$MCP_URL")"

  qs=$(capture_callback "$url") || exit $?
  err=$(qparam "$qs" error)
  if [[ -n $err ]]; then
    die 1 "authorization failed: $err $(qparam "$qs" error_description)"
  fi
  [[ $(qparam "$qs" state) == "$state" ]] || die 1 "state mismatch in the callback; login aborted"
  code=$(qparam "$qs" code)
  [[ -n $code ]] || die 1 "no authorization code in the callback"

  jq -rn --arg code "$code" --arg cid "$client_id" --arg ru "$REDIRECT_URI" --arg v "$verifier" --arg res "$MCP_URL" \
    '["grant_type=authorization_code","code="+($code|@uri),"redirect_uri="+($ru|@uri),"client_id="+($cid|@uri),"code_verifier="+$v,"resource="+($res|@uri)]|join("&")' \
    >"$TMPD/tok.req"
  http -X POST "$TOKEN_URL" -H 'Content-Type: application/x-www-form-urlencoded' -H 'Accept: application/json' --data-binary @"$TMPD/tok.req"
  case $HTTP_CODE in 2??) ;; *) die 1 "token exchange failed (HTTP $HTTP_CODE): ${HTTP_BODY:0:300}" ;; esac

  local access exp_in now exp
  access=$(printf '%s' "$HTTP_BODY" | jq -r '.access_token // empty')
  [[ -n $access ]] || die 1 "token response had no access_token"
  exp_in=$(printf '%s' "$HTTP_BODY" | jq -r '.expires_in // 0')
  now=$(date +%s)
  exp=0
  if [[ $exp_in =~ ^[0-9]+$ && $exp_in -gt 0 ]]; then exp=$((now + exp_in)); fi
  write_private "$TOKEN_FILE" "$(jq -nc --arg t "$access" --argjson e "$exp" '{access_token:$t,expires_at:$e}')"
  rm -f "$TOOL_FILE"
  echo "aish: logged in." >&2
}

cmd_logout() {
  rm -f "$TOKEN_FILE" "$TOOL_FILE"
  echo "aish: logged out." >&2
}

# ---------------------------------------------------------------- query

# rpc_json: print the JSON-RPC message from HTTP_BODY (plain JSON or SSE; last data: line)
rpc_json() {
  local b=$HTTP_BODY
  b="${b#"${b%%[![:space:]]*}"}"
  case $b in
    \{* | \[*) printf '%s' "$b" ;;
    *) printf '%s\n' "$b" | tr -d '\r' | grep '^data:' | tail -n 1 | sed 's/^data: \{0,1\}//' ;;
  esac
}

# check_http: map HTTP status to aish exit codes
check_http() {
  case $HTTP_CODE in
    2??) return 0 ;;
    401) die 2 "not logged in or the token expired. Run: aish login" ;;
    402)
      local m
      m=$(rpc_json | jq -r '.error.message // .message // .error // empty' 2>/dev/null)
      die 3 "payment required${m:+: $m}"
      ;;
    *) die 1 "MCP server returned HTTP $HTTP_CODE: ${HTTP_BODY:0:300}" ;;
  esac
}

# check_rpc <json>: die on a JSON-RPC error object
check_rpc() {
  if [[ -z $1 ]]; then die 1 "empty response from the MCP server"; fi
  if printf '%s' "$1" | jq -e 'type=="object" and has("error")' >/dev/null 2>&1; then
    die 1 "MCP error: $(printf '%s' "$1" | jq -r '.error.message // (.error|tostring)')"
  fi
}

# mcp_post <json-body>: POST to the MCP endpoint, sets HTTP_*; enforces status handling
mcp_post() {
  printf '%s' "$1" >"$TMPD/req.json"
  http -X POST "$MCP_URL" -H @"$TMPD/hdr" --data-binary @"$TMPD/req.json"
  check_http
}

strip_fences() {
  awk '
    /^[ \t]*```/ { next }
    { lines[++n] = $0 }
    END {
      s = 1; while (s <= n && lines[s] ~ /^[ \t]*$/) s++
      e = n; while (e >= s && lines[e] ~ /^[ \t]*$/) e--
      for (i = s; i <= e; i++) print lines[i]
    }' | awk '
    { l[++n] = $0 }
    END {
      if (n == 1 && l[1] ~ /^`[^`].*`$/) { l[1] = substr(l[1], 2, length(l[1]) - 2) }
      if (n == 1 && l[1] ~ /^".*"$/ && length(l[1]) >= 2) { l[1] = substr(l[1], 2, length(l[1]) - 2) }
      for (i = 1; i <= n; i++) print l[i]
    }'
}

cmd_query() {
  local query="$*"
  [[ -n ${query//[[:space:]]/} ]] || die 1 "empty query"

  [[ -f $TOKEN_FILE ]] || die 2 "not logged in. Run: aish login"
  need_deps
  init_tmp

  local token exp now
  token=$(jq -r '.access_token // empty' "$TOKEN_FILE" 2>/dev/null)
  [[ -n $token ]] || die 2 "stored token is unreadable. Run: aish login"
  exp=$(jq -r '.expires_at // 0' "$TOKEN_FILE" 2>/dev/null)
  now=$(date +%s)
  if [[ $exp =~ ^[0-9]+$ && $exp -gt 0 && $now -ge $((exp - 30)) ]]; then
    die 2 "the token expired. Run: aish login"
  fi

  (
    umask 077
    printf 'Authorization: Bearer %s\nContent-Type: application/json\nAccept: application/json, text/event-stream\n' "$token" >"$TMPD/hdr"
  )

  local body j sid tool os
  os=$(target_os)

  progress_start "connecting..."

  # initialize
  body=$(jq -nc '{jsonrpc:"2.0",id:1,method:"initialize",params:{protocolVersion:"2025-03-26",capabilities:{},clientInfo:{name:"aish",version:"'"$AISH_VERSION"'"}}}')
  mcp_post "$body"
  j=$(rpc_json)
  check_rpc "$j"
  sid=$(printf '%s\n' "$HTTP_HDRS" | tr -d '\r' | awk 'tolower($1)=="mcp-session-id:" {print $2; exit}')
  if [[ -n $sid ]]; then
    printf 'Mcp-Session-Id: %s\n' "$sid" >>"$TMPD/hdr"
  fi

  # initialized notification (no response body expected)
  mcp_post '{"jsonrpc":"2.0","method":"notifications/initialized"}'

  # resolve tool name
  tool=""
  [[ -f $TOOL_FILE ]] && tool=$(cat "$TOOL_FILE")
  if [[ -z $tool ]]; then
    progress_step "finding the tool..."
    mcp_post '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
    j=$(rpc_json)
    check_rpc "$j"
    tool=$(printf '%s' "$j" | jq -r '[.result.tools[]?.name | select(endswith("search_command"))][0] // empty')
    [[ -n $tool ]] || die 1 "no tool ending in 'search_command' found on the MCP server"
    write_private "$TOOL_FILE" "$tool"
  fi

  # call the tool (paid)
  progress_step "generating the command..."
  body=$(jq -nc --arg name "$tool" --arg q "$query" --arg os "$os" \
    '{jsonrpc:"2.0",id:3,method:"tools/call",params:{name:$name,arguments:{query:$q,target_os:$os}}}')
  mcp_post "$body"
  j=$(rpc_json)
  if [[ -z $j ]]; then die 1 "empty response from the MCP server"; fi
  if printf '%s' "$j" | jq -e 'type=="object" and has("error")' >/dev/null 2>&1; then
    rm -f "$TOOL_FILE" # a stale cached tool name is a likely cause
    check_rpc "$j"
  fi

  local text iserr
  text=$(printf '%s' "$j" | jq -r '[.result.content[]? | select(.type=="text") | .text] | join("\n")')
  iserr=$(printf '%s' "$j" | jq -r '.result.isError // false')
  if [[ $iserr == true ]]; then
    die 1 "tool error: ${text:-unknown error}"
  fi
  # The tool may return a JSON-encoded string ("ls -la") or an object {"command": "..."}: decode either
  local cmd_field
  cmd_field=$(printf '%s' "$text" | jq -Rrs 'try (fromjson | if type=="string" then . elif type=="object" then (.command // empty) else empty end) catch empty' 2>/dev/null)
  [[ -n $cmd_field ]] && text=$cmd_field

  text=$(printf '%s\n' "$text" | strip_fences)
  [[ -n $text ]] || die 1 "the tool returned no command"
  progress_stop
  printf '%s\n' "$text"
}

cmd_update() {
  local dest old new
  dest=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || die 1 "cannot resolve the install directory"
  [[ -e $dest/../.git && -f $dest/../install.sh ]] && die 1 "running from a git checkout ($dest); use git pull"
  command -v curl >/dev/null 2>&1 || die 1 "missing required tool: curl"
  old=$AISH_VERSION
  init_tmp
  curl -fsSL "https://raw.githubusercontent.com/gri-ai/aish-dist/${AISH_REF:-main}/install.sh" -o "$TMPD/install.sh" ||
    die 1 "could not download the installer"
  AISH_INSTALL_DIR="$dest" bash "$TMPD/install.sh" || die 1 "update failed"
  new=$("$dest/aish.sh" --version 2>/dev/null) || die 1 "cannot read the new version"
  new=${new#aish }
  if [[ $new == "$old" ]]; then
    echo "aish already up to date ($old)"
  else
    echo "aish updated: $old -> $new"
  fi
  echo "Open a new shell (or re-source the plugin) to load it."
  exit 0 # never read further from the replaced file
}

cmd_uninstall() { # cmd_uninstall [-y|--yes]
  local dest f ans removed=""
  dest=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || die 1 "cannot resolve the install directory"
  [[ -e $dest/../.git && -f $dest/../install.sh ]] && die 1 "running from a git checkout ($dest); nothing to uninstall"
  if [[ ${1:-} != -y && ${1:-} != --yes ]]; then
    { exec 3<>/dev/tty; } 2>/dev/null || die 1 "no terminal to confirm on; run: aish uninstall --yes"
    printf 'Remove aish from %s, its login data in %s, and its lines in your shell rc files? [y/N] ' "$dest" "$CONFIG_DIR" >&3
    read -r ans <&3 || ans=""
    exec 3>&-
    [[ $ans == [yY] || $ans == [yY][eE][sS] ]] || { echo "aborted"; exit 1; }
  fi

  for f in "$HOME/.zshrc" "$HOME/.bashrc" "$HOME/.bash_profile"; do
    [[ -f $f ]] && grep -qF "aish.plugin.sh" "$f" || continue
    cp -p "$f" "$f.aish.bak" || die 1 "cannot back up $f"
    # write through the original file so symlinked dotfiles stay symlinks
    grep -vE 'aish\.plugin\.sh|^# aish: natural language' "$f.aish.bak" >"$f" || true
    removed="$removed $f"
  done
  [[ -n $removed ]] && echo "removed the aish lines from:$removed (backups: *.aish.bak)"

  [[ -d $CONFIG_DIR ]] && rm -rf -- "$CONFIG_DIR" && echo "removed $CONFIG_DIR"
  # only delete files the installer created, then the directory if it is empty
  rm -f -- "$dest/aish.sh" "$dest/aish.plugin.sh" "$dest/aish.ps1"
  rmdir -- "$dest" 2>/dev/null && echo "removed $dest" || echo "removed aish files from $dest"
  echo "aish uninstalled. Open a new shell to finish."
  exit 0 # this file is gone; never read further from it
}

# ---------------------------------------------------------------- main

case ${1:-} in
  login) cmd_login ;;
  logout) cmd_logout ;;
  update) cmd_update ;;
  uninstall)
    shift
    cmd_uninstall "$@"
    ;;
  query)
    shift
    cmd_query "$@"
    ;;
  help | -h | --help) usage ;;
  version | --version) echo "aish $AISH_VERSION" ;;
  "")
    usage >&2
    exit 1
    ;;
  *) cmd_query "$@" ;;
esac
