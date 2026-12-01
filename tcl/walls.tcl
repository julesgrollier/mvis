# ==============================================================================
# walls.tcl - the walls of the flat-bottomed position restraints, drawn at
#             every frame
# ==============================================================================
#
# Used with "mvis ... -walls" or the box "restraint walls" of the mvis
# window. Files, written into visualization/ by "mvis prep" (NAME = the
# trajectory without extension):
#
#   NAME_restraints.dat  the flat-bottomed restraints of the .tpr
#                        (libexec/restraints.sh), grouped into walls: atoms
#                        with the same geometry, r, k and reference
#   NAME_frames.dat      one line per frame of the prepared trajectory:
#                        time (ps), shift x y z (nm), box x y z (nm)
#
# Where a wall is
# ---------------
# GROMACS (funct 2 of [ position_restraints ]): an atom with reference
# position R feels no force while its distance d to R is below r, and
# V = k/2 (d - r)^2 beyond; d is taken in the directions of the geometry
# only (layer z: |z - Rz|; cylinder along z: distance in x and y; sphere:
# in all three) and with periodic boundaries. r < 0: the other way round,
# the atom is kept out. R follows the box as refcoord-scaling says:
#   all  R = fraction stored by grompp x box of the frame
#   com  R = posres-com (fraction) x box + the stored value
#   no   R = the stored value
# R is in the coordinates of the original trajectory: as for the cylinder,
# the wall is drawn at R + shift of the frame, brought into the box
# (nm -> Angstrom). Drawn: a layer as its two planes, a cylinder as a tube
# through the box, a sphere as a sphere (with the periodic images that
# reach into the box), see-through (material mvisWalls, opacity
# wallsOpacity; on a molecule of their own, "mvis walls": see overlay_mol
# in mvis.tcl), one colour per wall; a line of text per wall; and, as
# spheres of the colour of their wall, the restrained beads that are
# beyond it at this frame (V > 0).
#
# The restrained atoms are marked once in VMD's occupancy field (number
# of their wall), so that the selection of a frame is a short text.
# ==============================================================================

namespace eval ::mvis {
    variable walls ""           ;# dict of what was read; "" = no files
    variable showWalls 0
    variable wallsDrawn {}      ;# {molecule id} of the graphics drawn for this frame
    variable wallsReps          ;# array: wall number -> name of the representation
    variable wallsOpacity 0.25  ;# of the walls (0 to 1)
    variable wallsMax 30        ;# more walls than this: only the first ones drawn
    variable wallColors {10 4 7 11 12 9 13 14 15 5}  ;# cyan yellow green purple ...
}

proc ::mvis::walls_load {prefix step} {
    # Read PREFIX_restraints.dat and PREFIX_frames.dat; mark the restrained
    # atoms. STEP: every STEP-th frame of the trajectory was loaded.
    # Returns 1 if usable.
    variable mol
    variable walls
    variable wallsMax

    set walls ""
    set wallsFile ${prefix}_restraints.dat
    set framesFile ${prefix}_frames.dat
    foreach file [list $wallsFile $framesFile] {
        if {![file exists $file]} {
            say "walls: no $file"
            return 0
        }
    }

    set scaling ""
    set com {0 0 0}
    set pbc xyz
    set list {}
    set handle [open $wallsFile r]
    while {[gets $handle line] >= 0} {
        set line [string trim $line]
        if {$line eq "" || [string index $line 0] eq "#"} { continue }
        switch -- [lindex $line 0] {
            refcoord-scaling { set scaling [lindex $line 1] }
            posres-com       { set com [lrange $line 1 3] }
            pbc              { set pbc [lindex $line 1] }
            wall {
                lassign $line - geometry r k x y z count types
                lappend list [dict create geometry $geometry r $r k $k \
                                  ref [list $x $y $z] count $count types $types]
            }
            atoms {
                if {[llength $list] == 0} { continue }
                set wall [lindex $list end]
                dict set wall atoms [lrange $line 1 end]
                lset list end $wall
            }
        }
    }
    close $handle
    if {$scaling ni {all com no} || [llength $list] == 0} {
        say "walls: $wallsFile is not a file of mvis prep: no walls"
        return 0
    }

    set all [atomselect $mol all]
    set atomCount [$all num]
    $all set occupancy 0
    $all delete
    set number 0
    set twice 0
    foreach wall $list {
        incr number
        set indices {}
        foreach atom [dict get $wall atoms] {
            if {$atom < 1 || $atom > $atomCount} {
                say "walls: $wallsFile names atoms that are not in the\
                     structure (prepared from another run?): no walls"
                return 0
            }
            set index [expr {$atom - 1}]
            if {[info exists wallOf($index)]} { incr twice }
            set wallOf($index) $number
            lappend indices $index
        }
        if {[llength $indices] != [dict get $wall count]} {
            say "walls: $wallsFile is incomplete: run mvis prep again"
            return 0
        }
        set marked [atomselect $mol "index $indices"]
        $marked set occupancy $number
        $marked delete
    }
    if {$twice > 0} {
        say "walls: $twice atoms have more than one restraint: their beads are\
             shown beyond the last one only"
    }

    set walls [dict create scaling $scaling com $com pbc $pbc walls $list \
                   frames [frame_rows $framesFile $step]]
    set summary {}
    foreach wall [lrange $list 0 [expr {$wallsMax - 1}]] {
        lappend summary "[wall_name $wall] ([dict get $wall count] atoms)"
    }
    say "walls: [llength $list] (refcoord-scaling $scaling): [join $summary {; }]"
    if {[llength $list] > $wallsMax} {
        say "walls: only the first $wallsMax are drawn"
    }
    return 1
}

proc ::mvis::wall_name {wall} {
    # Short description: geometry, r, k, the first molecule type.
    set types [split [dict get $wall types] ,]
    set name [lindex $types 0]
    if {[llength $types] > 1} { append name " +[expr {[llength $types] - 1}]" }
    set r [dict get $wall r]
    set what [dict get {1 sphere 2 "cylinder z" 3 "layer x" 4 "layer y" 5 "layer z"
                        6 "cylinder x" 7 "cylinder y" 8 "cylinder z"} [dict get $wall geometry]]
    set side [expr {$r < 0 ? ", kept outside" : ""}]
    return "$what r [expr {abs($r)}] nm k [dict get $wall k]$side, $name"
}

proc ::mvis::wall_place {wall shift box} {
    # Reference of WALL in the prepared trajectory, in Angstrom, brought
    # into the box; "-" in the directions the geometry does not use.
    # SHIFT and BOX of the frame, nm.
    variable walls
    set scaling [dict get $walls scaling]
    set centre {}
    foreach value [dict get $wall ref] size $box move $shift com [dict get $walls com] {
        if {$value eq "-"} {
            lappend centre -
            continue
        }
        switch $scaling {
            all     { set nm [expr {$value * $size}] }
            com     { set nm [expr {$com * $size + $value}] }
            default { set nm $value }
        }
        set length [expr {10.0 * $size}]
        set place [expr {10.0 * ($nm + $move)}]
        lappend centre [expr {$place - $length * floor($place / $length)}]
    }
    return $centre
}

proc ::mvis::walls_geometry {frame} {
    # The walls at FRAME (number of the loaded frame). Returns a dict: note
    # (why there are none, else ""), box (Angstrom), periodic (0/1 for x y
    # z), and walls: for each wall the dict of the file plus centre (from
    # wall_place) and radius (|r|, Angstrom).
    variable walls
    variable wallsMax
    set frames [dict get $walls frames]
    if {$frame < 0 || $frame >= [llength $frames]} {
        return [dict create note "no time known for this frame"]
    }
    lassign [lindex $frames $frame] time shiftX shiftY shiftZ boxA boxB boxC
    set shift [list $shiftX $shiftY $shiftZ]
    set box [list $boxA $boxB $boxC]
    set periodic {}
    foreach axis {x y z} {
        lappend periodic [expr {[string first $axis [dict get $walls pbc]] >= 0}]
    }
    set placed {}
    foreach wall [lrange [dict get $walls walls] 0 [expr {$wallsMax - 1}]] {
        dict set wall centre [wall_place $wall $shift $box]
        dict set wall radius [expr {10.0 * abs([dict get $wall r])}]
        lappend placed $wall
    }
    return [dict create note "" time $time walls $placed periodic $periodic \
                box [list [expr {10.0 * $boxA}] [expr {10.0 * $boxB}] [expr {10.0 * $boxC}]]]
}

proc ::mvis::wall_images {wall geometry} {
    # Centres of WALL and its periodic images (in the directions the
    # geometry uses; "-" elsewhere), as a list of {x y z}.
    set images [list {}]
    foreach c [dict get $wall centre] size [dict get $geometry box] \
            periodic [dict get $geometry periodic] {
        set offsets [expr {$c ne "-" && $periodic ? {0 -1 1} : {0}}]
        set next {}
        foreach image $images {
            foreach i $offsets {
                lappend next [linsert $image end \
                    [expr {$c eq "-" ? "-" : $c + $i * $size}]]
            }
        }
        set images $next
    }
    return $images
}

proc ::mvis::wall_selection {wall number geometry} {
    # Selection text: the atoms of wall NUMBER that are beyond it (V > 0).
    set r2 [format %.3f [expr {[dict get $wall radius] ** 2}]]
    set terms {}
    foreach image [wall_images $wall $geometry] {
        set squares {}
        foreach c $image axis {x y z} {
            if {$c eq "-"} { continue }
            # sqr(z-12.300) or sqr(z+4.100): no "z--4.1"
            lappend squares "sqr($axis[format %+.3f [expr {-$c}]])"
        }
        lappend terms "[join $squares +] < $r2"
    }
    set inside "([join $terms { or }])"
    set mine "occupancy > [expr {$number - 0.5}] and occupancy < [expr {$number + 0.5}]"
    if {[dict get $wall r] < 0} { return "$mine and $inside" }
    return "$mine and not $inside"
}

proc ::mvis::walls_graphics {args} {
    # graphics command on the molecule of the see-through shapes ("mvis
    # walls", see overlay_mol in mvis.tcl); the ids of what is drawn are kept.
    variable wallsDrawn
    set id [overlay_mol walls]
    set item [graphics $id {*}$args]
    if {$item ne ""} { lappend wallsDrawn [list $id $item] }
}

proc ::mvis::walls_text {at text size} {
    # A line of text, on the main molecule (opaque), in the text colour.
    variable mol
    variable style
    variable wallsDrawn
    set colour [expr {$style eq "figure" ? "black" : "white"}]
    foreach command [list {materials on} {material Opaque} [list color $colour] \
                         [list text $at $text size $size]] {
        set item [graphics $mol {*}$command]
        if {$item ne ""} { lappend wallsDrawn [list $mol $item] }
    }
}

proc ::mvis::walls_clear {} {
    variable wallsDrawn
    foreach pair $wallsDrawn { catch {graphics {*}[linsert $pair 1 delete]} }
    set wallsDrawn {}
}

proc ::mvis::wall_draw {wall geometry} {
    # The see-through shape of WALL at this frame (colour already set).
    # Returns where its text goes.
    set box [dict get $geometry box]
    set centre [dict get $wall centre]
    set radius [dict get $wall radius]
    set used {}
    foreach c $centre axis {0 1 2} { if {$c ne "-"} { lappend used $axis } }

    if {[llength $used] == 1} {
        # layer: its two planes, across the box
        set axis [lindex $used 0]
        set size [lindex $box $axis]
        set c [lindex $centre $axis]
        lassign [lsearch -all -inline -not {0 1 2} $axis] u v
        set labelAt [lreplace {0 0 0} $axis $axis $c]
        lset labelAt $u [expr {[lindex $box $u] + 10.0}]
        if {2.0 * $radius >= $size} { return $labelAt }   ;# no wall in the box
        foreach plane [list [expr {$c - $radius}] [expr {$c + $radius}]] {
            set plane [expr {$plane - $size * floor($plane / $size)}]
            set corners {}
            foreach {a b} [list 0 0 [lindex $box $u] 0 [lindex $box $u] [lindex $box $v] 0 [lindex $box $v]] {
                set point [lreplace {0 0 0} $axis $axis $plane]
                lset point $u $a
                lset point $v $b
                lappend corners $point
            }
            lassign $corners p0 p1 p2 p3
            walls_graphics triangle $p0 $p1 $p2
            walls_graphics triangle $p0 $p2 $p3
            foreach a [list $p0 $p1 $p2 $p3] b [list $p1 $p2 $p3 $p0] {
                walls_graphics line $a $b width 2
            }
        }
        return $labelAt
    }

    set labelAt ""
    foreach image [wall_images $wall $geometry] {
        set inBox 1
        foreach c $image size $box {
            if {$c ne "-" && ($c + $radius <= 0 || $c - $radius >= $size)} { set inBox 0 }
        }
        if {!$inBox} { continue }
        if {[llength $used] == 2} {
            # cylinder: a tube through the box along the unused direction
            set axis [lsearch -exact $image -]
            set start [lreplace $image $axis $axis 0.0]
            set end [lreplace $image $axis $axis [lindex $box $axis]]
            walls_graphics cylinder $start $end radius $radius resolution 48 filled no
            if {$labelAt eq ""} {
                set labelAt [lreplace $image $axis $axis [expr {[lindex $box $axis] + 10.0}]]
            }
        } else {
            walls_graphics sphere $image radius $radius resolution 32
            if {$labelAt eq ""} {
                set labelAt [lreplace $image 2 2 [expr {[lindex $image 2] + $radius + 10.0}]]
            }
        }
    }
    if {$labelAt eq ""} {
        foreach c $centre { lappend labelAt [expr {$c eq "-" ? 0 : $c}] }
    }
    return $labelAt
}

proc ::mvis::walls_draw {} {
    variable mol
    variable wallColors

    walls_clear
    set frame [molinfo $mol get frame]
    set geometry [walls_geometry $frame]
    if {[dict get $geometry note] ne ""} {
        walls_text {0 0 -20} "walls: [dict get $geometry note]" 1.2
        walls_beads_reps {}
        return
    }
    walls_graphics materials on
    walls_graphics material mvisWalls
    set number 0
    set selections {}
    foreach wall [dict get $geometry walls] {
        incr number
        set colour [lindex $wallColors [expr {($number - 1) % [llength $wallColors]}]]
        walls_graphics color $colour
        set labelAt [wall_draw $wall $geometry]

        set selection [wall_selection $wall $number $geometry]
        lappend selections $selection
        set beyond [atomselect $mol $selection frame $frame]
        set count [$beyond num]
        $beyond delete
        walls_text $labelAt "$number: [wall_name $wall]:\
            $count of [dict get $wall count] beyond" 1.0
    }
    walls_beads_reps $selections
}

proc ::mvis::walls_beads_reps {selections} {
    # One representation per wall: its beads beyond it, in its colour (made
    # again if a change of style removed it). No selection: all hidden.
    variable mol
    variable wallsReps
    variable wallColors
    set number 0
    foreach selection $selections {
        incr number
        set rep -1
        if {[info exists wallsReps($number)]} { set rep [mol repindex $mol $wallsReps($number)] }
        if {$rep < 0} {
            set colour [lindex $wallColors [expr {($number - 1) % [llength $wallColors]}]]
            set rep [rep $selection [vdw 1.0] [list ColorID $colour] Opaque]
            set wallsReps($number) [mol repname $mol $rep]
        } else {
            mol modselect $rep $mol $selection
        }
    }
    foreach number [array names wallsReps] {
        if {$number <= [llength $selections]} { continue }
        set rep [mol repindex $mol $wallsReps($number)]
        if {$rep >= 0} { mol modselect $rep $mol none }
    }
}

proc ::mvis::walls_on_frame {args} {
    variable showWalls
    if {$showWalls} { walls_draw }
}

proc ::mvis::show_walls {} {
    # Draw or remove the walls, following ::mvis::showWalls (option -walls,
    # box of the window). Also called after a change of style.
    variable mol
    variable walls
    variable showWalls
    variable wallsReps

    if {$walls eq ""} {
        set showWalls 0
        return
    }
    set callback [list ::mvis::walls_on_frame]
    catch {trace remove variable ::vmd_frame($mol) write $callback}
    if {$showWalls} {
        see_through mvisWalls $::mvis::wallsOpacity
        trace add variable ::vmd_frame($mol) write $callback
        walls_draw
    } else {
        walls_clear
        overlay_remove walls
        foreach number [array names wallsReps] {
            set rep [mol repindex $mol $wallsReps($number)]
            if {$rep >= 0} { mol delrep $rep $mol }
        }
        array unset wallsReps
    }
}
