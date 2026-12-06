#!/bin/bash
set -u

pid=$1
installed=$2
replacement=$3
staging=$4
backup="$staging/Previous.app"

for ((attempt = 0; attempt < 30; attempt++)); do
  if ! kill -0 "$pid" 2>/dev/null; then
    break
  fi
  sleep 1
done

if kill -0 "$pid" 2>/dev/null; then
  rm -rf -- "$staging"
  exit 1
fi

if ! mv -- "$installed" "$backup"; then
  rm -rf -- "$staging"
  open "$installed"
  exit 1
fi

if mv -- "$replacement" "$installed"; then
  if open "$installed"; then
    rm -rf -- "$staging"
    exit 0
  fi
  mv -- "$installed" "$replacement" || exit 1
fi

if mv -- "$backup" "$installed"; then
  rm -rf -- "$staging"
  open "$installed"
fi
exit 1
