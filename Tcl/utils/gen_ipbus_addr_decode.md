# gen_ipbus_addr_decode.tcl

A pure-Tcl port of the IPbus address-decoder generator
`/opt/cactus/bin/uhal/tools/gen_ipbus_addr_decode` (uHAL 2.8).

It reads a uHAL XML address table and writes `ipbus_decode_<table_name>.vhd`,
the VHDL package containing the IPbus slave-select function. Only core Tcl is
used: no uHAL, Python, Boost or tdom. That means it runs inside Vivado, or with
plain `tclsh`, on machines without cactus installed.

## Usage

Standalone:

```bash
tclsh gen_ipbus_addr_decode.tcl [options] addr_table.xml
vivado -mode batch -source gen_ipbus_addr_decode.tcl -tclargs [options] addr_table.xml
```

From a Vivado Tcl console or build script:

```tcl
source gen_ipbus_addr_decode.tcl          ;# no arguments: just defines the command
gen_ipbus_addr_decode -o ../hdl addr_table.xml
```

Used as a command, it returns the path of the generated file. On failure it
raises a Tcl error and does not exit Vivado.

### Options

| Option | Meaning |
|---|---|
| `-v`, `--verbose` | Info messages (slave list, significant address bits) |
| `-d`, `--debug` | Debug messages (full node tree) |
| `-n`, `--dry-run` | Check the table but don't write the VHDL |
| `-t`, `--template FILE` | Use a different decoder template. The default is a built-in, byte-exact copy of `/opt/cactus/etc/uhal/tools/ipbus_addr_decode.vhd` |
| `--no-timestamp` | Leave the timestamp out of the generated comments |
| `-o`, `--output-dir DIR` | Output directory (default: current directory). *Not in the Python tool.* |

### Exit codes (standalone)

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | Bad arguments, or the address table can't be read or parsed |
| 2 | Node address errors: overlap, misalignment, width too small, etc. |

Errors and warnings go to stderr as `LEVEL\t: message`, the same as the Python tool.

## What it reproduces

**From uHAL** (taken from the installed uHAL 2.8 library):

- Node addresses are relative: absolute = parent absolute + `address`, wrapping at 32 bits.
- Siblings are sorted by absolute address. The node list is a depth-first walk with parents before children.
- A node with `module="file://x.xml"` is replaced by the top `<node>` of `x.xml`. The path is relative to the including file, and a glob must match exactly one file. The referencing node's `id` is kept, and so are its `address` and `fwinfo` if it gives them. Its own child nodes are ignored.
- `fwinfo="endpoint;width=N"` marks an endpoint with an optional address width.
- `mode`: `single` (default), `block` / `incremental` / `inc`, `port` / `non-incremental` / `non-inc`. A node that has children is hierarchical.
- Nodes with a `mask` attribute (bit fields) are excluded, as in the Python tool.

**From the Python tool**, the logic is ported directly: endpoint width assignment
and its checks, the overlap and alignment checks, the significant-address-bit
calculation, the `std_match` patterns, the slave constants, `IPBUS_SEL_WIDTH`, and
the log messages.

## Testing

The Python tool was run alongside this script on 8 address tables. With
`--no-timestamp`, stdout, stderr, exit codes and the generated `.vhd` were
identical in every case. The tables covered:

- nested modules, including the same module included several times
- block, port and bit-mask nodes
- endpoints inside endpoints, with explicit and calculated widths
- nodes listed out of address order
- numeric-looking node ids
- error cases: overlap, misalignment, size larger than the width, missing width
- uHAL's own test tables (`/opt/cactus/etc/uhal/tests/dummy_*.xml`)

Limits of that testing:

- uHAL could not be run on the test machine, so the Python tool was given the
  node list this script read from each table. That fully checks the decoder
  logic. The XML reading rules come from the uHAL 2.8 library but were not
  compared against a real uHAL run.
- Tested with Tcl 9.0 only. Vivado ships Tcl 8.5 or 8.6. The script avoids
  commands those versions lack, but hasn't been run on them.

## Known differences from the Python tool

- **Hex fwinfo widths are accepted.** `fwinfo="endpoint;width=0x10"` works.
  The Python tool crashes on it with a traceback.
- **Width rounding bug is kept on purpose.** When a width is calculated (not
  given) and the endpoint span is exactly 2^29 or 2^31, the Python tool's
  floating-point `ceil(log2(...))` gives one bit too many (30 or 32). This port
  uses the same arithmetic so the VHDL matches.
- **Equal-address siblings stay in file order.** uHAL uses an unstable sort,
  which can reorder such siblings, but only when a node has more than 16
  children.
- **Simple XML reader.** It handles comments, processing instructions, CDATA,
  single or double quotes, `>` inside attribute values, and entities. It is not
  a validating parser, and a DOCTYPE with nested `[...]` sections would confuse
  it. Address tables don't normally contain either.
- **Output directory option.** `-o` is new. The Python tool always writes to
  the current directory.
