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
# Sourced by the Hog_msgRules button of the Vivado GUI: brings the message
# rules stored in the open project in line with its Top/<project>/msg_rules.conf,
# without re-creating the project.

source [file join [file dirname [info script]] msg_rules.tcl]
Tools::Vivado::MsgRules::RefreshCurrentProject
