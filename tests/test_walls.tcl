# Usage:
#   MVIS_PDB=visualization/NAME.pdb MVIS_WALLS=visualization/TRAJ \
#   MVIS_TEST_FRAMES="0 3" MVIS_TEST_GRO="f0.gro f3.gro" \
#   [MVIS_STEP=N MVIS_TEST_NUMFRAMES=N] tclsh tests/test_walls.tcl
#
# Runs tcl/mvis.tcl + walls.tcl with the stand-ins of vmd_stub.tcl and
# prints, for each frame of MVIS_TEST_FRAMES (each with its .gro: the
# prepared trajectory at that frame, e.g. gmx trjconv -dump), what would be
# drawn: the planes / tubes / spheres of the walls (Angstrom) and their
# texts (with the number of beads beyond, from the selection mvis gives
# VMD). Then, with the walls where mvis puts them, the restraint energy
# sum k/2 (d - r)^2 over the restrained atoms (kJ/mol): it must be what
# GROMACS wrote for that time (gmx energy, term Flat-bottom posres), up to
# the rounding of the .xtc. The number of atoms with d > r must be the
# number the selection gave.
set here [file dirname [file normalize [info script]]]
source [file join $here vmd_stub.tcl]
set frames $env(MVIS_TEST_FRAMES)
set ::numframes [expr {[info exists env(MVIS_TEST_NUMFRAMES)] ? $env(MVIS_TEST_NUMFRAMES) : 11}]
set env(MVIS_WALLS_SHOW) 1

proc read_gro {path} {
    # coordinates of a .gro, Angstrom
    set handle [open $path r]
    gets $handle
    gets $handle count
    set coords {}
    for {set i 0} {$i < $count} {incr i} {
        gets $handle line
        lappend coords [list [expr {10.0 * [string trim [string range $line 20 27]]}] \
                             [expr {10.0 * [string trim [string range $line 28 35]]}] \
                             [expr {10.0 * [string trim [string range $line 36 43]]}]]
    }
    close $handle
    return $coords
}

set ::coords [read_gro [lindex $env(MVIS_TEST_GRO) 0]]   ;# drawn at start
set ::frame [lindex $frames 0]
source [file join $here .. tcl mvis.tcl]


proc energy {geometry} {
    # k/2 (d - r)^2 over the restrained atoms, d the minimum image distance
    # to the wall centre in the directions of its geometry (nm, kJ/mol).
    set total 0.0
    set beyond 0
    set number 0
    foreach wall [dict get $geometry walls] source [dict get $::mvis::walls walls] {
        incr number
        set r [dict get $wall r]
        set k [dict get $wall k]
        foreach atom [dict get $source atoms] {
            set position [lindex $::coords [expr {$atom - 1}]]
            set d2 0.0
            foreach c [dict get $wall centre] p $position size [dict get $geometry box] {
                if {$c eq "-"} { continue }
                set dx [expr {$p - $c}]
                set dx [expr {$dx - $size * round($dx / $size)}]
                set d2 [expr {$d2 + $dx * $dx}]
            }
            set d [expr {sqrt($d2) / 10.0}]
            set out [expr {$r >= 0 ? $d - $r : -$r - $d}]
            if {$out > 0} {
                set total [expr {$total + 0.5 * $k * $out * $out}]
                incr beyond
            }
        }
    }
    return [list $total $beyond]
}

puts "walls available: [expr {$::mvis::walls ne ""}], shown: $::mvis::showWalls"
set number 0
foreach frame $frames {
    set ::coords [read_gro [lindex $env(MVIS_TEST_GRO) $number]]
    set ::frame $frame
    set ::vmd_frame(0) $frame               ;# what VMD does: the trace draws
    set geometry [::mvis::walls_geometry $frame]
    puts "--- frame $frame  (t [dict get $geometry time] ps, box [dict get $geometry box])"
    set planes {}
    set triangles 0
    dict for {id command} $::drawn {
        switch [lindex $command 0] {
            triangle {
                if {[incr triangles] % 2 == 1} {
                    lappend planes [format %.2f [lindex [lindex $command 1] 2]]
                }
            }
            cylinder - sphere { puts "    [lrange $command 0 3]" }
            text { puts "    text   [lindex $command 2]" }
        }
    }
    puts "    planes at z: $planes"
    puts "    materials: [materials_report]"
    set selected 0
    foreach rep $::reps {
        set selection [lindex [lindex $rep 0] 0]
        if {[string match "occupancy*" $selection]} {
            set chosen [atomselect 0 $selection]
            incr selected [$chosen num]
            $chosen delete
        }
    }
    lassign [energy $geometry] total beyond
    puts [format "    energy %.2f kJ/mol, %d atoms beyond (selections: %d)" $total $beyond $selected]
    incr number
}
::mvis::apply_style tails
set count 0
foreach rep $::reps { if {[string match "occupancy*" [lindex [lindex $rep 0] 0]]} { incr count } }
puts "--- after a change of style: $count bead representations of [llength $::reps]"
set ::mvis::showWalls 0
::mvis::show_walls
puts "--- walls off: [dict size $::drawn] graphics left, [llength $::reps] representations"
