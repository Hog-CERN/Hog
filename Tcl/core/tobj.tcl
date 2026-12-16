## @file tobj.tcl
#  @brief Typed object storage: tobj, tlist and tdict
#  @details Wraps values in a dict holding their type and value, so data can be exported as JSON
#  with the right types. tobj handles single values, tlist typed lists and tdict typed dicts.
# tclint-disable redefined-builtin

namespace eval tobj {
  variable _types_ {String Number Bool Null Dict List}

  ## @brief Check whether a value is a typed object
  #  @param[in] value any Tcl value
  #  @return 1 if value is a dict holding the __t__ (type) and __v__ (value) keys, 0 otherwise
  proc isobj {value} {
    return [expr {
      ![catch {dict size $value}] &&
      [dict exists $value __t__] &&
      [dict exists $value __v__]
    }]
  }

  ## @brief Create a typed object
  #  @param[in] type  one of String, Number, Bool, Null, Dict, List
  #  @param[in] value the raw value; for Dict a Tcl dict of typed objects, for List a Tcl list of typed objects
  #  @return the typed object
  #  @throws INVALID_TOBJ_TYPE if type is not one of the supported types
  proc create {type value} {
    variable _types_
    if {$type ni $_types_} {
      error "tobj: unknown type '$type'" "" {INVALID_TOBJ_TYPE}
    }
    return [dict create __t__ $type __v__ $value]
  }

  ## @brief Get the type of a typed object
  #  @param[in] obj the typed object
  #  @return the type name (String, Number, Bool, Null, Dict or List)
  #  @throws INVALID_TOBJ if obj is not a typed object
  proc type {obj} {
    if {![isobj $obj]} { error "tobj: not a tobj" "" {INVALID_TOBJ} }
    return [dict get $obj __t__]
  }

  ## @brief Check the type of a typed object
  #  @param[in] obj  the typed object
  #  @param[in] type the type name to compare with
  #  @return 1 if obj has the given type, 0 otherwise
  #  @throws INVALID_TOBJ if obj is not a typed object
  proc typeIs {obj type} {
    if {![isobj $obj]} { error "tobj: not a tobj" "" {INVALID_TOBJ} }
    return [expr {[dict get $obj __t__] eq $type}]
  }

  ## @brief Get the raw value of a typed object, one level deep
  #  @details Children of a Dict or List stay typed objects; use tobj native for a fully plain value.
  #  @param[in] obj the typed object
  #  @return the stored value
  #  @throws INVALID_TOBJ if obj is not a typed object
  proc value {obj} {
    if {![isobj $obj]} { error "tobj: not a tobj" "" {INVALID_TOBJ} }
    return [dict get $obj __v__]
  }

  ## @brief Serialise a typed object to JSON
  #  @param[in] node the typed object
  #  @param[in] arg  pass -pretty for indented, multi-line output; anything else gives one line
  #  @return the JSON text
  #  @throws INVALID_TOBJ if node is not a typed object
  proc tojson {node {arg {}}} {
    if {![isobj $node]} { error "tobj: not a tobj" "" {INVALID_TOBJ} }
    return [_tojson $node [expr {$arg eq "-pretty" ? 0 : -1}]]
  }

  ## @brief Recursive worker for tobj tojson (internal)
  #  @param[in] node   the typed object to serialise
  #  @param[in] indent the current indentation level, or -1 for single-line output
  #  @return the JSON text of node
  proc _tojson {node indent} {
    set type   [dict get $node __t__]
    set value  [dict get $node __v__]
    set pretty [expr {$indent >= 0}]
    set pad    [expr {$pretty ? [string repeat "  " $indent]            : ""}]
    set pad1   [expr {$pretty ? [string repeat "  " [expr {$indent+1}]] : ""}]
    set sep    [expr {$pretty ? ",\n" : ", "}]
    set next   [expr {$pretty ? $indent+1 : -1}]
    switch $type {
      Dict {
        if {$pretty && [dict size $value] == 0} { return "{}" }
        set pairs {}
        dict for {k child} $value {
          lappend pairs "${pad1}\"[_escape $k]\": [_tojson $child $next]"
        }
        if {$pretty} { return "{\n[join $pairs $sep]\n${pad}}" }
        return "{[join $pairs {, }]}"
      }
      List {
        if {$pretty && [llength $value] == 0} { return "\[\]" }
        set items {}
        foreach item $value { lappend items "${pad1}[_tojson $item $next]" }
        if {$pretty} { return "\[\n[join $items $sep]\n${pad}\]" }
        return "\[[join $items {, }]\]"
      }
      Number  { return $value }
      Bool    { return [expr {$value ? "true" : "false"}] }
      Null    { return "null" }
      default { return "\"[_escape $value]\"" }
    }
  }

  ## @brief Escape a string for use inside a JSON string literal (internal)
  #  @param[in] str the raw string
  #  @return str with backslashes, quotes, newlines, carriage returns and tabs escaped
  proc _escape {str} {
    return [string map {
      "\\" "\\\\"  "\"" "\\\""
      "\n" "\\n"   "\r" "\\r"  "\t" "\\t"
    } $str]
  }

  ## @brief Create a String typed object
  #  @param[in] value the string
  #  @return the typed object
  proc String {value}  { create String $value }

  ## @brief Create a Number typed object
  #  @param[in] value the number; it is not validated
  #  @return the typed object
  proc Number {value}  { create Number $value }

  ## @brief Create a Bool typed object
  #  @param[in] value any Tcl boolean (1, 0, true, false, yes, no...)
  #  @return the typed object
  proc Bool   {value}  { create Bool   $value }

  ## @brief Create a Null typed object
  #  @return the typed object
  proc Null   {}       { create Null   {}     }

  ## @brief Convert a typed object to a plain Tcl value, recursively
  #  @details String and Number give the string, Bool gives 1 or 0, Null gives an empty string,
  #  List gives a Tcl list and Dict gives a Tcl dict. A value that is not a typed object is
  #  returned unchanged, so calling this on a value that is already plain is harmless.
  #  @param[in] obj the typed object, or a plain value
  #  @return the plain Tcl value
  proc native {obj} {
    if {![isobj $obj]} { return $obj }
    switch [type $obj] {
      List    {
        set _r {}
        foreach item [value $obj] { lappend _r [native $item] }
        return $_r
      }
      Dict    {
        set result {}
        dict for {k v} [value $obj] { dict set result $k [native $v] }
        return $result
      }
      Bool    { return [expr {[value $obj] ? 1 : 0}] }
      Null    { return {} }
      default { return [value $obj] }
    }
  }

  namespace export create type typeIs value isobj tojson native String Number Bool Null
  namespace ensemble create
}

## @brief Shorthand for tobj create String
#  @param[in] v the string
#  @return the typed object
proc tstr  {v} { tobj create String $v }

## @brief Shorthand for tobj create Number
#  @param[in] v the number
#  @return the typed object
proc tnum  {v} { tobj create Number $v }

## @brief Shorthand for tobj create Bool
#  @param[in] v any Tcl boolean
#  @return the typed object
proc tbool {v} { tobj create Bool   $v }

## @brief Shorthand for tobj create Null
#  @return the typed object
proc tnull {}  { tobj create Null   {} }

## @brief Shorthand for tobj value
#  @param[in] obj the typed object
#  @return the stored value, one level deep
proc tval    {obj} { tobj value  $obj }

## @brief Shorthand for tobj native
#  @param[in] obj the typed object, or a plain value
#  @return the plain Tcl value
proc tnative {obj} { tobj native $obj }

## @brief Create a typed object, inferring the type from the value
#  @details Empty or "null" gives Null, "true"/"false" gives Bool, anything that parses as a
#  number gives Number, everything else gives String. Note that "9" becomes a Number:
#  use tstr (or tlist createstr) for text that must stay a string.
#  @param[in] value the plain value
#  @return the typed object
proc tinf {value} {
  if {$value eq {} || $value eq {null}}      { return [tobj Null]          }
  if {$value eq {true} || $value eq {false}} { return [tobj Bool   $value] }
  if {[string is double -strict $value]}     { return [tobj Number $value] }
  return [tobj String $value]
}

## @brief Infer a typed object for each argument (see tinf)
#  @param[in] args the plain values
#  @return a Tcl list of typed objects (not a List typed object)
proc tlinf {args} {
  set result {}
  ::foreach arg $args {
    lappend result [tinf $arg]
  }
  return $result
}

namespace eval tlist {

  ## @brief Create a List typed object
  #  @param[in] args the elements; typed objects are kept, plain values are typed with tinf
  #  @return the List typed object
  proc create {args} {
    ::set nodes {}
    ::foreach node $args { ::lappend nodes [expr {[tobj isobj $node] ? $node : [tinf $node]}] }
    return [tobj create List $nodes]
  }

  ## @brief Create a List typed object whose elements are all Strings
  #  @details Unlike tlist create, no type is inferred, so "9" stays the string "9".
  #  Use this for raw text that must survive a JSON round-trip unchanged.
  #  @param[in] args the elements, as plain strings
  #  @return the List typed object
  proc createstr {args} {
    ::set nodes {}
    ::foreach node $args { ::lappend nodes [tobj create String $node] }
    return [tobj create List $nodes]
  }

  ## @brief Append elements to a List typed object stored in a variable
  #  @param[in,out] listVar the name of the variable holding the List, in the caller's scope
  #  @param[in]     args    the elements; typed objects are kept, plain values are typed with tinf
  #  @return the updated List
  #  @throws INVALID_TOBJ, INVALID_TOBJ_LIST if the variable does not hold a List; INVALID_ARGS if no element is given
  proc append {listVar args} {
    upvar 1 $listVar lst
    if {![tobj isobj $lst]}         { error "tlist append: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $lst] ne "List"} { error "tlist append: not a List node" "" {INVALID_TOBJ_LIST} }
    if {[llength $args] == 0}       { error "tlist append: no nodes given"  "" {INVALID_ARGS}      }
    set current [tobj value $lst]
    ::foreach node $args { ::lappend current [expr {[tobj isobj $node] ? $node : [tinf $node]}] }
    set lst [tobj create List $current]
  }

  ## @brief Get an element of a List typed object
  #  @param[in] lst   the List typed object
  #  @param[in] index the index, as accepted by lindex (e.g. 0, end)
  #  @return the element as a typed object, or an empty string if out of range
  #  @throws INVALID_TOBJ, INVALID_TOBJ_LIST if lst is not a List
  proc get {lst index} {
    if {![tobj isobj $lst]}         { error "tlist get: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $lst] ne "List"} { error "tlist get: not a List node" "" {INVALID_TOBJ_LIST} }
    return [lindex [tobj value $lst] $index]
  }

  ## @brief Get an element of a List typed object as a plain value
  #  @param[in] lst   the List typed object
  #  @param[in] index the index, as accepted by lindex
  #  @return the element converted with tobj native
  #  @throws INVALID_TOBJ, INVALID_TOBJ_LIST if lst is not a List
  proc getval {lst index} {
    if {![tobj isobj $lst]}         { error "tlist getval: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $lst] ne "List"} { error "tlist getval: not a List node" "" {INVALID_TOBJ_LIST} }
    return [tobj native [lindex [tobj value $lst] $index]]
  }

  ## @brief Get the number of elements of a List typed object
  #  @param[in] lst the List typed object
  #  @return the number of elements
  #  @throws INVALID_TOBJ, INVALID_TOBJ_LIST if lst is not a List
  proc length {lst} {
    if {![tobj isobj $lst]}         { error "tlist length: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $lst] ne "List"} { error "tlist length: not a List node" "" {INVALID_TOBJ_LIST} }
    return [llength [tobj value $lst]]
  }

  ## @brief Remove an element from a List typed object
  #  @details Unlike tlist append, this takes the List by value and does not change any variable.
  #  @param[in] lst   the List typed object
  #  @param[in] index the index of the element to remove, as accepted by lreplace
  #  @return the new List without the element
  #  @throws INVALID_TOBJ, INVALID_TOBJ_LIST if lst is not a List
  proc remove {lst index} {
    if {![tobj isobj $lst]}         { error "tlist remove: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $lst] ne "List"} { error "tlist remove: not a List node" "" {INVALID_TOBJ_LIST} }
    set current [tobj value $lst]
    set lst [tobj create List [lreplace $current $index $index]]
  }

  ## @brief Remove and return the last element of a List typed object stored in a variable
  #  @param[in,out] listVar the name of the variable holding the List, in the caller's scope
  #  @return the removed element as a typed object, or an empty string if the List was empty
  #  @throws INVALID_TOBJ, INVALID_TOBJ_LIST if the variable does not hold a List
  proc pop {listVar} {
    upvar 1 $listVar lst
    if {![tobj isobj $lst]}         { error "tlist pop: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $lst] ne "List"} { error "tlist pop: not a List node" "" {INVALID_TOBJ_LIST} }
    set current [tobj value $lst]
    set popped [lindex $current end]
    set lst [tobj create List [lreplace $current end end]]
    return $popped
  }


  ## @brief Loop over the elements of a List typed object
  #  @details The body runs in the caller's scope; break, continue, return and errors behave as in ::foreach.
  #  @param[in] itemVar the loop variable, set to each element as a typed object
  #  @param[in] lst     the List typed object
  #  @param[in] body    the script to run for each element
  #  @throws INVALID_TOBJ, INVALID_TOBJ_LIST if lst is not a List
  proc foreach {itemVar lst body} {
    if {![tobj isobj $lst]}         { error "tlist foreach: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $lst] ne "List"} { error "tlist foreach: not a List node" "" {INVALID_TOBJ_LIST} }
    ::foreach item [tobj value $lst] {
      uplevel 1 [list set $itemVar $item]
      ::set _tlf_code [catch {uplevel 1 $body} _tlf_res _tlf_opts]
      switch -- $_tlf_code {
        0 {}
        3 { break }
        4 { continue }
        default {
          dict set _tlf_opts -level 2
          return -options $_tlf_opts $_tlf_res
        }
      }
    }
  }

  ## @brief Loop over the elements of a List typed object as plain values
  #  @details Like tlist foreach, but each element is converted with tobj native first.
  #  @param[in] itemVar the loop variable, set to each element as a plain value
  #  @param[in] lst     the List typed object
  #  @param[in] body    the script to run for each element
  #  @throws INVALID_TOBJ, INVALID_TOBJ_LIST if lst is not a List
  proc foreachval {itemVar lst body} {
    if {![tobj isobj $lst]}         { error "tlist foreachval: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $lst] ne "List"} { error "tlist foreachval: not a List node" "" {INVALID_TOBJ_LIST} }
    ::foreach item [tobj value $lst] {
      uplevel 1 [list set $itemVar [tobj native $item]]
      ::set _tlv_code [catch {uplevel 1 $body} _tlv_res _tlv_opts]
      switch -- $_tlv_code {
        0 {}
        3 { break }
        4 { continue }
        default {
          dict set _tlv_opts -level 2
          return -options $_tlv_opts $_tlv_res
        }
      }
    }
  }

  ## @brief Check whether a List typed object contains a scalar value
  #  @details Only scalar elements (String, Number, Bool, Null) are compared; Dict and List elements are skipped.
  #  @param[in] lst   the List typed object
  #  @param[in] value the plain value to look for, compared as a string
  #  @return 1 if found, 0 otherwise
  #  @throws INVALID_TOBJ, INVALID_TOBJ_LIST if lst is not a List
  proc elemExists {lst value} {
    if {![tobj isobj $lst]}         { error "tlist elemExists: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $lst] ne "List"} { error "tlist elemExists: not a List node" "" {INVALID_TOBJ_LIST} }
    ::foreach item [tobj value $lst] {
      set t [tobj type $item]
      if {$t ne "Dict" && $t ne "List" && [tobj value $item] eq $value} { return 1 }
    }
    return 0
  }

  ## @brief Find the position of a scalar value in a List typed object
  #  @details Only scalar elements are compared; Dict and List elements are skipped.
  #  @param[in] lst   the List typed object
  #  @param[in] value the value to look for, plain or typed, compared as a string
  #  @return the index of the first match, or -1 if not found
  #  @throws INVALID_TOBJ, INVALID_TOBJ_LIST if lst is not a List
  proc index {lst value} {
    if {![tobj isobj $lst]}         { error "tlist index: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $lst] ne "List"} { error "tlist index: not a List node" "" {INVALID_TOBJ_LIST} }
    set needle [expr {[tobj isobj $value] ? [tobj value $value] : $value}]
    set i 0
    ::foreach item [tobj value $lst] {
      set t [tobj type $item]
      if {$t ne "Dict" && $t ne "List" && [tobj value $item] eq $needle} { return $i }
      incr i
    }
    return -1
  }

  namespace export create createstr append get getval length remove pop foreach foreachval elemExists index
  namespace ensemble create
}

namespace eval tdict {

  ## @brief Create a Dict typed object
  #  @param[in] args key value pairs; typed values are kept, plain values are typed with tinf
  #  @return the Dict typed object
  #  @throws INVALID_ARGS if an odd number of arguments is given
  proc create {args} {
    if {[llength $args] % 2 != 0} {
      error "tdict create: args must be key-tobj pairs" "" {INVALID_ARGS}
    }
    ::set d [tobj create Dict {}]
    ::foreach {key obj} $args {
      _setPath d [list $key] [expr {[tobj isobj $obj] ? $obj : [tinf $obj]}]
    }
    return $d
  }

  ## @brief Set a value in a Dict typed object stored in a variable
  #  @details Missing intermediate keys are created as empty Dicts; an intermediate value that
  #  is not a Dict is replaced by one.
  #  @param[in,out] dictVar the name of the variable holding the Dict, in the caller's scope
  #  @param[in]     args    one or more keys (a path into nested Dicts) followed by the value;
  #                         a typed value is kept, a plain value is typed with tinf
  #  @return the updated Dict
  #  @throws INVALID_ARGS if fewer than a key and a value are given; INVALID_TOBJ, INVALID_TOBJ_DICT if the variable does not hold a Dict
  proc set {dictVar args} {
    if {[llength $args] < 2} {
      error "tdict set: usage: tdict set dictVar key ?key ...? tobjValue" "" {INVALID_ARGS}
    }
    upvar 1 $dictVar d
    if {![tobj isobj $d]}         { error "tdict set: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $d] ne "Dict"} { error "tdict set: not a Dict node" "" {INVALID_TOBJ_DICT} }
    ::set keyPath [lrange $args 0 end-1]
    ::set obj [lindex $args end]
    _setPath d $keyPath [expr {[tobj isobj $obj] ? $obj : [tinf $obj]}]
  }

  ## @brief Recursive worker for tdict set (internal)
  #  @param[in,out] dictVar the name of the variable holding the Dict, in the caller's scope
  #  @param[in]     keyPath the list of keys leading to the value
  #  @param[in]     obj     the typed object to store
  #  @return the updated Dict
  proc _setPath {dictVar keyPath obj} {
    upvar 1 $dictVar d
    ::set key     [lindex $keyPath 0]
    ::set rest    [lrange $keyPath 1 end]
    ::set current [tobj value $d]
    if {[llength $rest] == 0} {
      dict set current $key $obj
    } else {
      if {[dict exists $current $key]} {
        ::set nested [dict get $current $key]
        if {![tobj isobj $nested] || [tobj type $nested] ne "Dict"} {
          ::set nested [tobj create Dict {}]
        }
      } else {
        ::set nested [tobj create Dict {}]
      }
      _setPath nested $rest $obj
      dict set current $key $nested
    }
    ::set d [tobj create Dict $current]
  }

  ## @brief Get a value from a Dict typed object
  #  @param[in] d    the Dict typed object
  #  @param[in] args one or more keys, a path into nested Dicts
  #  @return the value as a typed object
  #  @throws INVALID_ARGS if no key is given; INVALID_TOBJ_KEY if a key is missing; INVALID_TOBJ_DICT if d or an intermediate value is not a Dict
  proc get {d args} {
    if {[llength $args] < 1} {
      error "tdict get: usage: tdict get dict key ?key ...?" "" {INVALID_ARGS}
    }
    if {![tobj isobj $d]}         { error "tdict get: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $d] ne "Dict"} { error "tdict get: not a Dict node" "" {INVALID_TOBJ_DICT} }
    return [_getPath $d $args]
  }

  ## @brief Get a value from a Dict typed object as a plain value
  #  @param[in] d    the Dict typed object
  #  @param[in] args one or more keys, a path into nested Dicts
  #  @return the value converted with tobj native
  #  @throws the same errors as tdict get
  proc getval {d args} {
    return [tobj native [get $d {*}$args]]
  }

  ## @brief Get a value from a Dict typed object as a plain value, with a default
  #  @param[in] d    the Dict typed object
  #  @param[in] args one or more keys (a path into nested Dicts) followed by the default value
  #  @return the value converted with tobj native, or the default if the path does not exist
  #  @throws INVALID_ARGS if fewer than a key and a default are given
  proc getor {d args} {
    if {[llength $args] < 2} {
      error "tdict getor: usage: tdict getor dict key ?key ...? default" "" {INVALID_ARGS}
    }
    ::set keyPath [lrange $args 0 end-1]
    if {![exists $d {*}$keyPath]} { return [lindex $args end] }
    return [getval $d {*}$keyPath]
  }

  ## @brief Get a value from a Dict typed object, with a default
  #  @param[in] d    the Dict typed object
  #  @param[in] args one or more keys (a path into nested Dicts) followed by the default
  #  @return the value as a typed object, or the default (returned as given) if the path does not exist
  #  @throws INVALID_ARGS if fewer than a key and a default are given
  proc getobjor {d args} {
    if {[llength $args] < 2} {
      error "tdict getobjor: usage: tdict getobjor dict key ?key ...? defaultObj" "" {INVALID_ARGS}
    }
    ::set keyPath [lrange $args 0 end-1]
    if {![exists $d {*}$keyPath]} { return [lindex $args end] }
    return [get $d {*}$keyPath]
  }

  ## @brief Recursive worker for tdict get (internal)
  #  @param[in] d       the Dict typed object
  #  @param[in] keyPath the list of keys leading to the value
  #  @return the value as a typed object
  #  @throws INVALID_TOBJ_KEY if a key is missing; INVALID_TOBJ_DICT if an intermediate value is not a Dict
  proc _getPath {d keyPath} {
    ::set key     [lindex $keyPath 0]
    ::set rest    [lrange $keyPath 1 end]
    ::set current [tobj value $d]
    if {![dict exists $current $key]} {
      error "tdict get: key '$key' not found" "" {INVALID_TOBJ_KEY}
    }
    ::set node [dict get $current $key]
    if {[llength $rest] == 0} { return $node }
    if {![tobj isobj $node] || [tobj type $node] ne "Dict"} {
      error "tdict get: '$key' is not a Dict node" "" {INVALID_TOBJ_DICT}
    }
    return [_getPath $node $rest]
  }

  ## @brief Check whether a key path exists in a Dict typed object
  #  @param[in] d    the Dict typed object
  #  @param[in] args one or more keys, a path into nested Dicts
  #  @return 1 if the path exists, 0 otherwise (also 0 if d is not a Dict or no key is given)
  proc exists {d args} {
    if {[llength $args] < 1} { return 0 }
    if {![tobj isobj $d] || [tobj type $d] ne "Dict"} { return 0 }
    return [expr {![catch {_getPath $d $args}]}]
  }

  ## @brief Get the keys of a Dict typed object
  #  @param[in] d    the Dict typed object
  #  @param[in] args optional glob pattern the keys must match
  #  @return the list of keys
  #  @throws INVALID_TOBJ, INVALID_TOBJ_DICT if d is not a Dict
  proc keys {d args} {
    if {![tobj isobj $d]}         { error "tdict keys: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $d] ne "Dict"} { error "tdict keys: not a Dict node" "" {INVALID_TOBJ_DICT} }
    if {[llength $args] > 0} {
      return [dict keys [tobj value $d] [lindex $args 0]]
    }
    return [dict keys [tobj value $d]]
  }

  ## @brief Get the number of keys of a Dict typed object
  #  @param[in] d the Dict typed object
  #  @return the number of keys
  #  @throws INVALID_TOBJ, INVALID_TOBJ_DICT if d is not a Dict
  proc size {d} {
    if {![tobj isobj $d]}         { error "tdict size: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $d] ne "Dict"} { error "tdict size: not a Dict node" "" {INVALID_TOBJ_DICT} }
    return [dict size [tobj value $d]]
  }

  ## @brief Loop over the entries of a Dict typed object
  #  @details The body runs in the caller's scope; break, continue, return and errors behave as in dict for.
  #  @param[in] kvPair a list of two variable names, set to each key and to its value as a typed object
  #  @param[in] d      the Dict typed object
  #  @param[in] body   the script to run for each entry
  #  @throws INVALID_TOBJ, INVALID_TOBJ_DICT if d is not a Dict
  proc for {kvPair d body} {
    if {![tobj isobj $d]}         { error "tdict for: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $d] ne "Dict"} { error "tdict for: not a Dict node" "" {INVALID_TOBJ_DICT} }
    lassign $kvPair keyVar valVar
    dict for {_k _v} [tobj value $d] {
      uplevel 1 [list set $keyVar $_k]
      uplevel 1 [list set $valVar $_v]
      ::set _tdf_code [catch {uplevel 1 $body} _tdf_res _tdf_opts]
      switch -- $_tdf_code {
        0 {}
        3 { break }
        4 { continue }
        default {
          # -level must be baked into the caught options dict, not passed as a
          # separate flag — -options carries its own -level (captured by catch)
          # that silently wins over a same-command -level override. Level 2
          # unwinds exactly the proc that contains this tdict-for call, no more.
          dict set _tdf_opts -level 2
          return -options $_tdf_opts $_tdf_res
        }
      }
    }
  }

  ## @brief Select the entries of a Dict typed object matching a glob pattern
  #  @param[in] d       the Dict typed object
  #  @param[in] mode    key to match the keys, value to match the scalar values
  #  @param[in] pattern the glob pattern, as for string match
  #  @return a new Dict typed object with the matching entries
  #  @throws INVALID_TOBJ, INVALID_TOBJ_DICT if d is not a Dict; INVALID_ARGS if mode is unknown
  proc filter {d mode pattern} {
    if {![tobj isobj $d]}         { error "tdict filter: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $d] ne "Dict"} { error "tdict filter: not a Dict node" "" {INVALID_TOBJ_DICT} }
    ::set result {}
    dict for {k v} [tobj value $d] {
      switch -- $mode {
        key   {
          if {[string match $pattern $k]} { dict set result $k $v }
        }
        value {
          ::set vraw [expr {[tobj isobj $v] && [tobj type $v] ni {Dict List}
                          ? [tobj value $v] : $v}]
          if {[string match $pattern $vraw]} { dict set result $k $v }
        }
        default { error "tdict filter: unknown mode '$mode'" "" {INVALID_ARGS} }
      }
    }
    return [tobj create Dict $result]
  }

  ## @brief Append an element to a List stored in a Dict typed object held in a variable
  #  @details If the key path does not exist, a new List is created there.
  #  @param[in,out] dictVar the name of the variable holding the Dict, in the caller's scope
  #  @param[in]     args    one or more keys (a path into nested Dicts) followed by the element;
  #                         a typed element is kept, a plain one is typed with tinf
  #  @return the updated Dict
  #  @throws INVALID_ARGS if fewer than a key and an element are given; INVALID_TOBJ_LIST if the existing value is not a List
  proc lappend {dictVar args} {
    if {[llength $args] < 2} {
      error "tdict lappend: usage: tdict lappend dictVar key ?key ...? tobjNode" "" {INVALID_ARGS}
    }
    upvar 1 $dictVar d
    if {![tobj isobj $d]}         { error "tdict lappend: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $d] ne "Dict"} { error "tdict lappend: not a Dict node" "" {INVALID_TOBJ_DICT} }

    ::set keyPath [lrange $args 0 end-1]
    ::set obj     [lindex $args end]
    ::set obj     [expr {[tobj isobj $obj] ? $obj : [tinf $obj]}]
    if {[exists $d {*}$keyPath]} {
      ::set node [_getPath $d $keyPath]
      if {![tobj isobj $node] || [tobj type $node] ne "List"} {
        error "tdict lappend: existing value is not a List node" "" {INVALID_TOBJ_LIST}
      }
      ::set lst [tobj value $node]
    } else {
      ::set lst {}
    }
    ::lappend lst $obj
    _setPath d $keyPath [tobj create List $lst]
  }

  ## @brief Remove a key from a Dict typed object
  #  @details Unlike tdict set, this takes the Dict by value and does not change any variable:
  #  use it as set d [tdict remove $d key].
  #  @param[in] d    the Dict typed object
  #  @param[in] args one or more keys, a path into nested Dicts
  #  @return the new Dict without the key
  #  @throws INVALID_ARGS if no key is given; INVALID_TOBJ_KEY if a key is missing; INVALID_TOBJ_DICT if d or an intermediate value is not a Dict
  proc remove {d args} {
    if {[llength $args] < 1} {
      error "tdict remove: usage: tdict remove dictr key ?key ...?" "" {INVALID_ARGS}
    }
    if {![tobj isobj $d]}         { error "tdict remove: not a tobj"      "" {INVALID_TOBJ}      }
    if {[tobj type $d] ne "Dict"} { error "tdict remove: not a Dict node" "" {INVALID_TOBJ_DICT} }
    _removePath d $args
  }

  ## @brief Recursive worker for tdict remove (internal)
  #  @param[in,out] dictVar the name of the variable holding the Dict, in the caller's scope
  #  @param[in]     keyPath the list of keys leading to the key to remove
  #  @return the updated Dict
  #  @throws INVALID_TOBJ_KEY if a key is missing; INVALID_TOBJ_DICT if an intermediate value is not a Dict
  proc _removePath {dictVar keyPath} {
    upvar 1 $dictVar d
    ::set key     [lindex $keyPath 0]
    ::set rest    [lrange $keyPath 1 end]
    ::set current [tobj value $d]
    if {![dict exists $current $key]} {
      error "tdict remove: key '$key' not found" "" {INVALID_TOBJ_KEY}
    }
    if {[llength $rest] == 0} {
      dict unset current $key
    } else {
      ::set nested [dict get $current $key]
      if {![tobj isobj $nested] || [tobj type $nested] ne "Dict"} {
        error "tdict remove: '$key' is not a Dict node" "" {INVALID_TOBJ_DICT}
      }
      _removePath nested $rest
      dict set current $key $nested
    }
    ::set d [tobj create Dict $current]
  }

  namespace export create set lappend get getval getor getobjor exists keys size for filter remove
  namespace ensemble create
}
