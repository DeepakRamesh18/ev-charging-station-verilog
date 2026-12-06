# EV Charging Station Controller (Verilog)

A four-bay electric vehicle charging station controller built in Verilog HDL, developed
version by version from a single-bay FSM into a multi-bay station with fault handling,
station-wide power status, and a solar-charged reserve battery.

## Features

- **Four independent bays.** Each bay has its own FSM (`IDLE`, `CHARGING`, `COMPLETE`,
  `FAULT`, `CHARGING_INTERRUPTED`), written once and replicated with arrays and `for` loops.
- **Start conditions per bay:** a car must be plugged in, payment must have cleared, and the
  start button must have been pressed. Payment and start are latched, so one-tick pulses are
  remembered.
- **Per-bay fault latch.** Over-heat, short-circuit, emergency-stop, and voltage-fault inputs
  each set that bay's fault flag, which stays set until that bay's own clear button is
  pressed. A fault in one bay does not affect the others.
- **Energy tracking.** A session energy counter per bay (cleared every session), plus a
  lifetime energy counter and a wrap counter per bay (rollovers are counted, not lost).
- **Station-wide status** computed live from the bays: how many bays are occupied and
  charging, power consumed, power available, and a station-full flag.
- **Reserve battery.** When the grid has no capacity left, a bay can start on a small
  solar-charged reserve instead. The reserve drains while a bay uses it, and a bay running on
  reserve is interrupted if the reserve runs out.
- **Race-free power allocation.** If several bays ask for the last unit of grid power in the
  same cycle, only one gets it (the lower-numbered bay), because a running tally of power
  already claimed this cycle is subtracted from what is available.
- **Unplug handling.** Pulling the plug mid-session ends the session through its own state,
  without reporting a completed charge.

## Design evolution

| Version | Addition |
|---|---|
| 1 | Single-bay FSM: plug, pay, start, charge for a fixed time, complete |
| 2 | Memory: payment and start latches, fault latch, session and lifetime energy counters |
| 3 | Multiple independent bays using arrays and loops |
| 4 | Derived station status (occupied and charging counts, power consumed and available) |
| 5 | Reserve battery with grid and reserve admission paths |
| 6 | Race fix for simultaneous requests, and the unplug interruption state |

## Files

- `ev_charger.v` - the controller module
- `ev_charger_tb.v` - a self-checking testbench

## Simulation

Requires [Icarus Verilog](https://github.com/steveicarus/iverilog).

```bash
iverilog -o sim ev_charger.v ev_charger_tb.v
vvp sim
```

The testbench prints a PASS or FAIL line for each check and `ALL TESTS PASSED` at the end.

## What was verified

- A single bay charges after plug, pay, and start, and finishes on a full battery
- A fault in one bay stops only that bay, stays latched, and is cleared by that bay's button
- Three bays use all grid capacity, and a fourth bay starts on reserve power
- `power_consumed` counts only grid draw, so it never exceeds the station capacity
- Unplugging mid-session stops charging without a completion pulse
- Two bays asking for the last grid unit in the same cycle: only one gets it

## Known limitations

- All power and time values are placeholders, not real units (`POWER_PER_BAY`,
  `STATION_CAPACITY`, `CHARGE_TIME`, `RESERVE_MAX`, `SOLAR_CHARGE_RATE`).
- With the default numbers, the solar refill rate equals the drain rate of one reserve bay, so
  the reserve settles at a steady level and the "reserve ran out" interruption does not
  trigger. It would trigger if more than one bay drew from the reserve, or if the solar rate
  were lower.
- The reserve logic assumes at most one bay is on reserve at a time.
- A bay that loses the same-cycle race for the last grid unit is served from the reserve one
  tick later, not in the same tick.
- Session energy is cleared when a session is interrupted (by a fault or an unplug).

## Why the code is written this way

Each block in the code has a comment banner explaining what it does and why. The main reasons,
so they are easy to remember when you open the code again:

- **One FSM written once, run for four bays.** Per-bay values are arrays (`state[0:3]`) or
  4-bit buses, and every block uses a `for` loop with the shared `integer i`. The loop sits
  inside the `always` block and wraps the whole `case`.
- **State names are shared constants and never get an index.** `IDLE`, `CHARGING` and the rest
  are the same values for every bay. The state register went to 3 bits when
  `CHARGING_INTERRUPTED` became the fifth state, because 2 bits only hold 4 values.
- **The energy outputs are flattened buses.** Plain Verilog ports cannot be arrays, so bay `i`
  lives in bits `[i*16 +: 16]` (or `[i*8 +: 8]`). The real values live in the arrays, and one
  flattening block at the bottom is the only place that touches the wide ports.
- **`paid` and `start_charge_btn` are latched into `auth_ok` and `start_charge`.** They are
  one-tick pulses, so the design has to remember them until the session ends.
- **Faults are latched per bay.** Any of a bay's four fault inputs sets its flag, and only that
  bay's own clear button clears it, so one bay's fault never touches the others.
- **`on_reserve` is set when a bay is admitted through the reserve path and cleared whenever
  that bay is not `CHARGING`.** That one rule covers completion, a fault and a reserve run-out.
  While the bay keeps charging, neither branch matches, so the flag holds.
- **`reserve_level`'s first branch is "filling and draining at once, net no change".** That is
  why, with the default numbers, the reserve settles at a steady level (see Known limitations).
- **The station status is combinational, not clocked.** Occupied count, charging count, power
  consumed and power available are live facts about right now, recomputed every cycle from
  current state. The counts are a sum of bits, the same pattern as in the parking project.
- **`power_consumed` subtracts the bays on reserve.** They draw from the battery, not the grid.
  Without that, `power_available` could go negative and silently wrap, since it is unsigned.
- **`STATION_CAPACITY` is deliberately less than 4 bays' worth of power.** That makes the power
  scarce, which gives the reserve and the allocation logic something to do.
- **`power_claimed` fixes the race for the last grid unit.** It is reset to 0 at the top of the
  next-state block, and each bay that is admitted adds to it, so a later bay in the same cycle
  sees what is left instead of the stale `power_available`. The lower-numbered bay wins.
- **Unplugging mid-session has its own state, `CHARGING_INTERRUPTED`.** It is a different event
  from a normal finish, so it does not go to `COMPLETE`. It lasts one cycle and then goes to
  `IDLE`, like `COMPLETE`.
- **A reserve run-out goes back to `IDLE`, not `FAULT`.** It is an interruption, not a fault, so
  no clear button is needed to try again.

## Note

This was an individual project. I used AI tools (Claude) to help me with errors, Verilog
syntax, debugging, assembling parts of the code, and writing the testbench. The system
design decisions (per-bay independence, how faults are scoped, the reserve-battery idea, and
what should happen on an interruption) were worked out by me version by version.
