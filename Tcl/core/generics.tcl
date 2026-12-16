namespace eval Generics {
  ## @brief Format a generic to a 32 bit verilog style hex number, e.g.
  #  take in ea8394c and return 32'h0ea8394c
  #
  #  @param[in]    unformatted generic
  proc FormatGeneric {generic} {
    if {[string is integer "0x$generic"]} {
      return [format "32'h%08X" "0x$generic"]
    } else {
      # for non integers (e.g. blanks) just return 0
      return [format "32'h%08X" 0]
    }
  }

  ## Format generics from conf file to string that simulators accepts
  #
  # @param[in]              dict containing generics from conf file
  # @param[in] target:      software target(vivado, questa)
  #                         defines the output format of the string
  proc GenericToSimulatorString {prop_dict target} {
    set prj_generics ""
    dict for {theKey theValue} $prop_dict {
      set theValue [string trim $theValue]
      set valueHexFull ""
      set valueNumBits ""
      set valueHexFlag ""
      set valueHex ""
      set valueIntFull ""
      set ValueInt ""
      set valueStrFull ""
      set ValueStr ""
      regexp {([0-9]*)('h)([0-9a-fA-F]*)} $theValue valueHexFull valueNumBits valueHexFlag valueHex
      regexp {^([0-9]*)$} $theValue valueIntFull ValueInt
      regexp {(?!^\d+$)^.+$} $theValue valueStrFull ValueStr
      if {[string tolower $target] == "vivado" || [string tolower $target] == "xsim"} {
        if {[string tolower $theValue] == "true" || [string tolower $theValue] == "false"} {
          set prj_generics "$prj_generics $theKey=[string tolower $theValue]"
        } elseif {$valueNumBits != "" && $valueHexFlag != "" && $valueHex != ""} {
          set prj_generics "$prj_generics $theKey=$valueHexFull"
        } elseif {$valueIntFull != "" && $ValueInt != ""} {
          set prj_generics "$prj_generics $theKey=$ValueInt"
        } elseif {$valueStrFull != "" && $ValueStr != ""} {
          set prj_generics "$prj_generics $theKey=\"$ValueStr\""
        } else {
          set prj_generics "$prj_generics $theKey=\"$theValue\""
        }
      } elseif {[lsearch -exact [GetSimulators] [string tolower $target]] >= 0} {
        if {$valueNumBits != "" && $valueHexFlag != "" && $valueHex != ""} {
          set numBits 0
          scan $valueNumBits %d numBits
          set numHex 0
          scan $valueHex %x numHex
          binary scan [binary format "I" $numHex] "B*" binval
          set numBits [expr {$numBits - 1}]
          set numBin [string range $binval end-$numBits end]
          set prj_generics "$prj_generics $theKey=\"$numBin\""
        } elseif {$valueIntFull != "" && $ValueInt != ""} {
          set prj_generics "$prj_generics $theKey=$ValueInt"
        } elseif {$valueStrFull != "" && $ValueStr != ""} {
          set prj_generics "$prj_generics {$theKey=\"$ValueStr\"}"
        } else {
          set prj_generics "$prj_generics {$theKey=\"$theValue\"}"
        }
      } else {
        Msg Warning "Target : $target not implemented"
      }
    }
    return $prj_generics
  }


  ## @brief Extract the generics from a file
  #
  # @param[in] filename The file from which to extract the generics
  # @param[in] entity   The entity in the file from which to extract the generics (default "")
  proc GetFileGenerics {filename {entity ""}} {
    set file_type [FindFileType $filename]
    if {[string equal $file_type "VERILOG_FILE"] || [string equal $file_type "SYSTEMVERILOG_FILE"]} {
      return [GetVerilogGenerics $filename]
    } elseif {[string equal $file_type "VHDL_FILE"]} {
      return [GetVhdlGenerics $filename $entity]
    } else {
      Msg CriticalWarning "Could not determine extension of top level file."
    }
  }

  ## @brief Extracts and validates the Hog generic prefix from an already-parsed
  #         hog.conf properties dictionary
  #
  # @param[in] properties  The dictionary returned by ReadConf
  # @return                Prefix string, or empty if not set/invalid
  proc GetHogGenericPrefixFromDict {properties} {
    set prefix [string trim [Utils::DictGet [Utils::DictGet $properties hog] HOG_GENERIC_PREFIX ""]]

    if {$prefix ne "" && ![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $prefix]} {
      Msg Warning "HOG_GENERIC_PREFIX '$prefix' contains invalid characters. Ignoring prefix."
      return ""
    }

    return $prefix
  }

  ## @brief Returns the optional Hog generic prefix from hog.conf
  #
  # @param[in] proj_dir   Project path relative to Top/ (e.g. group/project)
  # @param[in] repo_path  Optional repository root path (default: current directory)
  # @return               Prefix string, or empty if not set
  proc GetHogGenericPrefix {proj_dir {repo_path ""}} {
    if {$repo_path ne ""} {
      set conf_file [file normalize "$repo_path/Top/$proj_dir/hog.conf"]
    } else {
      set conf_file [file normalize "Top/$proj_dir/hog.conf"]
    }

    if {![file exists $conf_file]} {
      return ""
    }

    set properties [Conf::Read $conf_file]
    return [GetHogGenericPrefixFromDict $properties]
  }

  ## Get a dictionary of verilog parameters with their types for a given file
  #
  #  @param[in] file File to read parameters from
  proc GetVerilogParameters {file} {
    set fp [open $file r]
    set data [read $fp]
    close $fp
    set lines []

    # read in the verilog file and remove comments
    foreach line [split $data "\n"] {
      regsub "^\\s*\/\/.*" $line "" line
      regsub "(.*)\/\/.*" $line {\1} line
      if {![string equal $line ""]} {
        append lines $line " "
      }
    }

    # remove block comments also /* */
    regsub -all {/\*.*\*/} $lines "" lines

    # create a list of characters to split for tokenizing
    set punctuation [list]
    foreach char [list "(" ")" ";" "," " " "!" "<=" ":=" "=" "\[" "\]"] {
      lappend punctuation $char "\000$char\000"
    }

    # split the file into tokens
    set tokens [split [string map $punctuation $lines] \000]

    set parameters [dict create]

    set PARAM_NAME 1
    set PARAM_VALUE 2
    set LEXING 3
    set PARAM_WIDTH 4
    set state $LEXING

    # loop over the generic lines
    foreach token $tokens {
      set token [string trim $token]
      if {![string equal "" $token]} {
        if {[string equal [string tolower $token] "parameter"]} {
          set state $PARAM_NAME
        } elseif {[string equal $token ")"] || [string equal $token ";"]} {
          set state $LEXING
        } elseif {$state == $PARAM_WIDTH} {
          if {[string equal $token "\]"]} {
            set state $PARAM_NAME
          }
        } elseif {$state == $PARAM_VALUE} {
          if {[string equal $token ","]} {
            set state $PARAM_NAME
          } elseif {[string equal $token ";"]} {
            set state $LEXING
          } else {

          }
        } elseif {$state == $PARAM_NAME} {
          if {[string equal $token "="]} {
            set state $PARAM_VALUE
          } elseif {[string equal $token "\["]} {
            set state $PARAM_WIDTH
          } elseif {[string equal $token ","]} {
            set state $PARAM_NAME
          } elseif {[string equal $token ";"]} {
            set state $LEXING
          } elseif {[string equal $token ")"]} {
            set state $LEXING
          } else {
            dict set parameters $token "integer"
          }
        }
      }
    }

    return $parameters
  }

  ## Get a dictionary of VHDL generics with their types for a given file
  #
  #  @param[in] file File to read Generics from
  #  @param[in] entity The entity from which extracting the generics
  proc GetVhdlGenerics {file {entity ""}} {
    set fp [open $file r]
    set data [read $fp]
    close $fp
    set lines []

    # read in the vhdl file and remove comments
    foreach line [split $data "\n"] {
      regsub "^\\s*--.*" $line "" line
      regsub "(.*)--.*" $line {\1} line
      if {![string equal $line ""]} {
        append lines $line " "
      }
    }

    # extract the generic block
    set generic_block ""
    set generics [dict create]

    if {1 == [string equal $entity ""]} {
      regexp {(?i).*entity\s+([^\s]+)\s+is} $lines _ entity
    }

    set generics_regexp "(?i).*entity\\s+$entity\\s+is\\s+generic\\s*\\((.*)\\)\\s*;\\s*port.*end.*$entity"

    if {[regexp $generics_regexp $lines _ generic_block]} {
      # loop over the generic lines
      foreach line [split $generic_block ";"] {
        # split the line into the generic + the type
        regexp {(.*):\s*([A-Za-z0-9_]+).*} $line _ generic type

        # one line can have multiple generics of the same type, so loop over them
        set splits [split $generic ","]
        foreach split $splits {
          dict set generics [string trim $split] [string trim $type]
        }
      }
    }
    return $generics
  }

  ## @brief Applies the Hog generic prefix to a base generic name
  #
  # @param[in] base_name  Generic name without prefix
  # @param[in] prefix     Prefix from hog.conf
  # @return               Prefixed generic name
  proc HogGenericName {base_name {prefix ""}} {
    if {$prefix eq ""} {
      return $base_name
    }
    return "${prefix}${base_name}"
  }

  ## @brief Returns the list of Hog-managed generic base names (without prefix)
  proc HogGenericBaseNames {} {
    return [list \
      GLOBAL_DATE GLOBAL_TIME GLOBAL_VER GLOBAL_SHA \
      TOP_SHA TOP_VER HOG_SHA HOG_VER \
      CON_VER CON_SHA XML_VER XML_SHA FLAVOUR]
  }

  ## @brief Checks if a generic is managed by Hog (optionally with prefix)
  #
  # @param[in] generic    Generic name as set in the project
  # @param[in] prefix  Optional Hog generic prefix from hog.conf
  # @return            1 if Hog-managed, 0 otherwise
  proc IsHogManaged {generic {prefix ""}} {
    set upper_generic [string toupper $generic]
    set base_generic $upper_generic

    if {$prefix ne ""} {
      set prefix_upper [string toupper $prefix]
      if {[string match "${prefix_upper}*" $upper_generic]} {
        set base_generic [string range $upper_generic [string length $prefix_upper] end]
      }
    }

    if {$base_generic in [HogGenericBasegenerics]} {
      return 1
    }

    if {[regexp {_VER$|_SHA$} $base_generic]} {
      return 1
    }

    return 0
  }

  ## @brief Build the Hog generics of a project, independent of the IDE
  #
  #  @param[in] versions dict with keys date time commit version top_hash top_ver hog_hash hog_ver
  #                      cons_ver cons_hash libs vers hashes ext_names ext_hashes user_ip_repos
  #                      user_ip_vers user_ip_hashes flavour and, optionally, xml_ver xml_hash
  #                      cheby_ver cheby_hash (see CurrentVersions)
  #  @param[in] prefix   the HOG_GENERIC_PREFIX from hog.conf
  #  @return    dict generic name -> value: 32'hXXXXXXXX for versions and SHAs, FLAVOUR as a plain number
  proc Build {versions {prefix ""}} {
    set v [dict merge {xml_ver "" xml_hash "" cheby_ver "" cheby_hash ""} $versions]
    dict with v {}
    set g [dict create]
    foreach {name val} [list GLOBAL_DATE $date GLOBAL_TIME $time GLOBAL_VER $version GLOBAL_SHA $commit \
      TOP_SHA $top_hash TOP_VER $top_ver HOG_SHA $hog_hash HOG_VER $hog_ver CON_VER $cons_ver CON_SHA $cons_hash] {
      dict set g [HogGenericName $name $prefix] [FormatGeneric $val]
    }
    if {$xml_hash ne "" && $xml_ver ne ""} {
      dict set g [HogGenericName XML_VER $prefix] [FormatGeneric $xml_ver]
      dict set g [HogGenericName XML_SHA $prefix] [FormatGeneric $xml_hash]
    }
    if {$cheby_hash ne "" && $cheby_ver ne ""} {
      dict set g [HogGenericName CHEBY_VER $prefix] [FormatGeneric $cheby_ver]
      dict set g [HogGenericName CHEBY_SHA $prefix] [FormatGeneric $cheby_hash]
    }
    # Dots and hyphens in library and repository names are not valid in VHDL/Verilog identifiers
    foreach l $libs ver $vers h $hashes {
      set n [regsub -all {[\.-]} [HogGenericName [string toupper $l] $prefix] _]
      dict set g ${n}_VER [FormatGeneric $ver]
      dict set g ${n}_SHA [FormatGeneric $h]
    }
    foreach e $ext_names h $ext_hashes {
      dict set g [HogGenericName "[string toupper $e]_SHA" $prefix] [FormatGeneric $h]
    }
    foreach repo $user_ip_repos ver $user_ip_vers h $user_ip_hashes {
      set n [regsub -all {[\.-]} [HogGenericName [string toupper [file tail $repo]] $prefix] _]
      dict set g ${n}_VER [FormatGeneric $ver]
      dict set g ${n}_SHA [FormatGeneric $h]
    }
    if {$flavour != -1} {
      dict set g [HogGenericName FLAVOUR $prefix] $flavour
    }
    return $g
  }

  ## @brief Join a generics dict into the "NAME=value NAME=value" string the IDEs take
  proc Join {generics} {
    set s {}
    dict for {k v} $generics { lappend s "$k=$v" }
    return [join $s]
  }

  ## @brief Collect the versions Build needs for the current project
  #  @return the versions dict documented in Build
  proc CurrentVersions {} {
    set repo_path [Repo::Get repo_path]
    set proj_dir  [file normalize $repo_path/Top/[CurrentProject::Get project_name]]
    lassign [Version::GetRepoVersions $proj_dir $repo_path [CurrentProject::GetOr HOG_EXTERNAL_PATH ""]] \
      commit version hog_hash hog_ver top_hash top_ver libs hashes vers cons_ver cons_hash \
      ext_names ext_hashes xml_hash xml_ver user_ip_repos user_ip_hashes user_ip_vers cheby_hash cheby_ver
    lassign [Git::GetCommitDateAndTime $commit] date time
    return [dict create date $date time $time commit $commit version $version \
      top_hash $top_hash top_ver $top_ver hog_hash $hog_hash hog_ver $hog_ver \
      cons_ver $cons_ver cons_hash $cons_hash libs $libs vers $vers hashes $hashes \
      ext_names $ext_names ext_hashes $ext_hashes \
      user_ip_repos $user_ip_repos user_ip_vers $user_ip_vers user_ip_hashes $user_ip_hashes \
      flavour [CurrentProject::GetOr config flavour -1] \
      xml_ver $xml_ver xml_hash $xml_hash cheby_ver $cheby_ver cheby_hash $cheby_hash]
  }

  ## @brief Pass the Hog generics to the current project through the active tool
  #
  #  The tool applies them in its SetGenerics {generics mode} proc, and the Verilog defines
  #  from the [defines] section of hog.conf in its WriteDefines proc.
  #
  #  @param[in] mode create at project creation, synth before synthesis
  proc Apply {mode} {
    set tool   [ActiveTool::CurrentTool]
    set config [CurrentProject::Get config]
    set name   [namespace tail $tool]
    if {[info commands ${tool}::SetGenerics] ne ""} {
      Msg Info "Passing parameters/generics to project's top module..."
      set prefix [GetHogGenericPrefixFromDict $config]
      if {$prefix ne ""} {
        Msg Info "Using Hog generic prefix '$prefix'"
      }
      ${tool}::SetGenerics [Build [CurrentVersions] $prefix] $mode
    } else {
      Msg Warning "Hog generics are not supported for $name projects."
    }
    if {[dict size [Utils::DictGet $config verilog_defines]] > 0 && [info commands ${tool}::WriteDefines] eq ""} {
      Msg Error "Project [CurrentProject::Get project_name] has a \[defines\] section in hog.conf,\
        but Verilog defines are not supported for $name projects."
    }
  }

  ## Set the generics property
  #
  #  @param[in]    mode if it's "create", the function will assume the project is being created
  #  @param[in]    repo_path The path to the main git repository
  #  @param[in]    design The name of the design

  #  @param[in]    list of variables to be written in the generics in the usual order
  proc SetGenerics {
    mode repo_path design date timee
    commit version top_hash top_ver hog_hash hog_ver
    cons_ver cons_hash libs vers hashes ext_names ext_hashes
    user_ip_repos user_ip_vers user_ip_hashes flavour {xml_ver ""} {xml_hash ""}
    {cheby_ver ""} {cheby_hash ""}
  } {
    Msg Info "Passing parameters/generics to project's top module..."
    # Read the project hog.conf once and reuse it for both the generic prefix
    # and the user-defined project generics
    set conf_file [file normalize "$repo_path/Top/$design/hog.conf"]
    set hog_properties [dict create]
    if {[file exists $conf_file]} {
      set hog_properties [Conf::Read $conf_file]
    } else {
      Msg Warning "File $conf_file not found."
    }
    set hog_prefix [GetHogGenericPrefixFromDict $hog_properties]
    if {$hog_prefix ne ""} {
      Msg Info "Using Hog generic prefix '$hog_prefix'"
    }
    set versions [dict create date $date time $timee commit $commit version $version \
      top_hash $top_hash top_ver $top_ver hog_hash $hog_hash hog_ver $hog_ver \
      cons_ver $cons_ver cons_hash $cons_hash libs $libs vers $vers hashes $hashes \
      ext_names $ext_names ext_hashes $ext_hashes \
      user_ip_repos $user_ip_repos user_ip_vers $user_ip_vers user_ip_hashes $user_ip_hashes \
      flavour $flavour xml_ver $xml_ver xml_hash $xml_hash cheby_ver $cheby_ver cheby_hash $cheby_hash]
    set generic_string [Join [Build $versions $hog_prefix]]

    # Dealing with project generics in Vivado
    if {[IsVivado] || [IsVitisClassic] || [IsVitisUnified]} {
      set prj_generics [GenericToSimulatorString [Utils::DictGet $hog_properties generics] "Vivado"]
      set generic_string "$prj_generics $generic_string"
    }

    # Dealing with custom Verilog `define macros from the [defines] section of hog.conf
    WriteDefines $design

    # Extract the generics from the top level source file
    if {[IsXilinx]} {
      # Top File can be retrieved only at creation time or in ISE
      if {$mode == "create" || [IsISE]} {
        set top_file [GetTopFile]
        set top_name [GetTopModule]
        if {[file exists $top_file]} {
          set generics [GetFileGenerics $top_file $top_name]

          Msg Debug "Found top level generics $generics in $top_file"

          set filtered_generic_string ""

          foreach generic_to_set [split [string trim $generic_string]] {
            set key [lindex [split $generic_to_set "="] 0]
            if {[dict exists $generics $key]} {
              Msg Debug "Hog generic $key found in $top_name"
              lappend filtered_generic_string "$generic_to_set"
            } else {
              Msg Warning "Generic $key is passed by Hog but is NOT present in $top_name."
            }
          }

          # only filter in ISE
          if {[IsISE]} {
            set generic_string $filtered_generic_string
          }
        }
      }

      set_property generic $generic_string [current_fileset]
      Msg Info "Setting parameters/generics..."
      Msg Debug "Detailed parameters/generics: $generic_string"


      if {[IsVivado]} {
        # Dealing with project generics in Simulators
        set simulator [get_property target_simulator [current_project]]
        if {$mode == "create"} {
          SetGenericsSimulation $repo_path $design $simulator
        }

        WriteGenericsToBdIPs $mode $repo_path $design $generic_string
      }
    } elseif {[IsSynplify]} {
      Msg Info "Setting Synplify parameters/generics one by one..."
      foreach generic $generic_string {
        Msg Debug "Setting Synplify generic: $generic"
        set_option -hdl_param -set "$generic"
      }
    } elseif {[IsDiamond]} {
      Msg Info "Setting Diamond parameters/generics one by one..."
      prj_impl option -impl Implementation0 HDL_PARAM "$generic_string"
    } elseif {[IsVitisClassic] || [IsVitisUnified]} {
      if {[catch {set ws_apps [app list -dict]}]} {set ws_apps ""}

      foreach app_name [dict keys $ws_apps] {
        set defined_symbols [app config -name $app_name -get define-compiler-symbols]
        foreach generic_to_set [split [string trim $generic_string]] {
          set key [lindex [split $generic_to_set "="] 0]
          set value [lindex [split $generic_to_set "="] 1]
          if {[string match "32'h*" $value]} {
            set value [string map {"32'h" "0x"} $value]
          }

          foreach symbol [split $defined_symbols ";"] {
            if {[string match "$key=*" $symbol]} {
              Msg Debug "Generic $key found in $app_name, removing it..."
              app config -name $app_name -remove define-compiler-symbols "$symbol"
            }
          }

          Msg Info "Setting Vitis parameters/generics for app $app_name: $key=$value"
          app config -name $app_name define-compiler-symbols "$key=$value"
        }
      }
    }
  }
}