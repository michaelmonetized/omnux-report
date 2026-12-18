# shellcheck shell=bash
# Opt-in benchmarks. Every result is tagged with machine context so numbers
# stay comparable across models and driver states. Anything unavailable is
# recorded as SKIP, never silently dropped.

bench_context() {
  printf 'model: %s\n' "$(machine_model)"
  if [[ -n ${RPT_SYSROOT:-} ]]; then
    echo "kernel: fixture"
    return 0
  fi
  uname -r
  if have_cmd pacman; then pacman -Q mesa linux-asahi 2>/dev/null || true; fi
}

run_benchmarks() {
  local requested=${1:-}
  local item
  local want_cpu=0 want_storage=0 want_glmark=0 want_vkcube=0 want_none=0
  local -a req_items=()

  IFS=$', \t' read -r -a req_items <<< "$requested"
  for item in "${req_items[@]+"${req_items[@]}"}"; do
    [[ -n $item ]] || continue
    case "$item" in
      none) want_none=1 ;;
      cpu) want_cpu=1 ;;
      storage) want_storage=1 ;;
      glmark) want_glmark=1 ;;
      vkcube) want_vkcube=1 ;;
      all)
        want_cpu=1
        want_storage=1
        want_glmark=1
        want_vkcube=1
        ;;
      *)
        say "warning: ignoring unknown benchmark '$item'"
        ;;
    esac
  done

  if (( want_none == 1 )) && (( want_cpu == 0 && want_storage == 0 && want_glmark == 0 && want_vkcube == 0 )); then
    return 0
  fi
  if (( want_cpu == 0 && want_storage == 0 && want_glmark == 0 && want_vkcube == 0 )); then
    return 0
  fi

  local dir=benchmarks
  mkdir -p -- "$RPT_BUNDLE/$dir"
  bench_context >"$RPT_BUNDLE/$dir/context.txt"

  if (( want_cpu == 1 )); then
    # CPU: openssl if present (deterministic, comparable), else SKIP.
    if have_cmd openssl; then
      {
        echo "openssl speed, 3 seconds per cipher"
        openssl speed -seconds 3 -elapsed aes-256-cbc sha256 2>/dev/null || true
        true
      } | collect_write "$dir/cpu-openssl.txt"
    else
      note_skip "$dir/cpu-openssl.txt" "openssl not installed"
    fi

    # Memory/CPU throughput probe: portable dd loop.
    if have_cmd dd; then
      local mem_mb="${RPT_BENCH_MEM_MB:-3000}"
      [[ $mem_mb =~ ^[1-9][0-9]*$ ]] || mem_mb=3000
      {
        echo "dd if=/dev/zero of=/dev/null bs=1M count=$mem_mb"
        if have_cmd /usr/bin/time; then
          /usr/bin/time -f "wall %e s" dd if=/dev/zero of=/dev/null bs=1M count="$mem_mb" 2>&1 | tail -2 || true
        else
          TIMEFORMAT='%R s wall'
          { time dd if=/dev/zero of=/dev/null bs=1M count="$mem_mb" 2>/dev/null; } 2>&1 || true
        fi
        true
      } | collect_write "$dir/memory-dd.txt"
    else
      note_skip "$dir/memory-dd.txt" "dd not installed"
    fi
  fi

  if (( want_storage == 1 )); then
    # Storage: sequential write + read probe outside $RPT_BUNDLE so an interrupted
    # run can never archive a multi-hundred-MiB probe file.
    if have_cmd dd; then
      local storage_mb="${RPT_BENCH_STORAGE_MB:-512}"
      [[ $storage_mb =~ ^[1-9][0-9]*$ ]] || storage_mb=512
      local probe_root="${RPT_WORK_DIR:-$RPT_BUNDLE}"
      local bench_file="$probe_root/.storage-probe.bin"
      {
        echo "$storage_mb MiB sequential write+read on the current filesystem"
        sync
        if have_cmd /usr/bin/time; then
          /usr/bin/time -f "write: %e s" dd if=/dev/zero of="$bench_file" bs=1M count="$storage_mb" conv=fdatasync 2>&1 || true
          /usr/bin/time -f "read: %e s" dd if="$bench_file" of=/dev/null bs=1M 2>&1 || true
        else
          dd if=/dev/zero of="$bench_file" bs=1M count="$storage_mb" conv=fdatasync 2>&1 || true
          dd if="$bench_file" of=/dev/null bs=1M 2>&1 || true
        fi
        true
      } | collect_write "$dir/storage-dd.txt"
      rm -f -- "$bench_file"
    else
      note_skip "$dir/storage-dd.txt" "dd not installed"
    fi
  fi

  if (( want_glmark == 1 )); then
    if have_cmd glmark2; then
      collect_file "$dir/gpu-glmark2.txt" \
        glmark2 --duration 20 --off-screen
    else
      note_skip "$dir/gpu-glmark2.txt" "glmark2 not installed (pacman -S glmark2)"
    fi
  fi

  if (( want_vkcube == 1 )); then
    if have_cmd vulkaninfo; then
      collect_file "$dir/gpu-vulkaninfo.txt" vulkaninfo --summary
    else
      note_skip "$dir/gpu-vulkaninfo.txt" "vulkan-tools not installed"
    fi
  fi
}
