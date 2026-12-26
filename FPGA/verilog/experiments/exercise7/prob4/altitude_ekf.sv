// -----------------------------------------------------------------------------
// altitude_ekf.sv
// 2-state Extended Kalman Filter for altitude estimation from barometric pressure.
//
// State vector:
//   x[0] = altitude [m]
//   x[1] = vertical velocity [m/s]
//
// Process model (constant-velocity):
//   alt_k = alt_{k-1} + vel_{k-1} * dt
//   vel_k = vel_{k-1} + w_v
//
// Measurement model (isothermal atmosphere, nonlinear in altitude):
//   p(h) = p0 * exp(-C1 * h)
//   C1 = M*g/(R*T0) = 0.000118558 1/m
//
// The measurement is pressure [Pa] read from a barometric sensor.
// Jacobian H = [dp/dh, 0], dp/dh = -C1 * p(h)
//
// Fixed-point format: signed Q20.12 (32-bit, 12 fractional bits).
// For FPGA synthesis, replace the scalar division in ST_GAIN with a
// sequential/pipelined divider IP as appropriate for your target.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

module altitude_ekf #(
    parameter int signed P0_Q        = 32'sd414986240, // 101325 * 4096 (Q20.12 Pa)
    // C1 is small; represent as Q4.28 to keep precision.
    parameter int signed C1_Q28      = 32'sd31797,     // 0.000118558 * 2^28 = 31797
    parameter int signed DT_Q        = 32'sd41,        // 0.01 s * 4096 (100 Hz)
    parameter int signed Q_NOISE     = 32'sd4,         // process noise (velocity) Q20.12
    parameter int signed R_NOISE     = 32'sd40960,     // measurement noise (Pa^2 scaled) Q20.12
    parameter int signed P_INIT      = 32'sd4096000    // initial covariance diagonal
) (
    input  logic        clk,
    input  logic        rst_n,

    // Measurement input (valid/strobe interface)
    input  logic        meas_valid,     // pulse: new pressure sample available
    input  logic signed [31:0] pressure_q, // pressure measurement [Pa], Q20.12

    // Estimated state output
    output logic signed [31:0] alt_q,    // estimated altitude [m], Q20.12
    output logic signed [31:0] vel_q,    // estimated vertical velocity [m/s], Q20.12
    output logic               out_valid // pulses when estimate is updated
);

    // -------------------------------------------------------------------------
    // Q20.12 helpers
    // -------------------------------------------------------------------------
    localparam int FB = 12; // fractional bits

    function automatic logic signed [31:0] qmul(input logic signed [31:0] a, input logic signed [31:0] b);
        logic signed [63:0] p;
        begin
            p = $signed(a) * $signed(b);
            qmul = $signed(p >>> FB);
        end
    endfunction

    // Multiply Q20.12 by Q4.28 and return Q20.12 (for C1 * h)
    function automatic logic signed [31:0] qmul_c1(input logic signed [31:0] a_q12, input logic signed [31:0] c1_q28);
        logic signed [63:0] p;
        begin
            p = $signed(a_q12) * $signed(c1_q28);
            // result is Q24.40, shift down to Q20.12 => >>> 28
            qmul_c1 = $signed(p >>> 28);
        end
    endfunction

    // -------------------------------------------------------------------------
    // State and covariance
    // x = [alt; vel], P = [[p00,p01],[p01,p11]] (symmetric)
    // -------------------------------------------------------------------------
    logic signed [31:0] x_alt, x_vel;
    logic signed [31:0] p00, p01, p11;

    // Predicted state/covariance
    logic signed [31:0] x_alt_p, x_vel_p;
    logic signed [31:0] p00_p, p01_p, p11_p;

    // Measurement prediction and Jacobian
    logic signed [31:0] z_pred;   // predicted pressure
    logic signed [31:0] h_jac;    // dp/dh (scalar, H = [h_jac, 0])

    // Innovation and gain
    logic signed [31:0] innov;     // z - z_pred
    logic signed [31:0] k0, k1;    // Kalman gain

    // Temporary / working registers
    logic signed [31:0] c1h;       // C1*h in Q20.12
    logic signed [31:0] c1h2;      // (C1*h)^2 term
    logic signed [31:0] s_var;     // innovation variance S
    logic signed [31:0] ph0, ph1;  // P_pred * H'

    // -------------------------------------------------------------------------
    // FSM
    // -------------------------------------------------------------------------
    typedef enum logic [3:0] {
        ST_IDLE,
        ST_PREDICT,
        ST_MEAS_MODEL,
        ST_INNOV,
        ST_GAIN,
        ST_UPDATE_X,
        ST_UPDATE_P,
        ST_DONE
    } state_t;

    state_t state;

    // -------------------------------------------------------------------------
    // Main EKF FSM
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin : ekf_fsm
        automatic logic signed [31:0] exp_term;
        automatic logic signed [31:0] zpred;
        automatic logic signed [31:0] hj;
        automatic logic signed [31:0] kh0;
        automatic logic signed [31:0] kh1;
        automatic logic signed [31:0] one_minus_kh0;
        automatic logic signed [31:0] p01_b;
        if (!rst_n) begin
            state    <= ST_IDLE;
            x_alt    <= 32'sd0;
            x_vel    <= 32'sd0;
            p00      <= P_INIT;
            p01      <= 32'sd0;
            p11      <= P_INIT;
            x_alt_p  <= 32'sd0;
            x_vel_p  <= 32'sd0;
            p00_p    <= 32'sd0;
            p01_p    <= 32'sd0;
            p11_p    <= 32'sd0;
            z_pred   <= 32'sd0;
            h_jac    <= 32'sd0;
            innov    <= 32'sd0;
            s_var    <= 32'sd0;
            k0       <= 32'sd0;
            k1       <= 32'sd0;
            ph0      <= 32'sd0;
            ph1      <= 32'sd0;
            c1h      <= 32'sd0;
            c1h2     <= 32'sd0;
            alt_q    <= 32'sd0;
            vel_q    <= 32'sd0;
            out_valid<= 1'b0;
        end else begin
            out_valid <= 1'b0;

            case (state)
                ST_IDLE: begin
                    if (meas_valid) begin
                        state <= ST_PREDICT;
                    end
                end

                // -------------------------------------------------------------
                // Predict: x_pred = F*x, P_pred = F*P*F' + Q
                // -------------------------------------------------------------
                ST_PREDICT: begin
                    x_alt_p <= x_alt + qmul(DT_Q, x_vel);
                    x_vel_p <= x_vel;

                    // p00_p = p00 + 2*dt*p01 + dt^2*p11
                    p00_p   <= p00 + (qmul(DT_Q, p01) <<< 1) + qmul(qmul(DT_Q, DT_Q), p11);
                    // p01_p = p01 + dt*p11
                    p01_p   <= p01 + qmul(DT_Q, p11);
                    // p11_p = p11 + Q
                    p11_p   <= p11 + Q_NOISE;

                    state <= ST_MEAS_MODEL;
                end

                // -------------------------------------------------------------
                // Measurement model:
                //   c1h = C1 * alt_pred
                //   exp(-c1h) ~ 1 - c1h + 0.5*c1h^2  (Taylor, adequate for moderate altitudes)
                // -------------------------------------------------------------
                ST_MEAS_MODEL: begin
                    c1h   <= qmul_c1(x_alt_p, C1_Q28); // Q20.12
                    c1h2  <= qmul(qmul_c1(x_alt_p, C1_Q28), qmul_c1(x_alt_p, C1_Q28));
                    state <= ST_INNOV;
                end

                // -------------------------------------------------------------
                // z_pred = p0 * exp(-c1h), H = dp/dh = -C1 * z_pred
                // innovation y = z - z_pred
                // S = H*P*H' + R, P*H' = [p00*h, p01*h]
                // -------------------------------------------------------------
                ST_INNOV: begin
                    exp_term = (32'sd1 <<< FB) - c1h + (c1h2 >>> 1);
                    zpred    = qmul(P0_Q, exp_term);
                    hj       = -$signed(qmul_c1(zpred, C1_Q28));

                    z_pred <= zpred;
                    h_jac  <= hj;
                    innov  <= pressure_q - zpred;
                    ph0    <= qmul(p00_p, hj);
                    ph1    <= qmul(p01_p, hj);
                    s_var  <= qmul(qmul(hj, hj), p00_p) + R_NOISE;

                    state  <= ST_GAIN;
                end

                // -------------------------------------------------------------
                // Gain: K = P*H' / S
                // Division uses SystemVerilog operator; for FPGA synthesis,
                // replace with a pipelined/sequential divider IP if needed.
                // -------------------------------------------------------------
                ST_GAIN: begin
                    if (s_var != 0) begin
                        k0 <= $signed((($signed(ph0) <<< FB)) / $signed(s_var));
                        k1 <= $signed((($signed(ph1) <<< FB)) / $signed(s_var));
                    end else begin
                        k0 <= 32'sd0;
                        k1 <= 32'sd0;
                    end
                    state <= ST_UPDATE_X;
                end

                // -------------------------------------------------------------
                // State update: x = x_pred + K*y
                // -------------------------------------------------------------
                ST_UPDATE_X: begin
                    x_alt <= x_alt_p + qmul(k0, innov);
                    x_vel <= x_vel_p + qmul(k1, innov);
                    state <= ST_UPDATE_P;
                end

                // -------------------------------------------------------------
                // Covariance update:
                // P = (I - K*H) * P_pred, H = [h_jac, 0]
                // -------------------------------------------------------------
                ST_UPDATE_P: begin
                    kh0 = qmul(k0, h_jac);
                    kh1 = qmul(k1, h_jac);
                    one_minus_kh0 = (32'sd1 <<< FB) - kh0;
                    p01_b = -qmul(kh1, p00_p) + p01_p;

                    p00 <= qmul(one_minus_kh0, p00_p);
                    p01 <= (qmul(one_minus_kh0, p01_p) + p01_b) >>> 1; // symmetrize
                    p11 <= -qmul(kh1, p01_p) + p11_p;

                    state <= ST_DONE;
                end

                ST_DONE: begin
                    alt_q     <= x_alt;
                    vel_q     <= x_vel;
                    out_valid <= 1'b1;
                    state     <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
