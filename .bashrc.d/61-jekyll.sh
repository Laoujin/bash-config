# inotify does not fire for Windows-side edits on a 9p mount.
_bejs() {
  local poll=()
  case "$(pwd -P)" in /mnt/*) poll=(--force_polling) ;; esac
  bundle exec jekyll serve "$@" "${poll[@]}"
}

bejs()     { _bejs "$@"; }
bejsi()    { _bejs --incremental "$@"; }
bejsd()    { _bejs --drafts --incremental "$@"; }
bejsdev()  { _bejs --incremental --config _config_dev.yml "$@"; }
bejsddev() { _bejs --drafts --incremental --config _config_dev.yml "$@"; }
