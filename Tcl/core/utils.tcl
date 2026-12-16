namespace eval Utils {

  ##
  ## Copy a file or folder into a new path, not throwing an error if the final path is not empty
  ##
  ## @param      i_dirs  The directory or file to copy
  ## @param      o_dir  The final destination
  ##
  proc Copy {i_dirs o_dir} {
    foreach i_dir $i_dirs {
      if {[file isdirectory $i_dir] && [file isdirectory $o_dir]} {
        if {([file tail $i_dir] == [file tail $o_dir]) || ([file exists $o_dir/[file tail $i_dir]] && [file isdirectory $o_dir/[file tail $i_dir]])} {
          file delete -force $o_dir/[file tail $i_dir]
        }
      }

      file copy -force $i_dir $o_dir
    }
  }

  ## @brief Returns the value in a Tcl dictionary corresponding to the chosen key
  #
  # @param[in] dictName the name of the dictionary
  # @param[in] keyName  the name of the key
  # @param[in] default  the default value to be returned if the key is not found (default "")
  #
  # @return             The value in the dictionary corresponding to the provided key
  proc DictGet {dictName keyName {default ""}} {
    if {[dict exists $dictName $keyName]} {
      return [dict get $dictName $keyName]
    } else {
      return $default
    }
  }


  ## Sorts a dictionary
  #
  #  @param[in]    dict the dictionary
  #  @param[in]    args the arguments to pass to lsort, e.g. -ascii, -dictionary, -decreasing
  #  @returns a new dictionary with the keys sorted according to the arguments
  proc DictSort {dict args} {
    set res {}
    foreach key [lsort {*}$args [dict keys $dict]] {
      dict set res $key [dict get $dict $key]
    }
    return $res
  }

  ## @brief Compare two text files ignoring trailing whitespace and blank lines.
  #
  # Used by CopyChebyFiles to detect if a regenerated cheby output is
  # semantically different from what is currently committed on disk.
  #
  # @param[in] file1             Path to the first file.
  # @param[in] file2             Path to the second file.
  # @param[in] skip_cheby_header If 1, ignore cheby auto-generated comment headers.
  #
  # @return                      1 if the files are equivalent, 0 otherwise.
  proc FilesAreSemanticallyEqual {file1 file2 {skip_cheby_header 0}} {
    if {![file exists $file1] || ![file exists $file2]} {
      return 0
    }
    set fa [open $file1 r]
    set fb [open $file2 r]
    set la [list]
    set lb [list]
    while {[gets $fa line] != -1} {
      set line [string trimright $line]
      if {[string trim $line] eq ""} { continue }
      lappend la $line
    }
    while {[gets $fb line] != -1} {
      set line [string trimright $line]
      if {[string trim $line] eq ""} { continue }
      lappend lb $line
    }
    close $fa
    close $fb
    if {$skip_cheby_header} {
      set la [StripChebyGeneratedHeader $la]
      set lb [StripChebyGeneratedHeader $lb]
    }
    if {[llength $la] != [llength $lb]} {
      return 0
    }
    foreach x $la y $lb {
      if {$x ne $y} { return 0 }
    }
    return 1
  }

  # @brief Returns a list of files in a directory matching a pattern
  #
  # @param[in] basedir The directory to start looking in
  # @param[in  pattern A pattern, as defined by the glob command, that the files must match
  # Credit: https://stackexchange.com/users/14219/jackson
  proc FindFiles {basedir pattern} {
    # Fix the directory name, this ensures the directory name is in the
    # native format for the platform and contains a final directory seperator
    set basedir [string trimright [file join [file normalize $basedir] { }]]
    set fileList {}

    # Look in the current directory for matching files, -type {f r}
    # means ony readable normal files are looked at, -nocomplain stops
    # an error being thrown if the returned list is empty
    foreach fileName [glob -nocomplain -type {f r} -path $basedir $pattern] {
      lappend fileList $fileName
    }

    # Now look for any sub direcories in the current directory
    foreach dirName [glob -nocomplain -type {d  r} -path $basedir *] {
      # Recusively call the routine on the sub directory and append any
      # new files to the results
      set subDirList [FindFiles $dirName $pattern]
      if {[llength $subDirList] > 0} {
        foreach subDirFile $subDirList {
          lappend fileList $subDirFile
        }
      }
    }
    return $fileList
  }

  # @brief Get the name of the module in a HDL file. If module is not found, it returns an empty string
  #
  # @param[in] filename The name of the hdl file
  proc GetHDLModuleName {filename} {
    # Check if the file exists
    if {![file exists $filename]} {
      Msg CriticalWarning "Error: File $filename does not exist."
      return ""
    }

    # Open the file for reading
    set fileId [open $filename r]

    # Read the content of the file
    set file_content [read $fileId]

    # Close the file
    close $fileId


    if {[file extension $filename] == ".vhd" || [file extension $filename] == ".vhdl"} {
      # Convert the file content to lowercase for case-insensitive matching
      set file_content [string tolower $file_content]
      # Regular expression to match the entity name after the 'entity' keyword
      set pattern {(?m)^\s*entity\s+(\S+)\s+is}
    } elseif {[file extension $filename] == ".v" || [file extension $filename] == ".sv"} {
      # Regular expression to match the module name after the 'module' keyword
      set pattern {\n\s*module\s*(\w+)(\s*|\(|\n)}
    } else {
      Msg Debug "File is neither VHDL nor Verilog... Returning empty string..."
      return "'"
    }

    # Search for the module name using the regular expression
    if {[regexp $pattern $file_content match module_name]} {
      return $module_name
    } else {
      Msg Debug "No module was found in $filename. Returning an empty string..."
      return ""
    }
  }

  # @brief Returns 1 if an element is a list, 0 otherwise
  #
  # @param[in] element The element to search
  # @param[in] list    The list to search into
  # @param[in] regex   An optional regex to match. If 0, the element should match exactly an object in the list
  # @param[in] nocase  If 1, perform case-insensitive comparison
  proc IsInList {element list {regex 0} {nocase 0}} {
    foreach x $list {
      if {$regex == 1} {
        if {$nocase == 1} {
          if {[regexp -nocase $x $element]} {
            return 1
          }
        } else {
          if {[regexp $x $element]} {
            return 1
          }
        }
      } elseif {$regex == 0} {
        if {$nocase == 1} {
          if {[string tolower $x] eq [string tolower $element]} {
            return 1
          }
        } else {
          if {$x eq $element} {
            return 1
          }
        }
      }
    }
    return 0
  }



  ## Check if a path is absolute or relative
  #
  #  @param[in]    the path to check
  #
  proc IsRelativePath {path} {
    if {[string index $path 0] == "~"} {
      return 0
    }
    return [expr {[file pathtype $path] eq "relative"}]
  }

  ## @brief Evaluates the md5 sum of a file
  #
  #  @param[in] file_name: the name of the file of which you want to evaluate the md5 checksum
  #  @return           the md5 checksum of the file
  proc Md5Sum {file_name} {
    if {!([file exists $file_name])} {
      Msg Warning "Could not find $file_name."
      set file_hash -1
    }
    if {[catch {package require md5 2.0.7} result]} {
      Msg Warning "Tcl package md5 version 2.0.7 not found ($result), will use command line..."
      set file_hash [lindex [System::Execute md5sum $file_name] 0]
    } else {
      set file_hash [string tolower [md5::md5 -hex -file $file_name]]
    }
    return $file_hash
  }

  ## @brief Merges two tcl dictionaries of lists
  #
  # If the dictionaries contain same keys, the list at the common key is a merging of the two
  #
  # @param[in] dict0 the name of the first dictionary
  # @param[in] dict1 the name of the second dictionary
  # @param[in] remove_duplicates if 1, removes duplicates from the merged dictionary (default 1)
  #
  # @return  the merged dictionary
  #
  proc MergeDict {dict0 dict1 {remove_duplicates 1}} {
    set outdict [dict merge $dict1 $dict0]
    foreach key [dict keys $dict1] {
      if {[dict exists $dict0 $key]} {
        set temp_list [dict get $dict1 $key]
        foreach item $temp_list {
          # Avoid duplication
          if {[IsInList $item [DictGet $outdict $key]] == 0 || $remove_duplicates == 0} {
            # If the key exists in both dictionaries, append the item to the list
            dict lappend outdict $key $item
          }
        }
      }
    }
    return $outdict
  }

  # @brief Move an element in the list to the end
  #
  # @param[in] inputList the list
  # @param[in] element   the element to move to the end of the list
  proc MoveElementToEnd {inputList element} {
    set index [lsearch $inputList $element]
    if {$index != -1} {
      set inputList [lreplace $inputList $index $index]
      lappend inputList $element
    }
    return $inputList
  }

  ## @brief Parse JSON file
  #
  # @param[in] JSON_FILE  The JSON File to parse
  # @param[in] JSON_KEY   The key to extract from the JSON file
  #
  # @returns  -1 in case of failure, JSON KEY VALUE in case of success
  #
  proc ParseJSON {JSON_FILE JSON_KEY} {
    set result [catch {package require Tcl 8.4} TclFound]
    if {"$result" != "0"} {
      Msg CriticalWarning "Cannot find Tcl package version equal or higher than 8.4.\n $TclFound\n Exiting"
      return -1
    }

    set result [catch {package require json} JsonFound]
    if {"$result" != "0"} {
      Msg CriticalWarning "Cannot find JSON package equal or higher than 1.0.\n $JsonFound\n Exiting"
      return -1
    }
    set JsonDict [json::json2dict $JSON_FILE]
    set result [catch {dict get $JsonDict $JSON_KEY} RETURNVALUE]
    if {"$result" != "0"} {
      Msg CriticalWarning "Cannot find $JSON_KEY in $JSON_FILE\n Exiting"
      return -1
    } else {
      return $RETURNVALUE
    }
  }

  ## @brief Returns the destination path relative to base
  #
  # @param[in] base   the path with respect to witch the dst path is calculated
  # @param[in] dst    the path to be calculated with respect to base
  # @param[in] quiet  if 1, does not print warnings when paths are of different types
  #
  proc Relative {base dst {quiet 0}} {
    if {![string equal [file pathtype $base] [file pathtype $dst]]} {
      if {$quiet == 0} {
        Msg CriticalWarning "Unable to compute relation for paths of different path types: [file pathtype $base] vs. [file pathtype $dst], ($base vs. $dst)"
      }
      return ""
    }

    set base [file normalize [file join [pwd] $base]]
    set dst [file normalize [file join [pwd] $dst]]

    set save $dst
    set base [file split $base]
    set dst [file split $dst]

    while {[string equal [lindex $dst 0] [lindex $base 0]]} {
      set dst [lrange $dst 1 end]
      set base [lrange $base 1 end]
      if {![llength $dst]} {break}
    }

    set dstlen [llength $dst]
    set baselen [llength $base]

    if {($dstlen == 0) && ($baselen == 0)} {
      set dst .
    } else {
      while {$baselen > 0} {
        set dst [linsert $dst 0 ..]
        incr baselen -1
      }
      set dst [eval [linsert $dst 0 file join]]
    }

    return $dst
  }

  ## @brief Returns the path of filePath relative to pathName
  #
  # @param[in] pathName   the path with respect to which the returned path is calculated
  # @param[in] filePath   the path of filePath
  #
  proc RelativeLocal {pathName filePath} {
    if {[string first [file normalize $pathName] [file normalize $filePath]] != -1} {
      return [Relative $pathName $filePath]
    } else {
      return ""
    }
  }

  ## @brief Remove duplicates in a dictionary
  #
  # @param[in] mydict the input dictionary
  #
  # @return the dictionary stripped of duplicates
  proc RemoveDuplicates {mydict} {
    set new_dict [dict create]
    foreach key [dict keys $mydict] {
      set values [DictGet $mydict $key]
      foreach value $values {
        set idxs [lreverse [lreplace [lsearch -exact -all $values $value] 0 0]]
        foreach idx $idxs {
          set values [lreplace $values $idx $idx]
        }
      }
      dict set new_dict $key $values
    }
    return $new_dict
  }

  ## @brief Write into a file, and if the file exists, it will append the string
  #
  # @param[out] File The log file to write into the message
  # @param[in]  msg  The message text
  proc WriteToFile {File msg} {
    set f [open $File a+]
    puts $f $msg
    close $f
  }

  ## @brief Returns the real file linked by a soft link
  #
  # If the provided file is not a soft link, it will give a Warning and return an empty string.
  # If the link is broken, will give a warning but still return the linked file
  #
  # @param[in] link_file The soft link file
  proc GetLinkedFile {link_file} {
    if {[file type $link_file] eq "link"} {
      if {[System::OS] == "windows"} {
        #on windows we need to use readlink because Tcl is broken
        lassign [System::ExecuteRet realpath $link_file] ret msg
        lassign [System::ExecuteRet cygpath -m $msg] ret2 msg2
        if {$ret == 0 && $ret2 == 0} {
          set real_file $msg2
          Msg Debug "Found link file $link_file on Windows, the linked file is: $real_file"
        } else {
          Msg CriticalWarning "[file normalize $link_file] is a soft link. \
          Soft link are not supported on Windows and readlink.exe or cygpath.exe did not work: readlink=$ret: $msg, cygpath=$ret2: $msg2."
          set real_file $link_file
        }
      } else {
        #on linux Tcl just works
        set linked_file [file link $link_file]
        set real_file [file normalize [file dirname $link_file]/$linked_file]
      }

      if {![file exists $real_file]} {
        Msg Warning "$link_file is a broken link, because the linked file: $real_file does not exist."
      }
    } else {
      Msg Warning "$link file is not a soft link"
      set real_file $link_file
    }
    return $real_file
  }
}
