# aish.plugin.sh - prompt-line integration for zsh and bash.
# Source it from ~/.zshrc or ~/.bashrc:   source /path/to/aish.plugin.sh
#
# Type a description at the prompt and press Ctrl-G: the line is replaced by the
# suggested command (it is NOT executed; review it, then press Enter).
#
# Environment:
#   AISH_KEY   key to bind, in the shell's own notation
#              (zsh default '^G', bash default '\C-g')
#   AISH_SH    path to aish.sh (default: next to this file)
#   AISH_PROGRESS=0  turn off the progress bar

if [ -n "${ZSH_VERSION:-}" ]; then
  _aish_self="${(%):-%x}"
  _aish_dir="${_aish_self:A:h}"
elif [ -n "${BASH_VERSION:-}" ]; then
  _aish_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
else
  return 0 2>/dev/null || exit 0
fi
: "${AISH_SH:=$_aish_dir/aish.sh}"
unset _aish_self _aish_dir

# Only wire up key bindings in interactive shells.
case $- in
  *i*) ;;
  *) return 0 2>/dev/null || true ;;
esac

# a previous source may have defined the zsh alias, which breaks redefining the function
unalias aish 2>/dev/null

if [ -n "${ZSH_VERSION:-}" ]; then
  # ---------------------------------------------------------------- zsh
  _aish_widget() {
    if [[ -z ${BUFFER//[[:space:]]/} ]]; then
      zle -M "aish: type a description first, then press the key"
      return 0
    fi
    # (only syntax bash can also parse: bash reads this whole file)
    setopt localoptions localtraps nomonitor # no "[1] 1234" job messages
    local tmp pid out rc
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/aish-w.XXXXXX") || return 0
    # on Ctrl-C, stop the background query and clean up
    trap 'pkill -P "$pid" 2>/dev/null; kill "$pid" 2>/dev/null; rm -rf -- "$tmp"; zle -M ""; return 130' INT
    # run the query in the background so the widget can animate a progress bar
    ( "$AISH_SH" query "$BUFFER" >"$tmp/out" 2>"$tmp/err"; print -r -- $? >"$tmp/rc" ) &
    pid=$!
    disown "$pid" 2>/dev/null
    if [[ ${AISH_PROGRESS:-1} != 0 ]]; then
      local -i w=24 blk=7 pos=0 dir=1 k start=$SECONDS
      local bar
      while [[ ! -s $tmp/rc ]]; do
        bar=""
        for (( k = 0; k < w; k++ )); do
          if (( k >= pos && k < pos + blk )); then bar+="█"; else bar+="░"; fi
        done
        zle -M "$bar generating the command... $(( SECONDS - start ))s"
        zle -R
        (( pos += dir ))
        if (( pos <= 0 || pos >= w - blk )); then (( dir = -dir )); fi
        sleep 0.08
      done
    else
      zle -M "aish: thinking..."
      zle -R
      while [[ ! -s $tmp/rc ]]; do sleep 0.1; done
    fi
    rc=$(<"$tmp/rc")
    out=$(<"$tmp/out")
    if (( rc != 0 )); then
      zle -M "$(<"$tmp/err")"
      rm -rf -- "$tmp"
      return 0
    fi
    rm -rf -- "$tmp"
    BUFFER=$out
    CURSOR=${#BUFFER}
    zle -M ""
    zle -R
  }
  zle -N _aish_widget
  bindkey "${AISH_KEY:-^G}" _aish_widget

  aish() {
    case ${1:-} in
      login | logout | update | uninstall | help | -h | --help | version | --version | "")
        "$AISH_SH" "$@"
        return $?
        ;;
      query) shift ;;
    esac
    local out
    out=$("$AISH_SH" query "$@") || return $?
    print -z -- "$out"
  }
  alias aish='noglob aish'
else
  # ---------------------------------------------------------------- bash
  _aish_widget() {
    if [[ -z ${READLINE_LINE//[[:space:]]/} ]]; then
      printf '\naish: type a description first, then press the key\n' >&2
      return 0
    fi
    local out rc
    printf '\n' >&2
    # stderr stays on the terminal: aish.sh draws the progress bar and any error there
    out=$("$AISH_SH" query "$READLINE_LINE")
    rc=$?
    if ((rc != 0)); then
      return 0
    fi
    READLINE_LINE=$out
    READLINE_POINT=${#READLINE_LINE}
  }
  bind -x "\"${AISH_KEY:-\\C-g}\": _aish_widget"

  aish() {
    case ${1:-} in
      login | logout | update | uninstall | help | -h | --help | version | --version | "")
        "$AISH_SH" "$@"
        return $?
        ;;
      query) shift ;;
    esac
    local out
    out=$("$AISH_SH" query "$@") || return $?
    printf '%s\n' "$out"
    # bash cannot prefill the next prompt; put it in history (Up arrow) instead
    history -s -- "$out"
  }
fi
