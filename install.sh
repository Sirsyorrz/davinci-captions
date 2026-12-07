#!/bin/sh
set -e
here=$(cd "$(dirname "$0")" && pwd)
case "$(uname -s)" in
  Darwin) fusion="$HOME/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion" ;;
  *) fusion="$HOME/.local/share/DaVinciResolve/Fusion" ;;
esac

mkdir -p "$fusion/Scripts/Utility" "$fusion/Modules/Lua/captions"
cp "$here/src/DaVinci Captions.lua" "$fusion/Scripts/Utility/"
cp -R "$here/src/captions/." "$fusion/Modules/Lua/captions/"
echo "Installed to $fusion"
echo "In Resolve: Workspace > Scripts > DaVinci Captions"
