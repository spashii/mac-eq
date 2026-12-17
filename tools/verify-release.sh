#!/bin/zsh
set -euo pipefail
root=${0:A:h:h}

die() { print -u2 -- "$*"; exit 1 }

if (( $# == 2 )); then
  version=$1
  build=$2
elif (( $# == 0 )); then
  newest=$(perl -0ne 'print "$2 $1\n" if m{<item>.*?<sparkle:version>([^<]+)</sparkle:version>.*?<sparkle:shortVersionString>([^<]+)</sparkle:shortVersionString>}s' \
    $root/site/appcast.xml)
  [[ -n $newest ]] || die "No release in site/appcast.xml."
  version=${newest% *}
  build=${newest#* }
else
  die "usage: ${0:t} [VERSION BUILD]"
fi

if [[ $(uname) != Darwin ]]; then
  [[ -n ${MACEQ_MAC:-} ]] || die "Set MACEQ_MAC to the ssh host of the Mac that builds mac-eq."
  exec ssh $MACEQ_MAC "zsh -s -- ${(q)version} ${(q)build}" < ${0:A}
fi

app=/Applications/mac-eq.app
domain=io.github.spashii.mac-eq
deadline=$(( $(date +%s) + 20 * 60 ))
host=$(hostname -s)

installed() {
  local plist=$app/Contents/Info.plist
  print -r -- "$(plutil -extract CFBundleShortVersionString raw -o - $plist 2>/dev/null || true) $(plutil -extract CFBundleVersion raw -o - $plist 2>/dev/null || true)"
}

say() { print -r -- "[$(date +%H:%M:%S)] $*" }

now=$(installed)
say "expecting mac-eq $version ($build) on $host; installed: ${now:-none}"
if [[ $now == "$version $build" ]]; then
  say "verified: $app on $host is $version ($build)"
  exit 0
fi
[[ -d $app ]] || die "mac-eq is not installed in /Applications on $host."

feed=$(plutil -extract SUFeedURL raw -o - $app/Contents/Info.plist)
while true; do
  body=$(curl -fsS "$feed?self=1" 2>/dev/null || true)
  [[ $body == *"<sparkle:version>$build</sparkle:version>"* ]] && break
  (( $(date +%s) < deadline )) || die "Not verified: $feed does not list build $build after 20 minutes."
  sleep 30
done
say "the feed lists build $build"

ask() { defaults write $domain SULastCheckTime -date "2001-01-01 00:00:00 +0000" }
ask
asked=$(date +%s)
if ! pgrep -qx MacEQ; then
  open -g $app
  say "mac-eq was not running; opened it in the background"
fi

last=$now
while (( $(date +%s) < deadline )); do
  now=$(installed)
  if [[ $now == "$version $build" ]]; then
    say "verified: $app on $host is $version ($build)"
    exit 0
  fi
  if [[ $now != "$last" && -n ${now// /} ]]; then
    say "installed: $now"
    last=$now
  fi
  if (( $(date +%s) - asked >= 300 )); then
    ask
    asked=$(date +%s)
  fi
  sleep 10
done

die "Not verified: $app on $host is ${now:-unreadable}, not $version ($build). A running mac-eq checks on its own schedule; quit it and open it again to check at launch."
