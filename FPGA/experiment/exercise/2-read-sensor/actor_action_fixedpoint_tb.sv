`timescale 1ns/1ps

module actor_action_fixedpoint_tb;
    localparam int W = 32;
    localparam int F = 16;
    localparam logic signed [W-1:0] ONE = 32'sd65536;

    logic clk = 1'b0;
    logic rst_n = 1'b0;
    always #5 clk = ~clk;

    logic in_valid;
    logic in_ready;
    logic signed [W-1:0] mu_vx, mu_vy, mu_omega, grip_logit;
    logic out_valid;
    logic out_ready;
    logic signed [W-1:0] action_vx, action_vy, action_omega;
    logic action_grip;

    actor_action_fixedpoint #(.DATA_W(W), .FRAC_W(F)) dut (.*);

    task automatic send_sample(
        input logic signed [W-1:0] vx,
        input logic signed [W-1:0] vy,
        input logic signed [W-1:0] omega,
        input logic signed [W-1:0] gl
    );
        begin
            @(negedge clk);
            while (!in_ready) @(negedge clk);
            mu_vx = vx;
            mu_vy = vy;
            mu_omega = omega;
            grip_logit = gl;
            in_valid = 1'b1;
            @(negedge clk);
            in_valid = 1'b0;
            wait (out_valid);
            @(negedge clk);
        end
    endtask

    initial begin
        in_valid = 1'b0;
        out_ready = 1'b1;
        mu_vx = '0;
        mu_vy = '0;
        mu_omega = '0;
        grip_logit = '0;

        repeat (2) @(negedge clk);
        rst_n = 1'b1;
        @(negedge clk);

        // Saturation and positive grip logit.
        send_sample(32'sd98304, -32'sd98304, 32'sd16384, 32'sd1);
        if (action_vx !== ONE) $fatal(1, "vx saturation failed");
        if (action_vy !== -ONE) $fatal(1, "vy saturation failed");
        if (action_omega !== 32'sd16384) $fatal(1, "omega passthrough failed");
        if (action_grip !== 1'b1) $fatal(1, "positive grip decision failed");

        // Negative / zero grip logit maps to grip OFF.
        send_sample(32'sd0, 32'sd0, 32'sd0, 32'sd0);
        if (action_grip !== 1'b0) $fatal(1, "zero grip decision failed");

        send_sample(32'sd0, 32'sd0, 32'sd0, -32'sd1);
        if (action_grip !== 1'b0) $fatal(1, "negative grip decision failed");

        $display("PASS: actor_action_fixedpoint_tb");
        $finish;
    end
endmodule
