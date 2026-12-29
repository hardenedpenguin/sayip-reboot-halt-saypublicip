#!/bin/sh
# Remove leftover functions-sayip inheritance from rpt.conf.
# New installs load DTMF commands from custom/rpt/sayip.conf via [functions](+)
# and never modify rpt.conf. This helper exists so upgrades can drop the old
# per-node functions-sayip wiring.
set -e

rpt="${RPT_CONF:-/etc/asterisk/rpt.conf}"
mode="all"
node=""

case "${1-}" in
    --unwire-all|"")
        mode="all"
        ;;
    --unwire)
        mode="node"
        node="$2"
        ;;
    *)
        # Old wiring usage: configure-rpt-sayip.sh NODE
        # Wiring is obsolete; unwire that node if a number was given.
        if echo "$1" | grep -qE '^[0-9]{1,10}$'; then
            mode="node"
            node="$1"
        else
            echo "Usage: configure-rpt-sayip.sh [--unwire-all | --unwire <node_number>]" >&2
            exit 1
        fi
        ;;
esac

if [ "$mode" = "node" ] && ! echo "$node" | grep -qE '^[0-9]{1,10}$'; then
    echo "Invalid node number: $node" >&2
    exit 1
fi

if [ ! -f "$rpt" ]; then
    echo "Note: $rpt not found; skipping SayIP unwire."
    exit 0
fi

rpt_mode="$(stat -c '%a' "$rpt" 2>/dev/null || echo 644)"
rpt_uid="$(stat -c '%u' "$rpt" 2>/dev/null || echo 0)"
rpt_gid="$(stat -c '%g' "$rpt" 2>/dev/null || echo 0)"

stage="$(mktemp "${rpt}.sayip.XXXXXX")"
trap 'rm -f "$stage"' EXIT

awk -v mode="$mode" -v node="$node" '
function strip_comment(s,    p) {
    p = index(s, ";")
    if (p > 0) return substr(s, 1, p - 1)
    return s
}

function get_comment(s,    p) {
    p = index(s, ";")
    if (p > 0) return substr(s, p)
    return ""
}

function get_parents(s,    op, cp) {
    op = index(s, "(")
    cp = index(s, ")")
    if (op < 1 || cp <= op) return ""
    return substr(s, op + 1, cp - op - 1)
}

function get_header(s,    op) {
    op = index(s, "(")
    if (op < 1) {
        gsub(/[[:space:]]+$/, "", s)
        return s
    }
    s = substr(s, 1, op - 1)
    gsub(/[[:space:]]+$/, "", s)
    return s
}

function remove_exact_parent(list, token,    n, i, parts, out, p, c) {
    n = split(list, parts, ",")
    out = ""
    c = 0
    for (i = 1; i <= n; i++) {
        p = parts[i]
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", p)
        if (p == "" || p == token) continue
        if (c++) out = out ","
        out = out p
    }
    return out
}

function has_exact_parent(list, token,    n, i, parts, p) {
    n = split(list, parts, ",")
    for (i = 1; i <= n; i++) {
        p = parts[i]
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", p)
        if (p == token) return 1
    }
    return 0
}

function stanza_matches(line) {
    if (mode == "all") return (line ~ /^\[functions/)
    return (line ~ ("^\\[functions-" node "\\]"))
}

{
    line = $0
    body = strip_comment(line)
    if (stanza_matches(body) && index(body, "(") > 0 && has_exact_parent(get_parents(body), "functions-sayip")) {
        comment = get_comment(line)
        parents = remove_exact_parent(get_parents(body), "functions-sayip")
        header = get_header(body)
        # Keep functions-main if unwire would leave a per-node table with no parents.
        if (parents == "" && header ~ /^\[functions-[0-9]+\]$/) {
            parents = "functions-main"
        }
        if (parents == "") {
            line = header
        } else {
            line = header "(" parents ")"
        }
        if (comment != "") {
            line = line " " comment
            sub(/[[:space:]]+;/, " ;", line)
        }
    }
    print line
}
' "$rpt" > "$stage"

chmod "$rpt_mode" "$stage"
chown "$rpt_uid:$rpt_gid" "$stage"
mv "$stage" "$rpt"
trap - EXIT

if [ "$mode" = "node" ]; then
    echo "Removed functions-sayip inheritance from functions-${node} in $rpt (if present)."
else
    echo "Removed functions-sayip inheritance from $rpt (if present)."
fi
echo "SayIP DTMF commands load from custom/rpt/sayip.conf; rpt.conf wiring is no longer required."
exit 0
