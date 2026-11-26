#!/usr/bin/env bash
# Demonstrates the cell border protocol (draft version 1):
# https://github.com/joshka/ghostty/blob/joshka/cell-borders/specs/cell-border-protocol.md
#
# Needs a terminal of at least 78x24.  Pass --no-wait to return immediately
# instead of waiting for a key.

# Segment masks
TOP=3 RIGHT=12 BOTTOM=48 LEFT=192 OUTLINE=255 HORIZONTAL=768 VERTICAL=3072

# cb FIELDS...: send one command, fields joined with ';'
cb() {
    local IFS=';'
    printf '\033P1+bcell-border;%s\033\\' "$*"
}

at() { printf '\033[%d;%dH' "$1" "$2"; }

# Ask the terminal what it supports: the query is followed by DA1, which
# every terminal answers, so no timeout is needed to detect "unsupported".
query() {
    local reply='' piece saved
    [ -t 0 ] || return 1
    saved=$(stty -g)
    stty raw -echo min 0 time 10
    printf '\033P1+bcell-border;q\033\\\033[c'
    # The DA1 reply ends with a 'c'; so do some pieces of the border reply
    while IFS= read -r -d c piece; do
        reply+="${piece}c"
        case $piece in *$'\033[?'*) break ;; esac
    done
    stty "$saved"
    case $reply in
    *'cell-border;ok;'*$'\033\\'*)
        reply=${reply#*cell-border;ok;}
        FEATURES=${reply%%$'\033'*}
        return 0
        ;;
    esac
    return 1
}

# panel ROW COL HEIGHT WIDTH STROKE [EXTENSION...]: outline a rectangle of
# existing cells.  `set` gives every cell in a rectangle the stroke, so an
# outline is four strips, one cell thick.
panel() {
    local row=$1 col=$2 h=$3 w=$4 stroke=$5
    shift 5
    at "$row" "$col"
    cb set $TOP "$stroke" 1 "$w" "$@"
    cb set $LEFT "$stroke" "$h" 1 "$@"
    at "$((row + h - 1))" "$col"
    cb set $BOTTOM "$stroke" 1 "$w" "$@"
    at "$row" "$((col + w - 1))"
    cb set $RIGHT "$stroke" "$h" 1 "$@"
}

label() { at "$1" "$2"; printf '%s' "$3"; }

if ! query; then
    echo "This terminal does not support the cell border protocol."
    exit 1
fi

printf '\033[2J\033[H'
printf '\033[1mCell borders\033[m  version %s  features: %s\n' "${FEATURES%%;*}" "${FEATURES#*;}"

# STROKE is WIDTH;COLOR;PLACEMENT;LAYER.  Width is in 1/256 of the cell
# width; placement 0 is inside the cell and 1 is centred on its edge.
panel 3 2 5 22 '16;fg;0;0'
label 5 4 'inside, 16, fg'

panel 3 27 5 22 '48;p4;1;0'
label 5 29 'centred, 48, p4'

panel 3 52 5 24 '64;ff8800;1;0' style=double
label 5 54 'double, 64, ff8800'

panel 9 2 3 22 '32;p2;0;0' style=dashed
label 10 4 'dashed'

panel 9 27 3 22 '48;p5;0;0' style=dotted
label 10 29 'dotted'

# A table: adjacent cells share their centred edges, so each line is
# drawn once.  The stroke with the higher priority wins a shared edge,
# whatever order the cells were written in.
label 9 52 ' Mon  Tue  Wed  Thu '
label 10 52 '  12   15   19   11 '
for i in 0 1 2 3; do
    panel 9 $((52 + i * 5)) 1 5 '24;p8;1;0'
    panel 10 $((52 + i * 5)) 1 5 '24;p8;1;0'
done
panel 9 62 2 5 '24;p3;1;0' priority=1
label 11 52 'shared edges, priority'

# A text field: an underline that does not take up a row
at 14 2
printf 'Name: '
cb pen $BOTTOM '24;p6;0;0'
printf 'Ada Lovelace        '
printf '\033[m  '
# A button: one outline around several cells
printf '\033[42;30m  OK  \033[m'
panel 14 30 1 6 '32;p7;0;0'

# Centre arms: lines through the middle of cells.  The pen is a set of
# segments: `pen` adds to it and `pen-clear` removes from it.
at 13 52
cb pen $HORIZONTAL '32;p1;1;0'
printf '   '
cb pen $VERTICAL '32;p1;1;0'
printf ' '
cb pen-clear $VERTICAL
printf '   '
printf '\033[m'
at 12 55
cb set $VERTICAL '32;p1;1;0' 1 1
at 14 55
cb set 1024 '32;p1;1;0' 1 1
label 14 60 'centre arms'

# Above text (layer 1): a line through text
at 16 2
cb pen $HORIZONTAL '24;p1;1;1'
printf 'struck through'
printf '\033[m  layer 1 draws above the text'

# Wide characters: no line inside the glyph
at 18 2
cb pen $OUTLINE '24;p5;1;0'
printf '日本語'
printf '\033[m  wide characters'

# Half edges: the outline of each quadrant of a cell
at 18 40
cb pen 1345 '32;p3;1;0'
printf ' '
printf '\033[m '
cb pen 1542 '32;p3;1;0'
printf ' '
printf '\033[m '
cb pen 2600 '32;p3;1;0'
printf ' '
printf '\033[m '
cb pen 2448 '32;p3;1;0'
printf ' '
printf '\033[m  half edges (quadrants)'

# Nested panels with different placement
panel 20 2 3 40 '32;p4;1;0'
panel 20 4 3 36 '16;p6;0;0' style=dashed
label 21 6 'borders use no rows or columns'

at 23 1
if [ "$1" != --no-wait ]; then
    printf 'Press any key to clear the borders. '
    read -rsn1
    printf '\033[H'
    cb clear 4095 65535 65535
    printf '\033[2J\033[H'
fi
