# HogProjectObj
#   project_name     tstr  - full path relative to Top/, e.g. "group/myproj"
#   project          tstr  - file tail (e.g. "myproj")
#   group_name       tstr  - directory group (file dirname of project_name)
#   design           tstr  - same as project_name (legacy compat)
#   project_path     tstr  - absolute path to Top/<project_name>
#   conf_path        tstr  - absolute path to hog.conf
#   list_path        tstr  - absolute path to the list/ directory
#   build_dir        tstr  - absolute path to Projects/<project_name>
#   top_name         tstr  - file rootname of project tail
#   synth_top_module tstr  - conventional RTL top ("top_<top_name>")
#   config           tdict - hog.conf sections (ide, parameters, generics…)
#   list_files       tlist - absolute paths to .src/.sim/.con/.ipb files
#   libraries        tlist - union of all library names across parsed files
#   filesets         tlist - union of all fileset names
#   project_files    tdict - path -> HogFileObj for every parsed source file
#   user             tdict - reserved for caller/tool metadata; Hog never writes here

namespace eval HogProjectObj {

  proc New {project_name {repo_path .} args} {
    set top_path  [file normalize [file join $repo_path Top]]
    set proj_path [file normalize [file join $top_path $project_name]]
    set top_name  [file rootname [file tail $project_name]]

    set p [tdict create \
      project_name     [tstr $project_name] \
      project          [tstr [file tail $project_name]] \
      group_name       [tstr [file dirname $project_name]] \
      design           [tstr $project_name] \
      project_path     [tstr $proj_path] \
      conf_path        [tstr [file normalize [file join $proj_path hog.conf]]] \
      list_path        [tstr [file normalize [file join $proj_path list]]] \
      build_dir        [tstr [file normalize [file join $repo_path Projects $project_name]]] \
      top_name         [tstr $top_name] \
      synth_top_module [tstr "top_${top_name}"] \
      tool             [tstr ""] \
      tool_version     [tstr ""] \
      config           [tdict create] \
      list_files       [tlist create] \
      libraries        [tlist create] \
      filesets         [tlist create] \
      project_files    [tdict create] \
      user             [tdict create] \
    ]
    if {[dict exists $args -config]}        { tdict set p config        [dict get $args -config] }
    if {[dict exists $args -user]}          { tdict set p user          [dict get $args -user] }
    if {[file exists [tdict getval $p conf_path]]} {
      lassign [Conf::GetIDE [tdict getval $p conf_path]] tool tool_version
      tdict set p tool [string tolower $tool]
      tdict set p tool_version $tool_version
      lassign [Conf::GetConfFiles $proj_path] conf_file sim_file pre_file post_file pre_rtl_file post_rtl_file
      tdict set p config sim_file [tstr $sim_file]
      tdict set p config pre_creation_file [tstr $pre_file]
      tdict set p config post_creation_file [tstr $post_file]
      tdict set p config pre_rtl_file [tstr $pre_rtl_file]
      tdict set p config post_rtl_file [tstr $post_rtl_file]
      set description [Conf::GetDescription [tdict getval $p conf_path]]
      tdict set p config description [tstr $description]
    }

    set flavour [Projects::GetProjectFlavour $project_name]
    tdict set p config flavour [tstr $flavour]
    set verilog_defines [Conf::GetVerilogDefines $project_name]
    tdict set p config verilog_defines [tdict create {*}$verilog_defines]

    if {[file exists [tdict getval $p conf_path]]} {
      set PROPERTIES [Conf::Read [tdict getval $p conf_path]]
      dict for {section content} $PROPERTIES {
        dict for {key val} $content {
          Msg Debug "Setting property $key to $val for section $section"
          tdict set p config $section $key $val
        }
      }
    }

    set generics [Conf::GetGenerics $project_name]
    tdict set p config generics [tdict create {*}$generics]
    # simset generics live in the [generics] section of each .sim list file
    # simsets (simulator, properties, generics, hog) from the .sim list files; ghdl ones are a separate query
    set simsets [tdict create]
    foreach ghdl {0 1} {
      dict for {name s} [ListFile::GetSimSets $project_name $repo_path "" $ghdl] {
        tdict set simsets $name simulator [tstr [Utils::DictGet $s simulator]]
        foreach sec {properties generics hog} {
          tdict set simsets $name $sec [tdict create {*}[Utils::DictGet $s $sec]]
        }
      }
    }
    tdict set p simsets $simsets

    # tdict set p config simset_generics $simset_generics
    return $p
  }

}


namespace eval Projects {

  # Load a project from disk — reads hog.conf and returns a HogProjectObj.
  proc CreateHogProject {project_name {repo_path .}} {
    set proj [HogProjectObj::New $project_name $repo_path]
    return $proj
  }

  ## @brief The files the IDE project actually contains, as a HogProjectObj
  proc FromIde {project_name} {
    set ide [HogProjectObj::New $project_name [Repo::Get repo_path]]
    lassign [[ActiveTool::CurrentTool]::ExtractProjectFiles] libraries properties filesets
    AddFromDicts ide $libraries $properties $filesets
    return $ide
  }

  # Return a tdict of all projects in the repo (project_name → HogProjectObj).
  proc GetAll {{repo_path .}} {
    set top_path [file normalize $repo_path/Top]
    set ret [tdict create]
    foreach conf [lsort [Utils::FindFiles $top_path hog.conf]] {
      set name [Utils::Relative $top_path [file dirname $conf]]
      if {[catch {CreateHogProject $name $repo_path} proj]} {
        Msg Warning "Skipping project $name, its configuration is wrong: $proj"
      } else {
        tdict set ret $name $proj
      }
    }
    return $ret
  }



  ## @brief Populate list_files, libraries, filesets and project_files of a project from its list files
  #  @details Adapter over the legacy GetHogFiles, so the new core reads list files exactly like the
  #  legacy launcher: same files, library names, filesets and SHA. Each file becomes a HogFileObj
  #  whose properties are typed by the ListFile codecs (e.g. VHDL std, IPbus generated_vhd).
  #  Mutates the project in place, so list files are only read for the projects that need them.
  #  @param[in,out] hog_projectVar the name of the variable holding the HogProjectObj
  #  @param[in]     ext_path       the path of the external libraries; .ext list files are skipped if empty
  #  @param[in]     exts           the list-file extensions to read
  proc LoadListFiles {hog_projectVar {ext_path ""} {exts {.src .con .sim .ext .ipb}}} {
    # We need this to retrieve the project object from the variable name
    upvar 1 $hog_projectVar p
    set list_path [tdict getval $p list_path]
    set repo_path [Repo::Get repo_path]
    set tool      [tdict getval $p tool]

    if {$ext_path eq "" && ".ext" in $exts} {
      if {[llength [glob -nocomplain -directory $list_path *.ext]]} {
        Msg Warning "Skipping the .ext list files of [tdict getval $p project_name]: no ext_path provided."
      }
      set exts [lsearch -all -inline -not -exact $exts .ext]
    }
    # GetHogFiles reads every list file when given an empty pattern
    if {[llength $exts] == 0} { return }
    set pattern [join $exts ,]

    lassign [ListFile::GetHogFiles -tool $tool -list_files $pattern -ext_path $ext_path "$list_path/" $repo_path] \
      libraries properties filesets

    AddFromDicts p $libraries $properties $filesets

    # In SHA mode GetHogFiles also returns every list file it opened, nested ones included
    lassign [ListFile::GetHogFiles -tool $tool -list_files $pattern -sha_mode -ext_path $ext_path "$list_path/" $repo_path] sha_libraries
    set lf_list [tdict get $p list_files]
    dict for {_ files} $sha_libraries {
      foreach f $files {
        set f [file normalize $f]
        if {[file extension $f] in {.src .con .sim .ext .ipb .chb} && ![tlist elemExists $lf_list $f]} {
          tlist append lf_list [tstr $f]
        }
      }
    }
    tdict set p list_files $lf_list
  }

  ## @brief Add files to a project from the three dicts GetHogFiles returns
  #  @details Each file becomes a HogFileObj whose properties are typed by the ListFile codecs, so
  #  files read from list files and from an IDE project (in the same format) compare equal.
  #  @param[in,out] hog_projectVar the name of the variable holding the HogProjectObj
  #  @param[in]     libraries      library name (e.g. lib.src) -> list of files
  #  @param[in]     properties     file -> list of property tokens
  #  @param[in]     filesets       fileset name -> list of libraries
  proc AddFromDicts {hog_projectVar libraries properties filesets} {
    upvar 1 $hog_projectVar p
    set tool [tdict getval $p tool]

    set lib_filesets [dict create]
    dict for {fs libs} $filesets {
      foreach lib $libs { dict lappend lib_filesets $lib $fs }
    }

    dict for {lib files} $libraries {
      set list_ext [file extension $lib]
      set file_lib [file rootname $lib]
      set fsets    [Utils::DictGet $lib_filesets $lib]
      if {$fsets eq ""} {
        # Libraries not coming from a list file (HLS components declared in hog.conf) have no fileset
        set fsets [expr {$list_ext eq ".con" ? "constrs_1" : $list_ext eq ".sim" ? $file_lib : "sources_1"}]
      }
      foreach f $files {
        foreach fs $fsets {
          set hog_file [ListFile::Codec::Decode $f $list_ext $file_lib $fs [Utils::DictGet $properties $f] $tool]
          tdict set hog_file libraries [tlist createstr $lib]
          _AddFile p $hog_file
        }
      }
    }
  }

  # Merge a HogFileObj into the project's libraries/filesets/project_files.
  proc _AddFile {hog_projectVar hog_file} {
    upvar 1 $hog_projectVar p

    set path  [tobj value [tdict get $hog_file path]]
    set libs  [tdict get $p libraries]
    set fsets [tdict get $p filesets]
    set files [tdict get $p project_files]

    tlist foreach lib [tdict get $hog_file libraries] {
      if {![tlist elemExists $libs [tobj value $lib]]} { tlist append libs $lib }
    }
    tlist foreach fs [tdict get $hog_file filesets] {
      if {![tlist elemExists $fsets [tobj value $fs]]} { tlist append fsets $fs }
    }

    if {[tdict exists $files $path]} {
      set existing [tdict get $files $path]
      ListFile::HogFileObj::Merge existing $hog_file
      tdict set files $path $existing
    } else {
      tdict set files $path $hog_file
    }

    tdict set p libraries     $libs
    tdict set p filesets      $fsets
    tdict set p project_files $files
  }

  # @brief Check if a Hog project exists, and if it exists returns the conf file
  # if it doesnt returns 0
  #
  # @brief project   The project name
  # @brief repo_path The main path of the git repository
  proc Exists {project {repo_path .}} {
    set projects [GetAll $repo_path]
    if {[tdict exists $projects $project]} {
      return [tdict get $projects $project]
    } else {
      Msg Warning "Project not found. Available projects in $repo_path are"
      PrintAll $projects
      Msg Error "Project $project not found in repository $repo_path"
      return 1
    }
  }

  ## Returns the group name from the project directory
  #
  #  @param[in]    proj_dir project directory
  #  @param[in]    repo_dir repository directory
  #
  #  @return       the group name without initial and final slashes
  #
  proc GetGroupName {proj_dir repo_dir} {
    if {[regexp {^(.*)/(Top|Projects)/+(.*?)/*$} $proj_dir dummy possible_repo_dir proj_or_top dir]} {
      # The Top or Project folder is in the root of a the git repository
      if {[file normalize $repo_dir] eq [file normalize $possible_repo_dir]} {
        set group [file dir $dir]
        if {$group == "."} {
          set group ""
        }
      } else {
        # The Top or Project folder is NOT in the root of a git repository
        Msg Warning "Project directory $proj_dir seems to be in $possible_repo_dir which is not a the main Git repository $repo_dir."
      }
    } else {
      Msg Warning "Could not parse project directory $proj_dir"
      set group ""
    }
    return $group
  }

  # Query a loaded HogProjectObj's project_files with optional regex filters.
  #
  # Options:
  #   -library <regex>  match files whose library name matches regex
  #   -fileset <regex>  match files whose fileset name matches regex
  #   -file    <regex>  match files whose absolute path matches regex
  #   -symlinks <bool>  if 1 (default), append symlink_target paths (-as paths only)
  #   -as paths|objects return a list of path strings (default) or HogFileObj tdicts
  proc GetProjectFiles {hog_project args} {
    set lib_pat  [expr {[dict exists $args -library]  ? [dict get $args -library]  : ""}]
    set fs_pat   [expr {[dict exists $args -fileset]  ? [dict get $args -fileset]  : ""}]
    set file_pat [expr {[dict exists $args -file]     ? [dict get $args -file]     : ""}]
    set symlinks [expr {[dict exists $args -symlinks] ? [dict get $args -symlinks] : 1}]
    set as       [expr {[dict exists $args -as]       ? [dict get $args -as]       : "objects"}]

    # -as: objects (list of typed file objects, default), tdict (path -> typed
    # file object), dict (path -> plain Tcl dict, for tool code), or paths.
    set result [expr {$as eq "tdict" ? [tdict create] : {}}]
    tdict for {fp hog_file} [tdict get $hog_project project_files] {
      if {$lib_pat ne ""} {
        set ok 0
        tlist foreach lib [tdict get $hog_file libraries] {
          if {[regexp -- $lib_pat [tobj value $lib]]} { set ok 1; break }
        }
        if {!$ok} { continue }
      }
      if {$fs_pat ne ""} {
        set ok 0
        tlist foreach fs [tdict get $hog_file filesets] {
          if {[regexp -- $fs_pat [tobj value $fs]]} { set ok 1; break }
        }
        if {!$ok} { continue }
      }
      if {$file_pat ne "" && ![regexp -- $file_pat $fp]} { continue }

      if {$as eq "tdict"} {
        tdict set result $fp $hog_file
      } elseif {$as eq "dict"} {
        dict set result $fp [tnative $hog_file]
      } elseif {$as eq "objects"} {
        lappend result $hog_file
      } else {
        lappend result $fp
        if {$symlinks} {
          set target [tdict getval $hog_file symlink_target]
          if {$target ne ""} { lappend result $target }
        }
      }
    }
    return $result
  }

  ## Get the Project flavour
  #
  #  @param[in]    proj_name The project name
  proc GetProjectFlavour {proj_name} {
    # Calculating flavour if any
    set flavour [string map {. ""} [file extension $proj_name]]
    if {$flavour != ""} {
      if {[string is integer $flavour]} {
        Msg Info "Project $proj_name has flavour = $flavour, the generic variable FLAVOUR will be set to $flavour"
      } else {
        Msg Warning "Project name has a unexpected non numeric extension, flavour will be set to -1"
        set flavour -1
      }
    } else {
      set flavour -1
    }
    return $flavour
  }

  ## @brief Print the projects with their IDE and description, grouped by folder
  #  @param[in] projects tdict name -> HogProjectObj (from GetAll)
  #  @param[in] all      if 0, skip projects whose description marks them as tests
  proc PrintAll {projects {all 1}} {
    set g ""
    tdict for {name p} $projects {
      set desc [tdict getval $p config description]
      if {!$all && $desc eq "test"} { continue }
      set desc [expr {$desc eq "test" ? " - Test project" : $desc ne "" ? " - $desc" : ""}]
      if {[file dirname $name] ne $g} { set g [file dirname $name]; Msg Status "" }
      Msg Status "$name ([tdict getval $p tool] [tdict getval $p tool_version])$desc"
    }
  }

  # All tracked paths for SHA computation: list files (+ their symlink targets)
  # plus all project_files
  proc SHAFiles {hog_project} {
    set paths {}
    tlist foreachval lf [tdict get $hog_project list_files] {
      lappend paths $lf
      if {[file exists $lf] && [file type $lf] eq "link"} {
        lappend paths [Utils::GetLinkedFile $lf]
      }
    }
    lappend paths {*}[GetProjectFiles $hog_project -as paths]
    return $paths
  }
}
