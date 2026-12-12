#!/usr/bin/env bash
# Plain bash, no framework: this has to run on the Synology too.
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REAL_HOME="$HOME"
pass=0; fail=0; skipped=0

ok()      { printf 'ok    %s\n' "$1"; pass=$((pass+1)); }
no()      { printf 'FAIL  %s\n        %s\n' "$1" "${2:-}"; fail=$((fail+1)); }
skip()    { printf 'skip  %s (%s)\n' "$1" "$2"; skipped=$((skipped+1)); }

assert_eq()       { [ "$2" = "$3" ] && ok "$1" || no "$1" "expected [$2] got [$3]"; }
assert_contains() { case "$3" in *"$2"*) ok "$1";; *) no "$1" "[$3] lacks [$2]";; esac; }
assert_succeeds() { local n=$1; shift; if "$@" >/dev/null 2>&1; then ok "$n"; else no "$n" "failed: $*"; fi; }

# A throwaway HOME with the repo installed into it.
mkhome() {
  local h; h=$(mktemp -d)
  HOME="$h" "$REPO/install.sh" >/dev/null 2>&1
  # /etc/bash.bashrc prints a sudo hint unless one of these exists, and it
  # would land in the middle of every in_shell capture.
  touch "$h/.hushlogin"
  printf '%s' "$h"
}

# Interactive shell in a throwaway HOME. -i is what makes .bashrc load.
# env -i, because the runner's own shell exports half the variables under test.
in_shell() {
  env -i HOME="$1" TERM=dumb PATH=/usr/local/bin:/usr/bin:/bin \
    bash -i -c "$2" </dev/null 2>/dev/null
}

echo "== syntax =="
for f in "$REPO/.bashrc" "$REPO/install.sh" "$REPO"/.bashrc.d/*.sh; do
  assert_succeeds "bash -n $(basename "$f")" bash -n "$f"
done

# Load order is the only contract between fragments: 60-dev.sh calls a helper
# 05-path.sh defines. A misnumbered file shows up here as "command not found".
noise=$(bash -c 'for f in "$1"/.bashrc.d/*.sh; do . "$f"; done' _ "$REPO" 2>&1 >/dev/null)
assert_eq "fragments source clean" "" "$noise"

echo
echo "== install =="

h=$(mkhome)
assert_eq "links .bashrc"       "$REPO/.bashrc"       "$(readlink -f "$h/.bashrc")"
assert_eq "links .bashrc.d"     "$REPO/.bashrc.d"     "$(readlink -f "$h/.bashrc.d")"
assert_eq "links starship.toml" "$REPO/starship.toml" "$(readlink -f "$h/.config/starship.toml")"
assert_eq "links git-prompt.sh" "$REPO/git-prompt.sh" "$(readlink -f "$h/.config/starship-git-prompt.sh")"
assert_eq "links .inputrc"      "$REPO/.inputrc"      "$(readlink -f "$h/.inputrc")"
assert_eq "links .scmbrc"       "$REPO/.scmbrc"       "$(readlink -f "$h/.scmbrc")"
assert_eq "links .git.scmbrc"   "$REPO/.git.scmbrc"   "$(readlink -f "$h/.git.scmbrc")"

# Second run must not churn the links or make a backup of its own symlink.
HOME="$h" "$REPO/install.sh" >/dev/null 2>&1
assert_eq "idempotent"     "$REPO/.bashrc" "$(readlink -f "$h/.bashrc")"
assert_eq "no self-backup" ""              "$(ls "$h"/.bashrc.pre-bashconfig 2>/dev/null)"
rm -rf "$h"

# A pre-existing real file is preserved, not clobbered.
h=$(mktemp -d)
echo "MINE" > "$h/.bashrc"
HOME="$h" "$REPO/install.sh" >/dev/null 2>&1
assert_eq "backs up real file" "MINE"          "$(cat "$h/.bashrc.pre-bashconfig")"
assert_eq "then links"         "$REPO/.bashrc" "$(readlink -f "$h/.bashrc")"
rm -rf "$h"

echo
echo "== .bashrc contract =="

h=$(mkhome)

# Non-interactive shells run bun install and need the token.
# env -u: the runner's own shell already exports it, which would fake a pass.
# GH_CONFIG_DIR: the throwaway HOME hides gh's credentials, and gh with no
# GITHUB_TOKEN to echo back would then return nothing.
if command -v gh >/dev/null && gh auth token >/dev/null 2>&1; then
  out=$(env -u GITHUB_TOKEN HOME="$h" GH_CONFIG_DIR="${GH_CONFIG_DIR:-$REAL_HOME/.config/gh}" \
        bash -c '. "$HOME/.bashrc"; printf %s "${GITHUB_TOKEN:-}"')
  [ -n "$out" ] && ok "non-interactive exports GITHUB_TOKEN" \
                || no "non-interactive exports GITHUB_TOKEN" "empty"
else
  skip "non-interactive exports GITHUB_TOKEN" "gh unavailable or not authed"
fi

# ...but a non-interactive shell must not pick up the interactive fragments.
out=$(HOME="$h" bash -c '. "$HOME/.bashrc"; type ll' 2>&1)
assert_contains "guard blocks fragments" "not found" "$out"

rm -rf "$h"

echo
echo "== path and dev env =="

h=$(mkhome)
# 60-dev.sh only prepends paths that exist, so the test has to create them.
mkdir -p "$h/.local/bin" "$h/.bun/bin"

path=$(in_shell "$h" 'printf %s "$PATH"')
case ":$path:" in
  *":$h/.bun/bin:"*) ok "bun bin on PATH";;
  *)                 no "bun bin on PATH" "$path";;
esac
bun_pos=${path%%"$h"/.bun/bin*};   bun_pos=${#bun_pos}
loc_pos=${path%%"$h"/.local/bin*}; loc_pos=${#loc_pos}
[ "$bun_pos" -lt "$loc_pos" ] && ok "bun precedes .local/bin" \
                              || no "bun precedes .local/bin" "$path"

assert_eq "NUGET_PACKAGES"        "$h/.nuget/packages" "$(in_shell "$h" 'printf %s "$NUGET_PACKAGES"')"
assert_eq "telemetry optout"      "1"                  "$(in_shell "$h" 'printf %s "$DOTNET_CLI_TELEMETRY_OPTOUT"')"
assert_eq "GEM_HOME"              "$h/.gem"            "$(in_shell "$h" 'printf %s "$GEM_HOME"')"
assert_contains "GEM_HOME bin on PATH" "$h/.gem/bin"    "$(in_shell "$h" 'printf %s "$PATH"')"
assert_eq "prepend_path survives" "function"           "$(in_shell "$h" 'printf %s "$(type -t prepend_path)"')"

# Synology fragment must be inert on a non-Synology host.
out=$(bash -c ". '$REPO/.bashrc.d/50-host-synology.sh'; printf %s \"\$PATH\"" 2>&1)
case "$out" in *"/opt/bin"*) no "synology guard" "leaked /opt/bin";; *) ok "synology guard";; esac

if grep -qi microsoft /proc/version 2>/dev/null; then
  assert_eq "ii opens explorer" "function" "$(in_shell "$h" 'printf %s "$(type -t ii)"')"
else
  skip "ii opens explorer" "not WSL"
fi

rm -rf "$h"

echo
echo "== cd and completion =="

h=$(mkhome)

for o in cdspell autocd nocaseglob dirspell; do
  assert_eq "shopt $o" "shopt -s $o" "$(in_shell "$h" "shopt -p $o")"
done

# bind -v reports the parsed ~/.inputrc, so it also proves install linked it.
readline=$(in_shell "$h" 'bind -v')
for v in completion-ignore-case completion-map-case show-all-if-ambiguous \
         show-all-if-unmodified colored-stats; do
  assert_contains "readline $v" "set $v on" "$readline"
done

# bind -p writes Meta form when stdout is not a tty; bare Esc shows as \M-\000.
binds=$(in_shell "$h" 'bind -p')
assert_contains "esc clears line"   '"\M-\000": kill-whole-line'        "$binds"
assert_contains "up still history"  '"\M-[A": history-search-backward'  "$binds"
assert_contains "meta-dot survives" '"\M-.": yank-last-arg'             "$binds"
assert_contains "readline keyseq-timeout" "set keyseq-timeout 150" "$readline"

rm -rf "$h"

echo
echo "== keybindings =="

h=$(mkhome)

assert_contains "alt-w bound" '"\ew": "__push_line"' "$(in_shell "$h" 'bind -X')"

out=$(in_shell "$h" 'READLINE_LINE="echo pushed"; READLINE_POINT=11; __push_line
                     printf "line=[%s] point=[%s]" "$READLINE_LINE" "$READLINE_POINT"')
assert_eq "alt-w clears the line" "line=[] point=[0]" "$out"

out=$(in_shell "$h" 'READLINE_LINE="echo pushed"; __push_line; history 1')
assert_contains "alt-w banks in history" "echo pushed" "$out"

out=$(in_shell "$h" 'READLINE_LINE=; __push_line; printf "hist=[%s]" "$(history 1)"')
assert_contains "empty line not banked" "hist=[]" "$out"

rm -rf "$h"

echo
echo "== cd aliases =="

h=$(mkhome)

for a in code projects itenium ideas goca home pirateflix courses scout atlas adw \
         bliki userscripts sangu obsidian confac eli forge ttc truffle perch; do
  assert_contains "alias $a" "cd " "$(in_shell "$h" "alias $a" 2>&1)"
done

assert_eq "cde is a function" "function" "$(in_shell "$h" 'printf %s "$(type -t cde)"')"

# cde must reach the real binary past the `code` alias.
if command -v code >/dev/null; then
  assert_contains "cde reaches VS Code" "code" "$(in_shell "$h" 'type -a cde')"
else
  skip "cde reaches VS Code" "code not installed"
fi

# Targets are checked against the live filesystem, not the throwaway HOME.
if [ -d "$REAL_HOME/code" ]; then
  missing=$(grep -o '"\$HOME/code[^"]*"' "$REPO/.bashrc.d/15-cd-aliases.sh" \
    | tr -d '"' | while read -r p; do
        d=${p/\$HOME/$REAL_HOME}; [ -d "$d" ] || echo "$d"
      done)
  assert_eq "all cd targets exist" "" "$missing"
else
  skip "all cd targets exist" "\$HOME/code absent"
fi

rm -rf "$h"

echo
echo "== jekyll =="

h=$(mkhome)
mkdir -p "$h/.local/bin"
printf '#!/bin/sh\necho "bundle $*"\n' > "$h/.local/bin/bundle"
chmod +x "$h/.local/bin/bundle"

assert_eq "bejs"     "bundle exec jekyll serve"                    "$(in_shell "$h" 'cd ~ && bejs')"
assert_eq "bejsi"    "bundle exec jekyll serve --incremental"      "$(in_shell "$h" 'cd ~ && bejsi')"
assert_eq "bejsd"    "bundle exec jekyll serve --drafts --incremental" "$(in_shell "$h" 'cd ~ && bejsd')"
assert_eq "bejsdev"  "bundle exec jekyll serve --incremental --config _config_dev.yml" \
  "$(in_shell "$h" 'cd ~ && bejsdev')"
assert_eq "bejsddev" "bundle exec jekyll serve --drafts --incremental --config _config_dev.yml" \
  "$(in_shell "$h" 'cd ~ && bejsddev')"
assert_eq "bejs passes extra args" "bundle exec jekyll serve --port 4001" \
  "$(in_shell "$h" 'cd ~ && bejs --port 4001')"

if [ -d /mnt/c ]; then
  assert_eq "bejs polls on /mnt" "bundle exec jekyll serve --force_polling" \
    "$(in_shell "$h" 'cd /mnt/c && bejs')"
else
  skip "bejs polls on /mnt" "/mnt/c absent"
fi

rm -rf "$h"

echo
echo "== tab =="

h=$(mkhome)
tgt='code/projects/truffle/truffle'
# A fake claude on PATH so bare tab and the claude role don't launch the real one.
mkdir -p "$h/.local/bin"
printf '#!/usr/bin/env bash\nprintf "CLAUDE[%%s]" "$*"\n' > "$h/.local/bin/claude"
chmod +x "$h/.local/bin/claude"

assert_eq "tab is a function" "function" "$(in_shell "$h" 'printf %s "$(type -t tab)"')"

# Unknown alias fails loudly, before any launch.
out=$(in_shell "$h" 'tab __nope__ 2>&1; echo "rc=$?"')
assert_contains "tab rejects unknown alias" "unknown alias '__nope__'" "$out"
assert_contains "tab unknown returns 1"     "rc=1"                     "$out"

for flag in -h --help; do
  out=$(in_shell "$h" "tab $flag 2>/dev/null; echo \"rc=\$?\"")
  assert_contains "tab $flag lists n<K>" "tab n2 truffle" "$out"
  assert_contains "tab $flag lists t<K>" "tab t4 truffle" "$out"
  assert_contains "tab $flag returns 0"  "rc=0"           "$out"
done
out=$(in_shell "$h" 'tab 2>&1')
assert_contains "bare usage points at -h" "tab -h" "$out"

# A new WT tab greets with the help; tab's own panes and `bash -c` stay quiet.
wt_shell() {
  env -i HOME="$h" TERM=dumb PATH=/usr/local/bin:/usr/bin:/bin WT_SESSION=x "$@" \
    bash -i </dev/null 2>/dev/null
}
assert_contains "new WT tab shows tab help" "tab n2 truffle" "$(wt_shell)"
assert_eq "tab help only once a day" "" "$(wt_shell)"
echo 1999-01-01 > "$h/.cache/tab-help-day"
assert_contains "tab help again next day" "tab n2 truffle" "$(wt_shell)"
assert_eq "tab pane skips tab help" "" "$(wt_shell TAB_PANE=1)"
assert_eq "bash -c skips tab help"  "" "$(env -i HOME="$h" TERM=dumb PATH=/usr/bin:/bin WT_SESSION=x \
  bash -i -c true </dev/null 2>/dev/null)"

# _tab_resolve echoes the alias dir without moving the caller.
out=$(in_shell "$h" "cd \"\$HOME\"; mkdir -p \"\$HOME/$tgt\"; d=\$(_tab_resolve truffle); printf 'd=%s pwd=%s' \"\$d\" \"\$PWD\"")
assert_contains "_tab_resolve finds the dir"     "d=$h/$tgt" "$out"
assert_contains "_tab_resolve leaves the caller" "pwd=$h"    "$out"

# Auto colour: a stable hex hashed from the name.
color=$(in_shell "$h" 'printf %s "$(_tab_color truffle)"')
assert_contains "auto colour is a hex" "#" "$color"
assert_eq "auto colour is stable" "$color" "$(in_shell "$h" 'printf %s "$(_tab_color truffle)"')"

# _tab_nearest maps a hex to the nearest named Claude colour by hue.
assert_eq "nearest: orange" "orange" "$(in_shell "$h" '_tab_nearest "#e07b1a"')"
assert_eq "nearest: green"  "green"  "$(in_shell "$h" '_tab_nearest "#2e8b57"')"
assert_eq "nearest: cyan"   "cyan"   "$(in_shell "$h" '_tab_nearest "#2bb8c4"')"
assert_eq "nearest: blue"   "blue"   "$(in_shell "$h" '_tab_nearest "#2f6fd0"')"
assert_eq "nearest: yellow" "yellow" "$(in_shell "$h" '_tab_nearest "#c6b813"')"

# _tab_agent writes a thin colour-only agent carrying the named colour.
out=$(in_shell "$h" '_tab_agent orange; cat "$HOME/.claude/agents/tab-orange.md"')
assert_contains "agent names the colour" "name: tab-orange" "$out"
assert_contains "agent sets color:"      "color: orange"    "$out"

# Bare tab: cd + paint + title + colour-agent claude, all in the current shell.
# Clear truffle's configured colour so this exercises the auto-colour path.
out=$(in_shell "$h" "mkdir -p \"\$HOME/$tgt\"; unset 'TAB_COLORS[truffle]'; tab truffle; printf ' pwd=%s' \"\$PWD\"")
assert_contains "bare tab cds"             "pwd=$h/$tgt"        "$out"
assert_contains "bare tab paints"          "264;$color"         "$out"
assert_contains "bare tab titles"          "]0;Truffle"         "$out"
assert_contains "bare tab launches claude" "CLAUDE[--agent tab-" "$out"
assert_contains "bare tab names the session" "-n Truffle"       "$out"

# TAB_COLORS overrides the hash (seen on the tab paint).
out=$(in_shell "$h" "mkdir -p \"\$HOME/$tgt\"; TAB_COLORS[truffle]='#123456'; tab truffle")
assert_contains "TAB_COLORS overrides" "264;#123456" "$out"

# _tab_build: one wt command. t<K> targets this window (-w 0), n<K> opens a new
# one; claude in all but one shell; per-pane --title; the Claude colour on each.
s=$(in_shell "$h" '_tab_build t2 truffle /d "#123456" blue')
assert_eq "t2 targets this window" "1" "$(printf '%s\n' "$s" | grep -cx -- '-w')"
assert_contains "t2 names the launcher" "tab-pane" "$s"
assert_contains "t2 tab colour hex"     "#123456"  "$s"
assert_contains "t2 titles pane L" "Truffle (L)" "$s"
assert_contains "t2 titles pane R" "Truffle (R)" "$s"
assert_eq "t2 one split"  "1" "$(printf '%s\n' "$s" | grep -cx 'split-pane')"
assert_eq "t2 one claude" "1" "$(printf '%s\n' "$s" | grep -cx 'claude')"
assert_eq "t2 one shell"  "1" "$(printf '%s\n' "$s" | grep -cx 'shell')"
assert_eq "t2 Claude colour on each pane" "2" "$(printf '%s\n' "$s" | grep -cx 'blue')"

s=$(in_shell "$h" '_tab_build n2 truffle /d "#123456" blue')
assert_eq "n2 opens a new window" "0" "$(printf '%s\n' "$s" | grep -cx -- '-w')"

s=$(in_shell "$h" '_tab_build n3 truffle /d "#123456" blue')
assert_eq "n3 two splits"  "2" "$(printf '%s\n' "$s" | grep -cx 'split-pane')"
assert_eq "n3 two claudes" "2" "$(printf '%s\n' "$s" | grep -cx 'claude')"
assert_eq "n3 one shell"   "1" "$(printf '%s\n' "$s" | grep -cx 'shell')"

# n4: build 3 panes, then focus-pane -t 0 and split the fourth -> 2x2.
s=$(in_shell "$h" '_tab_build n4 truffle /d "#123456" blue')
assert_eq "n4 three splits"  "3" "$(printf '%s\n' "$s" | grep -cx 'split-pane')"
assert_contains "n4 refocuses pane 0" "focus-pane" "$s"
assert_eq "n4 three claudes" "3" "$(printf '%s\n' "$s" | grep -cx 'claude')"
assert_eq "n4 one shell"     "1" "$(printf '%s\n' "$s" | grep -cx 'shell')"
assert_contains "n4 titles TL" "Truffle (TL)" "$s"
assert_contains "n4 titles BL" "Truffle (BL)" "$s"

# tab-pane script: ensures the colour agent, runs claude --agent named "Truffle".
# (The pane title is set by wt --title, not here.)
out=$(HOME="$h" bash "$REPO/tab-pane" truffle TL claude orange </dev/null 2>&1)
assert_contains "pane runs claude as agent" "CLAUDE[--agent tab-orange" "$out"
assert_contains "pane names the session"    "-n Truffle"               "$out"
assert_contains "pane creates the colour agent" "color: orange" \
  "$(cat "$h/.claude/agents/tab-orange.md")"
out=$(HOME="$h" bash "$REPO/tab-pane" truffle BL shell orange </dev/null 2>&1)
case "$out" in *CLAUDE*) no "shell pane runs no claude" "launched claude";; *) ok "shell pane runs no claude";; esac

# Completion: modes+apps at word 1, apps at word 2 after a mode, nothing after an app.
out=$(in_shell "$h" 'COMP_WORDS=(tab tr); COMP_CWORD=1; _tab_complete; printf "%s\n" "${COMPREPLY[@]}"')
assert_contains "complete apps at word 1" "truffle" "$out"
out=$(in_shell "$h" 'COMP_WORDS=(tab n); COMP_CWORD=1; _tab_complete; printf "%s\n" "${COMPREPLY[@]}"')
assert_contains "complete modes at word 1" "n4" "$out"
out=$(in_shell "$h" 'COMP_WORDS=(tab n4 tr); COMP_CWORD=2; _tab_complete; printf "%s\n" "${COMPREPLY[@]}"')
assert_contains "complete apps at word 2 after a mode" "truffle" "$out"
out=$(in_shell "$h" 'COMP_WORDS=(tab truffle x); COMP_CWORD=2; _tab_complete; printf "[%s]" "${COMPREPLY[@]}"')
assert_eq "no completion at word 2 after an app" "[]" "$out"

rm -rf "$h"

echo
echo "== git =="

h=$(mkhome)
for a in gt gut gti got guit giut giot goit igt; do
  assert_contains "alias $a" "git" "$(in_shell "$h" "alias $a" 2>&1)"
done
assert_eq "pr is a function" "function" "$(in_shell "$h" 'printf %s "$(type -t pr)"')"
rm -rf "$h"

echo
echo "== fs helpers =="

h=$(mkhome)
for fn in mkd fp cwd; do
  assert_eq "$fn is a function" "function" "$(in_shell "$h" "printf %s \"\$(type -t $fn)\"")"
done

# mkd creates nested dirs and lands in them.
t=$(mktemp -d)
assert_eq "mkd creates and enters" "$t/a/b/c" \
  "$(in_shell "$h" "cd '$t' && mkd a/b/c && printf %s \"\$PWD\"")"
rm -rf "$t"

# fp filters $PATH case-insensitively, one entry per line.
# Append rather than replace: fp calls grep, which needs a working PATH.
assert_eq "fp filters PATH" "/ZZfp/lib" \
  "$(in_shell "$h" 'PATH="$PATH:/ZZfp/lib"; fp zzfp')"

rm -rf "$h"

echo
echo "== scm_breeze =="

# scm_breeze is cloned, not symlinked, so the throwaway HOME needs it borrowed.
if [ -d "$REAL_HOME/.scm_breeze" ]; then
  h=$(mkhome)
  ln -s "$REAL_HOME/.scm_breeze" "$h/.scm_breeze"

  assert_contains "gs numbers status"  "git_status_shortcuts" "$(in_shell "$h" 'alias gs')"
  assert_contains "ga adds by index"   "git_add_shortcuts"    "$(in_shell "$h" 'alias ga')"

  # The three names scm_breeze would otherwise take from us.
  assert_contains "gt stays git"       "'git'"                "$(in_shell "$h" 'alias gt')"
  assert_contains "code stays cd"      "cd "                  "$(in_shell "$h" 'alias code')"
  assert_contains "ls stays coloured"  "--color=auto"         "$(in_shell "$h" 'alias ls')"

  # Assets management off: no design_assets symlink farm, no repo index.
  assert_eq "no repo index" "" "$(in_shell "$h" 'type -t git_index')"

  # Assets management off silently leaves aliases pointing at functions that
  # never load, so check every alias resolves rather than just that one.
  dangling=$(in_shell "$h" 'while read -r a; do
      a=${a#alias }; t=${a#*=}; t=${t%\'"'"'}; t=${t#\'"'"'}
      set -- $t; [ -n "${1:-}" ] || continue
      type "$1" >/dev/null 2>&1 || echo "${a%%=*} -> $1"
    done < <(alias -p)')
  assert_eq "no dangling aliases" "" "$dangling"

  # End to end: numbered status, then stage file 1 by its number.
  if command -v git >/dev/null; then
    w=$(mktemp -d)
    ( cd "$w" && git init -q -b main . && git config user.email t@t && git config user.name t \
        && echo a > one.txt && echo b > two.txt ) >/dev/null 2>&1
    out=$(in_shell "$h" "cd '$w' && gs")
    assert_contains "gs numbers untracked" "1" "$out"
    assert_contains "gs lists the file"    "one.txt" "$out"

    staged=$(in_shell "$h" "cd '$w' && gs >/dev/null && ga 1 >/dev/null && git diff --cached --name-only")
    assert_eq "ga 1 stages file 1" "one.txt" "$staged"

    # The file shortcut variables are the reason to prefer scm_breeze over aliases.
    assert_eq "\$e2 names file 2" "two.txt" \
      "$(in_shell "$h" "cd '$w' && gs >/dev/null && printf %s \"\$(basename \"\$e2\")\"")"

    # Index expansion has to reach the plain `git x` aliases too, not just ga.
    assert_contains "gd 1 diffs file 1" "one.txt" \
      "$(in_shell "$h" "cd '$w' && git add -A >/dev/null && git commit -qm init >/dev/null \
                        && echo changed > one.txt && gs >/dev/null && gd --name-only 1")"

    rm -rf "$w"
  else
    skip "gs/ga end to end" "git missing"
  fi

  # Ruby is what keeps gs off the slow shell fallback.
  if command -v ruby >/dev/null; then
    ok "ruby present (fast git_status_shortcuts)"
  else
    skip "ruby present (fast git_status_shortcuts)" "ruby missing"
  fi

  rm -rf "$h"
else
  skip "scm_breeze" "~/.scm_breeze not cloned"
fi

echo
echo "== posh-git prompt =="

# Builds a repo with an upstream, runs git-prompt.sh in it, strips colour.
poshprompt() { ( cd "$1" && "$REPO/git-prompt.sh" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' ); }

newrepo() { # -> path to a clone with 'origin' upstream, one commit
  local base; base=$(mktemp -d)
  (
    cd "$base" && mkdir up && cd up
    git init -q -b main .
    git config user.email t@t; git config user.name t
    echo a > f.txt; echo b > g.txt; git add .; git commit -qm init
    cd "$base" && git clone -q up work
    cd work && git config user.email t@t; git config user.name t
  ) >/dev/null 2>&1
  printf '%s' "$base/work"
}

newsubrepo() { # -> path to a repo, in sync with origin, containing submodule 'sub'
  local base; base=$(mktemp -d)
  (
    cd "$base"
    git init -q -b main sub && cd sub
    git config user.email t@t; git config user.name t
    echo a > a.txt; git add .; git commit -qm init
    cd "$base" && git init -q --bare up && git init -q -b main work && cd work
    git config user.email t@t; git config user.name t
    echo a > f.txt; git add .; git commit -qm init
    git -c protocol.file.allow=always submodule add -q "$base/sub" sub
    git commit -qm add-sub
    git remote add origin ../up && git push -q -u origin main
  ) >/dev/null 2>&1
  printf '%s' "$base/work"
}

if command -v git >/dev/null; then
  assert_eq "not a repo" "" "$(poshprompt /tmp)"

  w=$(newrepo)
  assert_eq "clean and in sync"  "[main ≡]" "$(poshprompt "$w")"

  echo x >> "$w/f.txt"; echo x >> "$w/g.txt"
  assert_eq "two modified"       "[main ≡ +0 ~2 -0]" "$(poshprompt "$w")"

  rm "$w/g.txt"
  assert_eq "one modified one deleted" "[main ≡ +0 ~1 -1]" "$(poshprompt "$w")"

  ( cd "$w" && git checkout -q -- . ) >/dev/null 2>&1
  echo n > "$w/new.txt"
  assert_eq "untracked counts as add" "[main ≡ +1 ~0 -0]" "$(poshprompt "$w")"

  ( cd "$w" && git add new.txt ) >/dev/null 2>&1
  assert_eq "clean worktree drops its section" "[main ≡ +1 ~0 -0]" "$(poshprompt "$w")"

  echo x >> "$w/f.txt"
  assert_eq "staged splits sections" "[main ≡ +1 ~0 -0 | +0 ~1 -0]" "$(poshprompt "$w")"
  ( cd "$w" && git checkout -q -- f.txt ) >/dev/null 2>&1

  ( cd "$w" && git commit -qm local ) >/dev/null 2>&1
  assert_eq "ahead" "[main ↑1]" "$(poshprompt "$w")"

  ( cd "$w" && git branch -q --unset-upstream ) >/dev/null 2>&1
  assert_eq "no upstream" "[main]" "$(poshprompt "$w")"

  # Detached HEAD has no branch name in the porcelain header.
  ( cd "$w" && git checkout -q --detach HEAD ) >/dev/null 2>&1
  sha=$( cd "$w" && git rev-parse --short HEAD )
  assert_eq "detached HEAD" "[($sha)]" "$(poshprompt "$w")"

  rm -rf "$(dirname "$w")"


  # Submodule work trees are not scanned, so their dirt is invisible, but the
  # gitlink -- the commit this repo records for them -- still counts.
  w=$(newsubrepo)
  assert_eq "submodule clean" "[main ≡]" "$(poshprompt "$w")"

  touch "$w/sub/untracked.txt"; echo x >> "$w/sub/a.txt"
  assert_eq "dirty submodule work tree ignored" "[main ≡]" "$(poshprompt "$w")"

  ( cd "$w/sub" && git checkout -q -- . && rm untracked.txt \
      && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m c2 ) >/dev/null 2>&1
  assert_eq "unstaged submodule commit counts as modify" "[main ≡ +0 ~1 -0]" "$(poshprompt "$w")"

  ( cd "$w" && git add sub ) >/dev/null 2>&1
  touch "$w/sub/untracked.txt"
  assert_eq "staged submodule commit counts once" "[main ≡ +0 ~1 -0]" "$(poshprompt "$w")"

  rm -rf "$(dirname "$w")"

  # End-to-end through starship: the script passing on its own says nothing
  # about the module being wired into the prompt correctly.
  if command -v starship >/dev/null; then
    w=$(newrepo)
    echo x >> "$w/f.txt"
    out=$(cd "$w" && STARSHIP_CONFIG="$REPO/starship.toml" \
          starship module custom.git_posh 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')
    assert_contains "starship renders git_posh" "[main ≡ +0 ~1 -0]" "$out"

    # Full path, not truncated to the repo root.
    deep="$w/a/b/c"; mkdir -p "$deep"
    dir=$(cd "$deep" && STARSHIP_CONFIG="$REPO/starship.toml" \
          starship module directory 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')
    assert_contains "directory shows full path" "$deep" "$dir"

    # Outside a repo the module must contribute nothing, not a stray space.
    nogit=$(mktemp -d)
    assert_eq "no git segment outside repo" "" \
      "$(cd "$nogit" && STARSHIP_CONFIG="$REPO/starship.toml" \
         starship module custom.git_posh 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')"
    rm -rf "$nogit"

    rm -rf "$(dirname "$w")"
  else
    skip "starship renders git_posh" "starship missing"
  fi
else
  skip "posh-git prompt" "git missing"
fi

echo
printf 'pass %d  fail %d  skip %d\n' "$pass" "$fail" "$skipped"
[ "$fail" -eq 0 ]
