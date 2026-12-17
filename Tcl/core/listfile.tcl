
namespace eval ListFile {

  # HogFileObj
  #
  # Shape (tdict):
  #   path           tstr   — absolute path to the file
  #   filename       tstr   — file name only
  #   ext            tstr   — file extension
  #   symlink_target tstr   — resolved real path when file is a symlink; "" otherwise
  #   libraries  tlist  — library names this file belongs to
  #   filesets   tlist  — fileset names this file belongs to
  #   props      tdict  — key, value property pairs
  #   user       tdict  — open namespace for caller-defined metadata
  #
  namespace eval HogFileObj {

    proc New {path args} {
      set ext [file extension $path]
      set is_link [expr {[file exists $path] && [file type $path] eq "link"}]
      set hog_file [tdict create \
        path           [tstr $path] \
        filename       [tstr [file tail $path]] \
        ext            [tstr $ext] \
        symlink_target [tstr [expr {$is_link ? [Utils::GetLinkedFile $path] : ""}]] \
        libraries [tlist create] \
        filesets  [tlist create] \
        props     [tdict create] \
        user      [tdict create] \
      ]
      if {[dict exists $args -library]} {
        tdict set hog_file libraries [tlist create [tstr [dict get $args -library]]]
      }
      if {[dict exists $args -fileset]} {
        tdict set hog_file filesets [tlist create [tstr [dict get $args -fileset]]]
      }
      if {[dict exists $args -props]} {
        tdict set hog_file props [dict get $args -props]
      }
      if {[dict exists $args -user]} {
        tdict set hog_file user [dict get $args -user]
      }
      return $hog_file
    }

    # Merge src into dst: append missing libraries/filesets, add missing props.
    proc Merge {dstVar src} {
      upvar 1 $dstVar dst
      tlist foreach lib [tdict get $src libraries] {
        if {![tlist elemExists [tdict get $dst libraries] [tobj value $lib]]} {
          tdict lappend dst libraries $lib
        }
      }
      tlist foreach fs [tdict get $src filesets] {
        if {![tlist elemExists [tdict get $dst filesets] [tobj value $fs]]} {
          tdict lappend dst filesets $fs
        }
      }
      set dst_props [tdict get $dst props]
      tdict for {k v} [tdict get $src props] {
        if {![tdict exists $dst_props $k]} { tdict set dst_props $k $v }
      }
      tdict set dst props $dst_props
    }

  }

  # The IDE of the running interpreter, for callers that don't pass -tool
  proc _RunningTool {} {
    if {[info commands get_libero_version] ne ""} { return libero }
    if {![catch {package require ::quartus::flow}]} { return quartus }
    return ""
  }

  ## @brief Returns a dictionary for the allowed properties for each file type
  proc ALLOWED_PROPS {} {
    return [dict create ".vhd" [list "93" "nosynth" "noimpl" "nosim" "1987" "1993" "2008" "2019"] \
      ".vhdl" [list "93" "nosynth" "noimpl" "nosim" "1987" "1993" "2008" "2019"] \
      ".bd" [list "nosim"] \
      ".v" [list "SystemVerilog" "verilog_header" "nosynth" "noimpl" "nosim" "1995" "2001"] \
      ".sv" [list "verilog" "verilog_header" "nosynth" "noimpl" "nosim" "2005" "2009"] \
      ".svp" [list "verilog" "verilog_header" "nosynth" "noimpl" "nosim" "2005" "2009"] \
      ".do" [list "nosim"] \
      ".udo" [list "nosim"] \
      ".xci" [list "nosynth" "noimpl" "nosim" "locked"] \
      ".xdc" [list "nosynth" "noimpl" "scoped_to_ref" "scoped_to_cells"] \
      ".tcl" [list "nosynth" "noimpl" "nosim" "scoped_to_ref" "scoped_to_cells" "source" "qsys" "noadd" \
        "--block-symbol-file" "--clear-output-directory" "--example-design" \
        "--export-qsys-script" "--family" "--greybox" "--ipxact" \
        "--jvm-max-heap-size" "--parallel" "--part" "--search-path" \
        "--simulation" "--synthesis" "--testbench" "--testbench-simulation" \
        "--upgrade-ip-cores" "--upgrade-variation-file"] \
      ".qsys" [list "nogenerate" "noadd" "--block-symbol-file" "--clear-output-directory" "--example-design" \
        "--export-qsys-script" "--family" "--greybox" "--ipxact" "--jvm-max-heap-size" "--parallel" \
        "--part" "--search-path" "--simulation" "--synthesis" "--testbench" "--testbench-simulation" \
        "--upgrade-ip-cores" "--upgrade-variation-file"] \
      ".sdc" [list "notiming" "nosynth" "noplace"] \
      ".elf" [list "scoped_to_ref" "scoped_to_cells" "nosim" "noimpl"] \
      ".pdc" [list "nosynth" "noplace"] \
      ".lpf" [list "enable"]]
  }

  ## @brief Extract the [files] section from a sim list file
  #
  #  @param[in] the content of the simulation list file to extract the [files] section from
  #  @returns a list of files in the [files] section, or all lines if no [files] section is found
  proc ExtractFilesSection {file_data} {
    set in_files_section 0
    set result {}

    foreach line $file_data {
      if {[regexp {^ *\[ *files *\]} $line]} {
        set in_files_section 1
        continue
      }
      if {$in_files_section} {
        if {[regexp {^ *\[.*\]} $line]} {
          break
        }
        lappend result $line
      }
    }

    # If [files] was not found, return all file_data
    if {!$in_files_section} {
      return $file_data
    } else {
      return $result
    }
  }

  # @brief Expand a Vitis HLS configuration file (hls_config.cfg) into the list of
  #        repository files it references, so Hog can hash them for dirty/SHA
  #        detection without forcing the user to duplicate the list in a .src
  #
  # @param[in] cfg_file  Absolute or relative path to the hls_config.cfg file.
  # @return    A de-duplicated list of normalized absolute file paths.
  #
  proc ExpandHlsConfigFiles {cfg_file} {
    set out [list]
    if {![file exists $cfg_file] || ![file isfile $cfg_file]} {
      return $out
    }
    set cfg_dir [file normalize [file dirname $cfg_file]]

    if {[catch {set fp [open $cfg_file r]} err]} {
      Msg Warning "ExpandHlsConfigFiles: cannot open $cfg_file: $err"
      return $out
    }
    set lines [split [read $fp] "\n"]
    close $fp

    foreach line $lines {
      if {[regexp {^[\t\s]*$} $line]} {continue}
      if {[regexp {^[\t\s]*\#} $line]} {continue}
      if {[regexp {^\s*\[.*\]\s*$} $line]} {continue}
      if {![regexp {^\s*[^=\s]+\s*=\s*(.+?)\s*$} $line -> value]} {continue}

      foreach tok [regexp -all -inline {\S+} $value] {
        if {[file pathtype $tok] eq "absolute"} {
          set candidate [file normalize $tok]
        } else {
          set candidate [file normalize [file join $cfg_dir $tok]]
        }
        if {[file isfile $candidate]} {
          lappend out $candidate
        } elseif {[file isdirectory $candidate]} {
          set stack [list $candidate]
          while {[llength $stack] > 0} {
            set d [lindex $stack 0]
            set stack [lrange $stack 1 end]
            foreach f [glob -nocomplain -directory $d -types f *] {
              lappend out [file normalize $f]
            }
            foreach sub [glob -nocomplain -directory $d -types d *] {
              lappend stack $sub
            }
          }
        }
      }
    }
    return [lsort -unique $out]
  }

  # @brief Discover HLS components declared in a project's hog.conf and return
  #        the absolute path of each component's hls_config.cfg
  #
  # @param[in] conf_file  Absolute path of the project's hog.conf
  # @param[in] repo_path  Repository root (paths in HLS_CONFIG are relative to it)
  # @return    A dict { component_name -> absolute_cfg_path }. Empty if no HLS
  proc GetHlsConfigsFromProjConf {conf_file repo_path} {
    set out [dict create]
    if {![file exists $conf_file]} {return $out}
    if {[catch {set properties [Conf::Read $conf_file]} err]} {
      Msg Debug "GetHlsConfigsFromProjConf: cannot parse $conf_file: $err"
      return $out
    }
    set hls_components [dict filter $properties key {hls:*}]
    dict for {hls_key hls_props} $hls_components {
      if {![regexp {^hls:(.+)$} $hls_key -> component_name]} {continue}
      set component_name [string trim $component_name]
      set cfg_rel ""
      if {[dict exists $hls_props hls_config]} {
        set cfg_rel [dict get $hls_props hls_config]
      } elseif {[dict exists $hls_props HLS_CONFIG]} {
        set cfg_rel [dict get $hls_props HLS_CONFIG]
      }
      if {$cfg_rel eq ""} {continue}
      set cfg_abs [file normalize "$repo_path/$cfg_rel"]
      if {![file exists $cfg_abs]} {
        Msg CriticalWarning "HLS component '$component_name': HLS_CONFIG=$cfg_rel does not exist on disk."
        continue
      }
      dict set out $component_name $cfg_abs
    }
    return $out
  }

  ## @brief Gets the simulation sets from the project
  #
  # @param[in] project_name: the name of the project
  # @param[in] repo_path:    the path to the repository
  # @param[in] simsets:      a list of simulation sets to retrieve (default: all)
  # @param[in] ghdl:         if 1, only GHDL simulation sets are returned (default: 0),
  #                          otherwise only non-GHDL simulation sets are returned
  # @param[in] no_conf:      if 1, the simulation sets are returned without reading the sim.conf file (default: 0)
  # @return a      dictionary with the simulation sets, where the keys are the simulation set names
  #                      and the values are dictionaries with the properties of each simulation set
  proc GetSimSets {project_name repo_path {simsets ""} {ghdl 0} {no_conf 0}} {
    set simsets_dict [dict create]
    set list_dir "$repo_path/Top/$project_name/list"
    set list_files []
    if {$simsets != ""} {
      foreach s $simsets {
        set list_file "$list_dir/$s.sim"
        if {[file exists $list_file]} {
          lappend list_files $list_file
        } elseif {$s != "sim_1"} {
          Msg CriticalWarning "Simulation set list file $list_file not found."
          return ""
        }
      }
    } else {
      set list_files [glob -nocomplain -directory $list_dir "*.sim"]
    }

    # Get simulation properties from conf file
    set proj_dir [file normalize $repo_path/Top/$project_name]
    set sim_file [file normalize $proj_dir/sim.conf]

    foreach list_file $list_files {
      set file_name [file tail $list_file]
      set simset_name [file rootname $file_name]
      set fp [open $list_file r]
      set file_data [read $fp]
      close $fp
      set data [split $file_data "\n"]

      set firstline [lindex $data 0]
      # Find simulator
      if {[regexp {^ *\# *Simulator} $firstline]} {
        set simulator_prop [regexp -all -inline {\S+} $firstline]
        set simulator [string tolower [lindex $simulator_prop end]]
      } else {
        Msg Warning "Simulator not set in $simset_name.sim. \
        The first line of $simset_name.sim should be #Simulator <SIMULATOR_NAME>,\
        where <SIMULATOR_NAME> can be xsim, questa, modelsim, ghdl, riviera, activehdl,\
        ies, or vcs, e.g. #Simulator questa.\
        Setting simulator by default to xsim."
        set simulator "xsim"
      }
      if {$simulator eq "skip_simulation"} {
        Msg Info "Skipping simulation for $simset_name"
        continue
      }
      if {($ghdl == 1 && $simulator != "ghdl") || ($ghdl == 0 && $simulator == "ghdl")} {
        continue
      }

      set SIM_PROPERTIES ""
      if {[file exists $sim_file] && $no_conf == 0} {
        set SIM_PROPERTIES [Conf::Read $sim_file]
      }

      set global_sim_props [dict create]
      dict set global_sim_props "properties" [Utils::DictGet $SIM_PROPERTIES "sim"]
      dict set global_sim_props "generics" [Utils::DictGet $SIM_PROPERTIES "generics"]
      dict set global_sim_props "hog" [Utils::DictGet $SIM_PROPERTIES "hog"]


      set sim_dict [dict create]
      dict set sim_dict "simulator" $simulator
      if {[dict exists $SIM_PROPERTIES $simset_name]} {
        dict set sim_dict "properties" [Utils::DictGet $SIM_PROPERTIES $simset_name]
        dict set sim_dict "generics" [Utils::DictGet $SIM_PROPERTIES "$simset_name:generics"]
        dict set sim_dict "hog" [Utils::DictGet $SIM_PROPERTIES "$simset_name:hog"]
      } elseif {$no_conf == 0} {
        # Retrieve properties from .sim file
        set conf_dict [Conf::Read $list_file]
        set sim_dict [Utils::MergeDict $sim_dict $conf_dict 0]
      }
      set sim_dict [Utils::MergeDict $sim_dict $global_sim_props 0]
      dict set simsets_dict $simset_name $sim_dict
    }
    return $simsets_dict
  }

  # @brief Read a list file and return a list of three dictionaries
  #
  # Additional information is provided with text separated from the file name with one or more spaces
  #
  # @param[in] args The arguments are \<list_file\> \<path\> [options]
  #                 * list_file file containing vhdl list with optional properties
  #                 * path      path the vhdl file are referred to in the list file
  # Options:
  #                 * -lib \<library\> name of the library files will be added to, if not given will be extracted from the file name
  #                 * -sha_mode  if 1, the list files will be added as well and the IPs will be added to the file rather than to the special ip library.
  #                    The SHA mode should be used when you use the lists to calculate the git SHA, rather than to add the files to the project.
  #                 * -tool \<IDE\> the IDE the files are for (only libero changes the result); the running IDE if empty
  #
  # @return         a list of 3 dictionaries:
  #                   "libraries" has library name as keys and a list of filenames as values,
  #                   "properties" has as file names as keys and a list of properties as values
  #                   "filesets" has the fileset' names as keys and the list of associated libraries as values.
  proc Read {args} {
    if {[info commands load_package] ne ""} {
      load_package report
      if {[catch {package require cmdline} ERROR]} {
        puts "$ERROR\n If you are running this script on tclsh, you can fix this by installing 'tcllib'"
        return 1
      }
    }
    # tclint-disable line-length
    set parameters {
      {lib.arg     "" "The name of the library files will be added to, if not given will be extracted from the file name."}
      {fileset.arg "" "The name of the library, from the main list file"}
      {sha_mode       "If set, the list files will be added as well and the IPs will be added to the file rather than to the special IP library. The SHA mode should be used when you use the lists to calculate the git SHA, rather than to add the files to the project."}
      {print_log      "If set, will use PrintFileTree for the VIEW directive"}
      {indent.arg  "" "Used to indent files with the VIEW directive"}
      {tool.arg    "" "The IDE (e.g. libero), picks tool-specific library names. Taken from the running IDE if empty."}
    }
    # tclint-enable line-length
    set usage "USAGE: ListFile::Read \[options\] <list file> <path>"
    if {[catch {array set options [cmdline::getoptions args $parameters $usage]}] || [llength $args] != 2} {
      Msg CriticalWarning "[cmdline::usage $parameters $usage]"
      return
    }


    set list_file [lindex $args 0]
    set path [lindex $args 1]
    set sha_mode $options(sha_mode)
    set lib $options(lib)
    set fileset $options(fileset)
    set print_log $options(print_log)
    set indent $options(indent)
    set tool [expr {$options(tool) ne "" ? [string tolower $options(tool)] : [_RunningTool]}]

    if {$sha_mode == 1} {
      set sha_mode_opt "-sha_mode"
    } else {
      set sha_mode_opt ""
    }

    if {$print_log == 1} {
      set print_log_opt "-print_log"
    } else {
      set print_log_opt ""
    }

    # if no library is given, work it out from the file name
    if {$lib eq ""} {
      set lib [file rootname [file tail $list_file]]
    }
    set fp [open $list_file r]
    set file_data [read $fp]
    close $fp
    set list_file_ext [file extension $list_file]
    switch $list_file_ext {
      .sim {
        if {$fileset eq ""} {
          # If fileset is empty, use the library name for .sim file
          set fileset "$lib"
        }
      }
      .con {
        set fileset "constrs_1"
      }
      default {
        set fileset "sources_1"
      }
    }

    set libraries [dict create]
    set filesets [dict create]
    set properties [dict create]
    #  Process data file
    set data [split $file_data "\n"]
    set data [ExtractFilesSection $data]
    set n [llength $data]
    set last_printed ""
    if {$print_log == 1} {
      if {$indent eq ""} {
        set list_file_rel [file tail $list_file]
        Msg Status "\n$list_file_rel"
      }
      set last_printed [PrintFileTree $data $path "$indent"]
    }
    Msg Debug "$n lines read from $list_file."
    set cnt 0

    foreach line $data {
      # Exclude empty lines and comments
      if {![regexp {^[\t\s]*$} $line] & ![regexp {^[\t\s]*\#} $line]} {
        set file_and_prop [regexp -all -inline {\S+} $line]
        set srcfile [lindex $file_and_prop 0]
        set srcfile "$path/$srcfile"

        set srcfiles [glob -nocomplain $srcfile]

        # glob the file list for wildcards
        if {$srcfiles != $srcfile && ![string equal $srcfiles ""]} {
          Msg Debug "Wildcard source expanded from $srcfile to $srcfiles"
        } else {
          if {![file exists $srcfile]} {
            if {$print_log == 0} {
              Msg CriticalWarning "File: $srcfile (from list file: $list_file) does not exist."
            }
            continue
          }
        }

        foreach vhdlfile $srcfiles {
          if {[file exists $vhdlfile]} {
            set vhdlfile [file normalize $vhdlfile]
            set extension [file extension $vhdlfile]
            ### Set file properties
            set prop [lrange $file_and_prop 1 end]

            # The next lines should be inside the case for recursive list files, also we should check the allowed properties for the .src as well
            set library [lindex [regexp -inline {\ylib\s*=\s*(.+?)\y.*} $prop] 1]
            if {$library == ""} {
              set library $lib
            }

            if {$extension == $list_file_ext} {
              # Deal with recursive list files
              # In the next regex we use \S+ instead of .+? because we want to include forward slashes
              set ref_path [lindex [regexp -inline {\ypath\s*=\s*(\S+).*} $prop] 1]
              if {$ref_path eq ""} {
                set ref_path $path
              } else {
                set ref_path [file normalize $path/$ref_path]
              }
              Msg Debug "List file $vhdlfile found in list file, recursively opening it using path \"$ref_path\"..."
              if {$print_log == 1} {
                if {[file normalize $last_printed] ne [file normalize $vhdlfile]} {
                  Msg Status "$indent Inside [file tail $vhdlfile]:"
                  set last_printed ""
                }
              }
              lassign [Read {*}"-indent \"   $indent\" -tool {$tool} -lib $library -fileset $fileset $sha_mode_opt $print_log_opt $vhdlfile $ref_path"] l p fs
              set libraries [Utils::MergeDict $l $libraries]
              set properties [Utils::MergeDict $p $properties]
              set filesets [Utils::MergeDict $fs $filesets]
            } elseif {[lsearch {.src .sim .con ReadExtraFileList} $extension] >= 0} {
              # Not supported extensions
              Msg Error "$vhdlfile cannot be included into $list_file, $extension files must be included into $extension files."
            } else {
              # Deal with single files
              regsub -all " *= *" $prop "=" prop
              # Fill property dictionary
              foreach p $prop {
                # No need to append the lib= property
                if {[string first "lib=" $p] == -1} {
                  # Get property name up to the = (for QSYS properties at the moment)
                  set pos [string first "=" $p]
                  if {$pos == -1} {
                    set prop_name $p
                  } else {
                    set prop_name [string range $p 0 [expr {$pos - 1}]]
                  }
                  if {[Utils::IsInList $prop_name [Utils::DictGet [ALLOWED_PROPS] $extension]]
                      || [string first "top" $p] == 0
                      || $list_file_ext eq ".ipb"
                      || $list_file_ext eq ".chb"} {
                    if {$list_file_ext eq ".ipb"} {
                      dict lappend properties $vhdlfile $path/$p
                    } else {
                      dict lappend properties $vhdlfile $p
                    }
                    Msg Debug "Adding property $p to $vhdlfile..."
                  } elseif {$list_file_ext != ".ipb" && $list_file_ext != ".chb"} {
                    Msg Warning "Setting Property $p is not supported for file $vhdlfile or it is already its default. \
                    The allowed properties for this file type are \[ [Utils::DictGet [ALLOWED_PROPS] $extension]\]"
                  }
                }
              }
              if {[lsearch {.xci .ip .bd .xcix} $extension] >= 0} {
                # Adding IP library
                set lib_name "ips.src"
              } elseif {[Utils::IsInList $extension {.vhd .vhdl}] || $list_file_ext == ".sim"} {
                # VHDL files and simulation
                if {![Utils::IsInList $extension {.vhd .vhdl}]} {
                  set lib_name "others.sim"
                } else {
                  set lib_name "$library$list_file_ext"
                }
              } elseif {$list_file_ext == ".con"} {
                set lib_name "sources.con"
              } elseif {$list_file_ext == ".ipb"} {
                set lib_name "xml.ipb"
              } elseif {$list_file_ext == ".chb"} {
                set lib_name "cheby.chb"
              } elseif {[Utils::IsInList $list_file_ext {.src}] && [Utils::IsInList $extension {.c .cpp .h .hpp}]} {
                # Adding Vitis library
                set lib_name "$library$list_file_ext"
              } elseif {$tool eq "libero" && $list_file_ext == ".src"} {
                set lib_name "$library.src"
              } else {
                # Other files are stored in the OTHER dictionary from vivado (no library assignment)
                set lib_name "others.src"
              }

              Msg Debug "Appending $vhdlfile to $lib_name list..."
              dict lappend libraries $lib_name $vhdlfile
              if {$sha_mode != 0 && [file type $vhdlfile] eq "link"} {
                #if the file is a link, also add the linked file in sha mode
                set real_file [Utils::GetLinkedFile $vhdlfile]
                dict lappend libraries $lib_name $real_file
                Msg Debug "File $vhdlfile is a soft link, also adding the real file: $real_file"
              }

              # Auto-expand HLS config files: when a .cfg is referenced from a .src
              # we treat it as a Vitis HLS hls_config.cfg and add every existing
              # file/dir it references (syn.file, tb.file, -I include dirs, ...)
              # to the same library. This avoids forcing the user to duplicate the
              # HLS file list in both hls_config.cfg and the .src.
              if {$list_file_ext eq ".src" && $extension eq ".cfg"} {
                set hls_extras [ExpandHlsConfigFiles $vhdlfile]
                if {$print_log == 1 && [llength $hls_extras] > 0} {
                  Msg Status "$indent   Inside [file tail $vhdlfile] (HLS auto-expand):"
                }
                set n_extras [llength $hls_extras]
                set i 0
                foreach hls_extra $hls_extras {
                  incr i
                  if {$hls_extra eq $vhdlfile} {continue}
                  Msg Debug "HLS cfg expansion: adding $hls_extra (from $vhdlfile) to $lib_name"
                  if {$print_log == 1} {
                    if {$i == $n_extras} {set pad "└──"} else {set pad "├──"}
                    set rel [Utils::Relative [file dirname $vhdlfile] $hls_extra]
                    Msg Status "$indent     $pad $rel"
                  }
                  dict lappend libraries $lib_name $hls_extra
                  if {$sha_mode != 0 && [file type $hls_extra] eq "link"} {
                    set real_extra [Utils::GetLinkedFile $hls_extra]
                    dict lappend libraries $lib_name $real_extra
                    Msg Debug "HLS expanded file $hls_extra is a soft link, also adding $real_extra"
                  }
                }
              }


              # Create the fileset (if not already) and append the library
              if {[dict exists $filesets $fileset] == 0} {
                # Fileset has not been defined yet, adding to dictionary...
                Msg Debug "Adding $fileset to the fileset dictionary..."
                Msg Debug "Adding library $lib_name to fileset $fileset..."
                dict set filesets $fileset $lib_name
              } else {
                # Fileset already exist in dictionary, append library to list, if not already there
                if {[Utils::IsInList $lib_name [Utils::DictGet $filesets $fileset]] == 0} {
                  Msg Debug "Adding library $lib_name to fileset $fileset..."
                  dict lappend filesets $fileset $lib_name
                }
              }
            }
            incr cnt
          } else {
            Msg CriticalWarning "File $vhdlfile not found."
          }
        }
      }
    }

    if {$sha_mode != 0} {
      #In SHA mode we also need to add the list file to the list
      if {$list_file_ext eq ".ipb"} {
        set sha_lib "xml.ipb"
      } elseif {$list_file_ext eq ".chb"} {
        set sha_lib "cheby.chb"
      } else {
        set sha_lib $lib$list_file_ext
      }
      dict lappend libraries $sha_lib [file normalize $list_file]
      if {[file type $list_file] eq "link"} {
        #if the file is a link, also add the linked file
        set real_file [Utils::GetLinkedFile $list_file]
        dict lappend libraries $lib$list_file_ext $real_file
        Msg Debug "List file $list_file is a soft link, also adding the real file: $real_file"
      }
    }
    return [list $libraries $properties $filesets]
  }

  ## @brief Function used to read the list of files generated at creation time by tcl scripts in Project/proj/.hog/extra.files
  #
  #  @param[in] extra_file_name the path to the extra.files file
  #  @returns a dictionary with the full name of the files as key and a SHA as value
  #
  proc ReadExtraFileList {extra_file_name} {
    set extra_file_dict [dict create]
    if {[file exists $extra_file_name]} {
      set file [open $extra_file_name "r"]
      set file_data [read $file]
      close $file

      set data [split $file_data "\n"]
      foreach line $data {
        if {![regexp {^ *$} $line] & ![regexp {^ *\#} $line]} {
          set ip_and_md5 [regexp -all -inline {\S+} $line]
          dict lappend extra_file_dict "[lindex $ip_and_md5 0]" "[lindex $ip_and_md5 1]"
        }
      }
    }
    return $extra_file_dict
  }
  ## @brief Extract files, libraries and properties from the project's list files
  #
  # @param[in] args The arguments are \<list_path\> \<repository path\>[options]
  # * list_path path to the list file directory
  # Options:
  # * -list_files \<List files\> the file wildcard, if not specified all Hog list files will be looked for
  # * -sha_mode forwarded to Read, see there for info
  # * -ext_path \<external path\> path for external libraries forwarded to Read
  # * -tool \<IDE\> forwarded to Read
  #
  # @return a list of 3 dictionaries: libraries and properties
  # - libraries has library name as keys and a list of filenames as values
  # - properties has file names as keys and a list of properties as values
  # - filesets has the fileset name as keys and the correspondent list of libraries as values (significant only for simulations)
  proc GetHogFiles {args} {
    if {[info commands load_package] ne ""} {
      load_package report
      if {[catch {package require cmdline} ERROR]} {
        puts "$ERROR\n If you are running this script on tclsh, you can fix this by installing 'tcllib'"
        return 0
      }
    }


    set parameters {
      {list_files.arg "" "The file wildcard, if not specified all Hog list files will be looked for."}
      {sha_mode          "Forwarded to ListFile::Read, see there for info."}
      {ext_path.arg   "" "Path for the external libraries forwarded to Read."}
      {print_log         "Forwarded to ListFile::Read, see there for info."}
      {tool.arg       "" "Forwarded to ListFile::Read, see there for info."}
    }
    set usage "USAGE: GetHogFiles \[options\] <list path> <repository path>"
    if {[catch {array set options [cmdline::getoptions args $parameters $usage]}] || [llength $args] != 2} {
      Msg CriticalWarning [cmdline::usage $parameters $usage]
      return
    }
    set list_path [lindex $args 0]
    set repo_path [lindex $args 1]

    set list_files $options(list_files)
    set sha_mode $options(sha_mode)
    set ext_path $options(ext_path)
    set print_log $options(print_log)
    set tool_opt "-tool {$options(tool)}"

    if {$sha_mode == 1} {
      set sha_mode_opt "-sha_mode"
    } else {
      set sha_mode_opt ""
    }

    if {$print_log == 1} {
      set print_log_opt "-print_log"
    } else {
      set print_log_opt ""
    }


    if {$list_files == ""} {
      set list_files {.src,.con,.sim,.ext}
    }
    set libraries [dict create]
    set properties [dict create]
    set list_files [glob -nocomplain -directory $list_path "*{$list_files}"]
    set filesets [dict create]

    foreach f $list_files {
      set ext [file extension $f]
      if {$ext == ".ext"} {
        lassign [Read {*}"$tool_opt $sha_mode_opt $print_log_opt $f $ext_path"] l p fs
      } else {
        lassign [Read {*}"$tool_opt $sha_mode_opt $print_log_opt $f $repo_path"] l p fs
      }
      set libraries [Utils::MergeDict $l $libraries]
      set properties [Utils::MergeDict $p $properties]
      Msg Debug "list file $f, filesets: $fs"
      set filesets [Utils::MergeDict $fs $filesets]
      Msg Debug "Merged filesets $filesets"
    }

    # Auto-discover HLS components from the project's hog.conf (no .src needed).
    # The list_path argument is conventionally <proj_dir>/list/, so hog.conf sits
    # one level up. For each [hls:<comp>] section with HLS_CONFIG=<path>, add the
    # cfg + everything it references to a synthesized "<comp>" library, and -- if
    # print_log is on -- show the file tree exactly like a .src would
    set proj_conf [file normalize [file join [file dirname $list_path] hog.conf]]
    if {[file exists $proj_conf]} {
      set hls_configs [GetHlsConfigsFromProjConf $proj_conf $repo_path]
      set already_tracked [dict create]
      dict for {libname libfiles} $libraries {
        foreach lf $libfiles {dict set already_tracked [file normalize $lf] 1}
      }
      dict for {comp_name cfg_abs} $hls_configs {
        if {[dict exists $already_tracked $cfg_abs]} {
          Msg Debug "HLS component '$comp_name': cfg $cfg_abs already tracked via a .src, skipping conf-based GetHogFiles discovery."
          continue
        }
        set lib_name "${comp_name}.src"
        dict lappend libraries $lib_name $cfg_abs
        dict set already_tracked $cfg_abs 1
        set hls_extras [ExpandHlsConfigFiles $cfg_abs]
        Msg Info "HLS component '$comp_name' (from hog.conf): tracking [expr {1 + [llength $hls_extras]}] file(s) via $cfg_abs"
        if {$print_log == 1} {
          Msg Status "\nhog.conf \[hls:$comp_name\] (auto-discovered)"
          set rel_cfg [Utils::Relative $repo_path $cfg_abs 1]
          if {$rel_cfg eq ""} {set rel_cfg $cfg_abs}
          if {[llength $hls_extras] == 0} {
            Msg Status "└── $rel_cfg"
          } else {
            Msg Status "├── $rel_cfg"
            Msg Status "    Inside [file tail $cfg_abs] (HLS auto-expand):"
          }
        }
        set n_extras [llength $hls_extras]
        set i 0
        foreach hls_extra $hls_extras {
          incr i
          if {[dict exists $already_tracked $hls_extra]} {continue}
          dict lappend libraries $lib_name $hls_extra
          dict set already_tracked $hls_extra 1
          if {$print_log == 1} {
            if {$i == $n_extras} {set pad "└──"} else {set pad "├──"}
            set rel_extra [Utils::Relative [file dirname $cfg_abs] $hls_extra 1]
            if {$rel_extra eq ""} {set rel_extra $hls_extra}
            Msg Status "      $pad $rel_extra"
          }
        }
      }
    }

    return [list $libraries $properties $filesets]
  }

  # @brief Write the content of Hog-library-dictionary created from the project into a .src/.ext/.con list file
  #
  # @param[in] libs      The Hog-Library dictionary with the list of files in the project to write
  # @param[in] props     The Hog-library dictionary with the file sets
  # @param[in] list_path  The path of the output list file
  # @param[in] repo_path  The main repository path
  # @param[in] ext_path   The external path
  proc WriteListFiles {libs props list_path repo_path {ext_path ""}} {
    # Writing simulation list files
    foreach lib [dict keys $libs] {
      if {[llength [Utils::DictGet $libs $lib]] > 0} {
        set list_file_name $list_path$lib
        set list_file [open $list_file_name w]
        Msg Info "Writing $list_file_name..."
        puts $list_file "#Generated by Hog on [clock format [clock seconds] -format "%Y-%m-%d %H:%M:%S"]"
        foreach file [Utils::DictGet $libs $lib] {
          # Retrieve file properties from prop list
          set prop [Utils::DictGet $props $file]
          # Check if file is local to the repository or external
          if {[Utils::RelativeLocal $repo_path $file] != ""} {
            set file_path [Utils::RelativeLocal $repo_path $file]
            puts $list_file "$file_path $prop"
          } elseif {[Utils::RelativeLocal $ext_path $file] != ""} {
            set file_path [Utils::RelativeLocal $ext_path $file]
            set ext_list_file [open "[file rootname $list_file].ext" a]
            puts $ext_list_file "$file_path $prop"
            close $ext_list_file
          } else {
            # File is not relative to repo or ext_path... Write a Warning and continue
            Msg Warning "The path of file $file is not relative to your repository. Please check!"
          }
        }
        close $list_file
      }
    }
  }

  # @brief Write the content of Hog-library-dictionary created from the project into a .sim list file
  #
  # @param[in] libs      The Hog-Library dictionary with the list of files in the project to write
  # @param[in] props     The Hog-library dictionary with the file sets
  # @param[in] simsets       The Hog-library dictionary with the file sets (relevant only for simulation)
  # @param[in] list_path  The path of the output list file
  # @param[in] repo_path  The main repository path
  # @param[in] force      If 1, it will overwrite the existing list files
  proc WriteSimListFile {simset libs props simsets list_path repo_path {force 0}} {
    # Writing simulation list file
    set list_file_name $list_path/${simset}.sim
    if {$force == 0 && [file exists $list_file_name]} {
      Msg Info "List file $list_file_name already exists, skipping..."
      continue
    }

    set list_file [open $list_file_name a+]

    # Write the header with the simulator
    puts $list_file "\[files\]"
    Msg Info "Writing $list_file_name..."
    foreach lib [Utils::DictGet $simsets $simset] {
      foreach file [Utils::DictGet $libs $lib] {
        # Retrieve file properties from prop list
        set prop [Utils::DictGet $props $file]
        # Check if file is local to the repository or external
        if {[Utils::RelativeLocal $repo_path $file] != ""} {
          set file_path [Utils::RelativeLocal $repo_path $file]
          set lib_name [file rootname $lib]
          if {$lib_name != $simset && [file extension $file] == ".vhd" && [file extension $file] == ""} {
            lappend prop "lib=$lib_name"
          }
          puts $list_file "$file_path $prop"
        } else {
          # File is not relative to repo or ext_path... Write a Warning and continue
          Msg Warning "The path of file $file is not relative to your repository. Please check!"
        }
      }
    }
    close $list_file
  }

  namespace eval Codec {
    variable _table {}

    # Register a codec for a file extension pattern.
    #
    #   tool          Scope this codec to a specific tool (default: global).
    #
    #   decoder       Dict with optional keys:
    #     pre         Script. Implicit locals: hog_file (HogFileObj), raw_tokens, file_lib, list_ext.
    #                 Set `_done 1` to skip built-in decode.
    #     post        Script. Implicit locals: hog_file (HogFileObj), raw_tokens.
    #                 Called after prop parsing.
    #   encoder       Dict with optional keys:
    #     pre         Script. Implicit locals: hog_file (HogFileObj), tokens (list).
    #                 Set `_done 1` to skip default prop encoding.
    #     post        Script. Implicit locals: hog_file (HogFileObj), tokens (list).
    #                 Called after default encoding to add/modify tokens.
    #
    # Every field is optional. Last registered codec wins on pattern+tool conflict.
    proc RegisterCodec {pattern codec_dict} {
      variable _table
      set row [dict create \
        pattern      $pattern \
        tool         [expr {[dict exists $codec_dict tool]         ? [string toupper [dict get $codec_dict tool]] : ""}] \
        decoder_pre  "" \
        decoder_post "" \
        encoder_pre  "" \
        encoder_post "" \
      ]
      if {[dict exists $codec_dict decoder]} {
        set dec [dict get $codec_dict decoder]
        if {[dict exists $dec pre]}  { dict set row decoder_pre  [dict get $dec pre] }
        if {[dict exists $dec post]} { dict set row decoder_post [dict get $dec post] }
      }
      if {[dict exists $codec_dict encoder]} {
        set enc [dict get $codec_dict encoder]
        if {[dict exists $enc pre]}  { dict set row encoder_pre  [dict get $enc pre] }
        if {[dict exists $enc post]} { dict set row encoder_post [dict get $enc post] }
      }
      lappend _table $row
    }

    # Find the best matching codec for a file extension + tool.
    # Tool-specific beats global; last registered wins within each tier.
    # Returns the codec dict, or "" if nothing matches.
    proc _FindCodec {ext tool} {
      variable _table
      set tool [string toupper $tool]
      set global_match ""
      set tool_match   ""
      foreach row $_table {
        set pattern  [dict get $row pattern]
        set row_tool [dict get $row tool]
        if {![regexp -- $pattern $ext]}           { continue }
        if {$row_tool ne "" && $row_tool ne $tool} { continue }
        if {$row_tool ne ""} { set tool_match $row } else { set global_match $row }
      }
      return [expr {$tool_match ne "" ? $tool_match : $global_match}]
    }

    # Parse raw property tokens into a tdict.
    # Bare words become key="1";
    # key=value pairs become key="value";
    # Values containing commas become a tlist of tstr
    proc ParseTokens {raw_tokens} {
      set props [tdict create]
      foreach p $raw_tokens {
        regsub { *= *} $p "=" p
        set pos [string first "=" $p]
        if {$pos == -1} {
          tdict set props $p [tstr "1"]
        } else {
          set key [string range $p 0 [expr {$pos-1}]]
          set val [string range $p [expr {$pos+1}] end]
          if {[string first "," $val] >= 0} {
            set items [list]
            foreach item [split $val ","] {
              set item [string trim $item]
              if {$item ne ""} { lappend items [tstr $item] }
            }
            tdict set props $key [tlist create {*}$items]
          } else {
            tdict set props $key [tstr $val]
          }
        }
      }
      return $props
    }


    # Decode a list-file entry into a HogFileObj.
    # Scripts in the codec run in THIS proc's local scope — they can read/mutate
    # $hog_file, $raw_tokens, $file_lib, $list_ext directly (no upvar needed).
    proc Decode {file list_ext file_lib fileset raw_tokens tool} {
      set ext   [file extension $file]
      set codec [_FindCodec $ext $tool]
      set hog_file [ListFile::HogFileObj::New $file -fileset $fileset]

      if {$codec eq ""} {
        tdict set hog_file props [ParseTokens $raw_tokens]
        return $hog_file
      }

      # Decoder pre: set `_done 1` to skip built-in decode.
      set _done 0
      set pre [dict get $codec decoder_pre]
      if {$pre ne ""} { eval $pre }
      if {$_done} { return $hog_file }

      # Built-in: parse prop tokens. The library is set by the caller.
      tdict set hog_file props [ParseTokens $raw_tokens]

      # Decoder post: modify entry after built-in.
      set post [dict get $codec decoder_post]
      if {$post ne ""} { eval $post }

      return $hog_file
    }

    # Encode a single prop key+value into one list-file token.
    # Flag (value "1"): bare key.
    # List: key=item1,item2,...
    # Scalar: key=value.
    proc EncodeProp {key v} {
      if {[tobj type $v] eq "List"} {
        set items [list]
        tlist foreach item $v { lappend items [tobj value $item] }
        return "${key}=[join $items ","]"
      }
      set val [tobj value $v]
      if {$val eq "1"} { return $key }
      return "${key}=${val}"
    }

    # Convert a HogFileObj's props to a list of raw tokens.
    proc EncodeProps {hog_file {tool ""}} {
      set ext   [tdict getval $hog_file ext]
      set codec [_FindCodec $ext $tool]
      set tokens {}

      # Encoder pre: set `_done 1` to skip default prop encoding.
      set _done 0
      set pre [expr {$codec ne "" ? [dict get $codec encoder_pre] : ""}]
      if {$pre ne ""} { eval $pre }
      if {$_done} { return $tokens }

      # Default prop encoding via EncodeProp (flag / list / scalar).
      tdict for {k v} [tdict get $hog_file props] {
        lappend tokens [EncodeProp $k $v]
      }

      # Encoder post: add/modify tokens after default.
      set post [expr {$codec ne "" ? [dict get $codec encoder_post] : ""}]
      if {$post ne ""} { eval $post }

      return $tokens
    }

    ############################################################################
    # Built in Codecs
    ############################################################################

    RegisterCodec {\.vhdl?$} {
      decoder {
        post {
          set props [tdict get $hog_file props]
          set std "2008"
          foreach year {93 1987 1993 2008 2019} {
            if {[tdict exists $props $year]} {
              set std $year
              set props [tdict remove $props $year]
              break
            }
          }
          tdict set props std [tstr $std]
          tdict set hog_file props $props
        }
      }
      encoder {
        pre {
          tdict for {k v} [tdict get $hog_file props] {
            if {$k eq "std"} {
              lappend tokens [tobj value $v]
            } else {
              lappend tokens [EncodeProp $k $v]
            }
          }
          set _done 1
        }
      }
    }

    RegisterCodec {\.xml$} {
      decoder {
        post {
          set props [tdict get $hog_file props]
          if {[llength $raw_tokens] > 0} {
            tdict set props generated_vhd [tstr [lindex $raw_tokens 0]]
            set bare [lindex $raw_tokens 0]
            if {[tdict exists $props $bare]} {
              set props [tdict remove $props $bare]
              }
          }
          tdict set hog_file props $props
        }
      }
      encoder {
        pre {
          set props [tdict get $hog_file props]
          if {[tdict exists $props generated_vhd]} {
            lappend tokens [tdict getval $props generated_vhd]
          }
          tdict for {k v} $props {
            if {$k eq "generated_vhd"} { continue }
            lappend tokens [EncodeProp $k $v]
          }
          set _done 1
        }
      }
    }

  }
}
