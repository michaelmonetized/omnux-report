# shellcheck shell=bash
# Opt-in benchmarks. Every result is tagged with machine context so numbers
# stay comparable across models and driver states. Anything unavailable is
# recorded as SKIP, never silently dropped.

bench_context() {
  printf 'model: %s\n' "$(machine_model)"
  uname -r
  if have_cmd pacman; then pacman -Q mesa linux-asahi 2>/dev/null || true; fi
}

run_benchmarks() {
  local requested=${1:-}
  if [[ $requested == none ]]; then return 0; fi
  local dir=benchmarks
  mkdir -p "$RPT_BUNDLE/$dir"
  bench_context >"$RPT_BUNDLE/$dir/context.txt"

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
  {
    echo "dd if=/dev/zero of=/dev/null bs=1M count=3000"
    if have_cmd /usr/bin/time; then
      /usr/bin/time -f "wall %e s" dd if=/dev/zero of=/dev/null bs=1M count=3000 2>&1 | tail -2 || true
    else
      TIMEFORMAT='%R s wall'
      { time dd if=/dev/zero of=/dev/null bs=1M count=3000 2>/dev/null; } 2>&1 || true
    fi
    true
  } | collect_write "$dir/memory-dd.txt"

  # Storage: sequential write + read on the filesystem we run from.
  if have_cmd dd; then
    local bench_file="$RPT_BUNDLE/.storage-probe.bin"
    {
      echo "512 MiB sequential write+read on the current filesystem"
      sync
      if have_cmd /usr/bin/time; then
        /usr/bin/time -f "write: %e s" dd if=/dev/zero of="$bench_file" bs=1M count=512 conv=fdatasync 2>&1 || true
        /usr/bin/time -f "read: %e s" dd if="$bench_file" of=/dev/null bs=1M 2>&1 || true
      else
        dd if=/dev/zero of="$bench_file" bs=1M count=512 conv=fdatasync 2>&1 || true
        dd if="$bench_file" of=/dev/null bs=1M 2>&1 || true
      fi
      rm -f "$bench_file"
      true
    } | collect_write "$dir/storage-dd.txt"
  fi

  case ",$requested," in
    *,glmark,*|*,all,*)
      if have_cmd glmark2; then
        collect_file "$dir/gpu-glmark2.txt" \
          glmark2 --duration 20 --off-screen
      else
        note_skip "$dir/gpu-glmark2.txt" "glmark2 not installed (pacman -S glmark2)"
      fi
      ;;
  esac

  case ",$requested," in
    *,vkcube,*|*,all,*)
      if have_cmd vulkaninfo; then
        collect_file "$dir/gpu-vulkaninfo.txt" vulkaninfo --summary
      else
        note_skip "$dir/gpu-vulkaninfo.txt" "vulkan-tools not installed"
      fi
      ;;
  esac
}
