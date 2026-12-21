#!/usr/bin/env bash
# Writes a PipeWire filter-chain config that presents a stereo "iMac Speakers"
# output and feeds the iMac19,1's four speaker channels (needs the patched
# CS8409 driver loaded, and the sound card in the "Pro Audio" profile):
#
#   hardware channel 0 (AUX0) = left tweeter   -> silent (its amp channel crackles), unless LT=on
#   hardware channel 1 (AUX1) = right tweeter  -> high-pass at XOVER
#   hardware channel 2 (AUX2) = left woofer    -> carries the whole left channel,
#                                                low-passed at LW_LP
#   hardware channel 3 (AUX3) = right woofer   -> low-pass at XOVER
#
# HIGHS=mono (recommended while the left tweeter is dead): the right tweeter plays
# a mono mix of BOTH channels' highs, and both woofers are low-passed at XOVER, so
# neither woofer has to reproduce treble. Stereo is kept below the crossover only.
# (HIGHS=stereo is the older layout: left woofer carries the left channel up to LW_LP.)
#
# LT=on: use the left tweeter after all (the crackly one) in a normal two-way stereo
# layout: left tweeter = left highs, left woofer = left lows, both at XOVER. Use
# LT_GAIN_DB (e.g. -6) to turn it down; the crackle scales with the signal level.
# HIGHS and LW_LP are ignored in this mode.
#
# Before the split, each channel passes through: subsonic high-pass -> bass shelf
# -> mid peaking filter -> treble shelf -> automatic headroom (so boosts don't clip).
#
# Every run writes a COMPLETE config from the variables below (anything you leave
# out goes back to its default), then restart audio:
#   BASS_DB=4 TREBLE_DB=3 MID_DB=-2 LW_LP=9000 bash make-imac-speakers.sh
#
# Remove it again with:  bash make-imac-speakers.sh --remove
set -euo pipefail

CONF_DIR=${CONF_DIR:-$HOME/.config/pipewire/pipewire.conf.d}
CONF=$CONF_DIR/50-imac-speakers.conf
SINK=${SINK:-alsa_output.pci-0000_00_1f.3.pro-output-0}   # check with: pactl list short sinks

HIGHS=${HIGHS:-stereo}        # stereo | mono   (mono ignores LW_LP)
LT=${LT:-off}                 # off | on   (on = use the left tweeter; ignores HIGHS and LW_LP)
LT_GAIN_DB=${LT_GAIN_DB:-0}   # dB trim for the left tweeter (only used with LT=on)
XOVER=${XOVER:-2000}          # Hz, right tweeter/woofer crossover. Keep >= 1000 to protect the tweeter.
LW_LP=${LW_LP:-6000}          # Hz, low-pass on the left woofer (it covers the muted tweeter's job)
LW_GAIN_DB=${LW_GAIN_DB:-0}   # dB, level trims
RW_GAIN_DB=${RW_GAIN_DB:-0}
RT_GAIN_DB=${RT_GAIN_DB:-0}

SUB_HP=${SUB_HP:-50}          # Hz, subsonic high-pass: protects the woofers (they can't reproduce this anyway)
BASS_DB=${BASS_DB:-0}         # dB, low shelf   (-12 .. +6)
BASS_FREQ=${BASS_FREQ:-150}   # Hz, 40 .. 400
MID_DB=${MID_DB:-0}           # dB, peaking cut/boost (-12 .. +6)
MID_FREQ=${MID_FREQ:-800}     # Hz, 200 .. 3000
MID_Q=${MID_Q:-0.8}           # width of the mid filter (lower = broader)
TREBLE_DB=${TREBLE_DB:-0}     # dB, high shelf  (-12 .. +6)
TREBLE_FREQ=${TREBLE_FREQ:-5000}   # Hz, 2000 .. 12000

if [ "${1:-}" = "--remove" ]; then
  rm -f "$CONF"; echo "Removed $CONF"
  echo "Restart audio:  systemctl --user restart pipewire pipewire-pulse wireplumber"
  exit 0
fi

case "$HIGHS" in stereo|mono) ;; *) echo "ERROR: HIGHS must be 'stereo' or 'mono', got '$HIGHS'" >&2; exit 1;; esac
case "$LT" in on|off) ;; *) echo "ERROR: LT must be 'on' or 'off', got '$LT'" >&2; exit 1;; esac
[ "$LT" = on ] && [ "$HIGHS" = mono ] && echo "Note: LT=on overrides HIGHS=mono (two-way stereo is used)." >&2
for v in XOVER LT_GAIN_DB LW_LP LW_GAIN_DB RW_GAIN_DB RT_GAIN_DB SUB_HP BASS_DB BASS_FREQ MID_DB MID_FREQ MID_Q TREBLE_DB TREBLE_FREQ; do
  case "${!v}" in (*[!0-9.-]*|''|*-*-*|*.*.*) echo "ERROR: $v must be a number, got '${!v}'" >&2; exit 1;; esac
done
chk() { awk -v v="$1" -v lo="$2" -v hi="$3" 'BEGIN{exit !(v>=lo && v<=hi)}' || { echo "ERROR: $4 must be between $2 and $3 (got $1)" >&2; exit 1; }; }
chk "$XOVER" 1000 6000 XOVER              # below 1000 Hz can damage the tweeter
chk "$LW_LP" 2000 16000 LW_LP
chk "$SUB_HP" 20 120 SUB_HP
chk "$BASS_DB" -12 6 BASS_DB;     chk "$BASS_FREQ" 40 400 BASS_FREQ
chk "$MID_DB" -12 6 MID_DB;       chk "$MID_FREQ" 200 3000 MID_FREQ;  chk "$MID_Q" 0.3 4 MID_Q
chk "$TREBLE_DB" -12 6 TREBLE_DB; chk "$TREBLE_FREQ" 2000 12000 TREBLE_FREQ
for g in "$LW_GAIN_DB" "$RW_GAIN_DB" "$RT_GAIN_DB" "$LT_GAIN_DB"; do chk "$g" -24 6 "a gain trim"; done

# One bq_raw node with explicit biquad coefficients (RBJ cookbook) for the usual graph rates.
# Explicit coefficients keep the filters independent of how a PipeWire version interprets "Q".
#   bq <name> <lowpass|highpass|lowshelf|highshelf|peaking> <freq_hz> <gain_db> <q>
bq() {
  awk -v name="$1" -v kind="$2" -v fc="$3" -v gdb="$4" -v q="$5" 'BEGIN{
    pi=3.14159265358979; n=split("44100 48000 88200 96000", R, " ");
    printf "          { type = builtin name = %s label = bq_raw config = { coefficients = [\n", name;
    for (i=1;i<=n;i++) {
      fs=R[i]+0; w=2*pi*fc/fs; c=cos(w); s=sin(w); al=s/(2*q); A=10^(gdb/40); sA=sqrt(A);
      if (kind=="lowpass")       { b0=(1-c)/2; b1=1-c; b2=(1-c)/2; a0=1+al; a1=-2*c; a2=1-al }
      else if (kind=="highpass") { b0=(1+c)/2; b1=-(1+c); b2=(1+c)/2; a0=1+al; a1=-2*c; a2=1-al }
      else if (kind=="lowshelf") { b0=A*((A+1)-(A-1)*c+2*sA*al); b1=2*A*((A-1)-(A+1)*c); b2=A*((A+1)-(A-1)*c-2*sA*al);
                                   a0=(A+1)+(A-1)*c+2*sA*al; a1=-2*((A-1)+(A+1)*c); a2=(A+1)+(A-1)*c-2*sA*al }
      else if (kind=="highshelf"){ b0=A*((A+1)+(A-1)*c+2*sA*al); b1=-2*A*((A-1)+(A+1)*c); b2=A*((A+1)+(A-1)*c-2*sA*al);
                                   a0=(A+1)-(A-1)*c+2*sA*al; a1=2*((A-1)-(A+1)*c); a2=(A+1)-(A-1)*c-2*sA*al }
      else                       { b0=1+al*A; b1=-2*c; b2=1-al*A; a0=1+al/A; a1=-2*c; a2=1-al/A }
      printf "              { rate = %d b0 = %.12f b1 = %.12f b2 = %.12f a0 = 1.0 a1 = %.12f a2 = %.12f }\n", fs, b0/a0, b1/a0, b2/a0, a1/a0, a2/a0
    }
    printf "          ] } }\n"
  }'
}
mult() { awk -v d="$1" 'BEGIN{printf "%.6f", 10^(d/20)}'; }
flt()  { awk -v v="$1" 'BEGIN{printf "%.1f", v}'; }

XF=$(flt "$XOVER"); LPF=$(flt "$LW_LP")
LTM=$(mult "$LT_GAIN_DB"); LWM=$(mult "$LW_GAIN_DB"); RWM=$(mult "$RW_GAIN_DB"); RTM=$(mult "$RT_GAIN_DB")
# headroom: pull the whole signal down by the largest EQ boost so it cannot clip
PRE_DB=$(awk -v a="$BASS_DB" -v b="$MID_DB" -v c="$TREBLE_DB" 'BEGIN{m=0; if(a>m)m=a; if(b>m)m=b; if(c>m)m=c; printf "%.2f", -m}')
PRE=$(mult "$PRE_DB")

# the same EQ chain for each side: sub high-pass -> bass shelf -> mid -> treble shelf -> headroom
eqnodes() {  # eqnodes <L|R>
  bq "eq${1}_sub"  highpass  "$SUB_HP"      0              0.7071
  bq "eq${1}_bass" lowshelf  "$BASS_FREQ"   "$BASS_DB"     0.7071
  bq "eq${1}_mid"  peaking   "$MID_FREQ"    "$MID_DB"      "$MID_Q"
  bq "eq${1}_treb" highshelf "$TREBLE_FREQ" "$TREBLE_DB"    0.7071
  echo "          { type = builtin name = eq${1}_pre label = linear control = { \"Mult\" = $PRE \"Add\" = 0.0 } }"
}
eqlinks() {
  echo "          { output = \"eq${1}_sub:Out\"  input = \"eq${1}_bass:In\" }"
  echo "          { output = \"eq${1}_bass:Out\" input = \"eq${1}_mid:In\" }"
  echo "          { output = \"eq${1}_mid:Out\"  input = \"eq${1}_treb:In\" }"
  echo "          { output = \"eq${1}_treb:Out\" input = \"eq${1}_pre:In\" }"
  echo "          { output = \"eq${1}_pre:Out\"  input = \"copy${1}:In\" }"
}

LT_NODES='          { type = builtin name = lt_mute label = linear control = { "Mult" = 0.0 "Add" = 0.0 } }'
LT_LINKS='          { output = "copyL:Out"  input = "lt_mute:In" }'
LT_OUT='lt_mute:Out'
if [ "$LT" = on ]; then
  LAYOUT=two-way
  LT_NODES="$(bq lt_hp1 highpass "$XF" 0 0.7071)
$(bq lt_hp2 highpass "$XF" 0 0.7071)
          { type = builtin name = lt_gain label = linear control = { \"Mult\" = $LTM \"Add\" = 0.0 } }"
  LT_LINKS='          { output = "copyL:Out"  input = "lt_hp1:In" }
          { output = "lt_hp1:Out" input = "lt_hp2:In" }
          { output = "lt_hp2:Out" input = "lt_gain:In" }'
  LT_OUT='lt_gain:Out'
elif [ "$HIGHS" = mono ]; then LAYOUT=mono; else LAYOUT=stereo; fi
if [ "$LAYOUT" = mono ]; then
  RT_IN_NODE='          { type = builtin name = rt_mix label = mixer control = { "Gain 1" = 0.5 "Gain 2" = 0.5 } }'
  RT_IN_LINKS='          { output = "copyL:Out"  input = "rt_mix:In 1" }
          { output = "copyR:Out"  input = "rt_mix:In 2" }
          { output = "rt_mix:Out" input = "rt_hp1:In" }'
else
  RT_IN_NODE=''
  RT_IN_LINKS='          { output = "copyR:Out"  input = "rt_hp1:In" }'
fi
if [ "$LAYOUT" = stereo ]; then
  LW_NODES="$(bq lw_lp lowpass "$LPF" 0 0.7071)"
  LW_LINKS='          { output = "copyL:Out"  input = "lw_lp:In" }
          { output = "lw_lp:Out"  input = "lw_gain:In" }'
else   # mono or two-way: the left woofer only covers the lows, like the right one
  LW_NODES="$(bq lw_lp1 lowpass "$XF" 0 0.7071)
$(bq lw_lp2 lowpass "$XF" 0 0.7071)"
  LW_LINKS='          { output = "copyL:Out"  input = "lw_lp1:In" }
          { output = "lw_lp1:Out" input = "lw_lp2:In" }
          { output = "lw_lp2:Out" input = "lw_gain:In" }'
fi

mkdir -p "$CONF_DIR"
cat > "$CONF" <<EOF
# Generated by make-imac-speakers.sh
# LAYOUT=$LAYOUT LT=$LT LT_GAIN_DB=$LT_GAIN_DB HIGHS=$HIGHS XOVER=$XOVER LW_LP=$LW_LP LW_GAIN_DB=$LW_GAIN_DB RW_GAIN_DB=$RW_GAIN_DB RT_GAIN_DB=$RT_GAIN_DB
# SUB_HP=$SUB_HP BASS_DB=$BASS_DB BASS_FREQ=$BASS_FREQ MID_DB=$MID_DB MID_FREQ=$MID_FREQ MID_Q=$MID_Q TREBLE_DB=$TREBLE_DB TREBLE_FREQ=$TREBLE_FREQ
context.modules = [
  { name = libpipewire-module-filter-chain
    args = {
      node.description = "iMac Speakers"
      media.name       = "iMac Speakers"
      filter.graph = {
        nodes = [
$(eqnodes L)
$(eqnodes R)
          { type = builtin name = copyL label = copy }
          { type = builtin name = copyR label = copy }

          # left tweeter (AUX0): silent unless LT=on
$LT_NODES

          # right tweeter (AUX1): 4th-order Linkwitz-Riley high-pass
$RT_IN_NODE
$(bq rt_hp1 highpass "$XF" 0 0.7071)
$(bq rt_hp2 highpass "$XF" 0 0.7071)
          { type = builtin name = rt_gain label = linear control = { "Mult" = $RTM "Add" = 0.0 } }

          # left woofer (AUX2): whole left channel, low-passed, with level trim
$LW_NODES
          { type = builtin name = lw_gain label = linear control = { "Mult" = $LWM "Add" = 0.0 } }

          # right woofer (AUX3): 4th-order Linkwitz-Riley low-pass
$(bq rw_lp1 lowpass "$XF" 0 0.7071)
$(bq rw_lp2 lowpass "$XF" 0 0.7071)
          { type = builtin name = rw_gain label = linear control = { "Mult" = $RWM "Add" = 0.0 } }
        ]
        links = [
$(eqlinks L)
$(eqlinks R)
$LT_LINKS
$LW_LINKS
$RT_IN_LINKS
          { output = "copyR:Out"  input = "rw_lp1:In" }
          { output = "rt_hp1:Out" input = "rt_hp2:In" }
          { output = "rt_hp2:Out" input = "rt_gain:In" }
          { output = "rw_lp1:Out" input = "rw_lp2:In" }
          { output = "rw_lp2:Out" input = "rw_gain:In" }
        ]
        inputs  = [ "eqL_sub:In" "eqR_sub:In" ]
        outputs = [ "$LT_OUT" "rt_gain:Out" "lw_gain:Out" "rw_gain:Out" ]
      }
      capture.props = {
        node.name      = "imac_speakers"
        media.class    = Audio/Sink
        audio.channels = 2
        audio.position = [ FL FR ]
      }
      playback.props = {
        node.name      = "imac_speakers_out"
        node.passive   = true
        target.object  = "$SINK"
        audio.channels = 4
        audio.position = [ AUX0 AUX1 AUX2 AUX3 ]
        stream.dont-remix = true
      }
    }
  }
]
EOF

echo "Wrote $CONF"
case "$LAYOUT" in
  mono)    echo "  layout: mono highs on the right tweeter; both woofers low-passed at ${XOVER} Hz";;
  two-way) echo "  layout: two-way stereo using the left tweeter (trim ${LT_GAIN_DB} dB), crossover ${XOVER} Hz";;
  *)       echo "  layout: stereo; crossover ${XOVER} Hz, left woofer low-pass ${LW_LP} Hz";;
esac
echo "  subsonic high-pass ${SUB_HP} Hz"
echo "  EQ: bass ${BASS_DB} dB @ ${BASS_FREQ} Hz, mid ${MID_DB} dB @ ${MID_FREQ} Hz (Q ${MID_Q}), treble ${TREBLE_DB} dB @ ${TREBLE_FREQ} Hz"
echo "  trims: left woofer ${LW_GAIN_DB} dB, right woofer ${RW_GAIN_DB} dB, right tweeter ${RT_GAIN_DB} dB"
echo "  headroom applied: ${PRE_DB} dB   target sink: $SINK"
echo "Restart audio:  systemctl --user restart pipewire pipewire-pulse wireplumber"
