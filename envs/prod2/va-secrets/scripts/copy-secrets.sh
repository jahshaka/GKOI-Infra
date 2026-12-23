#!/bin/sh
# Runs inside the copy task (copy.tf), image amazon/aws-cli: sh, sed, cmp — no jq, no python.
#   MODE           check (read only) | copy; given at run time, no default
#   ROWS           words: copy|<us-east-1 name>|<us-west-2 name>, optional|… (the same, but empty on both sides passes)
#                  or built|<name>|<us-east-1 valkey secret>
#   CONTROL_HOME   control-home.json's home as applied; copy runs only at usw2
#   TARGET_REGION  must be us-east-1
# Prints one ROW line per secret (name, lengths, equal yes/no), ERR lines (an AWS error CODE only) and one DONE line.
# A value never reaches the log, a command line or a shell variable: values live in 0600 files, and they are carried as
# the JSON the AWS CLI writes, so a trailing newline survives. The CLI's own error text is not printed, because a
# parameter error quotes the value. Exit 0 = every row passes, 1 = a row does not, 2 = refused.
set -u
umask 077
export AWS_PAGER="" AWS_CLI_FILE_ENCODING=UTF-8 LC_ALL=C.UTF-8
OLD=us-west-2 NEW=us-east-1

refuse() { echo "REFUSED reason=$1"; exit 2; }
[ "${TARGET_REGION:-}" = "$NEW" ] || refuse target-region
case "${MODE:-}" in check | copy) ;; *) refuse mode ;; esac
[ "$MODE" = check ] || [ "${CONTROL_HOME:-}" = usw2 ] || refuse home
[ -n "${ROWS:-}" ] || refuse no-rows
W="$(mktemp -d)" || refuse no-work-directory
trap 'rm -rf "$W"' EXIT

sm() { op="$1"; shift; aws secretsmanager "$op" "$@" 2>"$W/err"; }
error_code() {
  code="$(sed -n 's/.*An error occurred (\([A-Za-z]*\)).*/\1/p' "$W/err" | head -n 1)"
  echo "ERR name=$1 op=$2 code=${code:-LocalError}"
}

# fetch <region> <secret> <file>: the value's JSON → <file>; LEN = its length, or empty (no value) | missing | error.
fetch() {
  LEN=error
  if sm get-secret-value --region "$1" --secret-id "$2" --query '{SecretString:SecretString}' --output json >"$3"; then
    if sm get-secret-value --region "$1" --secret-id "$2" --query 'length(SecretString)' --output text >"$W/len"; then
      LEN="$(cat "$W/len")"
      return
    fi
  elif grep -q 'ResourceNotFoundException.*staging label' "$W/err"; then
    LEN=empty
    return
  elif grep -q ResourceNotFoundException "$W/err"; then
    LEN=missing
  fi
  error_code "$2" "get-$1"
}
fetch_text() { sm get-secret-value --region "$1" --secret-id "$2" --query SecretString --output text >"$3" || error_code "$2" "get-$1"; }
has_value() { case "$1" in '' | *[!0-9]*) return 1 ;; esac; }
put() { # <secret> <json file>: never anywhere but us-east-1
  sm put-secret-value --region "$NEW" --secret-id "$1" --cli-input-json "file://$2" --query VersionId --output text >/dev/null || error_code "$1" put
}

compare() { # → EQUAL
  if has_value "$old" && has_value "$new"; then
    if cmp -s "$W/old.json" "$W/new.json"; then EQUAL=yes; else EQUAL=no; fi
  elif [ "$old" = empty ] && [ "$new" = empty ]; then EQUAL=empty/empty
  else EQUAL=no; fi
}

copy_row() { # <target> <source>
  fetch "$OLD" "$2" "$W/old.json"; old="$LEN"
  fetch "$NEW" "$1" "$W/new.json"; new="$LEN"
  compare
  if [ "$MODE" = copy ] && [ "$EQUAL" = no ] && has_value "$old" && [ "$new" != missing ] && [ "$new" != error ]; then
    put "$1" "$W/old.json"
    fetch "$NEW" "$1" "$W/new.json"; new="$LEN"
    compare
  fi
  HOST=-
  case "$kind $EQUAL" in *" yes" | "optional empty/empty") ;; *) failed=$((failed + 1)) ;; esac
}

# want.txt = the new store's url + the old value's "/N" (nothing when the old value has none), or 1 when either value
# does not look as expected.
build_url() { # <valkey secret>
  fetch_text "$OLD" "$target" "$W/old.txt"
  fetch_text "$NEW" "$1" "$W/valkey.txt"
  [ "$(wc -l <"$W/old.txt")" -eq 1 ] || return 1
  sed -n 's|^rediss\{0,1\}://[^/?#]*\(/[0-9]\{1,2\}\)\{0,1\}$|\1|p' "$W/old.txt" >"$W/db"
  sed -n 's#.*"url":"\(rediss://:[A-Za-z0-9]*@[A-Za-z0-9.-]*:[0-9]*\)".*#\1#p' "$W/valkey.txt" >"$W/url"
  [ "$(wc -l <"$W/db")" -eq 1 ] && [ "$(wc -l <"$W/url")" -eq 1 ] || return 1
  { tr -d '\n' <"$W/url"; cat "$W/db"; } >"$W/want.txt"
  sed 's/.*/{"SecretString":"&"}/' "$W/want.txt" >"$W/want.json"
  sed 's#.*@##; s#/.*##' "$W/old.txt" >"$W/old.host"
  sed 's#.*@##; s#/.*##' "$W/want.txt" >"$W/want.host"
}

built_row() { # <name> <valkey secret>
  target="$1" HOST=no wanted=no
  fetch "$OLD" "$1" "$W/old.json"; old="$LEN"
  fetch "$NEW" "$1" "$W/new.json"; new="$LEN"
  if has_value "$old" && [ "$new" != missing ] && [ "$new" != error ]; then
    if build_url "$2"; then wanted=yes; else echo "ERR name=$1 op=build code=UnexpectedShape"; fi
  fi
  if [ "$wanted" = yes ]; then
    has_value "$new" && fetch_text "$NEW" "$1" "$W/new.txt"
    if [ "$MODE" = copy ] && { ! has_value "$new" || ! cmp -s "$W/want.txt" "$W/new.txt"; }; then
      put "$1" "$W/want.json"
      fetch "$NEW" "$1" "$W/new.json"; new="$LEN"
      fetch_text "$NEW" "$1" "$W/new.txt"
    fi
    if has_value "$new" && cmp -s "$W/want.txt" "$W/new.txt" && ! cmp -s "$W/old.host" "$W/want.host"; then HOST=new; fi
  fi
  compare
  if [ "$EQUAL" != no ] || [ "$HOST" != new ]; then failed=$((failed + 1)); fi
}

rows=0 failed=0
for row in $ROWS; do
  kind="${row%%|*}" rest="${row#*|}"
  name="${rest%%|*}" from="${rest#*|}"
  rm -f "$W"/*
  case "$kind" in
    copy | optional) copy_row "$name" "$from" ;;
    built) built_row "$name" "$from" ;;
    *) refuse row-kind ;;
  esac
  rows=$((rows + 1))
  echo "ROW name=$name kind=$kind old=$old new=$new equal=$EQUAL host=$HOST"
done
echo "DONE mode=$MODE rows=$rows failed=$failed"
[ "$failed" -eq 0 ]
