namespace eval Conf {

  ## @brief Returns the description from the hog.conf file.
  # The description is the comment in the second line stripped of the hashes
  # If the description contains the word test, Test or TEST, then "test" is simply returned.
  # This is used to avoid printing them in ListProjects unless -all is specified
  #
  # @param[in] conf_file  the path to the hog.conf file
  #
  proc GetDescription {conf_file} {
    set f [open $conf_file "r"]
    set lines [split [read $f] "\n"]
    close $f
    set second_line [lindex $lines 1]


    if {![regexp {\#+ *(.+)} $second_line - description]} {
      set description ""
    }

    if {[regexp -all {test|Test|TEST} $description]} {
      set description "test"
    }

    return $description
  }

  ## @brief Gets custom generics from hog
  #
  # @param[in] proj_dir:    the top folder of the project
  # @return dict with generics
  #
  proc GetGenerics {proj_dir} {
    set generics_dict [dict create]
    set top_dir "Top/$proj_dir"
    set conf_file "$top_dir/hog.conf"
    set conf_index 0
    Msg Debug "Conf::GetGenerics called with proj_dir=$proj_dir, top_dir=$top_dir"

    if {[file exists $conf_file]} {
      set properties [Conf::Read [lindex [GetConfFiles $top_dir] $conf_index]]
      if {[dict exists $properties generics]} {
        set generics_dict [dict get $properties generics]
      }
    } else {
      Msg Warning "File $conf_file not found."
    }
    return $generics_dict
  }

  ## Get the configuration files to create a Hog project
  #
  #  @param[in] proj_dir: The project directory containing the conf file or the the tcl file
  #
  #  @return[in] the paths of hog.conf, sim.conf, pre-creation.tcl, post-creation.tcl,
  #              pre-rtl.tcl and post-rtl.tcl,
  #              followed by path patterns for all project pre/post hooks
  proc GetConfFiles {proj_dir} {
    Msg Debug "Conf::GetConfFiles called with proj_dir=$proj_dir"
    if {![file isdirectory $proj_dir]} {
      Msg Error "$proj_dir is supposed to be the top project directory"
      return -1
    }
    set conf_file [file normalize $proj_dir/hog.conf]
    set sim_file [file normalize $proj_dir/sim.conf]
    set pre_tcl [file normalize $proj_dir/pre-creation.tcl]
    set post_tcl [file normalize $proj_dir/post-creation.tcl]
    set pre_rtl [file normalize $proj_dir/pre-rtl.tcl]
    set post_rtl [file normalize $proj_dir/post-rtl.tcl]

    # Include all project hooks in version tracking, including deleted hooks.
    return [list $conf_file $sim_file $pre_tcl $post_tcl $pre_rtl $post_rtl \
                [file normalize $proj_dir/pre-*.tcl] \
                [file normalize $proj_dir/post-*.tcl]]
  }

  ## @brief Gets custom Verilog `define macros from hog.conf
  #
  # @param[in] proj_dir:    the top folder of the project
  # @return dict with defines
  #
  proc GetVerilogDefines {proj_dir} {
    set defines_dict [dict create]
    set top_dir "Top/$proj_dir"
    set conf_file "$top_dir/hog.conf"
    set conf_index 0
    Msg Debug "Conf::GetVerilogDefines called with proj_dir=$proj_dir, top_dir=$top_dir"

    if {[file exists $conf_file]} {
      set properties [Conf::Read [lindex [GetConfFiles $top_dir] $conf_index]]
      if {[dict exists $properties defines]} {
        set defines_dict [dict get $properties defines]
      }
    } else {
      Msg Warning "File $conf_file not found."
    }
    return $defines_dict
  }

  ## Get the IDE (Vivado,Quartus,PlanAhead,Libero) version from the conf file she-bang
  #
  #  @param[in]    conf_file The hog.conf file
  proc GetIDE {conf_file} {
    set f [open $conf_file "r"]
    set line [gets $f]
    close $f
    if {[regexp -all {^\# *(\w*) *(vitis_(?:classic|unified))? *(\d+\.\d+(?:\.\d+)?(?:\.\d+)?)?(_.*)? *$} $line dummy ide vitisflag version patch]} {
      if {[info exists vitisflag] && $vitisflag != ""} {
        set ide "${ide}_${vitisflag}"
      }

      if {[info exists version] && $version != ""} {
        set ver $version
      } else {
        set ver 0.0.0
      }
      # what shall we do with $patch? ignored for the time being
      set ret [list $ide $ver]
    } else {
      Msg CriticalWarning "The first line of hog.conf should be \#<IDE name> <version>, \
      where <IDE name>. is quartus, vivado, planahead, libero, diamond or ghdl, \
      and <version> the tool version, e.g. \#vivado 2020.2. Will assume vivado."
      set ret [list "vivado" "0.0.0"]
    }

    return $ret
  }

  ## @brief Gets MAX number of Threads property from property.conf file in Top/$proj_name directory.
  #
  # If property is not set returns default = 1
  #
  # @param[in] proj_dir:   the top folder of the project
  #
  # @return 1 if property is not set else the value of MaxThreads
  #
  proc GetMaxThreads {proj_dir} {
    set maxThreads 1
    if {[file exists $proj_dir/hog.conf]} {
      set properties [Conf::Read [lindex [GetConfFiles $proj_dir] 0]]
      if {[dict exists $properties parameters]} {
        set propDict [dict get $properties parameters]
        if {[dict exists $propDict MAX_THREADS]} {
          set maxThreads [dict get $propDict MAX_THREADS]
        }
      }
    } else {
      Msg Warning "File $proj_dir/hog.conf not found. Max threads will be set to default value 1"
    }
    return $maxThreads
  }

  ## @brief Gets all custom <simset>:generics from sim.conf
  #
  # @param[in] proj_dir:    the top folder of the project
  # @return nested dict with all <simset>:generics
  #
  proc GetSimsetGenerics {proj_dir} {
    set simsets_generics_dict [dict create]
    set top_dir "Top/$proj_dir"
    set conf_file "$top_dir/sim.conf"
    set conf_index 1

    if {[file exists $conf_file]} {
      set properties [Conf::Read [lindex [GetConfFiles $top_dir] $conf_index]]
      # Filter the dictionary for keys ending with ":generics"
      set simsets_generics_dict [dict filter $properties key *:generics]
    } else {
      Msg Warning "File $conf_file not found."
    }
    return $simsets_generics_dict
  }

  ## Read a property configuration file and returns a dictionary
  #
  #  @param[in]    file_name the configuration file
  #
  #  @return       The dictionary
  #
  proc Read {file_name} {
    if {[catch {package require inifile 0.2.3} ERROR]} {
      Msg Error "Could not find inifile package version 0.2.3 or higher.\n
      To use ghdl, libero or diamond with Hog, you need to install the tcllib package\n
      You can install it with 'sudo apt install tcllib' on Debian/Ubuntu or 'sudo dnf install tcllib' on Fedora/RedHat/CentOs."
    }

    ::ini::commentchar "#"
    set f [::ini::open $file_name]
    set properties [dict create]
    foreach sec [::ini::sections $f] {
      set new_sec $sec
      if {$new_sec == "files"} {
        continue
      }
      set key_pairs [::ini::get $f $sec]
      #manipulate strings here:
      regsub -all {\{\"} $key_pairs "\{" key_pairs
      regsub -all {\"\}} $key_pairs "\}" key_pairs
      #" VSCode comment
      dict set properties $new_sec [dict create {*}$key_pairs]
    }

    ::ini::close $f

    return $properties
  }

  ## @brief Write a property configuration file from a dictionary
  #
  #  @param[in]    file_name the configuration file
  #  @param[in]    config the configuration dictionary
  #  @param[in]    comment comment to add at the beginning of configuration file
  #
  #
  proc Write {file_name config {comment ""}} {
    if {[catch {package require inifile 0.2.3} ERROR]} {
      puts "$ERROR\n If you are running this script on tclsh, you can fix this by installing 'tcllib'"
      return 1
    }

    ::ini::commentchar "#"
    set f [::ini::open $file_name w]

    foreach sec [dict keys $config] {
      set section [dict get $config $sec]
      dict for {p v} $section {
        if {[string trim $v] == ""} {
          Msg Warning "Property $p has empty value. Skipping..."
          continue
        }
        ::ini::set $f $sec $p $v
      }
    }

    #write comment before the first section (first line of file)
    if {![string equal "$comment" ""]} {
      ::ini::comment $f [lindex [::ini::sections $f] 0] "" $comment
      set hog_header "Generated by Hog on [clock format [clock seconds] -format "%Y-%m-%d %H:%M:%S"]"
      ::ini::comment $f [lindex [::ini::sections $f] 0] "" $hog_header
    }
    ::ini::commit $f

    ::ini::close $f
  }
}
