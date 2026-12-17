namespace eval RemoteStorage {

    ## @brief Handle eos commands
    #
    # It can be used with lassign like this: lassign [eos \<eos command\> ] ret result
    #
    #  @param[in] command: the EOS command to be run, e.g. ls, cp, mv, rm
    #  @param[in] attempt: (default 0) how many times the command should be attempted in case of failure
    #
    #  @returns a list of 2 elements: the return value (0 if no error occurred) and the output of the EOS command
    proc Eos {command {attempt 1}} {
    global env
    if {![info exists env(EOS_MGM_URL)]} {
        Msg Warning "Environment variable EOS_MGM_URL not set, setting it to default value root://eosuser.cern.ch"
        set ::env(EOS_MGM_URL) "root://eosuser.cern.ch"
    }
    if {$attempt < 1} {
        Msg Warning "The value of attempt should be 1 or more, not $attempt, setting it to 1 as default"
        set attempt 1
    }
    for {set i 0} {$i < $attempt} {incr i} {
        set ret [catch {exec -ignorestderr eos {*}$command} result]
        if {$ret == 0} {
        break
        } else {
        if {$attempt > 1} {
            set wait [expr {1 + int(rand() * 29)}]
            Msg Warning "Command $command failed ($i/$attempt): $result, trying again in $wait seconds..."
            after [expr {$wait * 1000}]
        }
        }
    }
    return [list $ret $result]
  }

  ## @brief Check if a file is present in an Rclone remote repository
  #
  # The output of rclone is captured rather than printed, so that the error messages that rclone
  # emits when the file (or its parent directory) is not there do not pollute the Hog log.
  # Any other rclone failure (e.g. wrong credentials, unreachable remote) is reported instead.
  #
  # @param[in] remote_file: the full rclone path of the file to look for
  # @param[in] config_path: the rclone configuration file to be used
  #
  # @return 1 if the file exists, 0 if it does not exist or if rclone could not be run
  proc RcloneFileExists {remote_file config_path} {
    if {[catch {exec rclone ls $remote_file --config $config_path 2>@1} result opt] == 0} {
      return 1
    }
    # rclone exits with 3 (directory not found) or 4 (file not found) when the file is simply not there
    set rclone_ret [lindex [dict get $opt -errorcode] end]
    if {$rclone_ret ne "3" && $rclone_ret ne "4"} {
      Msg CriticalWarning "Could not check if $remote_file is in the Rclone repository: $result"
    } else {
      Msg Debug "$remote_file not found in the Rclone repository (rclone exit code $rclone_ret)."
    }
    return 0
  }

  ## @brief Check the settings for the remote IP path. It checks if the path is on EOS or Rclone and if the necessary tools are available.
  # @param[in] repo_path The path to the repository
  # @param[in] ip_path The path to the remote IP repository
  #
  # @return A list with the following elements:
  # 1. on_eos: 1 if the path is on EOS, 0 otherwise
  # 2. on_rclone: 1 if the path is on Rclone, 0 otherwise
  # 3. config_path: The path to the rclone config file if on Rclone
  proc CheckRemoteIpPath {repo_path ip_path} {
    global env
    set on_eos 0
    set on_rclone 0
    set config_path ""
    set old_path [pwd]
    cd $repo_path

    if {[regexp {^[^/]+:} $ip_path]} {
      # Rclone path (e.g., dropbox:Project/IPs or eos:user/d/dcieri/...)
      set on_rclone 1
      # Check if rclone is available
      lassign [System::ExecuteRet rclone --version] rclone_ret rclone_ver
      if {$rclone_ret != 0} {
        Msg Warning "Rclone path specified but rclone not found or failed: $rclone_ver"
        cd $old_path
        return [list 0 0 0 ""]
      } else {
        Msg Info "IP remote directory path, on Rclone, is set to: $ip_path"
        # Check if RCLONE_CONFIG environment variable is set, if not set it to the default path
        if {[info exists env(HOG_RCLONE_CONFIG)]} {
          Msg Info "Using rclone config from environment variable HOG_RCLONE_CONFIG: $env(HOG_RCLONE_CONFIG)"
          set config_path $env(HOG_RCLONE_CONFIG)
        } else {
          set config_path "/dev/null"
          Msg Info "Environment variable HOG_RCLONE_CONFIG not set, using rclone environmental variables..."
        }

        set remote_name "[lindex [split $ip_path ":"] 0]:"
        lassign [System::ExecuteRet rclone listremotes --config $config_path] rclone_list_ret remotes
        if {$rclone_list_ret != 0} {
          Msg Warning "Could not list rclone remotes: $remotes"
          cd $old_path
          return [list 0 0 0 ""]
        } else {
          if {![Utils::IsInList $remote_name $remotes]} {
            Msg Warning "Rclone remote $remote_name not found among available remotes: $remotes"
            cd $old_path
            return [list 0 0 0 ""]
          }
        }
      }
    } elseif {[string first "/eos/" $ip_path] == 0} {
      # IP Path is on EOS
      # Check if kinit is done
      if {!([info exists ::env(ENABLE_EOS)] && $::env(ENABLE_EOS) == 1)} {
        Msg Warning "IP remote directory path is on EOS but kinit was not successfull or not done. I will not copy IPs from/to EOS."
        cd $old_path
        return [list 0 0 0 ""]
      }
      # Check if eos is mounted
      if {[file isdirectory $ip_path]} {
        Msg Info "Eos is mounted in the current machine. Treating it as a normal directory..."
      } else {
        set on_eos 1
        lassign [Eos "ls $ip_path"] ret result
        if {$ret != 0} {
          Msg Warning "Could not run ls for for EOS path: $ip_path (error: $result). \
          Either the drectory does not exist or there are (temporary) problem with EOS."
          cd $old_path
          return [list 0 0 0 ""]
        } else {
          Msg Info "IP remote directory path, on EOS, is set to: $ip_path"
        }
      }
    } else {
      file mkdir $ip_path
    }

    cd $old_path
    return [list 1 $on_eos $on_rclone $config_path]
  }

  ## @brief Check a remote IP path and return a handle for the transfer procs below
  #
  # @param[in] repo_path The path to the repository
  # @param[in] ip_path   The remote IP path: an rclone remote (name:path), an EOS path (/eos/...) or a directory
  #
  # @return a dict {kind rclone|eos|local path <ip_path> config <rclone config>}, or "" if the path cannot be used
  proc Open {repo_path ip_path} {
    lassign [CheckRemoteIpPath $repo_path $ip_path] ready on_eos on_rclone config
    if {!$ready} { return "" }
    return [dict create kind [expr {$on_rclone ? "rclone" : $on_eos ? "eos" : "local"}] path $ip_path config $config]
  }

  ## @brief Check if a file exists in a remote storage
  # @param[in] remote the handle from Open
  # @param[in] name   the file name, relative to the remote path
  # @return 1 if the file exists, 0 otherwise
  proc Exists {remote name} {
    set f [dict get $remote path]/$name
    switch [dict get $remote kind] {
      rclone  { return [RcloneFileExists $f [dict get $remote config]] }
      eos     { return [expr {[lindex [Eos "ls $f"] 0] == 0}] }
      default { return [file exists $f] }
    }
  }

  ## @brief Copy a local file to a remote storage, keeping its name
  # @param[in] remote     the handle from Open
  # @param[in] local_file the file to copy
  # @return a list: the return value (0 if no error occurred) and the error message
  proc Put {remote local_file} {
    set root [dict get $remote path]
    switch [dict get $remote kind] {
      rclone  { return [System::ExecuteRet rclone copyto $local_file $root/[file tail $local_file] --config [dict get $remote config]] }
      eos     { return [System::ExecuteRet xrdcp -f -s $local_file $::env(EOS_MGM_URL)//$root/] }
      default { return [list [catch {Utils::Copy $local_file $root/} msg] $msg] }
    }
  }

  ## @brief Copy a file from a remote storage into a local directory
  # @param[in] remote   the handle from Open
  # @param[in] name     the file name, relative to the remote path
  # @param[in] dest_dir the local directory to copy into
  # @return a list: the return value (0 if no error occurred) and the error message
  proc Get {remote name dest_dir} {
    set f [dict get $remote path]/$name
    switch [dict get $remote kind] {
      rclone  { return [System::ExecuteRet rclone copyto $f $dest_dir/$name --config [dict get $remote config]] }
      eos     { return [System::ExecuteRet xrdcp -f -r -s $::env(EOS_MGM_URL)//$f $dest_dir] }
      default { return [list [catch {Utils::Copy $f $dest_dir} msg] $msg] }
    }
  }

  ## @brief Delete a file from a remote storage
  # @param[in] remote the handle from Open
  # @param[in] name   the file name, relative to the remote path
  # @return a list: the return value (0 if no error occurred) and the error message
  proc Delete {remote name} {
    set f [dict get $remote path]/$name
    switch [dict get $remote kind] {
      rclone  { return [System::ExecuteRet rclone delete $f --config [dict get $remote config]] }
      eos     { return [Eos "rm -rf $f" 5] }
      default { return [list [catch {file delete -force $f} msg] $msg] }
    }
  }
}
