# `tab [mode] <app>` -- jump to a cd-alias and brand the Windows Terminal tab.
#   tab truffle       cd + colour + title in the current tab, then launch claude
#   tab n2 truffle    new WINDOW: one tab split into 2 panes (claude + shell)
#   tab t4 truffle    new TAB in this window, split 2x2 (3 claude + 1 shell)
# n<K>/t<K>: K in 1..4; n = new window, t = new tab here. Panes run claude in
# all but one shell. Colour per app via TAB_COLORS (else auto from the name);
# each claude is themed to the same colour.

declare -A TAB_COLORS=(
  [anvil]='#e05561'   [portal]='#e07b1a'  [pirateflix]='#c9a227' [hens]='#c6b813'
  [confac]='#7cb342'  [forge]='#2e8b57'   [security]='#14a098'   [ui]='#2bb8c4'
  [ttc]='#4098d7'     [template]='#2f6fd0' [obsidian]='#5a5fc7'   [yoink]='#9b59b6'
  [perch]='#c2328a'   [bliki]='#e06c9a'   [truffle]='#8b5a2b'    [eli]='#5b6b7a'
  [goca]='#6e7a16'    [adw]='#e8704f'     [scout]='#8a5a9e'      [atlas]='#8a5a9e'
)
TAB_FG='#ffffff'

# Real path of the pane launcher: BASH_SOURCE is the ~/.bashrc.d symlink.
_TAB_PANE=$(realpath -- "${BASH_SOURCE[0]}" 2>/dev/null)
_TAB_PANE="${_TAB_PANE%/.bashrc.d/*}/tab-pane"

# Windows Terminal has no tab-colour escape; it paints the tab from palette
# slots 264 (background) and 263 (text) over OSC 4, which survives ConPTY.
_tab_paint() { printf '\033]4;264;%s\007\033]4;263;%s\007' "$1" "$2"; }

_tab_color() {
  local s=$1 i c h=0
  for (( i = 0; i < ${#s}; i++ )); do
    printf -v c "%d" "'${s:i:1}"
    h=$(( (h * 31 + c) & 0xffffff ))
  done
  local -a palette=(
    '#268bd2' '#859900' '#b58900' '#d33682'
    '#2aa198' '#cb4b16' '#6c71c4' '#dc322f'
  )
  printf '%s' "${palette[h % ${#palette[@]}]}"
}

# Claude only colours a session through an agent's `color:`, from a fixed named
# set. Map the app hex to the nearest of those by hue, and echo the name.
_tab_nearest() {
  local hex=${1#\#} r g b max min d hue
  r=$((16#${hex:0:2})); g=$((16#${hex:2:2})); b=$((16#${hex:4:2}))
  max=$r; min=$r
  (( g > max )) && max=$g; (( b > max )) && max=$b
  (( g < min )) && min=$g; (( b < min )) && min=$b
  d=$((max - min)); hue=0
  if   (( d == 0 ));     then hue=0
  elif (( max == r ));   then hue=$(( (60 * (g - b) / d + 360) % 360 ))
  elif (( max == g ));   then hue=$(( 60 * (b - r) / d + 120 ))
  else                       hue=$(( 60 * (r - g) / d + 240 ))
  fi
  local -a names=(orange yellow green cyan blue purple magenta pink)
  local -a hues=(25 55 130 180 215 265 300 335)
  local best=orange bestd=999 i hd
  for i in "${!names[@]}"; do
    hd=$(( hue - hues[i] )); (( hd < 0 )) && hd=$(( -hd ))
    (( hd > 180 )) && hd=$(( 360 - hd ))
    (( hd < bestd )) && { bestd=$hd; best=${names[i]}; }
  done
  printf '%s' "$best"
}

# Ensure a thin colour-only agent exists so `claude --agent tab-<cc>` tints the
# window without changing how the session behaves.
_tab_agent() {
  local cc=$1
  local f="$HOME/.claude/agents/tab-$cc.md"
  [ -f "$f" ] || {
    mkdir -p "$HOME/.claude/agents"
    printf -- '---\nname: tab-%s\ndescription: tab window colour (%s).\ncolor: %s\n---\nRun as an ordinary Claude Code session; this agent only tints the window.\n' \
      "$cc" "$cc" "$cc" > "$f"
  }
}

# Echo the directory a cd-alias points at, without moving the caller.
_tab_resolve() {
  local def body
  def=$(alias "$1" 2>/dev/null) || return 1
  body=${def#*=\'}; body=${body%\'}
  ( eval "$body" >/dev/null 2>&1 && pwd )
}

# The window to target: 0 (this window) for t<K>, a fresh named window for n<K>.
_tab_win() { [ "${1:0:1}" = t ] && printf 0 || printf 'tab%s-%s' "$$" "${RANDOM}"; }

# Emit the wt.exe invocations for an n<K>/t<K> split: tokens one per line, each
# invocation terminated by a line `;;`. Tokens are space-free -- wt re-splits its
# commandline on spaces -- and `;` alone is wt's own subcommand separator.
# The 2x2 is three invocations: build three panes, then refocus and split the
# fourth separately, because move-focus is ignored inside a startup command.
_tab_steps() {
  local mode=$1 app=$2 dir=$3 color=$4 cc=$5 win=$6
  local k=${mode#?}; [ "$mode" = n ] && k=1; [ -z "$k" ] && k=1
  local -a pos role
  case $k in
    1) pos=(-);           role=(claude) ;;
    2) pos=(L R);         role=(claude shell) ;;
    3) pos=(L TR BR);     role=(claude claude shell) ;;
    4) pos=(TL TR BR BL); role=(claude claude claude shell) ;;
  esac
  # Per-pane wt title "App (pos)" (wt shows the focused pane's --title; this
  # survives Claude, unlike a shell OSC title). "-" means no position suffix.
  _title() { local d="${app^}"; [ "${pos[$1]}" != - ] && d="$d (${pos[$1]})"; printf '%s' "$d"; }
  # A pane's commandline: run tab-pane with the Claude colour NAME (not the hex,
  # which wt would drop as a comment token).
  _p() { printf 'wsl.exe\n-d\nUbuntu\n--cd\n%s\n--\nbash\n%s\n%s\n%s\n%s\n%s\n' \
           "$dir" "$_TAB_PANE" "$app" "${pos[$1]}" "${role[$1]}" "$cc"; }

  printf -- '-w\n%s\nnew-tab\n-p\nUbuntu\n--tabColor\n%s\n--title\n%s\n' "$win" "$color" "$(_title 0)"; _p 0
  [ "$k" -ge 2 ] && { printf ';\nsplit-pane\n-V\n-p\nUbuntu\n--tabColor\n%s\n--title\n%s\n' "$color" "$(_title 1)"; _p 1; }
  [ "$k" -ge 3 ] && { printf ';\nsplit-pane\n-H\n-p\nUbuntu\n--tabColor\n%s\n--title\n%s\n' "$color" "$(_title 2)"; _p 2; }
  printf ';;\n'

  if [ "$k" -eq 4 ]; then
    printf -- '-w\n%s\nmove-focus\nleft\n;;\n' "$win"
    printf -- '-w\n%s\nsplit-pane\n-H\n-p\nUbuntu\n--tabColor\n%s\n--title\n%s\n' "$win" "$color" "$(_title 3)"; _p 3; printf ';;\n'
  fi
}

tab() {
  local mode app
  case $1 in
    n|n[1-4]|t[1-4]) mode=$1; app=$2 ;;
    '') echo "usage: tab [n|n1-4|t1-4] <app>" >&2; return 2 ;;
    *)  mode=bare; app=$1 ;;
  esac
  [ -n "$app" ] || { echo "usage: tab [n|n1-4|t1-4] <app>" >&2; return 2; }

  local dir color
  dir=$(_tab_resolve "$app") || { echo "tab: unknown alias '$app'" >&2; return 1; }
  color=${TAB_COLORS[$app]:-$(_tab_color "$app")}

  if [ "$mode" = bare ]; then
    cd "$dir" || return
    printf '\033]0;%s\007' "${app^}"
    _tab_paint "$color" "$TAB_FG"
    local cc; cc=$(_tab_nearest "$color"); _tab_agent "$cc"
    CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1 claude --agent "tab-$cc" -n "${app^}"
    return
  fi

  # Run each wt invocation in turn, pausing between so the layout is realised
  # before the next one refocuses it.
  local cc win started tok
  cc=$(_tab_nearest "$color"); win=$(_tab_win "$mode")
  # Create the colour agent once up front: panes launch together and would
  # otherwise race to write it, leaving some Claudes uncoloured.
  _tab_agent "$cc"
  local -a step=()
  while IFS= read -r tok; do
    if [ "$tok" = ';;' ]; then
      [ -n "$started" ] && sleep 0.4
      wt.exe "${step[@]}"; started=1; step=()
    else
      step+=("$tok")
    fi
  done < <(_tab_steps "$mode" "$app" "$dir" "$color" "$cc" "$win")
}

_tab_complete() {
  local cur=${COMP_WORDS[COMP_CWORD]} apps
  local modes="n n1 n2 n3 n4 t1 t2 t3 t4"
  COMPREPLY=()
  apps=$(alias 2>/dev/null | sed -n "s/^alias \([^=]*\)='cd .*/\1/p")
  if [ "$COMP_CWORD" -eq 1 ]; then
    COMPREPLY=( $(compgen -W "$modes $apps" -- "$cur") )
  elif [ "$COMP_CWORD" -eq 2 ] && [[ " $modes " == *" ${COMP_WORDS[1]} "* ]]; then
    COMPREPLY=( $(compgen -W "$apps" -- "$cur") )
  fi
}
complete -F _tab_complete tab
