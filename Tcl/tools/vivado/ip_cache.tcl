## @file ip_cache.tcl
#  Vivado IP cache: push/pull the generated files of an IP to/from HOG_IP_PATH.
#  Sourced by vivado.tcl and by the legacy hog.tcl, so it must not need the tool registry.

namespace eval Tools::Vivado {

  ## @brief Push or pull the generated files of a Vivado IP to/from a remote IP repository
  #
  #  The files are stored as one archive named <xci name>_<md5 of the xci>.tar, so a changed
  #  IP gets a new archive.
  #
  #  @param[in] what_to_do "push" or "pull"
  #  @param[in] xci_file   the .xci file of the IP
  #  @param[in] remote     the remote IP repository, from RemoteStorage::Open
  #  @param[in] repo_path  the main path of the git repository
  #  @param[in] gen_dir    the directory of the IP generated files (push only)
  #  @param[in] force      if 1, replace an archive already in the repository (push only)
  #
  #  @return 0 on success, -1 if nothing was done
  proc HandleIP {what_to_do xci_file remote repo_path {gen_dir "."} {force 0}} {
    if {!($what_to_do eq "push") && !($what_to_do eq "pull")} {
      Msg Error "You must specify push or pull as first argument."
    }

    if {[catch {package require tar} TARPACKAGE]} {
      Msg CriticalWarning "Cannot find package tar. You can fix this by installing package \"tcllib\""
      return -1
    }

    set old_path [pwd]
    cd $repo_path

    if {!([file exists $xci_file])} {
      Msg CriticalWarning "Could not find $xci_file."
      cd $old_path
      return -1
    }

    set xci_name [file tail $xci_file]
    set xci_ip_name [file rootname $xci_name]
    set file_name $xci_name\_[Utils::Md5Sum $xci_file]
    set tar_name $file_name.tar
    set kind [dict get $remote kind]
    set ip_path [dict get $remote path]

    # IPs that are subcores of a BD file are handled with the BD
    if {[get_property -quiet SCOPE [get_ips $xci_ip_name]] != ""} {
      Msg Debug "IP $xci_name is a subcore of a BD file, will not pull/push it from/to the remote directory."
      cd $old_path
      return 0
    }

    Msg Info "Preparing to $what_to_do IP: $xci_name ($file_name)."

    if {$what_to_do eq "push"} {
      set will_remove 0
      if {![RemoteStorage::Exists $remote $tar_name]} {
        set will_copy 1
      } elseif {$force == 0} {
        Msg Info "IP already in the $kind repository, will not copy..."
        set will_copy 0
      } else {
        Msg Info "IP already in the $kind repository, will forcefully replace..."
        set will_copy 1
        set will_remove 1
      }

      if {$will_copy == 1} {
        Msg Info "Looking for generated files in $gen_dir..."
        set ip_gen_files [glob -nocomplain $gen_dir/*]

        if {[llength $ip_gen_files] > 0} {
          Msg Info "Found some IP synthesised files matching $xci_ip_name"
          if {$will_remove == 1} {
            Msg Info "Removing old synthesised directory $ip_path/$tar_name..."
            lassign [RemoteStorage::Delete $remote $tar_name] ret result
            if {$ret != 0} {
              Msg CriticalWarning "Could not delete $tar_name from the $kind repository: $result"
            }
          }

          Msg Info "Creating local archive with IP generated files..."
          set tar_files {}
          set at_least_one_long 0
          foreach f $ip_gen_files {
            set new_f [Utils::Relative [file normalize $repo_path] $f]
            set len [string length $new_f]
            if {$len > 254} {
              Msg Warning "One file in $xci_ip_name is too long ($len chars): $new_f"
              set at_least_one_long 1
            }
            lappend tar_files $new_f
          }

          Msg Debug "Tar files: $tar_files"
          # The Tcl tar package can't store names longer than 254 characters
          if {$at_least_one_long == 1} {
            Msg Warning "Using regular tar, please cross your fingers..."
            lassign [System::ExecuteRet tar -cf $tar_name {*}$tar_files] ret_tar result_tar
            if {$ret_tar != 0} {
              Msg CriticalWarning "Something went wrong when using regular tar. Error message: $result_tar"
            }
          } elseif {[catch {::tar::create $tar_name $tar_files} err]} {
            Msg Warning "Tcl built-in tar failed: $err, will try regular tar..."
            lassign [System::ExecuteRet tar -cf $tar_name {*}$tar_files] ret_tar result_tar
            if {$ret_tar != 0} {
              Msg CriticalWarning "Something went wrong when using regular tar. Error message: $result_tar"
            }
          }

          Msg Info "Copying IP generated files for $xci_name..."
          lassign [RemoteStorage::Put $remote $tar_name] ret result
          if {$ret != 0} {
            Msg CriticalWarning "Something went wrong when copying the IP files to the $kind repository. Error message: $result"
          }
          Msg Info "Removing local archive"
          file delete $tar_name
        } else {
          Msg Warning "Could not find synthesized files matching $gen_dir/$file_name*"
        }
      }
    } else {
      if {![RemoteStorage::Exists $remote $tar_name]} {
        Msg Info "Nothing for $xci_name was found in the $kind IP repository, cannot pull."
        cd $old_path
        return -1
      }
      Msg Info "IP $xci_name found in the $kind repository $ip_path, copying it locally to $repo_path..."
      lassign [RemoteStorage::Get $remote $tar_name $repo_path] ret result
      if {$ret != 0} {
        Msg CriticalWarning "Something went wrong when copying the IP files from the $kind repository. Error message: $result"
      }

      if {[file exists $tar_name]} {
        remove_files $xci_file
        Msg Info "Extracting IP files from archive to $repo_path..."
        ::tar::untar $tar_name -dir $repo_path -noperms
        Msg Info "Removing local archive"
        file delete $tar_name
        add_files -norecurse -fileset sources_1 $xci_file
      }
    }
    cd $old_path
    return 0
  }
}
