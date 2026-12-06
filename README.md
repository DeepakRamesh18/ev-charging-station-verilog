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

## Note

This was an individual project. I used AI tools (Claude) to help me with errors, Verilog
syntax, debugging, assembling parts of the code, and writing the testbench. The system
design decisions (per-bay independence, how faults are scoped, the reserve-battery idea, and
what should happen on an interruption) were worked out by me version by version.
