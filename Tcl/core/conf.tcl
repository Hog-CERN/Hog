namespace eval Conf {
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
      set properties [ReadConf [lindex [GetConfFiles $proj_dir] 0]]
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
}