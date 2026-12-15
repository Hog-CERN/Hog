namespace eval Git {

  # @brief Returns the common child of two git commits
  #
  # @param[in] SHA1 The first commit
  # @param[in] SHA2 The second commit
  proc FindCommonChild {SHA1 SHA2} {
    # Get the list of all commits in the repository
    set commits [Git::Run {log --oneline --merges}]
    set ancestor 0
    # Iterate over each commit
    foreach line [split $commits "\n"] {
      set commit [lindex [split $line] 0]

      # Check if both SHA1 and SHA2 are ancestors of the commit
      if {[IsCommitAncestor $SHA1 $commit] && [IsCommitAncestor $SHA2 $commit]} {
        set ancestor $commit
        break
      }
    }
    return $ancestor
  }

  # Find repo root by walking up from a start dir until we see Top/ and Projects/.
  # For absolute paths we do not normalize, so the path form is preserved and [file exists]
  # sees the same view as the script was loaded from.
  proc FindRepoRoot {start_dir} {
    if {[file pathtype $start_dir] eq "relative"} {
      set dir [file normalize [file join [pwd] $start_dir]]
    } else {
      set dir $start_dir
    }
    while {1} {
      if {[file exists [file join $dir Top]] && [file exists [file join $dir Projects]]} {
        return $dir
      }
      set parent [file dirname $dir]
      if {$parent eq $dir} {
        return ""
      }
      set dir $parent
    }
  }

  ## Get the Date and time of a commit (or current time if Git < 2.9.3)
  #
  #  @param[in]    commit The commit
  proc GetCommitDateAndTime {commit} {
    set clock_seconds [clock seconds]

    if {[Git::CheckVersion 2.9.3]} {
      set date [Git::Run "log -1 --format=%cd --date=format:%d%m%Y $commit"]
      set timee [Git::Run "log -1 --format=%cd --date=format:00%H%M%S $commit"]
    } else {
      Msg Warning "Found Git version older than 2.9.3. Using current date and time instead of commit time."
      set date [clock format $clock_seconds -format {%d%m%Y}]
      set timee [clock format $clock_seconds -format {00%H%M%S}]
    }
    return [list $date $timee]
  }

  ## @brief Get a list of all modified the files matching then pattern
  #
  # @param[in] repo_path the path of the git repository
  # @param[in] pattern the pattern with wildcards that files should match
  #
  # @return    a list of all modified files matching the pattern
  #
  proc GetModifiedFiles {{repo_path "."} {pattern "."}} {
    set old_path [pwd]
    cd $repo_path
    set ret [Git::Run "ls-files --modified $pattern"]
    cd $old_path
    return $ret
  }

  ## @brief Get git SHA of a subset of list file
  #
  # @param[in] path the file/path or list of files/path the git SHA should be evaluated from. If is not set, use the current path
  #
  # @return         the value of the desired SHA
  #
  proc GetSHA {{path ""}} {
    set old_path [pwd]
    if {$path == ""} {
      lassign [Git::RunRet {log --format=%h --abbrev=7 -1}] status result
      if {$status == 0} {
        return [string tolower $result]
      } else {
        Msg Error "Something went wrong while finding the latest SHA. Does the repository have a commit?"
        exit 1
      }
    }

    # Get repository top level
    set repo_path [lindex [Git::Run {rev-parse --show-toplevel}] 0]
    cd $repo_path
    set paths {}
    # Retrieve the list of submodules in the repository
    foreach f $path {
      set file_in_module 0
      if {[file exists .gitmodules]} {
        lassign [Git::RunRet "config --file .gitmodules --get-regexp path"] status result
        if {$status == 0} {
          set submodules [split $result "\n"]
        } else {
          set submodules ""
          Msg Warning "Something went wrong while trying to find submodules: $result"
        }

        foreach mod $submodules {
          set module [lindex $mod 1]
          if {[string first "$repo_path/$module" $f] == 0} {
            # File is in a submodule. Append
            set file_in_module 1
            lappend paths "$module"
            break
          }
        }
      }
      if {$file_in_module == 0} {
        #File is not in a submodule
        lappend paths $f
      }
    }

    # paths are relative to the repo root, so git must run from there; restore cwd before returning
    lassign [Git::RunRet {log --format=%h --abbrev=7 -1} $paths] status result
    cd $old_path
    if {$status != 0} {
      Msg Error "Something went wrong while finding the latest SHA. Does the repository have a commit?"
      exit 1
    }
    return [string tolower $result]
  }

  # @brief Returns 1 if a commit is an ancestor of another, otherwise 0
  #
  # @param[in] ancestor The potential ancestor commit
  # @param[in] commit   The potential descendant commit
  proc IsCommitAncestor {ancestor commit} {
    lassign [Git::RunRet "merge-base --is-ancestor $ancestor $commit"] status result
    if {$status == 0} {
      return 1
    } else {
      return 0
    }
  }

  ## @brief Checks if file was committed into the repository
  #
  #
  #  @param[in] File: file name
  #
  #  @returns 1 if file was committed and 0 if file was not committed
  proc IsFileCommitted {File} {
    set Ret 1
    set currentDir [pwd]
    cd [file dirname [file normalize $File]]
    set GitLog [Git::Run ls-files [file tail $File]]
    if {$GitLog == ""} {
      Msg CriticalWarning "File [file normalize $File] is not in the git repository. Please add it with:\n git add [file normalize $File]\n"
      set Ret 0
    }
    cd $currentDir
    return $Ret
  }

  ## Reset files in the repository
  #
  #  @param[in]    reset_file a file containing a list of files separated by new lines or spaces (Hog-CI creates such a file in Projects/hog_reset_files)
  #
  #  @return       Nothing
  #
  proc ResetRepoFiles {reset_file} {
    if {[file exists $reset_file]} {
      Msg Info "Found $reset_file, opening it..."
      set fp [open $reset_file r]
      set wild_cards [lsearch -all -inline -not -regexp [split [read $fp] "\n"] "^ *$"]
      close $fp
      Msg Info "Found the following files/wild cards to restore if modified: $wild_cards..."
      foreach w $wild_cards {
        set mod_files [GetModifiedFiles "." $w]
        if {[llength $mod_files] > 0} {
          Msg Info "Found modified $w files: $mod_files, will restore them..."
          RestoreModifiedFiles "." $w
        } else {
          Msg Info "No modified $w files found."
        }
      }
    }
  }

  ## @brief Restore with checkout -- the files specified in pattern
  #
  # @param[in] repo_path the path of the git repository
  # @param[in] pattern the pattern with wildcards that files should match
  #
  proc RestoreModifiedFiles {{repo_path "."} {pattern "."}} {
    set old_path [pwd]
    cd $repo_path
    set ret [Git::Run checkout $pattern]
    cd $old_path
    return
  }

  ## @brief Handle git commands
  #
  #
  #  @param[in] command: the git command to be run including refs (branch, tags, sha, etc.), except files.
  #  @param[in] files: files given to git as argument. They will always be separated with -- to avoid weird accidents
  #
  #  @returns the output of the git command
  proc Run {command {files ""}} {
    lassign [Git::RunRet $command $files] ret result
    if {$ret != 0} {
      Msg Error "Code $ret returned by git running: $command -- $files"
    }

    return $result
  }

  ## @brief Handle git commands without causing an error if ret is not 0
  #
  # It can be used with lassign like this: lassign [GitRet \<git command\> \<possibly files\> ] ret result
  #
  #  @param[in] command: the git command to be run including refs (branch, tags, sha, etc.), except files.
  #  @param[in] files: files given to git as argument. They will always be separated with -- to avoid weird accidents
  # Sometimes you need to remove the --. To do that just set files to " "
  #
  #  @returns a list of 2 elements: the return value (0 if no error occurred) and the output of the git command
  proc RunRet {command {files ""}} {
    if {$files eq ""} {
      set ret [catch {exec -ignorestderr git {*}$command} result]
    } else {
      set ret [catch {exec -ignorestderr git {*}$command -- {*}$files} result]
    }
    return [list $ret $result]
  }

  ## @brief Check git version installed in this machine
  #
  # @param[in] target_version the version required by the current project
  #
  # @return Returns 1, if the system git version is greater or equal to the target
  proc CheckVersion {target_version} {
    set ver [split $target_version "."]
    set v [Git::Run {--version}]
    #Msg Info "Found Git version: $v"
    set current_ver [split [lindex $v 2] "."]
    set target [expr {[lindex $ver 0] * 100000 + [lindex $ver 1] * 100 + [lindex $ver 2]}]
    set current [expr {[lindex $current_ver 0] * 100000 + [lindex $current_ver 1] * 100 + [lindex $current_ver 2]}]
    return [expr {$target <= $current}]
  }


}


