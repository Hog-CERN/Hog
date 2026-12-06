#!/usr/bin/env tclsh
#   Copyright 2018-2026 The University of Birmingham
#   Copyright 2018-2026 Max-Planck-Institute for Physics
#
#   Licensed under the Apache License, Version 2.0 (the "License");
#   you may not use this file except in compliance with the License.
#   You may obtain a copy of the License at
#
#       http://www.apache.org/licenses/LICENSE-2.0
#
#   Unless required by applicable law or agreed to in writing, software
#   distributed under the License is distributed on an "AS IS" BASIS,
#   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
#   See the License for the specific language governing permissions and
#   limitations under the License.

# @file
# Per-project Vivado message rules.
#
# A project can change the severity of Vivado messages, or suppress them, with
# rules in Top/<project>/msg_rules.conf. Each rule has a message ID, an action,
# an optional scope and a description:
#
#   [synthesis]
#   Synth 8-3917 | w2i | flash_spi | Top ports driven by constant
#
# The scope limits the rule to the messages that contain it; an empty scope
# matches every message with that ID. See Templates/msg_rules.conf.
#
# Hog applies the rules with set_msg_config:
#   - when the project is created, so that they are stored in the .xpr and in
#     the scripts of every run;
#   - before each synthesis and implementation run, so that rules added to or
#     changed in msg_rules.conf apply without re-creating the project;
#   - from the Hog_msgRules button in the Vivado GUI, which also removes from
#     the project the rules deleted from msg_rules.conf.
#
# Vivado message rules apply to the whole project, so a rule affects every run
# whatever its section: the sections only group the rules in the audit logs.
#
# This file only defines procedures and needs nothing from Hog but Msg, with a
# fallback, so that the legacy and the decoupled flow, the run hooks and the
# GUI button can all source it.

namespace eval Tools::Vivado::MsgRules {
  # Hog's Msg is not loaded when the GUI button sources this file
  if {[info commands ::Msg] eq ""} {
    proc Msg {level msg} {
      if {$level ne "Debug"} {
        puts "[string toupper $level]: $msg"
      }
    }
  }

  variable conf_name  "msg_rules.conf"
  # Rules this file stored in the project, to find the ones deleted from msg_rules.conf
  variable state_name "msg_rules.state"
  # Action -> new severity, empty for suppress
  variable actions {w2i INFO c2i INFO c2w WARNING e2w WARNING suppress ""}


  ## @brief Return the path of the msg_rules.conf of a project.
  #
  # @param[in] top_dir  The project folder in Top/.
  proc ConfFile {top_dir} {
    variable conf_name
    return [file normalize [file join $top_dir $conf_name]]
  }


  ## @brief Map a section or phase name to "synth" or "impl", or "" if unknown.
  proc _Phase {name} {
    switch -- [string tolower $name] {
      synthesis -
      synth {
        return synth
      }
      implementation -
      impl {
        return impl
      }
      default {
        return ""
      }
    }
  }


  ## @brief Parse a msg_rules.conf file.
  #
  # Lines starting with # and blank lines are ignored. Every rule must be in a
  # [synthesis] or [implementation] section and has the form:
  #   <message id> | <action> | <scope, optional> | <description, optional>
  # A line that cannot be used is reported as a critical warning and skipped.
  #
  # @param[in] conf_file  Path of the msg_rules.conf file.
  #
  # @return  A list of rules, each a dict with keys id, action, scope, desc,
  #          phase (synth or impl) and line.
  proc ParseConf {conf_file} {
    variable actions
    set fp [open $conf_file r]
    set lines [split [read $fp] "\n"]
    close $fp

    set tail    [file tail $conf_file]
    set rules   [list]
    set section ""
    set phase   ""
    # "<id>\t<scope>" -> action, to find rules that contradict each other
    set seen    [dict create]
    set n 0
    foreach line $lines {
      incr n
      set trimmed [string trim $line]
      if {$trimmed eq "" || [string index $trimmed 0] eq "#"} {
        continue
      }

      if {[regexp {^\[\s*([^\]]*?)\s*\]$} $trimmed -> section]} {
        set phase [_Phase $section]
        if {$phase eq ""} {
          Msg CriticalWarning "$tail:$n: unknown section \[$section\], use \[synthesis\] or \[implementation\].\
                               The rules in this section are ignored."
        }
        continue
      }

      if {$phase eq ""} {
        if {$section eq ""} {
          Msg CriticalWarning "$tail:$n: rule outside of a \[synthesis\] or \[implementation\] section, ignored: $trimmed"
        }
        continue
      }

      set fields [split $trimmed "|"]
      set id     [string trim [lindex $fields 0]]
      set action [string tolower [string trim [lindex $fields 1]]]
      set scope  [string trim [lindex $fields 2]]
      set desc   [string trim [join [lrange $fields 3 end] "|"]]

      if {[llength $fields] < 2 || $id eq ""} {
        Msg CriticalWarning "$tail:$n: expected \"<message id> | <action> | <scope> | <description>\", ignored: $trimmed"
        continue
      }
      if {![dict exists $actions $action]} {
        Msg CriticalWarning "$tail:$n: unknown action \"$action\", use one of: [join [dict keys $actions] {, }]. Rule ignored."
        continue
      }

      set key "$id\t$scope"
      if {[dict exists $seen $key] && [dict get $seen $key] ne $action} {
        Msg CriticalWarning "$tail:$n: [_RuleText $id $scope] already has the action \"[dict get $seen $key]\".\
                             Vivado message rules apply to the whole project, so the action \"$action\" is ignored."
        continue
      }
      dict set seen $key $action

      lappend rules [dict create id $id action $action scope $scope desc $desc phase $phase line $n]
    }
    return $rules
  }


  ## @brief Describe a message ID and scope for the log, e.g. "Synth 8-3917 (scope "flash_spi")".
  proc _RuleText {id scope} {
    if {$scope eq ""} {
      return $id
    }
    return "$id (scope \"$scope\")"
  }


  ## @brief Return the key identifying a rule in Vivado: "<id>\t<scope>\t<action>".
  proc _Key {rule} {
    return "[dict get $rule id]\t[dict get $rule scope]\t[dict get $rule action]"
  }


  ## @brief Remove the rules that set the same thing in Vivado, keeping the first one.
  proc _Unique {rules} {
    set unique [dict create]
    foreach rule $rules {
      set key [_Key $rule]
      if {![dict exists $unique $key]} {
        dict set unique $key $rule
      }
    }
    return [dict values $unique]
  }


  ## @brief Return the set_msg_config / reset_msg_config qualifiers of a rule.
  #
  # -string takes a list of strings, so the scope is passed as one element to
  # keep a scope with spaces as a single substring.
  proc _Qualifiers {id scope} {
    set qualifiers [list -id $id]
    if {$scope ne ""} {
      lappend qualifiers -string [list $scope]
    }
    return $qualifiers
  }


  ## @brief Set one rule in Vivado.
  #
  # @return 1 if Vivado accepted the rule, 0 otherwise.
  proc _Configure {rule} {
    variable actions
    set id       [dict get $rule id]
    set scope    [dict get $rule scope]
    set action   [dict get $rule action]
    set severity [dict get $actions $action]
    if {$severity eq ""} {
      set operation [list -suppress]
    } else {
      set operation [list -new_severity $severity]
    }
    if {[catch {set_msg_config {*}[_Qualifiers $id $scope] {*}$operation} err]} {
      Msg CriticalWarning "Vivado refused the message rule \"$action\" for [_RuleText $id $scope]: $err"
      return 0
    }
    return 1
  }


  ## @brief Remove one rule from Vivado.
  #
  # Vivado only resets a rule given with the same qualifiers it was set with,
  # and only the aspect it set: the suppression or the new severity.
  proc _Reset {id scope action} {
    variable actions
    if {[dict exists $actions $action] && [dict get $actions $action] eq ""} {
      set aspect -suppress
    } else {
      set aspect -default_severity
    }
    catch {reset_msg_config {*}[_Qualifiers $id $scope] $aspect}
  }


  ## @brief Silence the notice Vivado prints each time a rule replaces an equal one.
  #
  # Common 17-1361 is printed when a rule is set again, which happens each time
  # the rules are re-applied. Its own suppression is stored in the project, so
  # it is only set at creation and refresh: setting it again inside a run would
  # itself print a Common 17-1361. It is reset first, for the same reason.
  proc _QuietReplace {} {
    catch {reset_msg_config -id {Common 17-1361} -suppress -quiet}
    catch {set_msg_config -id {Common 17-1361} -suppress}
  }


  ## @brief Return the path of the file listing the rules stored in the project.
  proc _StateFile {build_dir} {
    variable state_name
    return [file join $build_dir .hog $state_name]
  }


  ## @brief Record the rules stored in the project, one key per line.
  proc _WriteState {build_dir rules} {
    set state_file [_StateFile $build_dir]
    if {[catch {
      file mkdir [file dirname $state_file]
      set fp [open $state_file w]
      foreach rule $rules {
        puts $fp [_Key $rule]
      }
      close $fp
    } err]} {
      Msg Warning "Cannot write $state_file: $err. Rules deleted from msg_rules.conf will not be removed from the project."
    }
  }


  ## @brief Return the keys of the rules recorded as stored in the project.
  proc _ReadState {build_dir} {
    set state_file [_StateFile $build_dir]
    set keys [list]
    if {[file exists $state_file] && ![catch {open $state_file r} fp]} {
      foreach line [split [read $fp] "\n"] {
        if {$line ne ""} {
          lappend keys $line
        }
      }
      close $fp
    }
    return $keys
  }


  ## @brief Return the keys of the rules stored in the project but no longer in @a rules.
  #
  # A rule whose action changed counts as removed too: its old action is still
  # stored in the project.
  proc _Removed {build_dir rules} {
    set current [dict create]
    foreach rule $rules {
      dict set current [_Key $rule] 1
    }
    set removed [list]
    foreach key [_ReadState $build_dir] {
      if {![dict exists $current $key]} {
        lappend removed $key
      }
    }
    return $removed
  }


  ## @brief Read the rules of a project.
  #
  # @return  A list {found rules}: found is 0 when the project has no
  #          msg_rules.conf, rules the parsed rules without duplicates.
  proc _Load {top_dir} {
    set conf_file [ConfFile $top_dir]
    if {![file exists $conf_file]} {
      Msg Debug "No $conf_file, no Vivado message rules to apply."
      return [list 0 [list]]
    }
    return [list 1 [_Unique [ParseConf $conf_file]]]
  }


  ## @brief Apply the rules to a newly created project.
  #
  # To be called right after create_project, so that the rules are stored in
  # the .xpr, and from there in the scripts of every run.
  #
  # @param[in] top_dir    The project folder in Top/.
  # @param[in] build_dir  The folder of the Vivado project, in Projects/.
  #
  # @return  The number of rules applied.
  proc ApplyAtCreate {top_dir build_dir} {
    lassign [_Load $top_dir] found rules
    if {!$found} {
      return 0
    }
    _QuietReplace
    set n 0
    foreach rule $rules {
      incr n [_Configure $rule]
    }
    _WriteState $build_dir $rules
    Msg Info "Applied $n Vivado message rule(s) from [ConfFile $top_dir]."
    return $n
  }


  ## @brief Apply the rules again at the start of a run.
  #
  # Rules added to or changed in msg_rules.conf since the project was created
  # then apply to this run. A run cannot remove rules from the project, so the
  # rules deleted from msg_rules.conf are only reported.
  #
  # @param[in] top_dir    The project folder in Top/.
  # @param[in] build_dir  The folder of the Vivado project, in Projects/.
  # @param[in] phase      synthesis or implementation, for the log.
  #
  # @return  The number of rules applied.
  proc ApplyInRun {top_dir build_dir phase} {
    lassign [_Load $top_dir] found rules
    set n 0
    foreach rule $rules {
      incr n [_Configure $rule]
    }

    set removed [list]
    foreach key [_Removed $build_dir $rules] {
      lassign [split $key "\t"] id scope action
      lappend removed "[_RuleText $id $scope]: $action"
    }
    if {[llength $removed] > 0} {
      Msg Warning "[llength $removed] Vivado message rule(s) are no longer in [ConfFile $top_dir] but are still stored\
                   in the project, so they still apply: [join $removed {, }]. Press the Hog_msgRules button in the Vivado GUI,\
                   or re-create the project, to remove them."
    }

    if {$found} {
      Msg Info "Applied $n Vivado message rule(s) from [ConfFile $top_dir] to the $phase run."
    }
    return $n
  }


  ## @brief Bring the rules stored in an open project in line with msg_rules.conf.
  #
  # Removes the rules deleted from msg_rules.conf, applies the current ones and
  # records them. The project is updated at once, so the GUI shows the new
  # severities; the runs use them from their next launch.
  #
  # @param[in] top_dir    The project folder in Top/.
  # @param[in] build_dir  The folder of the Vivado project, in Projects/.
  #
  # @return  The number of rules applied.
  proc Refresh {top_dir build_dir} {
    if {[llength [get_projects -quiet]] == 0} {
      Msg Warning "Open a project first: the message rules are stored in the project."
      return 0
    }
    lassign [_Load $top_dir] found rules
    _QuietReplace

    set removed [_Removed $build_dir $rules]
    foreach key $removed {
      lassign [split $key "\t"] id scope action
      _Reset $id $scope $action
    }
    set n 0
    foreach rule $rules {
      incr n [_Configure $rule]
    }
    _WriteState $build_dir $rules

    Msg Info "Vivado message rules refreshed from [ConfFile $top_dir]: $n applied, [llength $removed] removed.\
              They apply from the next synthesis or implementation run."
    return $n
  }


  ## @brief Refresh the rules of the project open in the GUI.
  #
  # Finds the project folder in Top/ from the folder of the open project,
  # which Hog creates in Projects/ with the same relative path.
  proc RefreshCurrentProject {} {
    if {[llength [get_projects -quiet]] == 0} {
      Msg Warning "Open a project first: the message rules are stored in the project."
      return 0
    }
    set build_dir [file normalize [get_property DIRECTORY [current_project]]]
    set index [string last "/Projects/" $build_dir]
    if {$index < 0} {
      Msg Warning "The project in $build_dir is not in the Projects folder of a Hog repository."
      return 0
    }
    set repo_path [string range $build_dir 0 [expr {$index - 1}]]
    set rel_path  [string range $build_dir [expr {$index + [string length "/Projects/"]}] end]
    return [Refresh [file join $repo_path Top $rel_path] $build_dir]
  }
}
