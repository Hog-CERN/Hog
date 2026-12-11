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
# A line "include <path>" reads the rules of another file, e.g. rules shared by
# several projects:
#
#   include ../shared/msg_rules.conf
#
# The path is relative to the file with the include line. The included file
# has its own sections, it can include other files, and each file is read only
# once. The included files count in the project version like msg_rules.conf.
#
# Hog applies the rules with set_msg_config:
#   - when the project is created, so that they are stored in the .xpr and in
#     the scripts of every run;
#   - before each synthesis and implementation run, so that rules added to or
#     changed in msg_rules.conf apply without re-creating the project;
#   - from the Hog_msgRules button in the Vivado GUI, which also removes from
#     the project the rules deleted from msg_rules.conf.
#
# After synthesis and after implementation, an audit log next to runme.log
# (msg_rules_synth.log, msg_rules_impl.log, also copied to bin/) lists the
# rules, the messages they changed, the rules that changed nothing and the
# remaining errors and warnings.
#
# Vivado message rules apply to the whole project, so a rule affects every run
# whatever its section: the sections only group the rules in the audit logs.
#
# This file only defines procedures and needs nothing from Hog but Msg, with a
# fallback, so that the legacy and the decoupled flow, the run hooks and the
# GUI button can all source it.

# Absolute name: vivado.tcl sources this file from inside namespace Tools::Vivado
namespace eval ::Tools::Vivado::MsgRules {
  # Hog's Msg is not loaded when the GUI button sources this file
  if {[info commands ::Msg] eq ""} {
    proc Msg {level msg {title ""}} {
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


  ## @brief Parse a msg_rules.conf file and the files it includes.
  #
  # Lines starting with # and blank lines are ignored. Every rule must be in a
  # [synthesis] or [implementation] section and has the form:
  #   <message id> | <action> | <scope, optional> | <description, optional>
  # A line "include <path>" reads the rules of another file at that point.
  # A line that cannot be used is reported as a critical warning and skipped.
  #
  # @param[in] conf_file  Path of the msg_rules.conf file.
  # @param[in] quiet      If 1, do not report the lines that cannot be used,
  #                       e.g. because they were already reported in this run.
  #
  # @return  A list of rules, each a dict with keys id, action, scope, desc,
  #          phase (synth or impl), file (the file of the rule, relative to
  #          the folder of @a conf_file) and line.
  proc ParseConf {conf_file {quiet 0}} {
    return [dict get [_Parse $conf_file $quiet] rules]
  }


  ## @brief Return a msg_rules.conf and the files it includes, directly or not.
  #
  # @param[in] conf_file  Path of the msg_rules.conf file.
  #
  # @return  The absolute paths of @a conf_file and of the files it includes,
  #          in the order they are read. Only @a conf_file if it does not exist.
  proc ConfFiles {conf_file} {
    set conf_file [file normalize $conf_file]
    if {![file exists $conf_file]} {
      return [list $conf_file]
    }
    return [dict get [_Parse $conf_file 1] files]
  }


  ## @brief Parse a msg_rules.conf file and the files it includes.
  #
  # @return  A dict with keys rules (as ParseConf) and files (as ConfFiles).
  proc _Parse {conf_file quiet} {
    set conf_file [file normalize $conf_file]
    # "<id>\t<scope>" -> {action where}, to find rules that contradict each other
    set parse [dict create rules [list] files [list] seen [dict create] base [file dirname $conf_file]]
    _ParseFile $conf_file $quiet parse
    return [dict create rules [dict get $parse rules] files [dict get $parse files]]
  }


  ## @brief Parse one file into the dict @a parse_var of _Parse, then the files it includes.
  #
  # The top file is opened without a check, as before includes existed: its
  # caller checks that it exists.
  proc _ParseFile {conf_file quiet parse_var} {
    variable actions
    upvar 1 $parse_var parse
    dict lappend parse files $conf_file
    set name [_RelPath $conf_file [dict get $parse base]]

    set fp [open $conf_file r]
    set lines [split [read $fp] "\n"]
    close $fp

    set section ""
    set phase   ""
    set n 0
    foreach line $lines {
      incr n
      set trimmed [string trim $line]
      if {$trimmed eq "" || [string index $trimmed 0] eq "#"} {
        continue
      }

      if {[regexp {^include\s+([^|]+)$} $trimmed -> path]} {
        set path [file normalize [file join [file dirname $conf_file] [string trim $path]]]
        if {$path in [dict get $parse files]} {
          # Already read: a file included twice, or an include loop
          continue
        }
        if {![file isfile $path]} {
          _Problem $quiet "$name:$n: included file $path not found, ignored."
          continue
        }
        _ParseFile $path $quiet parse
        continue
      }

      if {[regexp {^\[\s*([^\]]*?)\s*\]$} $trimmed -> section]} {
        set phase [_Phase $section]
        if {$phase eq ""} {
          _Problem $quiet "$name:$n: unknown section \[$section\], use \[synthesis\] or \[implementation\].\
                           The rules in this section are ignored."
        }
        continue
      }

      if {$phase eq ""} {
        if {$section eq ""} {
          _Problem $quiet "$name:$n: rule outside of a \[synthesis\] or \[implementation\] section, ignored." [list $trimmed]
        }
        continue
      }

      set fields [split $trimmed "|"]
      set id     [string trim [lindex $fields 0]]
      set action [string tolower [string trim [lindex $fields 1]]]
      set scope  [string trim [lindex $fields 2]]
      set desc   [string trim [join [lrange $fields 3 end] "|"]]

      if {[llength $fields] < 2 || $id eq ""} {
        _Problem $quiet "$name:$n: expected \"<message id> | <action> | <scope> | <description>\", ignored." [list $trimmed]
        continue
      }
      if {![dict exists $actions $action]} {
        _Problem $quiet "$name:$n: unknown action \"$action\", use one of: [join [dict keys $actions] {, }]. Rule ignored."
        continue
      }

      set key "$id\t$scope"
      if {[dict exists $parse seen $key]} {
        lassign [dict get $parse seen $key] seen_action seen_where
        if {$seen_action ne $action} {
          _Problem $quiet "$name:$n: the rule of $seen_where has the same message ID and scope with the action\
                           \"$seen_action\". Vivado message rules apply to the whole project, so the action\
                           \"$action\" is ignored." [list $trimmed]
          continue
        }
      } else {
        dict set parse seen $key [list $action "$name:$n"]
      }

      dict lappend parse rules [dict create id $id action $action scope $scope desc $desc phase $phase file $name line $n]
    }
  }


  ## @brief Return @a path relative to the folder @a base, e.g. ../shared/msg_rules.conf.
  #
  # Returns @a path unchanged when the two have nothing in common, e.g. on two Windows drives.
  proc _RelPath {path base} {
    set path_parts [file split [file normalize $path]]
    set base_parts [file split [file normalize $base]]
    set i 0
    while {$i < [llength $base_parts] && $i < [llength $path_parts] &&
           [lindex $path_parts $i] eq [lindex $base_parts $i]} {
      incr i
    }
    if {$i == 0} {
      return [file normalize $path]
    }
    return [file join {*}[lrepeat [expr {[llength $base_parts] - $i}] ..] {*}[lrange $path_parts $i end]]
  }


  ## @brief Return where a rule is defined, e.g. "msg_rules.conf:12".
  proc _Where {rule} {
    return "[dict get $rule file]:[dict get $rule line]"
  }


  ## @brief Report a line of msg_rules.conf that cannot be used, unless @a quiet.
  proc _Problem {quiet msg {details ""}} {
    if {!$quiet} {
      _Say CriticalWarning $msg $details
    }
  }


  ## @brief Print a message, with the details that name message IDs on the lines after it.
  #
  # Vivado matches the ID of a rule anywhere in the text of a message, so a Hog
  # message naming a message ID would get that ID's rules: a warning about a
  # w2i rule would become an info, one about a suppress rule would vanish. The
  # details are therefore printed with puts, which the rules do not filter.
  #
  # @param[in] level    The level of Msg.
  # @param[in] msg      The message, without any message ID.
  # @param[in] details  The lines naming message IDs, printed after the message.
  proc _Say {level msg {details ""}} {
    # Tag the message with the procedure that reports it, as Msg would
    set caller [lindex [info level -1] 0]
    if {[string match *_Problem $caller]} {
      set caller [lindex [info level -2] 0]
    }
    Msg $level $msg [string trimleft $caller :]
    foreach line $details {
      puts "    $line"
    }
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
      _Say CriticalWarning "Vivado refused the message rule of [_Where $rule]:"\
        [list "[_RuleText $id $scope]: $action" $err]
      return 0
    }
    return 1
  }


  ## @brief Set rules in Vivado, the rules without a scope first.
  #
  # When several rules change the severity of a message, Vivado uses the one
  # set last. Setting the rules with a scope last makes them win over the rules
  # without one, whatever their order in msg_rules.conf. A suppression always
  # wins, whatever the order.
  #
  # @return  The number of rules Vivado accepted.
  proc _ConfigureAll {rules} {
    set n 0
    foreach with_scope {0 1} {
      foreach rule $rules {
        if {([dict get $rule scope] ne "") == $with_scope} {
          incr n [_Configure $rule]
        }
      }
    }
    return $n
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
  # @param[in] top_dir  The project folder in Top/.
  # @param[in] quiet    If 1, do not report the lines that cannot be used.
  #
  # @return  A list {found rules}: found is 0 when the project has no
  #          msg_rules.conf, rules the parsed rules without duplicates.
  proc _Load {top_dir {quiet 0}} {
    set conf_file [ConfFile $top_dir]
    if {![file exists $conf_file]} {
      Msg Debug "No $conf_file, no Vivado message rules to apply."
      return [list 0 [list]]
    }
    return [list 1 [_Unique [ParseConf $conf_file $quiet]]]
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
    set n [_ConfigureAll $rules]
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
    set n [_ConfigureAll $rules]

    set removed [list]
    foreach key [_Removed $build_dir $rules] {
      lassign [split $key "\t"] id scope action
      lappend removed "[_RuleText $id $scope]: $action"
    }
    if {[llength $removed] > 0} {
      _Say Warning "[llength $removed] Vivado message rule(s) are no longer in [ConfFile $top_dir] but are still stored\
                    in the project, so they still apply. Press the Hog_msgRules button in the Vivado GUI, or re-create\
                    the project, to remove them:" $removed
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
    set n [_ConfigureAll $rules]
    _WriteState $build_dir $rules

    Msg Info "Vivado message rules refreshed from [ConfFile $top_dir]: $n applied, [llength $removed] removed.\
              They apply from the next synthesis or implementation run."
    return $n
  }


  ## @brief Return the rule matching a message of runme.log, or "" if none.
  #
  # Rules with a scope are tried first, as they are the more specific ones.
  #
  # @param[in] rules  The rules.
  # @param[in] id     The message ID.
  # @param[in] line   The whole message, searched for the scope.
  proc _Match {rules id line} {
    foreach scoped {1 0} {
      foreach rule $rules {
        set scope [dict get $rule scope]
        if {[dict get $rule id] ne $id || ($scope ne "") != $scoped} {
          continue
        }
        if {$scope eq "" || [string first $scope $line] >= 0} {
          return $rule
        }
      }
    }
    return ""
  }


  ## @brief Find in the log of a run what the rules changed, and what is left.
  #
  # A message is counted as changed by a rule when it matches the rule and has
  # the severity the rule sets. A matching message with another severity, e.g.
  # because Vivado refused the rule, is counted with the remaining ones.
  # Suppressed messages are not in the log, so they cannot be counted.
  #
  # @param[in] rules    The rules.
  # @param[in] run_log  The runme.log of the run.
  #
  # @return  A dict with keys:
  #            found      0 if the log could not be read
  #            changed    rule key -> list of {line_number message}
  #            remaining  ERROR, CRITICAL WARNING, WARNING -> list of {line_number message}
  proc Audit {rules run_log} {
    variable actions
    set changed [dict create]
    foreach rule $rules {
      dict set changed [_Key $rule] [list]
    }
    set remaining [dict create ERROR [list] {CRITICAL WARNING} [list] WARNING [list]]

    if {![file exists $run_log] || [catch {open $run_log r} fp]} {
      return [dict create found 0 changed $changed remaining $remaining]
    }
    set n 0
    while {[gets $fp line] >= 0} {
      incr n
      if {![regexp {^(INFO|WARNING|CRITICAL WARNING|ERROR): \[([^\]]+)\]} $line -> severity id]} {
        continue
      }
      set rule [_Match $rules $id $line]
      if {$rule ne "" && [dict get $actions [dict get $rule action]] eq $severity} {
        dict lappend changed [_Key $rule] [list $n $line]
      } elseif {$severity ne "INFO"} {
        dict lappend remaining $severity [list $n $line]
      }
    }
    close $fp
    return [dict create found 1 changed $changed remaining $remaining]
  }


  ## @brief Write the audit log of a run.
  #
  # Lists the rules of this phase, plus the rules of the other phase that
  # changed messages in this run, then the changed messages, the rules that
  # changed nothing, the remaining errors and warnings, and a summary.
  #
  # @param[in] log_file   The audit log to write.
  # @param[in] phase      synth or impl.
  # @param[in] conf_file  The msg_rules.conf the rules come from.
  # @param[in] run_log    The runme.log of the run.
  # @param[in] rules      The rules.
  # @param[in] audit      The result of Audit.
  proc _WriteReport {log_file phase conf_file run_log rules audit} {
    set changed   [dict get $audit changed]
    set remaining [dict get $audit remaining]
    set rule_line [string repeat "=" 100]
    set sep_line  [string repeat "-" 100]
    set row       "%-24s %-8s %7s  %-24s %s"

    set shown [list]
    foreach rule $rules {
      if {[dict get $rule phase] eq $phase || [llength [dict get $changed [_Key $rule]]] > 0} {
        lappend shown $rule
      }
    }

    set fp [open $log_file w]
    puts $fp $rule_line
    puts $fp "VIVADO MESSAGE RULES - [expr {$phase eq "impl" ? "IMPLEMENTATION" : "SYNTHESIS"}]\
              - [clock format [clock seconds] -format {%Y-%m-%d %H:%M:%S}]"
    set conf_files [ConfFiles $conf_file]
    puts $fp "Rules:   [lindex $conf_files 0]"
    foreach included [lrange $conf_files 1 end] {
      puts $fp "Include: $included"
    }
    puts $fp "Run log: $run_log"
    puts $fp $rule_line
    if {![dict get $audit found]} {
      puts $fp "\n$run_log could not be read: the messages of this run were not checked."
    }

    puts $fp "\nRULES\n$sep_line"
    puts $fp [format $row ID ACTION CHANGED SCOPE DESCRIPTION]
    foreach rule $shown {
      set scope [dict get $rule scope]
      if {$scope eq ""} {
        set scope "-"
      }
      if {[dict get $rule action] eq "suppress"} {
        set n "-"
      } else {
        set n [llength [dict get $changed [_Key $rule]]]
      }
      puts $fp [format $row [dict get $rule id] [dict get $rule action] $n $scope [dict get $rule desc]]
    }
    puts $fp "CHANGED: messages of this run whose severity the rule changed. Suppressed messages are not in the run log."

    puts $fp "\nCHANGED MESSAGES\n$sep_line"
    set n_changed 0
    foreach rule $shown {
      set messages [dict get $changed [_Key $rule]]
      if {[llength $messages] == 0} {
        continue
      }
      incr n_changed [llength $messages]
      puts $fp "\n[_RuleText [dict get $rule id] [dict get $rule scope]] [dict get $rule action]:\
                [llength $messages] message(s) - [dict get $rule desc]"
      foreach message $messages {
        lassign $message line_number text
        puts $fp "  runme.log:$line_number: $text"
      }
    }
    if {$n_changed == 0} {
      puts $fp "  (none)"
    }

    puts $fp "\nRULES THAT CHANGED NOTHING IN THIS RUN (no longer needed?)\n$sep_line"
    set n_unused 0
    foreach rule $shown {
      if {[dict get $rule action] ne "suppress" && [llength [dict get $changed [_Key $rule]]] == 0} {
        incr n_unused
        puts $fp "  [_RuleText [dict get $rule id] [dict get $rule scope]] [dict get $rule action]\
                  ([_Where $rule]) - [dict get $rule desc]"
      }
    }
    if {$n_unused == 0} {
      puts $fp "  (none)"
    }

    foreach {severity title} {ERROR "REMAINING ERRORS" {CRITICAL WARNING} "REMAINING CRITICAL WARNINGS" WARNING "REMAINING WARNINGS"} {
      puts $fp "\n$title\n$sep_line"
      set messages [dict get $remaining $severity]
      if {[llength $messages] == 0} {
        puts $fp "  (none)"
      }
      foreach message $messages {
        lassign $message line_number text
        puts $fp "  runme.log:$line_number: $text"
      }
    }

    puts $fp "\n$rule_line\nSUMMARY\n$sep_line"
    puts $fp [format "  Messages changed by the rules:  %d" $n_changed]
    puts $fp [format "  Rules that changed nothing:     %d" $n_unused]
    puts $fp [format "  Remaining errors:               %d" [llength [dict get $remaining ERROR]]]
    puts $fp [format "  Remaining critical warnings:    %d" [llength [dict get $remaining {CRITICAL WARNING}]]]
    puts $fp [format "  Remaining warnings:             %d" [llength [dict get $remaining WARNING]]]
    puts $fp $rule_line
    close $fp
  }


  ## @brief Write the audit log of a run, next to its runme.log.
  #
  # The log is called msg_rules_synth.log or msg_rules_impl.log. Problems in
  # msg_rules.conf are not reported again: the run already did when it applied
  # the rules.
  #
  # @param[in] top_dir  The project folder in Top/.
  # @param[in] phase    synthesis or implementation.
  # @param[in] run_dir  The folder of the run, containing runme.log.
  # @param[in] dst_dir  If not empty, the bin/ folder of the project: the log is
  #                     also copied to its reports/ folder.
  #
  # @return  The path of the audit log, or "" if there is none.
  proc Report {top_dir phase run_dir {dst_dir ""}} {
    lassign [_Load $top_dir 1] found rules
    if {!$found} {
      return ""
    }
    set phase    [_Phase $phase]
    set run_log  [file normalize [file join $run_dir runme.log]]
    set log_file [file normalize [file join $run_dir msg_rules_$phase.log]]
    set audit    [Audit $rules $run_log]
    if {[catch {_WriteReport $log_file $phase [ConfFile $top_dir] $run_log $rules $audit} err]} {
      Msg Warning "Cannot write the Vivado message rules audit log $log_file: $err"
      return ""
    }
    if {$dst_dir ne ""} {
      catch {
        file mkdir [file join $dst_dir reports]
        file copy -force $log_file [file join $dst_dir reports]
      }
    }

    set n_changed 0
    dict for {key messages} [dict get $audit changed] {
      incr n_changed [llength $messages]
    }
    set remaining [dict get $audit remaining]
    Msg Info "Vivado message rules changed $n_changed message(s) in this run. Remaining:\
              [llength [dict get $remaining ERROR]] error(s), [llength [dict get $remaining {CRITICAL WARNING}]] critical warning(s),\
              [llength [dict get $remaining WARNING]] warning(s). Audit log: $log_file"
    return $log_file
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
