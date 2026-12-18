# shellcheck shell=bash
# Guided ADT dump: the dump itself runs on a SECOND host via m1n1's
# proxyclient, never on this machine. This helper prints the exact commands
# for that host, pre-filled with this machine's model.

adt_helper() {
  local model compatible compat_path
  model=$(machine_model)
  compatible=""
  compat_path=$(syspath /proc/device-tree/compatible)
  if [[ -r $compat_path ]]; then
    compatible=$(tr '\0' ' ' <"$compat_path" 2>/dev/null || true)
  fi

  {
    echo "ADT capture instructions for this machine"
    echo "model:      ${model:-unknown}"
    echo "compatible: ${compatible:-unknown}"
    cat <<'EOF'

The Apple Device Tree (ADT) is dumped from macOS on THIS machine while it
is connected over USB to a second host running m1n1's proxyclient. Never
dump or share more than you are comfortable with; an ADT contains hardware
identifiers.

On the second host (one time):
    git clone https://github.com/AsahiLinux/m1n1 --recurse-submodules
    pip install -r m1n1/proxyclient/requirements.txt

Put the target machine in DFU and connect it to the second host, then:
    cd m1n1/proxyclient
    python3 -m m1n1.proxy        # leaves the target suspended under m1n1
    python3 experiments/dt.py > adt-<model>.txt

Before attaching the file to an issue, scrub these if present:
    serial-number, wifi-mac, bluetooth-mac, ethernet-mac, unique-chip-id

Then attach adt-<model>.txt to the ADT collection issue:
    https://github.com/michaelmonetized/omnux/issues/4
EOF
  } | collect_write adt/instructions.txt
}
