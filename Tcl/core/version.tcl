namespace eval Version {

  ## @brief 1 if USE_EXPERIMENTAL=1 and the new core is loaded (it is not in tclsh CI scripts or IDE hooks)
  proc UseCore {} {
    expr {[info exists ::env(USE_EXPERIMENTAL)] && $::env(USE_EXPERIMENTAL) eq "1"
          && [namespace exists ::Projects] && [namespace exists ::Repo]}
  }

  ## @brief Shadow check: compare the files GetHogFiles found with what the new core finds
  #
  # Legacy result is still the one used; this only warns, so the versions cannot change.
  # shortcut: compares file sets only, not library names; drop once the core result is used directly.
  #
  # @param[in] ext       the list-file extension, e.g. .src
  # @param[in] proj_dir  the project top directory (Top/<project>)
  # @param[in] repo_path the repository path
  # @param[in] legacy    the libraries dict returned by GetHogFiles -sha_mode
  proc CompareHogFiles {ext proj_dir repo_path legacy} {
    if {![UseCore]} { return }
    set old {}
    dict for {_ files} $legacy { foreach f $files { lappend old [file normalize $f] } }
    set name [Relative [file normalize $repo_path/Top] [file normalize $proj_dir]]
    if {[catch {
      set p [HogProjectObj::New $name $repo_path]
      Projects::LoadListFiles p "" "" [list $ext]
      set new [lmap f [Projects::SHAFiles $p] {file normalize $f}]
    } err]} {
      Msg CriticalWarning "New core could not read the $ext list files of $name: $err"
      return
    }
    set old [lsort -unique $old]
    set new [lsort -unique $new]
    set only_old {}
    set only_new {}
    foreach f $old { if {$f ni $new} { lappend only_old $f } }
    foreach f $new { if {$f ni $old} { lappend only_new $f } }
    if {[llength $only_old] || [llength $only_new]} {
      Msg CriticalWarning "Legacy and new core disagree on the $ext files of $name.\
        \n Only legacy: $only_old\n Only new core: $only_new"
    } else {
      Msg Debug "Legacy and new core agree on the $ext files of $name ([llength $old] files)."
    }
  }

  ## Get custom Hog describe for the project under investigation
  #
  #  @param[in] proj_dir    the top directory of the project (e.g. repo_path/Top/group/project)
  #  @param[in] repo_path   the main path of the repository
  #
  #  @return            the Hog describe of the project, with a "-dirty" suffix if the project files are not clean
  #
  proc GetHogDescribe {proj_dir {repo_path .}} {
    lassign [GetRepoVersions $proj_dir $repo_path] global_commit global_version
    if {$global_commit == 0} {
      # in case the repo is dirty, we use the last committed sha and add a -dirty suffix
      set new_sha "[string toupper [GetSHA]]"
      set suffix "-dirty"
    } else {
      set new_sha [string toupper $global_commit]
      set suffix ""
    }
    set describe "v[HexVersionToString $global_version]-$new_sha$suffix"
    return $describe
  }

  ## @brief Get git version and commit hash of a subset of files
  #
  # @param[in] path list file or path containing the subset of files whose latest commit hash will be returned
  #
  # @return  a list: the git SHA, the version in hex format
  #
  proc GetPathVersion {path {force_develop 0}} {
    set SHA [Git::GetSHA $path]
    #oldest tag containing SHA
    if {$SHA eq ""} {
      Msg CriticalWarning "Empty SHA found for ${path}. Commit to Git to resolve this warning."
    }
    set old_path [pwd]
    set p [lindex $path 0]
    if {[file isdirectory $p]} {
      cd $p
    } else {
      cd [file dirname $p]
    }
    set repo_path [Git {rev-parse --show-toplevel}]
    cd $old_path

    return [list [GetVerFromSHA $SHA $repo_path $force_develop] $SHA]
  }

  ## Get the project version
  #
  #  @param[in] proj_dir: The top folder of the project of which all the version must be calculated
  #  @param[in] repo_path: The top folder of the repository
  #  @param[in] ext_path: path for external libraries
  #  @param[in] sim: if enabled, check the version also for the simulation files
  #
  #  @return  returns the project version
  proc GetProjectVersion {proj_dir repo_path {ext_path ""} {sim 0}} {
    if {![file exists $proj_dir]} {
      Msg CriticalWarning "$proj_dir not found"
      return -1
    }
    set old_dir [pwd]
    cd $proj_dir

    #The latest version the repository
    lassign [Git::RunRet {describe --tags --abbrev=0 --match "v*"}] ret result
    if {$ret != 0} {
      Msg CriticalWarning "No Hog versioning tags (v*) in repo"
      return -1
    }

    set v_last [ExtractVersionFromTag $result]
    lassign [GetRepoVersions $proj_dir $repo_path $ext_path $sim] sha ver
    if {$sha == 0} {
      Msg Warning "Repository is not clean"
      cd $old_dir
      return -1
    }

    #The project version
    set v_proj [ExtractVersionFromTag v[HexVersionToString $ver]]
    set comp [CompareVersions $v_proj $v_last]
    Msg Debug "Project version $v_proj, latest tag $v_last"
    if {$comp == 1} {
      Msg Debug "The specified project was modified since official version."
      set ret 0
    } else {
      set ret v[HexVersionToString $ver]
    }

    if {$comp == 0} {
      Msg Info "The specified project was modified in the latest official version $ret"
    } elseif {$comp == -1} {
      Msg Info "The specified project was modified in a past official version $ret"
    }

    cd $old_dir
    return $ret
  }


  ## Get the versions for all libraries, submodules, etc. for a given project
  #
  #  @param[in] proj_dir: The project directory containing the conf file or the the tcl file
  #  @param[in] repo_path: top path of the repository
  #  @param[in] ext_path: path for external libraries
  #  @param[in] sim: if enabled, check the version also for the simulation files
  #
  #  @return  a list containing all the versions: global, top (hog.conf, pre and post tcl scripts, etc.), constraints,
  #           libraries, submodules, external, ipbus xml, user ip repos, cheby (hash and ver)
  proc GetRepoVersions {proj_dir repo_path {ext_path ""} {sim 0}} {
    global NOT_CLEAN_WARNED
    if {[catch {package require cmdline} ERROR]} {
      Msg Error "If you are running this script on tclsh, you can fix this by installing 'tcllib'"
      return 1
    }

    set old_path [pwd]
    set conf_files [GetConfFiles $proj_dir]

    # This will be the list of all the SHAs of this project, the most recent will be picked up as GLOBAL SHA
    set SHAs ""
    set versions ""

    # Hog submodule
    cd $repo_path

    # Append the SHA in which Hog submodule was changed, not the submodule SHA
    lappend SHAs [Git::GetSHA {Hog}]
    lappend versions [GetVerFromSHA $SHAs $repo_path]

    cd "$repo_path/Hog"
    if {[Git::Run {status --untracked-files=no  --porcelain}] eq ""} {
      Msg Debug "Hog submodule [pwd] clean."
      lassign [GetPathVersion ./] hog_ver hog_hash
    } else {
      Msg CriticalWarning "Hog submodule [pwd] not clean, commit hash will be set to 0."
      set hog_hash "0000000"
      set hog_ver "00000000"
    }

    cd $repo_path
    # Collect all project-relevant files; the clean check will be deferred until all files are known
    # set project_files $conf_files
    foreach conf_file $conf_files {
      if {[string match "$repo_path/*" $conf_file]} {
        set conf_file [string replace $conf_file 0 [string length $repo_path]]
      }
      lappend project_files $conf_file
    }

    lappend project_files Hog

    # Top project directory
    lassign [GetPathVersion [join $conf_files]] top_ver top_hash
    lappend SHAs $top_hash
    lappend versions $top_ver

    # Read list files
    set libs ""
    set vers ""
    set hashes ""
    # Specify sha_mode 1 for GetHogFiles to get all the files, including the list-files themselves
    lassign [GetHogFiles -list_files "*.src" -sha_mode "$proj_dir/list/" $repo_path] src_files dummy
    CompareHogFiles .src $proj_dir $repo_path $src_files
    dict for {f files} $src_files {
      # library names have a .src extension in values returned by GetHogFiles
      set name [file rootname [file tail $f]]
      if {[file ext $f] == ".oth"} {
        set name "OTHERS"
      }
      lassign [GetPathVersion $files] ver hash
      # Msg Info "Found source list file $f, version: $ver commit SHA: $hash"
      lappend libs $name
      lappend versions $ver
      lappend vers $ver
      lappend hashes $hash
      lappend SHAs $hash
      set relative_files ""
      foreach fil $files {
        if {[string match "$repo_path/*" $fil]} {
          set fil [string replace $fil 0 [string length $repo_path]]
        }
        lappend relative_files $fil
      }

      lappend project_files $f {*}$relative_files
    }

    # Read constraint list files
    set cons_hashes ""
    # Specify sha_mode 1 for GetHogFiles to get all the files, including the list-files themselves
    lassign [GetHogFiles -list_files "*.con" -sha_mode "$proj_dir/list/" $repo_path] cons_files dummy
    CompareHogFiles .con $proj_dir $repo_path $cons_files
    dict for {f files} $cons_files {
      #library names have a .con extension in values returned by GetHogFiles
      set name [file rootname [file tail $f]]
      lassign [GetPathVersion $files] ver hash
      #Msg Info "Found constraint list file $f, version: $ver commit SHA: $hash"
      if {$hash eq ""} {
        Msg CriticalWarning "Constraints file $f not found in Git."
      }
      lappend cons_hashes $hash
      lappend SHAs $hash
      lappend versions $ver
      set relative_files ""
      foreach fil $files {
        if {[string match "$repo_path/*" $fil]} {
          set fil [string replace $fil 0 [string length $repo_path]]
        }
        lappend relative_files $fil
      }
      lappend project_files $f {*}$relative_files
    }

    # Read simulation list files
    if {$sim == 1} {
      set sim_hashes ""
      # Specify sha_mode 1 for GetHogFiles to get all the files, including the list-files themselves
      lassign [GetHogFiles -list_files "*.sim" -sha_mode "$proj_dir/list/" $repo_path] sim_files dummy
      CompareHogFiles .sim $proj_dir $repo_path $sim_files
      dict for {f files} $sim_files {
        #library names have a .sim extension in values returned by GetHogFiles
        set name [file rootname [file tail $f]]
        lassign [GetPathVersion $files] ver hash
        #Msg Info "Found simulation list file $f, version: $ver commit SHA: $hash"
        lappend sim_hashes $hash
        lappend SHAs $hash
        lappend versions $ver
        set relative_files ""
        foreach fil $files {
          if {[string match "$repo_path/*" $fil]} {
            set fil [string replace $fil 0 [string length $repo_path]]
          }
          lappend relative_files $fil
        }
        lappend project_files $f {*}$relative_files
      }
    }


    #Of all the constraints we get the most recent
    if {[IsInList {} $cons_hashes]} {
      #" Fake comment for Visual Code Studio
      Msg CriticalWarning "No hashes found for constraints files (not in git)"
      set cons_hash ""
    } else {
      set cons_hash [string tolower [Git "log --format=%h -1 $cons_hashes"]]
    }
    set cons_ver [GetVerFromSHA $cons_hash $repo_path]
    #Msg Info "Among all the constraint list files, if more than one, the most recent version was chosen: $cons_ver commit SHA: $cons_hash"

    # Read external library files
    set ext_hashes ""
    set ext_files [glob -nocomplain "$proj_dir/list/*.ext"]
    set ext_names ""

    foreach f $ext_files {
      set name [file rootname [file tail $f]]
      set hash [GetSHA $f]
      #Msg Info "Found source file $f, commit SHA: $hash"
      lappend ext_names $name
      lappend ext_hashes $hash
      lappend SHAs $hash
      set ext_ver [GetVerFromSHA $hash $repo_path]
      lappend versions $ext_ver
      lappend project_files $f

      set fp [open $f r]
      set file_data [read $fp]
      close $fp
      set data [split $file_data "\n"]
      #Msg Info "Checking checksums of external library files in $f"
      foreach line $data {
        if {![regexp {^ *$} $line] & ![regexp {^ *\#} $line]} {
          #Exclude empty lines and comments
          set file_and_prop [regexp -all -inline {\S+} $line]
          set hdlfile [lindex $file_and_prop 0]
          set hdlfile $ext_path/$hdlfile
          if {[file exists $hdlfile]} {
            set hash [lindex $file_and_prop 1]
            set current_hash [Md5Sum $hdlfile]
            if {[string first $hash $current_hash] == -1} {
              Msg CriticalWarning "File $hdlfile has a wrong hash. Current checksum: $current_hash, expected: $hash"
            }
          }
        }
      }
    }

    # Ipbus XML
    if {[llength [glob -nocomplain $proj_dir/list/*.ipb]] > 0} {
      #Msg Info "Found IPbus XML list file, evaluating version and SHA of listed files..."
      lassign [GetHogFiles -list_files "*.ipb" -sha_mode "$proj_dir/list/" $repo_path] xml_files dummy
      CompareHogFiles .ipb $proj_dir $repo_path $xml_files
      set xml_source_files [dict get $xml_files "xml.ipb"]
      lassign [GetPathVersion $xml_source_files] xml_ver xml_hash
      lappend SHAs $xml_hash
      lappend versions $xml_ver
      set relative_files ""
      foreach fil $xml_source_files {
        if {[string match "$repo_path/*" $fil]} {
          set fil [string replace $fil 0 [string length $repo_path]]
        }
        lappend relative_files $fil
      }
      lappend project_files {*}[glob $proj_dir/list/*.ipb] {*}$relative_files
      #Msg Info "Found IPbus XML SHA: $xml_hash and version: $xml_ver."
    } else {
      Msg Debug "This project does not use IPbus XMLs"
      set xml_ver ""
      set xml_hash ""
    }

    # Cheby register-map sources
    if {[llength [glob -nocomplain $proj_dir/list/*.chb]] > 0} {
      lassign [GetHogFiles -list_files "*.chb" -sha_mode "$proj_dir/list/" $repo_path] cheby_files dummy
      if {[dict exists $cheby_files "cheby.chb"]} {
        set cheby_source_files [dict get $cheby_files "cheby.chb"]
        lassign [GetPathVersion $cheby_source_files] cheby_ver cheby_hash
        lappend SHAs $cheby_hash
        lappend versions $cheby_ver
        lappend project_files {*}[glob $proj_dir/list/*.chb] {*}$cheby_source_files
      } else {
        set cheby_ver ""
        set cheby_hash ""
      }
    } else {
      Msg Info "This project does not use Cheby register maps"
      set cheby_ver ""
      set cheby_hash ""
    }

    set user_ip_repos ""
    set user_ip_repo_hashes ""
    set user_ip_repo_vers ""
    # User IP Repository (Vivado only, hog.conf only)
    if {[file exists [lindex $conf_files 0]]} {
      set PROPERTIES [ReadConf [lindex $conf_files 0]]
      if {[dict exists $PROPERTIES main]} {
        set main [dict get $PROPERTIES main]
        dict for {p v} $main {
          if {[string tolower $p] == "ip_repo_paths"} {
            foreach repo $v {
              if {[file isdirectory "$repo_path/$repo"]} {
                set repo_file_list [glob -nocomplain "$repo_path/$repo/*"]
                if {[llength $repo_file_list] == 0} {
                  Msg Warning "IP_REPO_PATHS property set to $repo in hog.conf but directory is empty."
                } else {
                  lappend user_ip_repos "$repo_path/$repo"
                }
              }
            }
          }
        }
      }

      # For each defined IP repository get hash and version if directory exists and not empty
      foreach repo $user_ip_repos {
        if {[file isdirectory $repo]} {
          set repo_file_list [glob -nocomplain "$repo/*"]
          if {[llength $repo_file_list] != 0} {
            lassign [GetVer $repo] ver sha
            lappend user_ip_repo_hashes $sha
            lappend user_ip_repo_vers $ver
            lappend versions $ver
            lappend project_files $repo
          } else {
            Msg Warning "IP_REPO_PATHS property set to $repo in hog.conf but directory is empty."
          }
        } else {
          Msg Warning "IP_REPO_PATHS property set to $repo in hog.conf but directory does not exist."
        }
      }
    }

    cd $repo_path
    # Check cleanliness only for the files that belong to this project
    set dirty ""
    # if {[OS] == "windows"} {
    #   set chunk_size 10
    #   for {set i 0} {$i < [llength $project_files]} {incr i $chunk_size} {
    #     set chunk [lrange $project_files $i [expr {$i + $chunk_size - 1}]]
    #     append dirty [Git "status --untracked-files=no --porcelain" $chunk]
    #   }
    # } else {
    append dirty [Git "status --untracked-files=no --porcelain" $project_files]
    # }

    if {$dirty eq ""} {
      Msg Debug "Project-relevant files are clean."
      set clean 1
    } else {
      if {![info exists NOT_CLEAN_WARNED]} {
        Msg CriticalWarning "Project-relevant files not clean, commit hash and version will be set to 0."
        set NOT_CLEAN_WARNED 1
      }
      set clean 0
    }

    #The global SHA and ver is the most recent among everything
    if {$clean == 1} {
      set found 0
      while {$found == 0} {
        set global_commit [Git "log --topo-order --format=%h -1 --abbrev=7 $SHAs"]
        foreach sha $SHAs {
          set found 1
          if {![IsCommitAncestor $sha $global_commit]} {
            set common_child [FindCommonGitChild $global_commit $sha]
            if {$common_child == 0} {
              Msg CriticalWarning "The commit $sha is not an ancestor of the global commit $global_commit, which is OK. \
              But $sha and $global_commit do not have any common child, which is NOT OK. \
              This is probably do to a REBASE that is forbidden in Hog methodology as it changes git history. \
              Hog cannot guarantee the accuracy of the SHAs. \
              A way to fix this is to make a commit that touches all the projects in the repositories (e.g. change the Hog version), \
              but please do not rebase in the official branches in the future."
            } else {
              Msg Info "The commit $sha is not an ancestor of the global commit $global_commit, adding the first common child $common_child instead..."
              lappend SHAs $common_child
            }
            set found 0

            break
          }
        }
      }
      set global_version [FindNewestVersion $versions]
    } else {
      set global_commit "0000000"
      set global_version "00000000"
    }

    cd $old_path

    set top_hash [format %+07s $top_hash]
    set cons_hash [format %+07s $cons_hash]
    return [list $global_commit $global_version \
      $hog_hash $hog_ver $top_hash $top_ver \
      $libs $hashes $vers $cons_ver $cons_hash \
      $ext_names $ext_hashes $xml_hash $xml_ver \
      $user_ip_repos $user_ip_repo_hashes $user_ip_repo_vers \
      $cheby_hash $cheby_ver]
  }


  ## @brief Get git version and commit hash of a specific commit give the SHA
  #
  # @param[in] SHA the git SHA of the commit
  # @param[in] repo_path the path of the repository, this is used to open the Top/repo.conf file
  # @param[in] force_develop Force a tag for the develop branch (increase m)
  #
  # @return  a list: the git SHA, the version in hex format
  #
  proc GetVerFromSHA {SHA repo_path {force_develop 0}} {
    global NO_HOG_VER_TAG_WARNED
    if {$SHA eq ""} {
      Msg CriticalWarning "Empty SHA found"
      set ver "v0.0.0"
    } else {
      lassign [GitRet "tag --sort=creatordate --contain $SHA -l v*.*.* -l b*v*.*.*"] status result

      if {$status == 0} {
        if {[regexp {^ *$} $result]} {
          # We do not want the most recent tag, we want the biggest value
          lassign [GitRet "log --oneline --pretty=\"%d\""] status2 tag_list
          #Msg Status "List of all tags including $SHA: $tag_list."
          #cleanup the list and get only the tags
          set pattern {tag: v\d+\.\d+\.\d+}
          set real_tag_list {}
          foreach x $tag_list {
            set x_untrimmed [regexp -all -inline $pattern $x]
            regsub "tag: " $x_untrimmed "" x_trimmed
            set tt [lindex $x_trimmed 0]
            if {![string equal $tt ""]} {
              lappend real_tag_list $tt
              #puts "<$tt>"
            }
          }
          Msg Debug "Cleaned up list: $real_tag_list."
          # Sort the tags in version order
          set sorted_tags [lsort -decreasing -command CompareVersions $real_tag_list]

          Msg Debug "Sorted Tag list: $sorted_tags"
          # Select the newest tag in terms of number, not time
          set tag [lindex $sorted_tags 0]

          # Msg Debug "Chosen Tag $tag"
          set pattern {v\d+\.\d+\.\d+}
          if {![regexp $pattern $tag]} {
            if {![info exists NO_HOG_VER_TAG_WARNED]} {
              Msg CriticalWarning "No Hog version tags found in this repository."
              set NO_HOG_VER_TAG_WARNED 1
            }
            set ver v0.0.0
          } else {
            lassign [ExtractVersionFromTag $tag] M m p mr
            # Open repo.conf and check prefixes
            set repo_conf $repo_path/Top/repo.conf

            # Check if the develop/master scheme is used and where is the merge directed to
            # Default values
            set hotfix_prefix "hotfix/"
            set minor_prefix "minor_version/"
            set major_prefix "major_version/"
            set is_hotfix 0
            set enable_develop_branch $force_develop

            set branch_name [Git {rev-parse --abbrev-ref HEAD}]

            if {[file exists $repo_conf]} {
              set PROPERTIES [ReadConf $repo_conf]
              # [main] section
              if {[dict exists $PROPERTIES main]} {
                set mainDict [dict get $PROPERTIES main]

                # ENABLE_DEVELOP_ BRANCH property
                if {[dict exists $mainDict ENABLE_DEVELOP_BRANCH]} {
                  set enable_develop_branch [dict get $mainDict ENABLE_DEVELOP_BRANCH]
                }
                # More properties in [main] here ...
              }

              # [prefixes] section
              if {[dict exists $PROPERTIES prefixes]} {
                set prefixDict [dict get $PROPERTIES prefixes]

                if {[dict exists $prefixDict HOTFIX]} {
                  set hotfix_prefix [dict get $prefixDict HOTFIX]
                }
                if {[dict exists $prefixDict MINOR_VERSION]} {
                  set minor_prefix [dict get $prefixDict MINOR_VERSION]
                }
                if {[dict exists $prefixDict MAJOR_VERSION]} {
                  set major_prefix [dict get $prefixDict MAJOR_VERSION]
                }
                # More properties in [prefixes] here ...
              }
            }

            if {[string match "HEAD" $branch_name]} {
              Msg Debug "Detached HEAD detected - attempting to find branch name"

              # if the branch_name is HEAD (not a legal branch name btw)
              # then the branch has been checked out in a detached head state
              # this is a fallback condition to enable finding the branch name that the commit is linked too
              set log_refs [Git {show -s --pretty=%D HEAD}]
              set branch_list [split $log_refs ","]
              Msg Debug "list of possible branch refs $log_refs"

              # iterate over all possible refs and match against all prefix types
              # set branch name as matched prefix if and only if one match is found

              set match_count 0
              set match_prefixes [list $hotfix_prefix $minor_prefix $major_prefix]
              set prev_branch_name $branch_name

              foreach br $branch_list {
                foreach pr $match_prefixes {
                  if {[string match "$pr*" [string trim $br]]} {
                    set branch_name [string trim $br]
                    incr match_count 1
                  }
                }
              }

              if {!$match_count == 1} {
                set branch_name $prev_branch_name
                Msg Debug "Branch name not found. Using $branch_name"
              } else {
                Msg Debug "Branch name found: $branch_name"
              }
            }

            if {$enable_develop_branch == 1} {
              if {[string match "$hotfix_prefix*" $branch_name]} {
                set is_hotfix 1
              }
            }

            if {[string match "$major_prefix*" $branch_name]} {
              # If major prefix is used, we increase M regardless of anything else
              set version_level major
            } elseif {[string match "$minor_prefix*" $branch_name] || ($enable_develop_branch == 1 && $is_hotfix == 0)} {
              # This is tricky. We increase m if the minor prefix is used or if we are in develop mode and this IS NOT a hotfix
              set version_level minor
            } else {
              # This is even trickier... We increase p if no prefix is used AND we are not in develop mode or if we are in develop mode this IS a Hotfix
              set version_level patch
            }

            if {$M == -1} {
              Msg CriticalWarning "Tag $tag does not contain a Hog compatible version in this repository."
              exit
              #set ver v0.0.0
            } elseif {$mr == 0} {
              switch $version_level {
                minor {
                  incr m
                  set p 0
                }
                major {
                  incr M
                  set m 0
                  set p 0
                }
                default {
                  incr p
                }
              }
            } else {
              Msg Info "No tag contains $SHA, will use most recent tag $tag. As this is a candidate tag, the patch level will be kept at $p."
            }
            set ver v$M.$m.$p
          }
        } else {
          #The tag in $result contains the current SHA
          set vers [split $result "\n"]
          set ver [lindex $vers 0]
          foreach v $vers {
            if {[regexp {^v.*$} $v]} {
              set un_ver $ver
              set ver $v
              break
            }
          }
        }
      } else {
        Msg CriticalWarning "Error while trying to find tag for $SHA"
        set ver "v0.0.0"
      }
    }
    lassign [ExtractVersionFromTag $ver] M m c mr

    if {$mr > -1} {
      # Candidate tab
      set M [format %02X $M]
      set m [format %02X $m]
      set c [format %04X $c]
    } elseif {$M > -1} {
      # official tag
      set M [format %02X $M]
      set m [format %02X $m]
      set c [format %04X $c]
    } else {
      Msg Warning "Tag does not contain a properly formatted version: $ver"
      set M [format %02X 0]
      set m [format %02X 0]
      set c [format %04X 0]
    }

    return $M$m$c
  }
}