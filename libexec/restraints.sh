#!/usr/bin/env bash
# ==============================================================================
# restraints.sh - the flat-bottomed position restraints of a run input file,
#                 grouped into walls, for "mvis ... -walls"
# ==============================================================================
#
# Part of mvis (called by "mvis prep"). Needs bash, awk and GROMACS.
#
#   restraints.sh -s TPR -o OUT
#
# Reads "gmx dump -s TPR": for every restrained atom the geometry, r and k of
# its restraint ([ position_restraints ] with funct 2) and its reference
# position (the -r file of grompp, as grompp stored it). Atoms with the same
# geometry, r, k and reference (in the directions the geometry uses) share
# one wall: one line "wall" in OUT, followed by a line "atoms" with their
# numbers (from 1). OUT is written only if there is at least one restraint;
# exit status 0 either way (the message on stderr tells).
#
# Reference positions, as grompp stores them (refcoord-scaling of the run):
#   all  fraction of the box: the reference follows the box of each frame
#   com  posres-com (fraction of the box) x box + the value (nm)
#   no   the value (nm)
# Geometries of GROMACS: 1 sphere, 2 cylinder along z (old), 3/4/5 layer
# normal to x/y/z, 6/7/8 cylinder along x/y/z; r < 0 restrains the atom
# outside instead of inside.
# ==============================================================================

set -o nounset -o pipefail

PROGRAM="$(basename "$0")"

die()
{
    echo "ERROR: $*" >&2
    exit 1
}

tpr=""
output=""
while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || die "$PROGRAM: $1 needs a value."
    case "$1" in
        -s) tpr="$2" ;;
        -o) output="$2" ;;
        *)  die "$PROGRAM: unknown option: $1" ;;
    esac
    shift 2
done
[ -n "$tpr" ] && [ -n "$output" ] || die "$PROGRAM: -s and -o are required."
[ -f "$tpr" ] || die "File not found: $tpr"

if ! command -v gmx > /dev/null; then
    [ -n "${MVIS_GMX_SETUP:-}" ] \
        || die "No gmx on the PATH: load GROMACS first, or give the commands" \
               "that load it in MVIS_GMX_SETUP."
    set +u
    eval "$MVIS_GMX_SETUP" > /dev/null 2>&1     # (module messages not shown)
    set -u
    command -v gmx > /dev/null \
        || die "Still no gmx after running MVIS_GMX_SETUP: $MVIS_GMX_SETUP"
fi

workDir=$(mktemp -d "$(dirname "$output")/.restraints.XXXXXX") \
    || die "Cannot write into $(dirname "$output")"
trap 'rm -rf "$workDir"' EXIT

gmx dump -s "$tpr" > "$workDir/dump.txt" 2> "$workDir/gmx.out" || {
    cat "$workDir/gmx.out" >&2
    die "gmx dump failed on $tpr (output above)."
}

awk -v tprName="$(basename "$tpr")" '
    function fail(text) {
        print "ERROR: " text > "/dev/stderr"
        failed = 1
        exit 1
    }
    function vector(line,    parts) {    # "name[ i]={ x, y, z}" -> v[1..3]
        sub(/^[^{]*\{/, "", line)
        sub(/\}.*$/, "", line)
        gsub(/,/, " ", line)
        split(line, parts, " ")
        v[1] = parts[1] + 0; v[2] = parts[2] + 0; v[3] = parts[3] + 0
    }
    function value(line, key,    rest) { # number after "key=" in line
        if (!match(line, key "= *[-0-9.eE+]+")) return ""
        rest = substr(line, RSTART, RLENGTH)
        sub(/^[^=]*= */, "", rest)
        return rest + 0
    }
    BEGIN { moltype = -1; block = -1; scaling = ""; pbc = "xyz" }

    # inputrec
    $1 ~ /^refcoord[-_]scaling$/ { scaling = tolower($3); next }
    $1 == "pbc" && $2 == "=" { pbc = $3; next }
    /^ *posres[-_]com\[[0-2]\]=/ {
        match($0, /\[[0-2]\]/)
        com[substr($0, RSTART + 1, 1) + 1] = value($0, "\\]")
        next
    }

    # molecule blocks: type, number of molecules, reference positions
    /^ *molblock \([0-9]+\):/ { block++; blocks = block + 1; next }
    block >= 0 && /^ *moltype += / { blockType[block] = $3 + 0; next }
    block >= 0 && /^ *#molecules += / { blockCount[block] = $3 + 0; next }
    block >= 0 && /^ *posres_xA\[ *[0-9]+\]=/ {
        match($0, /\[ *[0-9]+\]/)
        i = substr($0, RSTART + 1, RLENGTH - 2) + 0
        vector($0)
        refX[block, i] = v[1]; refY[block, i] = v[2]; refZ[block, i] = v[3]
        next
    }

    # parameters of the flat-bottomed restraints
    /^ *functype\[[0-9]+\]=FBPOSRES,/ {
        match($0, /\[[0-9]+\]/)
        t = substr($0, RSTART + 1, RLENGTH - 2) + 0
        geometry[t] = value($0, "geometry")
        radius[t] = value($0, "r")
        force[t] = value($0, "k")
        next
    }

    # molecule types: name, number of atoms, restrained atoms
    /^ *moltype \([0-9]+\):/ {
        match($0, /\([0-9]+\)/)
        moltype = substr($0, RSTART + 1, RLENGTH - 2) + 0
        next
    }
    moltype >= 0 && /^ *name="/ {
        name = $0
        sub(/^ *name="/, "", name); sub(/".*$/, "", name)
        typeName[moltype] = name
        next
    }
    moltype >= 0 && /^ *atom \([0-9]+\):/ && !(moltype in typeAtoms) {
        match($0, /\([0-9]+\)/)
        typeAtoms[moltype] = substr($0, RSTART + 1, RLENGTH - 2) + 0
        next
    }
    moltype >= 0 && /type=[0-9]+ \(FBPOSRES\)/ {
        match($0, /type=[0-9]+/)
        k = ++restrained[moltype]
        restrainedType[moltype, k] = substr($0, RSTART + 5, RLENGTH - 5) + 0
        restrainedAtom[moltype, k] = $NF + 0
        next
    }

    END {
        if (failed) exit 1
        if (scaling == "") fail("no refcoord-scaling in the dump of " tprName)
        # directions used by each geometry (x y z)
        split("111 110 100 010 001 011 101 110", used, " ")
        offset = 0
        walls = 0
        atoms = 0
        for (b = 0; b < blocks; b++) {
            t = blockType[b]
            n = typeAtoms[t]
            for (m = 0; m < blockCount[b]; m++) {
                for (k = 1; k <= restrained[t]; k++) {
                    a = restrainedAtom[t, k]
                    p = restrainedType[t, k]
                    i = m * n + a
                    if (!((b, i) in refX))
                        fail("no reference position of atom " offset + i + 1 " in " tprName)
                    g = geometry[p]
                    if (g < 1 || g > 8) fail("unknown geometry " g " of a flat-bottomed restraint")
                    mask = used[g]
                    x = substr(mask, 1, 1) == "1" ? sprintf("%.6g", refX[b, i]) : "-"
                    y = substr(mask, 2, 1) == "1" ? sprintf("%.6g", refY[b, i]) : "-"
                    z = substr(mask, 3, 1) == "1" ? sprintf("%.6g", refZ[b, i]) : "-"
                    key = sprintf("%d %.6g %.6g %s %s %s", g, radius[p], force[p], x, y, z)
                    if (!(key in wallOf)) {
                        wallOf[key] = ++walls
                        wallKey[walls] = key
                    }
                    w = wallOf[key]
                    wallAtoms[w] = wallAtoms[w] " " offset + i + 1
                    wallSize[w]++
                    if (index("," wallTypes[w] ",", "," typeName[t] ",") == 0)
                        wallTypes[w] = wallTypes[w] (wallTypes[w] == "" ? "" : ",") typeName[t]
                    atoms++
                }
            }
            offset += blockCount[b] * n
        }
        if (walls == 0) exit 0
        printf "refcoord-scaling %s\n", scaling
        printf "posres-com %.6g %.6g %.6g\n", com[1], com[2], com[3]
        printf "pbc %s\n", pbc
        for (w = 1; w <= walls; w++) {
            printf "wall %s %d %s\n", wallKey[w], wallSize[w], wallTypes[w]
            printf "atoms%s\n", wallAtoms[w]
        }
        printf "%d atoms with a flat-bottomed restraint, %d walls\n", atoms, walls > "/dev/stderr"
    }
' "$workDir/dump.txt" > "$workDir/walls.dat" \
    || die "The restraints of $tpr could not be read."

if [ ! -s "$workDir/walls.dat" ]; then
    echo "no flat-bottomed position restraint in $(basename "$tpr")" >&2
    exit 0
fi

{
    cat <<EOF
# Written by mvis prep: the flat-bottomed position restraints of
# $(basename "$tpr"), grouped into walls (same geometry, r, k, reference).
# refcoord-scaling all: reference = fraction of the box; com: posres-com
# (fraction of the box) x box + value in nm; no: value in nm.
# wall GEOMETRY R(nm) K(kJ/mol/nm2) REFX REFY REFZ ATOMS MOLECULE_TYPES
#   geometry 1 sphere, 2 cylinder z, 3/4/5 layer x/y/z, 6/7/8 cylinder
#   x/y/z; "-": direction not used; R < 0: restrained outside.
# atoms: the atom numbers (from 1) of the wall above.
EOF
    cat "$workDir/walls.dat"
} > "$workDir/out.dat"
mv "$workDir/out.dat" "$output" || die "Cannot write $output"
