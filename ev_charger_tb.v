`timescale 1ns/1ps

// Self-checking testbench for ev_charger.
// Inputs are driven on the falling clock edge so they never race the clock.

module ev_charger_tb;

    reg clk, rst;
    reg [3:0] plug_detected, paid, start_charge_btn, battery_full;
    reg [3:0] over_heat, short_circuit, emergency_stop, voltage_fault, fault_clear_btn;

    wire [3:0]  charging_enable, charge_complete, fault_active;
    wire [63:0] session_energy_counter;
    wire [31:0] lifetime_energy_counter, wrap_count;
    wire [2:0]  bays_occupied_count, bays_charging_count;
    wire [7:0]  power_consumed, power_available;
    wire        station_full;
    wire [1:0]  reserve_level;
    wire [3:0]  on_reserve;

    ev_charger #(.CHARGE_TIME(20)) DUT (
        .clk(clk), .rst(rst),
        .plug_detected(plug_detected), .paid(paid), .start_charge_btn(start_charge_btn), .battery_full(battery_full),
        .over_heat(over_heat), .short_circuit(short_circuit), .emergency_stop(emergency_stop),
        .voltage_fault(voltage_fault), .fault_clear_btn(fault_clear_btn),
        .charging_enable(charging_enable), .charge_complete(charge_complete), .fault_active(fault_active),
        .session_energy_counter(session_energy_counter), .lifetime_energy_counter(lifetime_energy_counter),
        .wrap_count(wrap_count),
        .bays_occupied_count(bays_occupied_count), .bays_charging_count(bays_charging_count),
        .power_consumed(power_consumed), .power_available(power_available), .station_full(station_full),
        .reserve_level(reserve_level), .on_reserve(on_reserve)
    );

    initial begin clk = 0; forever #1 clk = ~clk; end

    integer fails;
    reg [3:0] seen_complete;               // remembers which bays ever pulsed charge_complete

    always @(posedge clk) seen_complete <= seen_complete | charge_complete;

    task tick(input integer n);
        begin repeat (n) @(negedge clk); end
    endtask

    task check(input ok, input [1023:0] what);
        begin
            if (ok) $display("PASS: %0s", what);
            else begin $display("FAIL: %0s", what); fails = fails + 1; end
        end
    endtask

    // plug in, pay, and press start on the bays in `mask`, all together
    task start_bays(input [3:0] mask);
        begin
            @(negedge clk);
            plug_detected = plug_detected | mask;
            paid = paid | mask;
            start_charge_btn = start_charge_btn | mask;
            @(negedge clk);
            paid = paid & ~mask;
            start_charge_btn = start_charge_btn & ~mask;
        end
    endtask

    task do_reset;
        begin
            @(negedge clk); rst = 1;
            plug_detected = 0; paid = 0; start_charge_btn = 0; battery_full = 0;
            over_heat = 0; short_circuit = 0; emergency_stop = 0; voltage_fault = 0; fault_clear_btn = 0;
            @(negedge clk); rst = 0;
            seen_complete = 0;
            tick(2);
        end
    endtask

    initial begin
        fails = 0; seen_complete = 0;
        rst = 1;
        plug_detected = 0; paid = 0; start_charge_btn = 0; battery_full = 0;
        over_heat = 0; short_circuit = 0; emergency_stop = 0; voltage_fault = 0; fault_clear_btn = 0;
        #3; rst = 0;
        tick(3);

        // ---- 1. one bay: start, charge, finish ----
        start_bays(4'b0001);
        tick(4);
        check(charging_enable[0] === 1, "bay 0 starts charging after plug, pay, and start");
        check(power_consumed === 1 && power_available === 2, "power_consumed is 1 and power_available is 2 with one bay charging");
        check(bays_charging_count === 1 && bays_occupied_count === 1, "status counts show 1 occupied and 1 charging");
        battery_full[0] = 1; tick(4);
        check(seen_complete[0] === 1, "bay 0 pulsed charge_complete when the battery was full");
        check(charging_enable[0] === 0, "bay 0 stopped charging after the session finished");
        battery_full[0] = 0;

        // ---- 2. a fault in one bay does not touch another ----
        do_reset;
        start_bays(4'b0011);
        tick(4);
        over_heat[1] = 1; tick(1); over_heat[1] = 0; tick(3);
        check(fault_active[1] === 1 && charging_enable[1] === 0, "bay 1 latched a fault and stopped charging");
        check(charging_enable[0] === 1 && fault_active[0] === 0, "bay 0 kept charging, unaffected by bay 1's fault");
        check(fault_active[1] === 1, "the fault stays latched after the sensor clears");
        fault_clear_btn[1] = 1; tick(1); fault_clear_btn[1] = 0; tick(2);
        check(fault_active[1] === 0, "bay 1's own clear button released the fault");

        // ---- 3. grid full, the fourth bay runs on reserve ----
        do_reset;
        start_bays(4'b0111);
        tick(6);
        check(power_available === 0 && power_consumed === 3, "three bays use all of the grid capacity");
        check(reserve_level === 2, "the reserve filled up from the solar trickle");
        start_bays(4'b1000);
        tick(4);
        check(charging_enable[3] === 1 && on_reserve[3] === 1, "bay 3 started on reserve when the grid had no room");
        check(power_consumed === 3, "power_consumed still counts only grid draw (3), not the reserve bay");
        check(bays_charging_count === 4 && station_full === 1, "all four bays are charging and the station is full");

        // ---- 4. unplugging mid-session is an interruption, not a completion ----
        do_reset;
        start_bays(4'b0001);
        tick(5);
        plug_detected[0] = 0; tick(4);
        check(charging_enable[0] === 0, "bay 0 stopped charging when the plug was pulled");
        check(seen_complete[0] === 0, "an unplug did not count as a completed session");

        // ---- 5. two bays racing for the last unit of grid power ----
        do_reset;
        start_bays(4'b0011);               // two bays charging, one unit of grid power left
        tick(5);
        check(power_available === 1, "one unit of grid power left before the race");
        battery_full = 0;
        @(negedge clk);
        plug_detected = plug_detected | 4'b1100;
        paid = paid | 4'b1100;
        start_charge_btn = start_charge_btn | 4'b1100;   // bays 2 and 3 both ask in the same cycle
        @(negedge clk);
        paid = paid & ~4'b1100; start_charge_btn = start_charge_btn & ~4'b1100;
        tick(1);
        check((charging_enable[2] + charging_enable[3]) === 1, "only one of two same-cycle requests got the last grid unit");
        check(charging_enable[2] === 1, "the lower-numbered bay won the tie");
        tick(2);
        check(on_reserve[3] === 1, "the losing bay was served from the reserve a tick later, not from the grid");
        check(power_consumed === 3 && power_available === 0, "grid draw never went over capacity (3 units)");

        if (fails == 0) $display("ALL TESTS PASSED");
        else            $display("%0d TEST(S) FAILED", fails);
        $finish;
    end

endmodule
