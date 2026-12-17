#!/bin/zsh
set -euo pipefail
root=${0:A:h:h}
cd $root

die() { print -u2 -- "$*"; exit 1 }

publish=false
dry=false
tests=true
for arg in "$@"; do
  case $arg in
    --publish) publish=true ;;
    --dry-run) dry=true ;;
    --skip-tests) tests=false ;;
    *) die "usage: ${0:t} [--publish | --dry-run] [--skip-tests]" ;;
  esac
done
$publish && $dry && die "--publish and --dry-run cannot be combined."
$publish && ! $tests && die "A release runs the tests."
[[ $(uname) == Darwin ]] || die "Run this on the Mac: it needs Xcode, codesign and hdiutil."

version=$(<VERSION)
[[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || die "VERSION must be semver, like 0.2.0: $version"

testFeed=${MACEQ_TEST_FEED:-}
$publish && [[ -n $testFeed ]] && die "MACEQ_TEST_FEED builds are for update tests and cannot be published."

if [[ -n ${MACEQ_BUILD_NUMBER:-} ]]; then
  $publish && die "MACEQ_BUILD_NUMBER is for test builds; a release uses the commit count."
  number=$MACEQ_BUILD_NUMBER
else
  number=$(git rev-list --count HEAD) || die "The build number is the commit count, so this needs a git checkout."
fi

signing=$HOME/.blend-signing
kc=$HOME/Library/Keychains/blend-release.keychain-db
identity=-
profile=
keychainFlags=()
if ! $dry; then
  if [[ -n ${MACEQ_SIGN_ID:-} ]]; then
    identity=$MACEQ_SIGN_ID
    profile=${MACEQ_NOTARY_PROFILE:-}
  elif [[ -f $kc ]]; then
    security unlock-keychain -p "$(<$signing/keychain-password)" $kc
    identity=$(security find-identity -v -p codesigning $kc |
      sed -nE 's/.*"(Developer ID Application: .*)"$/\1/p' | head -1)
    [[ -n $identity ]] || identity=-
    profile=${MACEQ_NOTARY_PROFILE:-blend-notary}
    keychainFlags=(--keychain $kc)
  fi
fi
sparkle=${MACEQ_SPARKLE_DIR:-$signing/sparkle-2.10.1}
sparkleKey=${MACEQ_SPARKLE_KEY:-$signing/sparkle-private-key}
canNotarize=false
if [[ $identity == Developer\ ID\ Application:* && -n $profile ]]; then
  canNotarize=true
fi
canFeed=false
if $canNotarize && [[ -f $sparkleKey && -x $sparkle/bin/sign_update ]]; then
  canFeed=true
fi

releases=${MACEQ_RELEASES_URL:-https://github.com/spashii/mac-eq/releases/download}

if $publish; then
  [[ -z $(git status --porcelain) ]] || die "Commit everything first. A release built earlier without --publish leaves site/appcast.xml and Casks/mac-eq.rb changed; git restore them."
  git fetch -q origin
  [[ $(git rev-parse HEAD) == $(git rev-parse "@{u}") ]] || die "Push HEAD first."
  gh auth status >/dev/null
  [[ $(gh api user -q .login) == spashii ]] || die "gh is not logged in as spashii."
  if [[ -n $(gh release list --json tagName -q ".[] | select(.tagName == \"v$version\")") ]]; then
    die "v$version is already released; raise VERSION."
  fi
  $canFeed || die "Not published: a release needs the Developer ID, a notarytool profile and the update key."
fi

out=$root/build/release
[[ -n $testFeed ]] && out=$root/build/release-test
rm -rf $out
mkdir -p $out

notarize() {
  local result id
  result=$(xcrun notarytool submit $1 --keychain-profile $profile $keychainFlags --wait \
    --output-format json)
  id=$(print -r -- $result | plutil -extract id raw -o - -)
  if [[ $(print -r -- $result | plutil -extract status raw -o - -) != Accepted ]]; then
    xcrun notarytool log $id --keychain-profile $profile $keychainFlags >&2
    return 1
  fi
  echo "notarized: ${1:t} ($id)"
}

rejectDebugger() {
  local signed entitlements
  for signed in "$@"; do
    entitlements=$(codesign -d --entitlements - $signed 2>&1 || true)
    [[ $entitlements != *get-task-allow* ]] ||
      die "$signed carries the get-task-allow entitlement; a release cannot be notarized."
  done
}

if $tests; then
  swift test
fi

MACEQ_SIGN_ID=$identity MACEQ_KEYCHAIN=${keychainFlags[2]:-} MACEQ_OUT=$out/build \
  MACEQ_BUILD_NUMBER=$number MACEQ_NO_DMG=1 MACEQ_TEST_FEED=$testFeed ./build.sh

app=$out/build/mac-eq.app
cli=$out/build/mac-eq
framework=$app/Contents/Frameworks/Sparkle.framework
codesign --verify --deep --strict $app
rejectDebugger $app $cli $framework/Versions/B/Autoupdate $framework/Versions/B/Updater.app \
  $framework/Versions/B/XPCServices/Installer.xpc $framework/Versions/B/XPCServices/Downloader.xpc

stage=$out/stage
mkdir -p $stage
ditto $app $stage/mac-eq.app
if $canNotarize; then
  ditto -c -k --keepParent $stage/mac-eq.app $out/mac-eq.zip
  notarize $out/mac-eq.zip
  xcrun stapler staple $stage/mac-eq.app
  rm $out/mac-eq.zip
  spctl --assess --type execute -v $stage/mac-eq.app
  ditto -c -k --keepParent $cli $out/mac-eq-cli.zip
  notarize $out/mac-eq-cli.zip
  rm $out/mac-eq-cli.zip
fi
tarball=$out/mac-eq-cli-$version.tar.gz
tar -czf $tarball -C ${cli:h} mac-eq

ln -s /Applications $stage/Applications
dmg=$out/mac-eq-$version.dmg
hdiutil create -quiet -volname "mac-eq $version" -srcfolder $stage -fs HFS+ -format ULFO -ov $dmg
hdiutil verify -quiet $dmg || die "hdiutil wrote an unreadable image: $dmg"
if [[ $identity != - ]]; then
  codesign --force --sign "$identity" --timestamp $keychainFlags $dmg
fi
if $canNotarize; then
  notarize $dmg
  xcrun stapler staple $dmg
  spctl --assess --type open --context context:primary-signature -v $dmg
fi
(cd $out && shasum -a 256 ${dmg:t} | tee ${dmg:t}.sha256 && shasum -a 256 ${tarball:t} | tee ${tarball:t}.sha256)

updateFeed() {
  local signature item sha
  signature=$($sparkle/bin/sign_update --ed-key-file $sparkleKey $dmg)
  item="    <item>
      <title>mac-eq $version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$number</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url=\"$releases/v$version/${dmg:t}\" $signature type=\"application/octet-stream\"/>
    </item>"
  ITEM=$item BUILD=$number perl -0pi -e '
    s{\s*<item>(?:(?!</item>).)*<sparkle:version>\Q$ENV{BUILD}\E</sparkle:version>.*?</item>}{}s;
    s{(<!-- tools/release.sh adds each release below this line. -->)}{$1\n$ENV{ITEM}}' site/appcast.xml
  sha=$(cut -d' ' -f1 $dmg.sha256)
  sed -i '' -e "s/^  version \".*\"/  version \"$version\"/" -e "s/^  sha256 \".*\"/  sha256 \"$sha\"/" \
    Casks/mac-eq.rb
}

if $canFeed && [[ -z $testFeed ]]; then
  updateFeed
fi

if $publish; then
  gh release create v$version $dmg $dmg.sha256 $tarball $tarball.sha256 --target $(git rev-parse HEAD) \
    --title "mac-eq $version" --generate-notes
  git commit -q -m "chore: release $version" site/appcast.xml Casks/mac-eq.rb
  git push -q
  echo "Published v$version."
  tools/verify-release.sh $version $number
elif $canFeed && [[ -z $testFeed ]]; then
  echo "Updated site/appcast.xml and Casks/mac-eq.rb; tools/release.sh --publish uploads and pushes."
fi
echo $dmg
echo $tarball
