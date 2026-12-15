namespace eval System {
  ## @brief Handle shell commands
  #
  # Usage Exec <command>
  #
  #  @param[in] args: the shell command
  #
  #  @returns the output of the command
  proc Execute {args} {
    lassign [ExecuteRet {*}$args] ret result
    if {$ret != 0} {
      Msg Error "Command [join $args] returned error code: $ret"
    }

    return $result
  }

  ## @brief Handle shell commands
  #
  # It can be used with lassign like this: lassign [ExecuteRet \<command\> ] ret result
  #
  #  @param[in] args: the shell command
  #
  #  @returns a list of 2 elements: the return value (0 if no error occurred) and the output of the command
  proc ExecuteRet {args} {
    if {[llength $args] == 0} {
      Msg CriticalWarning "No argument given"
      set ret -1
      set result ""
    } else {
      set ret [catch {exec -ignorestderr {*}$args} result]
    }
    return [list $ret $result]
  }

  ## @brief Run an external command using the user's shell environment.
  #
  # Inside Vivado, Tcl's exec can route Python scripts through Vivado's bundled
  # Python (missing deps such as PyYAML). Re-run via bash with Vivado Python env
  # cleared, and for .py tools call /usr/bin/python3 explicitly.
  #
  # Optional env HOG_PYTHON overrides the python command (full path or name).
  # Important: the bash -c script must be passed as ONE Tcl list element, otherwise
  # Tcl word-splits it and bash only runs the first token (e.g. bare `env`).
  proc ExecuteRetUserEnv {args} {
    global env
    if {![IsVivado]} {
      return [ExecuteRet {*}$args]
    }

    set run_args $args
    set tool [lindex $args 0]
    if {[regexp {\.py$} $tool]} {
      if {[info exists env(HOG_PYTHON)] && $env(HOG_PYTHON) ne ""} {
        set py $env(HOG_PYTHON)
      } else {
        set py /usr/bin/python3
      }
      set run_args [linsert $args 0 $py]
    }

    set quoted [list]
    foreach a $run_args {
      lappend quoted [ShellSingleQuote $a]
    }
    set inner [join $quoted { }]

    if {[OS] eq "windows"} {
      return [ExecuteRet {*}[list cmd /c $inner]]
    }

    # Vivado sets PYTHON/PYTHONPATH/PYTHONHOME to its bundled 3.8.3. Clear them
    # and put system bins first so cheby sees system packages (e.g. PyYAML).
    set cmd "env -u PYTHONHOME -u PYTHONPATH -u PYTHON \
  PATH=/usr/local/bin:/usr/bin:/bin:\$PATH $inner"
    return [ExecuteRet {*}[list /bin/bash -c $cmd]]
  }

  ## @brief Tries to find the coorrect command to be launched for curl
  #
  # @details If running in vivado shell you may need to unsed LD_LIBRARY_PATH befor running curl to avoid conflicts with vivado libraries.
  # This procedure tests curl if execution is correct returns "curl"
  # If execution fails tries to run env -u LD_LIBRARY_PATH curl --silent --show-error, and returns "env -u LD_LIBRARY_PATH curl --silent --show-error" on success.
  # If both fail returns "curl", this will most probably generate failures later
  proc GetCurl {{gitlab_url "https://gitlab.com"}} {
    if {[auto_execok curl] == ""} {
      Msg Warning "Cannot find a working curl invocation"
      return 0
    }

    if {[IsTclsh]} {
      set cmd [list curl --silent --show-error]
    } else {
      set cmd [list env -u LD_LIBRARY_PATH curl --silent --show-error]
    }

    if {![catch {exec {*}$cmd -I $gitlab_url}]} {
      return $cmd
    } else {
      Msg Warning "Impossible to contact $gitlab_url"
      return 0
    }
  }

  # @brief Import TCL Lib from an external installation for Libero, Synplify and Diamond
  proc ImportTclLib {} {
    global env
    if {[IsLibero] || [IsDiamond] || [IsSynplify]} {
      if {[info exists env(HOG_TCLLIB_PATH)]} {
        lappend ::auto_path $::env(HOG_TCLLIB_PATH)
        return 1
      } else {
        puts "ERROR: To run Hog with Microsemi Libero SoC or Lattice Diamond, you need to define the HOG_TCLLIB_PATH variable."
        return 0
      }
    }
  }

  ## @brief Return the operative system name
  proc OS {} {
    global tcl_platform
    return $tcl_platform(platform)
  }

  ## @brief Quote a string for a POSIX shell single-quoted literal.
  proc ShellSingleQuote {s} {
    return "'[string map {' '\\''} $s]'"
  }
}
