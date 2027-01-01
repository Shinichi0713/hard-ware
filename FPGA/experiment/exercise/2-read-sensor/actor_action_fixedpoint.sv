`timescale 1ns/1ps

// Deterministic Actor output adapter for a Q8.16 inference pipeline.
// This module implements the final Actor decision only:
//   continuous action = clamp(mu, -1, +1)
//   grip action       = (grip_logit > 0)
//
// The encoder and policy heads must provide mu/grip_logit in Q8.16.
// The full source Actor encoder (ViT/RoPE/GEGLU) is not implemented here.
module actor_action_fixedpoint #(
    parameter int DATA_W = 32,
    parameter int FRAC_W = 16
) (
    input  logic                       clk,
    input  logic                       rst_n,

    // Ready/valid input from the fixed-point Actor inference pipeline.
    input  logic                       in_valid,
    output logic                       in_ready,
    input  logic signed [DATA_W-1:0]   mu_vx,
    input  logic signed [DATA_W-1:0]   mu_vy,
    input  logic signed [DATA_W-1:0]   mu_omega,
    input  logic signed [DATA_W-1:0]   grip_logit,

    // Ready/valid output to the environment/action interface.
    output logic                       out_valid,
    input  logic                       out_ready,
    output logic signed [DATA_W-1:0]   action_vx,
    output logic signed [DATA_W-1:0]   action_vy,
    output logic signed [DATA_W-1:0]   action_omega,
    output logic                       action_grip
);
    localparam logic signed [DATA_W-1:0] ONE =
        ({{(DATA_W-1){1'b0}}, 1'b1} <<< FRAC_W);
    localparam logic signed [DATA_W-1:0] NEG_ONE = -ONE;

    function automatic logic signed [DATA_W-1:0] sat_unit(
        input logic signed [DATA_W-1:0] x
    );
        if (x > ONE)
            sat_unit = ONE;
        else if (x < NEG_ONE)
            sat_unit = NEG_ONE;
        else
            sat_unit = x;
    endfunction

    // One-entry output register. Back-pressure holds output stable.
    assign in_ready = !out_valid || out_ready;

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            out_valid    <= 1'b0;
            action_vx    <= '0;
            action_vy    <= '0;
            action_omega <= '0;
            action_grip  <= 1'b0;
        end else if (in_ready) begin
            out_valid <= in_valid;
            if (in_valid) begin
                action_vx    <= sat_unit(mu_vx);
                action_vy    <= sat_unit(mu_vy);
                action_omega <= sat_unit(mu_omega);
                // Deterministic Bernoulli decision: sigmoid(logit) > 0.5 iff logit > 0.
                action_grip  <= (grip_logit > 0);
            end
        end
    end

`ifndef SYNTHESIS
    initial begin
        if (DATA_W < 2) $error("DATA_W must be >= 2");
        if (FRAC_W < 1 || FRAC_W >= DATA_W) $error("FRAC_W must be in [1, DATA_W-1]");
    end
`endif
endmodule
