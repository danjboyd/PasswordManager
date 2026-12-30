#!/bin/bash
# As in alone.sh, on Windows: does Vault load parts that somebody put in the
# person's own folders? Run it in the toolchain's shell, with the app built.
#   parts-windows.sh [THEME-FOLDER]      Only for a machine that's thrown away.
set -u
here=$(cd "$(dirname "$0")" && pwd); app=$here/../../Vault.app/Vault.exe
T=$(mktemp -d); W=$(cygpath -m "$T"); bad=0 p=
# Where programs look, from one of them: this shell's home is another folder.
cat >"$T/where.m" <<'X'
#import <Foundation/Foundation.h>
int main(void) { @autoreleasepool { puts([NSSearchPathForDirectoriesInDomains(NSAllLibrariesDirectory, NSUserDomainMask, YES)[0] UTF8String]); } return 0; }
X
# shellcheck disable=SC2046
clang $(gnustep-config --objc-flags) -o "$T/where.exe" "$T/where.m" $(gnustep-config --base-libs) || exit 2
lib=$(cygpath -u "$("$T/where.exe" | tr -d '\r')"); mine=$lib/Themes/Cromatica.theme; echo "     the person's parts are in $lib"
[ ! -e "$mine" ] || { echo "$mine is there already"; exit 2; }
end() { [ -z "$p" ] || kill "$p" 2>/dev/null; defaults delete NSGlobalDomain GSAppKitUserBundles 2>/dev/null; rm -rf "$T" "$mine"; }; trap end EXIT
say() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; bad=1; fi; }
part() {
  mkdir -p "$1/Resources"
  # shellcheck disable=SC2046
  clang -shared $(gnustep-config --objc-flags) -DMARK="\"$W/ran-$2\"" -DPART="VaultTest$2" -o "$1/Part.dll" "$here/part.m" $(gnustep-config --base-libs) || exit 2
  echo "{ NSExecutable = \"Part.dll\"; NSPrincipalClass = VaultTest$2; }" | tee "$1/Info-gnustep.plist" >"$1/Resources/Info-gnustep.plist"
}
part "$T/Part.bundle" bundle; part "$mine" theme
defaults write NSGlobalDomain GSAppKitUserBundles "(\"$W/Part.bundle\")"
cat >"$T/other.m" <<'X'
#import <AppKit/AppKit.h>
int main(void) { @autoreleasepool { [NSApplication sharedApplication]; [GSTheme loadThemeNamed: @"Cromatica"]; } return 0; }
X
sed -i 's#^\#import <AppKit/AppKit.h>#&\n\#import <GNUstepGUI/GSTheme.h>#' "$T/other.m"
# shellcheck disable=SC2046
clang $(gnustep-config --objc-flags) -o "$T/other.exe" "$T/other.m" $(gnustep-config --gui-libs) || exit 2
export VAULT_FILE=$W/v.db
for how in chosen "by name"; do
  if [ "$how" = chosen ]; then set -- -GSTheme "${1:-GNUstep}"; else set --; fi
  "$app" "$@" >"$T/log" 2>&1 & p=$!; sleep 12
  kill -0 $p 2>/dev/null; say $? "Vault runs (theme $how)"
  [ ! -e "$T/ran-bundle" ] && [ ! -e "$T/ran-theme" ]; say $? "it loads only parts of its installation (theme $how)"
  grep "doesn’t load" "$T/log"; kill $p 2>/dev/null; p=; sleep 2
done
"$T/other.exe" >"$T/other.log" 2>&1
[ -e "$T/ran-bundle" ]; say $? "another app does load such a part"
[ -e "$T/ran-theme" ]; say $? "and such a theme"
[ $bad = 0 ] || cat "$T/other.log" "$T/log" | tail -40
exit $bad
