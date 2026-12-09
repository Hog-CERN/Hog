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

import vitis
import os
import re
import sys
import json
from hsi import *
from xsdb import *

# Import functions from SharedCommands
_shared_commands_path = os.path.join(os.path.dirname(__file__), "SharedCommands.py")
if os.path.exists(_shared_commands_path):
  import importlib.util
  spec = importlib.util.spec_from_file_location("shared_commands", _shared_commands_path)
  shared_commands = importlib.util.module_from_spec(spec)
  spec.loader.exec_module(shared_commands)
  PrintInfo = shared_commands.PrintInfo
  PrintError = shared_commands.PrintError
  PrintWarning = shared_commands.PrintWarning
  InitVitisWorkspace = shared_commands.InitVitisWorkspace
  CheckBspPathLength = shared_commands.CheckBspPathLength
else:
  print("ERROR: [Hog:Python:PlatformCommands.py] Failed to import SharedCommands, file not found: %s" % _shared_commands_path)


def ParsePlatformOptions(platform_options_str):
  """
  Parse platform options string into dictionary
  Args:
    platform_options_str: String like "{ -name TestPlatform1 -proc psu_cortexa53_0 ... }"
  Returns:
    Dictionary with extracted options
  """
  options_str = platform_options_str.strip("{}").strip()

  # Find all -key patterns and their values
  pattern = r'-(\w+)\s+'
  matches = list(re.finditer(pattern, options_str))

  opt_dict = {}
  for i, match in enumerate(matches):
    key = match.group(1)
    # Find the start of the value (end of current match)
    value_start = match.end()
    # Find the end of the value (start of next match, or end of string)
    if i + 1 < len(matches):
      value_end = matches[i + 1].start()
    else:
      value_end = len(options_str)

    value = options_str[value_start:value_end].strip()
    opt_dict[key] = value

  return opt_dict

def StrToBool(value):
  """
  Convert string to boolean
  Args:
    value: String or boolean value
  Returns:
    bool: Converted boolean value, or None if value is None
  """
  if value is None:
    return None
  if isinstance(value, bool):
    return value
  if isinstance(value, str):
    return value.lower() in ('true', '1', 'yes', 'on')
  return False

def ParseAdvancedOptions(value):
  """
  Parse advanced_options from string to dictionary
  Args:
    value: String representation of dict or actual dict
  Returns:
    dict: Parsed dictionary or None
  """
  if value is None:
    return None
  if isinstance(value, dict):
    return value
  if isinstance(value, str):
    try:
      return json.loads(value)
    except json.JSONDecodeError:
      PrintWarning("Could not parse advanced_options as JSON: %s" % value)
      return None
  return None

def ValidateRequiredOptions(options):
  """
  Validate that required options are present
  Args:
    options: Dictionary of parsed options
  Returns:
    tuple: (is_valid, error_message)
  """
  # name is always required
  if not options.get("name"):
    return False, "Missing required option: name"

  # At least one of hw_design, emu_design, or platform_xpfm_path must be provided
  has_hw_design = options.get("hw_design") or options.get("hw")
  has_emu_design = options.get("emu_design")
  has_xpfm = options.get("platform_xpfm_path")

  if not has_hw_design and not has_emu_design and not has_xpfm:
    return False, "Missing required option: at least one of 'hw_design', 'emu_design', or 'platform_xpfm_path' must be specified"

  return True, None

def ExtractProcsFromXsa(xsa_path, output_file):
  """Extract soft-processor information from an XSA file using the HSI Python API.

  HSI's Python surface is not stable across Vitis installs:
    - some installs return an object from ``HwManager.open_hw_design(xsa)``
      that exposes ``get_cells(...)`` and per-cell attribute access;
    - some return only the design name (a plain string);
    - some expose no equivalent classmethod on ``HwManager`` at all.

  Because PROC_MAP extraction is best-effort and only meaningful for designs
  that contain soft processors, this function tries the object-style API and,
  if it is not available on the current install, returns an empty result
  instead of raising. Genuine HSI failures (e.g. the XSA cannot be opened at
  all) still propagate so the caller can flag them as real errors.

  Args:
    xsa_path: Path to the XSA file.
    output_file: Path to output PROC_MAP file (one "<hier_name> <address_tag>"
                 line per soft processor). Not written if no processors are
                 found.

  Returns:
    Dictionary with key ``processors`` mapping to a list of dicts. Empty for
    hard-processor-only XSAs and for HSI variants where the cell API cannot
    be queried.
  """
  processors = []

  HwDesign = HwManager.open_hw_design(xsa_path)

  # Probe the surface this HSI install exposes; if the design handle does not
  # provide get_cells(), we cannot enumerate cells from here and there is no
  # portable fallback. Skip extraction silently - the platform build does not
  # need PROC_MAP for hard-processor-only designs.
  if not hasattr(HwDesign, 'get_cells'):
    return {'processors': processors}

  for proc in HwDesign.get_cells(hierarchical='true', filter='IP_TYPE==PROCESSOR'):
    # Hard processors (e.g. psu_cortexa53, ps7_cortexa9) are PROCESSOR cells too,
    # keep only soft processors, as the Vitis Classic flow does
    if not re.search(r'microblaze|risc', str(proc), re.IGNORECASE):
      continue
    PrintInfo("Found soft processor in XSA: name=%s, address_tag=%s"
              % (proc.hier_name, proc.address_tag))
    processors.append({
      'name': proc,
      'hier_name': proc.hier_name,
      'address_tag': proc.address_tag,
    })

  if output_file and processors:
    output_dir = os.path.dirname(output_file)
    if output_dir and not os.path.exists(output_dir):
      os.makedirs(output_dir, exist_ok=True)
    with open(output_file, 'w') as f:
      for proc_info in processors:
        f.write("%s %s\n" % (proc_info['hier_name'], proc_info['address_tag']))

  return {'processors': processors}

def CreatePlatform(platform_options=None, ws_dir=None):
  """
  Create a Vitis Unified platform component
  Args:
    platform_options: String or dict with platform options
    ws_dir: Workspace directory path
  Returns:
    bool: True if successful, False otherwise
  """
  try:
    # Parse platform options
    if isinstance(platform_options, str):
      options = ParsePlatformOptions(platform_options)
    elif isinstance(platform_options, dict):
      options = platform_options
    else:
      PrintError("platform_options must be a string or dictionary")
      return False

    # Validate required options
    is_valid, error_msg = ValidateRequiredOptions(options)
    if not is_valid:
      PrintError(error_msg)
      return False

    # Required arguments
    name = options.get("name")
    hw_design = options.get("hw_design") or options.get("hw") or ''
    emu_design = options.get("emu_design") or ''
    platform_xpfm_path = options.get("platform_xpfm_path") or ''

    # Determine XSA path for processor extraction
    # If hw_design is not provided, we can't extract soft processors
    xsa_path = hw_design if hw_design else None

    # Optional arguments (only include if explicitly provided)
    desc = options.get("desc")
    os_type = options.get("os")
    cpu = options.get("cpu") or options.get("proc")  # Support both "cpu" and "proc"
    domain_name = options.get("domain_name")
    template = options.get("template")

    # Boolean options - convert from string if provided
    no_boot_bsp = StrToBool(options.get("no_boot_bsp")) if "no_boot_bsp" in options else None
    is_pmufw_req = StrToBool(options.get("is_pmufw_req")) if "is_pmufw_req" in options else None
    generate_dtb = StrToBool(options.get("generate_dtb")) if "generate_dtb" in options else None

    # For ZynqMP platforms, ensure is_pmufw_req is True to create boot directory structure
    # Detect ZynqMP by checking CPU name (psu_cortexa53, psu_cortexr5) or XSA path
    is_zynqmp = False
    if cpu:
      cpu_lower = cpu.lower()
      if "psu_cortexa53" in cpu_lower or "psu_cortexr5" in cpu_lower:
        is_zynqmp = True
    elif hw_design and ("zynqmp" in hw_design.lower() or "zu" in hw_design.lower()):
      is_zynqmp = True

    if is_zynqmp and is_pmufw_req is None:
      is_pmufw_req = True
      PrintInfo("Detected ZynqMP platform, setting is_pmufw_req=True to create boot directory structure")

    # Create export directory with all binaries for a given platform
    if is_zynqmp and domain_name is None:
      domain_name = name
      PrintInfo("Detected ZynqMP platform, setting domain_name=%s to match platform name" % name)

    # Path options
    fsbl_target = options.get("fsbl_target")
    fsbl_path = options.get("fsbl_path")
    pmufw_Elf = options.get("pmufw_Elf")

    # Advanced options, parse from string if needed
    advanced_options = ParseAdvancedOptions(options.get("advanced_options"))

    # Build kwargs dictionary for create_platform_component
    # Include all arguments, using API defaults for optional ones not provided
    platform_kwargs = {
      "name": name,
      "hw_design": hw_design,
      "emu_design": emu_design,
      "platform_xpfm_path": platform_xpfm_path
    }

    # Add optional arguments only if explicitly provided
    if desc is not None:
      platform_kwargs["desc"] = desc
    if os_type is not None:
      platform_kwargs["os"] = os_type
    if cpu is not None:
      platform_kwargs["cpu"] = cpu
    if domain_name is not None:
      platform_kwargs["domain_name"] = domain_name
    if template is not None:
      platform_kwargs["template"] = template
    if no_boot_bsp is not None:
      platform_kwargs["no_boot_bsp"] = no_boot_bsp
    if fsbl_target is not None:
      platform_kwargs["fsbl_target"] = fsbl_target
    if fsbl_path is not None:
      platform_kwargs["fsbl_path"] = fsbl_path
    if pmufw_Elf is not None:
      platform_kwargs["pmufw_Elf"] = pmufw_Elf
    if is_pmufw_req is not None:
      platform_kwargs["is_pmufw_req"] = is_pmufw_req
    if generate_dtb is not None:
      platform_kwargs["generate_dtb"] = generate_dtb
    if advanced_options is not None:
      platform_kwargs["advanced_options"] = advanced_options

    # Warn before the long BSP build starts, not after it has failed
    CheckBspPathLength(ws_dir, name, cpu)

    # Extract processor information from XSA before starting the Vitis client,
    # so HSI does not interfere with the Vitis server session.
    # The PROC_MAP file is written only after the workspace is set: Vitis refuses
    # to use a non-empty folder that is not yet a workspace.
    proc_map_file = os.path.join(ws_dir, "%s.PROC_MAP" % name)
    processors = []
    if xsa_path and os.path.exists(xsa_path):
      PrintInfo("Opening hardware design to check if proc to cell mapping needs to be extracted for soft processors...")
      try:
        result = ExtractProcsFromXsa(xsa_path, None)
        processors = result.get('processors', [])
        if len(processors) == 0:
          PrintInfo("No soft processors found in XSA (this is normal for hard processors like ARM)")
      except Exception as e:
        PrintError("Failed to extract processor information from XSA '%s': %s" % (xsa_path, str(e)))
        return False

    # Remove stale platform directory if it already exists from a previous run,
    # otherwise Vitis may fail to re-create the platform component cleanly
    import shutil
    platform_dir = os.path.join(ws_dir, name)
    if os.path.isdir(platform_dir):
      PrintInfo("Removing existing platform directory '%s' before re-creation..." % platform_dir)
      shutil.rmtree(platform_dir, ignore_errors=True)

    client = InitVitisWorkspace(ws_dir)
    if client is None:
      return False

    if processors:
      with open(proc_map_file, 'w') as f:
        for proc_info in processors:
          f.write("%s %s\n" % (proc_info['hier_name'], proc_info['address_tag']))
      PrintInfo("Extracted processor information for %d soft processor(s) to %s" % (len(processors), proc_map_file))

    # Create platform component
    try:
      PrintInfo("Creating platform component '%s'..." % name)
      PrintInfo("  Options: %s" % ', '.join(['%s=%s' % (k, v) for k, v in platform_kwargs.items() if v]))
      platform = client.create_platform_component(**platform_kwargs)
      PrintInfo("Platform component '%s' created successfully" % name)
    except Exception as e:
      PrintError("Failed to create platform component: %s" % e)
      vitis.dispose()
      return False

    # Get platform component
    try:
      platform = client.get_component(name=name)
    except Exception as e:
      PrintError("Failed to get platform component '%s': %s" % (name, e))
      vitis.dispose()
      return False

    # Build platform
    try:
      PrintInfo("Building platform '%s'..." % name)
      status = platform.build()
      if status:
        PrintError("Failed to build platform '%s', build returned status %s" % (name, status))
        vitis.dispose()
        return False
      PrintInfo("Platform '%s' built successfully" % name)
    except Exception as e:
      PrintError("Failed to build platform '%s': %s" % (name, e))
      vitis.dispose()
      return False

    # Closes all client connections and terminates the connection to the server
    vitis.dispose()
    return True

  except Exception as e:
    PrintError("Unexpected error in create_platform: %s" % e)
    import traceback
    traceback.print_exc()
    sys.stdout.flush()
    try:
      vitis.dispose()
    except:
      pass
    return False


if __name__ == "__main__":
  if len(sys.argv) < 3:
    PrintError("Workspace path is required")
    print("Usage: HOG_VITIS_PLATFORM_OPTIONS='{ -name <platform_name> -hw <xsa_file_path> -os <os_type> -proc <cpu_type> }' \\", flush=True)
    print("         vitis -s PlatformCommands.py create_platform <workspace_path>", flush=True)
    print("\nExample:", flush=True)
    print("  HOG_VITIS_PLATFORM_OPTIONS='{ -name TestPlatform1 -hw my_project.xsa -proc psu_cortexa53_0 -os standalone }' \\", flush=True)
    print("         vitis -s PlatformCommands.py create_platform my_workspace_path", flush=True)
    sys.exit(1)

  command = sys.argv[1]
  if command != "create_platform":
    PrintError("Unknown command: %s" % command)
    print("Available command: create_platform", file=sys.stderr, flush=True)
    sys.exit(1)

  # The options contain spaces, so they are passed in the environment. As a command
  # line argument they get split by the Windows shell that runs vitis.bat, and the
  # braces mean nothing outside Tcl.
  platform_options = os.environ.get("HOG_VITIS_PLATFORM_OPTIONS")
  if not platform_options:
    PrintError("HOG_VITIS_PLATFORM_OPTIONS is not set, it must contain the platform options")
    sys.exit(1)

  ws_dir = sys.argv[2]
  result = CreatePlatform(platform_options=platform_options, ws_dir=ws_dir)
  sys.exit(0 if result else 1)