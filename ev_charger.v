module ev_charger(
    input clk,
    input rst,

    input [3:0] plug_detected,     // level signal - stays 1 while cable is inserted
    input [3:0] paid,              // momentary - fires once when payment clears
    input [3:0] start_charge_btn,  // momentary - fires once on physical button press
    input [3:0] battery_full,      // level signal - car reports battery is full

    // ---------------- FAULT INPUTS (V2, now per-bay) ----------------
    input [3:0] over_heat,
    input [3:0] short_circuit,
    input [3:0] emergency_stop,
    input [3:0] voltage_fault,
    input [3:0] fault_clear_btn,

    output reg [3:0] charging_enable,   // 1 while power is actively being delivered, per bay
    output reg [3:0] charge_complete,   // 1 for the one cycle a session finishes, per bay
    output reg [3:0] fault_active,      // 1 while a fault is latched, per bay

    // ---------------- ENERGY TRACKING (V2, now per-bay) ----------------
    // Module ports can't be unpacked arrays in plain Verilog, so each of
    // these is one flattened bus instead of 4 separate registers - bay i's
    // slice is read/written with an indexed part-select (session_energy_counter[i*16 +: 16],
    // etc.), driven from the real per-bay arrays declared below.
    output reg [63:0] session_energy_counter,   // 4 bays x 16 bits - resets every session
    output reg [31:0] lifetime_energy_counter,  // 4 bays x 8 bits  - never resets except rst
    output reg [31:0] wrap_count,               // 4 bays x 8 bits  - counts lifetime_energy rollovers

    // ---------------- STATION-WIDE STATUS (V4) ----------------
    output reg [2:0] bays_occupied_count,  // 0-4, how many bays have a car plugged in right now
    output reg [2:0] bays_charging_count,  // 0-4, how many bays are actively CHARGING right now
    output reg [7:0] power_consumed,       // live, not accumulated - bays_charging_count * POWER_PER_BAY
    output reg [7:0] power_available,      // live - STATION_CAPACITY - power_consumed
    output reg       station_full,         // 1 when all 4 bays are occupied

    // ---------------- RESERVE BATTERY (V5) ----------------
    output reg [1:0] reserve_level,   // 0-2, charged by solar, drained by bays on reserve power
    output reg [3:0] on_reserve       // per bay - 1 if that bay is currently powered by reserve, not grid
);

    // =========================================================
    // STATES
    // Shared constants - the same values every bay's own state
    // register can hold. These never get a per-bay index.
    // V6: widened to 3 bits to fit CHARGING_INTERRUPTED - a 5th
    // value, no longer fits in 2 bits (max 4 values).
    // =========================================================

    parameter IDLE                 = 3'b000,
              CHARGING              = 3'b001,
              COMPLETE              = 3'b010,
              FAULT                 = 3'b011,
              CHARGING_INTERRUPTED  = 3'b100;

    parameter CHARGE_TIME = 20;   // placeholder fixed session length, shared by all bays

    // V4: placeholder power units, same spirit as CHARGE_TIME - not real
    // physical units. STATION_CAPACITY is deliberately set below
    // 4 * POWER_PER_BAY, so the station genuinely can't fully power all 4
    // bays at once - real scarcity, which is what V5's allocation logic
    // will need to matter. Change this if you want a different scenario.
    parameter POWER_PER_BAY    = 1;
    parameter STATION_CAPACITY = 3;

    // V5: reserve battery, topped up by a constant assumed solar trickle
    // (no new input - we're not modeling day/night). Deliberately small so
    // continuous drain while a bay is on reserve empties it fast.
    parameter RESERVE_MAX        = 2;
    parameter SOLAR_CHARGE_RATE  = 1;


    // =========================================================
    // REGISTERS (V3: per-bay ones become arrays of 4, or a
    // 4-bit bus for anything that's only 1 bit per bay)
    // =========================================================

    reg [2:0] state     [0:3];
    reg [2:0] next_state [0:3];
    reg [7:0] charge_timer [0:3];

    reg [3:0] auth_ok;
    reg [3:0] start_charge;
    reg [3:0] session_done;

    reg [15:0] session_energy  [0:3];
    reg [7:0]  lifetime_energy [0:3];
    reg [7:0]  wrap_cnt        [0:3];

    integer i;               // shared loop variable for every per-bay for-loop below
    integer power_claimed;   // V6: running tally of grid power already handed out
                              // to earlier bays THIS cycle - reset to 0 at the top
                              // of NEXT STATE LOGIC, before the for-loop starts


    // =========================================================
    // SESSION_DONE (derived, combinational, per bay)
    // =========================================================

    always @(*) begin
        for (i = 0; i < 4; i = i + 1)
            session_done[i] = battery_full[i] || (charge_timer[i] == CHARGE_TIME - 1);
    end


    // =========================================================
    // STATE REGISTER (per bay)
    // =========================================================

    always @(posedge clk or posedge rst) begin

        if (rst) begin
            for (i = 0; i < 4; i = i + 1)
                state[i] <= IDLE;
        end

        else begin
            for (i = 0; i < 4; i = i + 1)
                state[i] <= next_state[i];
        end

    end


    // =========================================================
    // CHARGE TIMER (per bay)
    // =========================================================

    always @(posedge clk or posedge rst) begin

        if (rst) begin
            for (i = 0; i < 4; i = i + 1)
                charge_timer[i] <= 0;
        end

        else begin
            for (i = 0; i < 4; i = i + 1) begin

                if (state[i] == CHARGING) begin
                    if (charge_timer[i] == CHARGE_TIME - 1)
                        charge_timer[i] <= 0;
                    else
                        charge_timer[i] <= charge_timer[i] + 1;
                end

                else
                    charge_timer[i] <= 0;

            end
        end

    end


    // =========================================================
    // AUTH_OK LATCH (per bay)
    // =========================================================

    always @(posedge clk or posedge rst) begin

        if (rst) begin
            for (i = 0; i < 4; i = i + 1)
                auth_ok[i] <= 0;
        end

        else begin
            for (i = 0; i < 4; i = i + 1) begin

                if (paid[i])
                    auth_ok[i] <= 1;
                else if (state[i] == CHARGING && session_done[i])
                    auth_ok[i] <= 0;

            end
        end

    end


    // =========================================================
    // START_CHARGE LATCH (per bay)
    // =========================================================

    always @(posedge clk or posedge rst) begin

        if (rst) begin
            for (i = 0; i < 4; i = i + 1)
                start_charge[i] <= 0;
        end

        else begin
            for (i = 0; i < 4; i = i + 1) begin

                if (start_charge_btn[i])
                    start_charge[i] <= 1;
                else if (state[i] == CHARGING && session_done[i])
                    start_charge[i] <= 0;

            end
        end

    end


    // =========================================================
    // FAULT LATCH (V2 pattern, per bay)
    //
    // Independent power supply per bay (per earlier decision), so
    // over_heat/short_circuit/voltage_fault are per-bay sensors, and
    // emergency_stop/fault_clear_btn are per-bay too - each bay has
    // its own button. Set by any of that bay's four fault inputs;
    // only that bay's own fault_clear_btn clears it.
    // =========================================================

    always @(posedge clk or posedge rst) begin

        if (rst) begin
            for (i = 0; i < 4; i = i + 1)
                fault_active[i] <= 0;
        end

        else begin
            for (i = 0; i < 4; i = i + 1) begin

                if (over_heat[i] || short_circuit[i] || emergency_stop[i] || voltage_fault[i])
                    fault_active[i] <= 1;
                else if (fault_clear_btn[i] == 1)
                    fault_active[i] <= 0;

            end
        end

    end


    // =========================================================
    // ON_RESERVE LATCH (per bay, V5)
    //
    // Set the moment a bay is admitted into CHARGING via the reserve path
    // (see NEXT STATE LOGIC below). Cleared whenever that bay is not
    // CHARGING at all - covers normal completion, faulting out, and the
    // new reserve-depleted interruption, all at once, since all three
    // leave state[i] != CHARGING. While a bay stays CHARGING on reserve,
    // neither branch matches, so on_reserve[i] just holds its value.
    // =========================================================

    always @(posedge clk or posedge rst) begin

        if (rst) begin
            for (i = 0; i < 4; i = i + 1)
                on_reserve[i] <= 0;
        end

        else begin
            for (i = 0; i < 4; i = i + 1) begin

                if (state[i] == IDLE && plug_detected[i] && auth_ok[i] && start_charge[i] &&
                    power_available < POWER_PER_BAY && reserve_level >= POWER_PER_BAY)
                    on_reserve[i] <= 1;

                else if (state[i] != CHARGING)
                    on_reserve[i] <= 0;

            end
        end

    end


    // =========================================================
    // RESERVE BATTERY LEVEL (V5)
    //
    // Fills from solar (a constant assumed trickle, no new input) when
    // under RESERVE_MAX; drains by POWER_PER_BAY for whichever bay is
    // currently on reserve. Assumes at most one bay is ever on reserve
    // at a time (reasonable given RESERVE_MAX is this small) - true
    // concurrency here is a V6 question, not V5's.
    // =========================================================

    always @(posedge clk or posedge rst) begin

        if (rst)
            reserve_level <= 0;

        else if ((reserve_level < RESERVE_MAX) && (on_reserve[0] || on_reserve[1] || on_reserve[2] || on_reserve[3]))
            reserve_level <= reserve_level;   // filling and draining at once - net no change

        else if (reserve_level < RESERVE_MAX)
            reserve_level <= reserve_level + SOLAR_CHARGE_RATE;

        else if (on_reserve[0] || on_reserve[1] || on_reserve[2] || on_reserve[3])
            reserve_level <= reserve_level - POWER_PER_BAY;

        else
            reserve_level <= reserve_level;

    end


    // =========================================================
    // SESSION ENERGY (per bay)
    // =========================================================

    always @(posedge clk or posedge rst) begin

        if (rst) begin
            for (i = 0; i < 4; i = i + 1)
                session_energy[i] <= 0;
        end

        else begin
            for (i = 0; i < 4; i = i + 1) begin

                if (session_done[i])
                    session_energy[i] <= 0;
                else if (state[i] == CHARGING)
                    session_energy[i] <= session_energy[i] + 1;
                else
                    session_energy[i] <= 0;

            end
        end

    end


    // =========================================================
    // LIFETIME ENERGY + WRAP_COUNT (per bay)
    // =========================================================

    always @(posedge clk or posedge rst) begin

        if (rst) begin
            for (i = 0; i < 4; i = i + 1) begin
                lifetime_energy[i] <= 0;
                wrap_cnt[i]        <= 0;
            end
        end

        else begin
            for (i = 0; i < 4; i = i + 1) begin

                if (state[i] == CHARGING) begin

                    if (lifetime_energy[i] == {8{1'b1}}) begin
                        lifetime_energy[i] <= 0;
                        wrap_cnt[i]        <= wrap_cnt[i] + 1;
                    end

                    else
                        lifetime_energy[i] <= lifetime_energy[i] + 1;

                end

                // else: not charging (including FAULT) - both hold.

            end
        end

    end


    // =========================================================
    // NEXT STATE LOGIC (per bay)
    // =========================================================

    always @(*) begin

        power_claimed = 0;   // V6: reset the tally once per cycle, before anyone's checked

        for (i = 0; i < 4; i = i + 1) begin

            next_state[i] = state[i];

            case (state[i])

                IDLE: begin

                    if (fault_active[i] == 1)
                        next_state[i] = FAULT;

                    // grid path - V6: subtract what earlier bays THIS cycle already
                    // claimed, not just the stale pre-cycle power_available, so a
                    // second bay racing for the same last unit correctly sees none left
                    else if (plug_detected[i] == 1 && auth_ok[i] == 1 && start_charge[i] == 1 &&
                             (power_available - power_claimed) >= POWER_PER_BAY) begin
                        next_state[i] = CHARGING;
                        power_claimed = power_claimed + POWER_PER_BAY;
                    end

                    // reserve path - grid has no room, but the battery does
                    else if (plug_detected[i] == 1 && auth_ok[i] == 1 && start_charge[i] == 1 &&
                             power_available < POWER_PER_BAY && reserve_level >= POWER_PER_BAY)
                        next_state[i] = CHARGING;

                    else
                        next_state[i] = IDLE;

                end

                CHARGING: begin

                    if (fault_active[i] == 1)
                        next_state[i] = FAULT;

                    // V6: car unplugged mid-session, before it actually
                    // finished - a different event from a normal completion,
                    // so it gets its own state rather than going to COMPLETE.
                    else if (plug_detected[i] == 0 && session_done[i] == 0)
                        next_state[i] = CHARGING_INTERRUPTED;

                    // reserve ran dry mid-session - interrupted, not a fault,
                    // so no fault_clear_btn needed to try again later.
                    else if (on_reserve[i] == 1 && reserve_level == 0)
                        next_state[i] = IDLE;

                    else if (session_done[i])
                        next_state[i] = COMPLETE;

                    else
                        next_state[i] = CHARGING;

                end

                // V6: one-cycle pass-through, same shape as COMPLETE - no
                // button or trigger needed to leave it, just falls through
                // to IDLE next cycle (unless a fault is also active).
                CHARGING_INTERRUPTED: begin

                    if (fault_active[i] == 1)
                        next_state[i] = FAULT;

                    else
                        next_state[i] = IDLE;

                end

                COMPLETE: begin

                    if (fault_active[i] == 1)
                        next_state[i] = FAULT;

                    else
                        next_state[i] = IDLE;

                end

                FAULT: begin

                    if (fault_clear_btn[i] == 1)
                        next_state[i] = IDLE;
                    else
                        next_state[i] = FAULT;

                end

                default: next_state[i] = IDLE;

            endcase

        end

    end


    // =========================================================
    // OUTPUT LOGIC (per bay)
    // =========================================================

    always @(*) begin

        for (i = 0; i < 4; i = i + 1) begin

            charging_enable[i] = 0;
            charge_complete[i] = 0;

            case (state[i])
                CHARGING: charging_enable[i] = 1;
                COMPLETE: charge_complete[i] = 1;
            endcase

        end

    end


    // =========================================================
    // ENERGY COUNTER PORT FLATTENING
    //
    // The real per-bay values live in session_energy / lifetime_energy /
    // wrap_cnt above (plain arrays - easy to index with a loop). This
    // block is the only place that deals with the flattened output
    // ports, copying bay i's slice into bits [i*16 +: 16] (or [i*8 +: 8]).
    // =========================================================

    always @(*) begin
        for (i = 0; i < 4; i = i + 1) begin
            session_energy_counter[i*16 +: 16] = session_energy[i];
            lifetime_energy_counter[i*8 +: 8]  = lifetime_energy[i];
            wrap_count[i*8 +: 8]               = wrap_cnt[i];
        end
    end


    // =========================================================
    // STATION-WIDE STATUS (V4)
    //
    // All 5 of these are live facts about "right now" - none of them
    // have history to remember, so none of them are clocked and none
    // use <=. Same reasoning as occupied_count/available_slots in the
    // parking project: recomputed fresh every cycle from current state,
    // not maintained by increment/decrement.
    // =========================================================

    // How many bays currently have a car plugged in, regardless of
    // whether that bay is actually charging yet (could still be
    // waiting on payment/auth). Same sum-of-bits shape as parking's
    // occupied_count, just summing plug_detected instead of slot_sensor.
    always @(*) begin
        bays_occupied_count = plug_detected[0] + plug_detected[1] + plug_detected[2] + plug_detected[3];
    end

    // How many bays are actively CHARGING right now. Always a subset of
    // bays_occupied_count, since a bay can't be CHARGING without having
    // been plugged in first.
    always @(*) begin
        bays_charging_count = charging_enable[0] + charging_enable[1] + charging_enable[2] + charging_enable[3];
    end

    // Total GRID power being drawn by the station THIS INSTANT - not an
    // accumulating energy total (that's what session_energy/lifetime_energy
    // already are, per bay). If a bay stops charging, this drops
    // immediately, because it's recalculated from scratch every cycle.
    // V5: bays currently on_reserve draw from the battery, not the grid,
    // so they're subtracted out here - otherwise power_available could
    // go negative (and silently wrap, since these are unsigned) the
    // moment a reserve-powered bay pushed total draw past STATION_CAPACITY.
    always @(*) begin
        power_consumed = (bays_charging_count - (on_reserve[0] + on_reserve[1] + on_reserve[2] + on_reserve[3])) * POWER_PER_BAY;
    end

    // How much of the station's power budget is left, live.
    always @(*) begin
        power_available = STATION_CAPACITY - power_consumed;
    end

    // Whether every bay currently has a car in it.
    always @(*) begin
        if (bays_occupied_count == 4)
            station_full = 1;
        else
            station_full = 0;
    end

endmodule
