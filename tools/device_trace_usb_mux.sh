#!/system/bin/sh
set -u

cmd="${1:-}"
base="${2:-}"
hold_ms="${3:-1500}"

if [ -z "$cmd" ] || [ -z "$base" ]; then
  echo "usage: $0 <sethub|setalt|switchport> <output_base> [hold_ms]" >&2
  exit 2
fi

trace_dir=/sys/kernel/tracing
driver=/data/local/tmp/clienttest_pty_driver
trace_file="${base}-trace.txt"
driver_log="${base}-driver.log"
driver_out="${base}-driver.out"
setup_log="${base}-setup.log"

log() {
  echo "$*" >> "$setup_log"
}

enable_group() {
  group="$1"
  if [ -d "$trace_dir/events/$group" ]; then
    echo 1 > "$trace_dir/events/$group/enable" 2>>"$setup_log" || true
    log "enabled group $group"
  fi
}

disable_group() {
  group="$1"
  if [ -d "$trace_dir/events/$group" ]; then
    echo 0 > "$trace_dir/events/$group/enable" 2>>"$setup_log" || true
  fi
}

add_probe() {
  name="$1"
  symbol="$2"
  echo "p:${name} ${symbol}" >> "$trace_dir/kprobe_events" 2>>"$setup_log" \
    && log "probe ${name} ${symbol}" \
    || log "probe_failed ${name} ${symbol}"
}

run_cycle() {
  case "$cmd" in
    sethub)
      "$driver" sethub-cycle 1 0 "$hold_ms" "$driver_log" > "$driver_out" 2>&1
      ;;
    setalt)
      "$driver" setalt-cycle 1 0 "$hold_ms" "$driver_log" > "$driver_out" 2>&1
      ;;
    switchport)
      "$driver" switchport-cycle 1 0 "$hold_ms" "$driver_log" > "$driver_out" 2>&1
      ;;
    *)
      echo "unknown cmd: $cmd" >&2
      return 2
      ;;
  esac
}

rm -f "$trace_file" "$driver_log" "$driver_out" "$setup_log"
echo "[trace] cmd=$cmd hold_ms=$hold_ms base=$base" > "$setup_log"

echo 0 > "$trace_dir/tracing_on" 2>>"$setup_log" || true
disable_group kprobes
disable_group gpio
disable_group gadget
disable_group dwc3
disable_group regulator
echo > "$trace_dir/trace" 2>>"$setup_log" || true
echo > "$trace_dir/kprobe_events" 2>>"$setup_log" || true

add_probe p_rtk_select_hub rtk_usb_hub_select_cur_hub
add_probe p_rtk_check_downstream rtk_usb_hub_check_and_set_hub_downstream_port_state
add_probe p_rtk_usp_enable rtk_usb_hub_usp_enable
add_probe p_rtk_host_port_onoff rtk_usb_host_port_onoff
add_probe p_rtk_special_dsp rtk_usb_hub_specail_dsp_enable
add_probe p_rtk_dsp rtk_usb_hub_dsp_enable
add_probe p_rtk_switch_hub rtk_usb_hub_switch_hub
add_probe p_rtk_vbus_toggle rtk_usb_vbus_toggle
add_probe p_rtk_otg_switch rtk_otg_switch_handler
add_probe p_dwc3_role dwc3_usb_role_switch_set
add_probe p_gpio_value gpiod_set_value
add_probe p_gpio_value_sleep gpiod_set_value_cansleep
add_probe p_gpio_raw_value gpiod_set_raw_value
add_probe p_gpio_raw_value_sleep gpiod_set_raw_value_cansleep
add_probe p_rtk_gpio_output rtk_gpio_output
add_probe p_rtk_gpio_output_get rtk_gpio_output_get
add_probe p_rtk_gpio_find rtk_gpio_find
add_probe p_rtk_gpio_get_pcb_info rtk_gpio_get_pcb_info
add_probe p_i2c_rtk_switch_gpio i2c_rtk_switch_gpio

enable_group kprobes
enable_group gpio
enable_group gadget
enable_group regulator
echo 1 > "$trace_dir/tracing_on" 2>>"$setup_log" || true

run_cycle
cycle_rc=$?

echo 0 > "$trace_dir/tracing_on" 2>>"$setup_log" || true
cat "$trace_dir/trace" > "$trace_file" 2>>"$setup_log" || true
disable_group kprobes
disable_group gpio
disable_group gadget
disable_group dwc3
disable_group regulator
echo > "$trace_dir/kprobe_events" 2>>"$setup_log" || true

echo "[trace] cycle_rc=$cycle_rc" >> "$setup_log"
exit "$cycle_rc"
