
Commands::RegisterCommand LIST {
  aliases {L LI}
  description "List the projects in the repository. To show hidden projects use the -all option"
  options {
    {all     "List all projects, including test projects."}
  }
  script {
    Msg Status "\n** The projects in this repository are:"
    if {[Launcher::Get options all]} {
      ListProjects [Repo::Get repo_path] 1
    } else {
      ListProjects [Repo::Get repo_path] 2 1
    }
    Msg Status "\n"
    exit 0
  }
}

Commands::RegisterCommand VHDL-LS {
  aliases {VHDL VHDLLS}
  description "Create a VHDL-LS configuration file for the chosen project. Without a project, create vhdl_ls.toml for all\
  the projects (test projects only with -all)."
  options {
    {all             "Include test projects, when no project is given."}
    {ext_path.arg "" "Sets the absolute path for the external libraries."}
    {vendor_libs     "Add the Xilinx libraries (unisim, unimacro, xpm) of the local Vivado, with paths valid only on this machine."}
  }
  script {
    source [file join [Repo::Get tcl_path] utils vhdl_ls.tcl]
    CreateVhdlLsConfig [Repo::Get repo_path] [Launcher::Get project_name] [Launcher::Get options all] \
      [Launcher::Get options ext_path] [Launcher::Get options vendor_libs]
    exit 0
  }
}
