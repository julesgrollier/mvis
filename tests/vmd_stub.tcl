# Stand-ins for the VMD commands used by tcl/*.tcl, to run them in tclsh.
# The "molecule" is read from the .pdb in MVIS_PDB (atoms + CONECT); every
# VMD command is logged in ::log. Selections understand only what the test
# needs: all, resname "X" and index N N ...; any other text is worked out
# on the coordinates in ::coords (list of {x y z}, Angstrom; set by a
# test) with the fields x y z index beta occupancy (selection set).
# For the cylinder (test_cylinder.tcl): ::frame and ::numframes are what
# molinfo answers, graphics keeps what is drawn in ::drawn (id -> command),
# representations have names (mol repname / repindex / modselect).
# "mol new" without a file makes an empty molecule (ids 1, 2, ...); each
# item of ::drawn ends with "mol ID"; ::lastMaterial(ID) is the last
# material set on the graphics of molecule ID (VMD uses that one for all).
set ::frame 0
set ::numframes 11
set ::drawn [dict create]
set ::graphicsId -1
set ::repCounter 0
set ::log {}
set ::reps {}
set ::molecules {0}
set ::nextMol 0
proc logcmd {args} { lappend ::log $args }
proc read_pdb {path} {
    set ::atoms {}; array unset ::bonds; array unset ::serial
    set handle [open $path r]; set i 0
    while {[gets $handle line] >= 0} {
        if {[string match ATOM* $line] || [string match HETATM* $line]} {
            set name [string trim [string range $line 12 15]]
            set resname [string trim [string range $line 17 20]]
            set resid [string trim [string range $line 22 25]]
            lappend ::atoms [list $i $name $resname $resid]
            set ::serial([string trim [string range $line 6 10]]) $i
            set ::bonds($i) {}
            incr i
        } elseif {[string match CONECT* $line]} {
            # columns of 5 characters (they touch from atom 10000 on)
            set numbers {}
            for {set column 6} {$column < [string length $line]} {incr column 5} {
                set number [string trim [string range $line $column [expr {$column + 4}]]]
                if {$number ne ""} { lappend numbers $number }
            }
            set a $::serial([lindex $numbers 0])
            foreach other [lrange $numbers 1 end] {
                set b $::serial($other)
                if {$b ni $::bonds($a)} { lappend ::bonds($a) $b }
                if {$a ni $::bonds($b)} { lappend ::bonds($b) $a }
            }
        }
    }
    close $handle
    # residue number: changes when resid or resname changes
    set residue -1; set previous ""; set out {}
    foreach atom $::atoms {
        set key [lrange $atom 2 3]
        if {$key ne $previous} { incr residue; set previous $key }
        lappend out [linsert $atom end $residue]
    }
    set ::atoms $out
}
set ::selcount 0
proc selection_test {text} {
    # VMD selection text -> Tcl expression on $x $y $z $index $beta $occupancy
    regsub -all {\m(beta|occupancy|index|x|y|z)\M} $text {$\1} test
    set test [string map {" and " " && " " or " " || " "not " "!"} $test]
    if {$test eq "none"} { set test 0 }
    return $test
}
proc tcl::mathfunc::sqr {value} { expr {$value * $value} }
proc atomselect {mol text args} {
    set picked {}
    if {$text eq "all"} {
        foreach atom $::atoms { lappend picked [lindex $atom 0] }
    } elseif {[regexp {^resname "(.*)"$} $text -> resname]} {
        foreach atom $::atoms { if {[lindex $atom 2] eq $resname} { lappend picked [lindex $atom 0] } }
    } elseif {[regexp {^index (.*)$} $text -> indices]} {
        set picked $indices
    } elseif {[info exists ::coords]} {
        proc ::selection_matches {x y z index beta occupancy} "expr {[selection_test $text]}"
        set i 0
        foreach xyz $::coords {
            lassign $xyz x y z
            set beta [expr {[info exists ::field(beta,$i)] ? $::field(beta,$i) : 0}]
            set occupancy [expr {[info exists ::field(occupancy,$i)] ? $::field(occupancy,$i) : 0}]
            if {[::selection_matches $x $y $z $i $beta $occupancy]} { lappend picked $i }
            incr i
        }
    } else { error "stub: selection not understood: $text" }
    set name sel[incr ::selcount]
    set ::picked($name) $picked
    proc ::$name {sub args} "selection_command $name \$sub {*}\$args"
    return $name
}
proc selection_command {name sub args} {
    set picked $::picked($name)
    switch $sub {
        num { return [llength $picked] }
        delete { rename ::$name {}; return }
        getbonds { set out {}; foreach i $picked { lappend out $::bonds($i) }; return $out }
        setbonds { foreach i $picked partners [lindex $args 0] { set ::bonds($i) $partners }; return }
        set {
            logcmd sel set {*}[lrange $args 0 0]
            foreach i $picked { set ::field([lindex $args 0],$i) [lindex $args 1] }
            return
        }
        get {
            set column [dict get {index 0 name 1 resname 2 resid 3 residue 4} [lindex $args 0]]
            set out {}; foreach i $picked { lappend out [lindex [lindex $::atoms $i] $column] }; return $out
        }
    }
    error "stub: selection command $sub"
}
proc mol {sub args} {
    logcmd mol $sub {*}$args
    switch $sub {
        new {
            if {[llength $args] == 0} {
                lappend ::molecules [incr ::nextMol]
                return $::nextMol
            }
            read_pdb [lindex $args 0]; return 0
        }
        delete {
            set id [lindex $args 0]
            set ::molecules [lsearch -all -inline -not -exact $::molecules $id]
            dict for {item command} $::drawn {
                if {[lindex $command end] == $id} { dict unset ::drawn $item }
            }
        }
        addrep { lappend ::reps [list $::cur(selection) $::cur(representation) $::cur(color) $::cur(material) rep[incr ::repCounter]] }
        delrep { set ::reps [lreplace $::reps [lindex $args 0] [lindex $args 0]] }
        repname { return [lindex [lindex $::reps [lindex $args 1]] 4] }
        repindex {
            set number 0
            foreach rep $::reps {
                if {[lindex $rep 4] eq [lindex $args 1]} { return $number }
                incr number
            }
            return -1
        }
        modselect { lset ::reps [lindex $args 0] 0 [list [lindex $args 2]] }
        representation - color - selection - material { set ::cur($sub) $args }
    }
    return
}
proc molinfo {args} {
    if {$args eq "list"} { return $::molecules }
    lassign $args mol get what
    if {$get eq "set"} { return }
    switch $what {
        numreps { return [llength $::reps] }
        numframes { return $::numframes }
        frame { return $::frame }
    }
}
proc colorinfo {what} {
    switch $what { num { return 33 } max { return 1057 } }
    set out {}; for {set i 0} {$i < 33} {incr i} { lappend out color$i }; return $out
}
proc graphics {mol sub args} {
    if {$mol ni $::molecules} { error "graphics: no molecule $mol" }
    if {$sub eq "delete"} { dict unset ::drawn [lindex $args 0]; return }
    if {$sub eq "material"} { set ::lastMaterial($mol) [lindex $args 0] }
    if {$sub in {color material materials}} { set ::pen($sub) $args; return }
    dict set ::drawn [incr ::graphicsId] [list $sub {*}$args color $::pen(color) mol $mol]
    return $::graphicsId
}
proc materials_report {} {
    # What VMD would draw each molecule's graphics with, and what is on it.
    set out {}
    foreach id [lsort -integer [array names ::lastMaterial]] {
        if {$id ni $::molecules} { continue }
        set kinds {}
        dict for {item command} $::drawn {
            if {[lindex $command end] == $id} { dict incr kinds [lindex $command 0] }
        }
        lappend out "mol $id: $::lastMaterial($id) ($kinds)"
    }
    return [join $out "; "]
}
proc material {sub args} {
    logcmd material $sub {*}$args
    if {$sub eq "list"} { return {Opaque Transparent} }
}
foreach command {color display axes animate} { proc $command {args} "logcmd $command {*}\$args" }
