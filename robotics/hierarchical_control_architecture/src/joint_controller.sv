// ============================================================================
// joint_controller.sv
// 【下位層】1脚2自由度（hip + knee）PID制御器
//
// 機能:
//   - 1kHz PID制御（P/I/D項 + 積分飽和 + 微分フィルタ）
//   - 接地/遊脚ゲイン切替（contactフラグでKp自動切替）
//   - トルク飽和（±TORQUE_MAX）
//   - トルク → PWMデューティ変換
//   - ウォッチドッグ（指令タイムアウト検出）
// ============================================================================
`ifndef JOINT_CONTROLLER_SV
`define JOINT_CONTROLLER_SV

module joint_controller (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        tick_1khz,
    input  logic        contact,            // 1=stance(接地), 0=swing(遊脚)
    input  logic        cmd_valid,          // 上位層からの指令有効フラグ
    input  robot_hier_pkg::fix32_t target_hip,
    input  robot_hier_pkg::fix32_t target_knee,
    input  robot_hier_pkg::fix32_t enc_hip,       // 現在の関節角 [rad] Q16.16
    input  robot_hier_pkg::fix32_t enc_knee,
    input  robot_hier_pkg::fix32_t force_z,       // 足先垂直力 [N] Q16.16（接地判定補助）
    input  robot_hier_pkg::fix32_t cfg_kp_stance, // AXIレジスタから書き換え可能
    input  robot_hier_pkg::fix32_t cfg_kp_swing,
    input  robot_hier_pkg::fix32_t cfg_ki,
    input  robot_hier_pkg::fix32_t cfg_kd,
    input  robot_hier_pkg::fix32_t cfg_int_max,
    input  robot_hier_pkg::fix32_t cfg_torque_max,
    output robot_hier_pkg::fix32_t torque_hip,
    output robot_hier_pkg::fix32_t torque_knee,
    output logic signed [15:0] pwm_duty_hip,
    output logic signed [15:0] pwm_duty_knee,
    output logic        saturated,
    output logic        watchdog_expired
);
    import robot_hier_pkg::*;

    // -------------------------------------------------------------------------
    // ウォッチドッグ（指令タイムアウト検出）
    // cmd_valid が 2秒間立たない場合に watchdog_expired をアサート
    // -------------------------------------------------------------------------
    logic [$clog2(WDOG_MAX)-1:0] wdog_cnt;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wdog_cnt <= '0;
        end else if (tick_1khz) begin
            if (cmd_valid)
                wdog_cnt <= '0;
            else if (wdog_cnt < WDOG_MAX)
                wdog_cnt <= wdog_cnt + 1'b1;
        end
    end

    assign watchdog_expired = (wdog_cnt >= WDOG_MAX);

    // ウォッチドッグ発動時は指令を0に（安全停止）
    fix32_t target_hip_safe;
    fix32_t target_knee_safe;
    assign target_hip_safe  = watchdog_expired ? enc_hip  : target_hip;
    assign target_knee_safe = watchdog_expired ? enc_knee : target_knee;

    // -------------------------------------------------------------------------
    // 接地判定補正（force_z + contactフラグの融合）
    // force_z > 5N（Q16.16で 5*65536=327680）で接地確定
    // -------------------------------------------------------------------------
    localparam fix32_t FORCE_THRESH = 32'sd327680;  // 5.0 N
    logic contact_fused;

    always_comb begin
        if (force_z > FORCE_THRESH)
            contact_fused = 1'b1;
        else if (force_z < (FORCE_THRESH >>> 2))  // < 1.25N で離地判定
            contact_fused = 1'b0;
        else
            contact_fused = contact;  // 中間域はcontactフラグを使用
    end

    // -------------------------------------------------------------------------
    // ゲイン選択（接地/遊脚）
    // -------------------------------------------------------------------------
    fix32_t kp_eff;
    assign kp_eff = contact_fused ? cfg_kp_stance : cfg_kp_swing;

    // -------------------------------------------------------------------------
    // PID制御（hip）
    // -------------------------------------------------------------------------
    fix32_t err_hip, err_knee;
    fix32_t prev_err_hip, prev_err_knee;
    fix32_t int_hip, int_knee;
    fix32_t der_hip_raw, der_knee_raw;
    fix32_t der_hip, der_knee;

    // 微分フィルタ（1次LPF: y[n] = 0.7*y[n-1] + 0.3*Δe）
    localparam fix32_t D_LPF_A = 32'sd45875;  // 0.7 * 65536
    localparam fix32_t D_LPF_B = 32'sd19660;  // 0.3 * 65536

    assign err_hip  = target_hip_safe  - enc_hip;
    assign err_knee = target_knee_safe - enc_knee;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prev_err_hip  <= '0;
            prev_err_knee <= '0;
            int_hip       <= '0;
            int_knee      <= '0;
            der_hip       <= '0;
            der_knee      <= '0;
            torque_hip    <= '0;
            torque_knee   <= '0;
            saturated     <= '0;
        end else if (tick_1khz && cmd_valid && !watchdog_expired) begin
            prev_err_hip  <= err_hip;
            prev_err_knee <= err_knee;

            // --- Hip PID ---
            fix32_t p_hip, i_hip, t_hip_raw;

            p_hip = fx_mul(kp_eff, err_hip);

            // 積分（飽和付き）
            int_hip <= fx_clamp(int_hip + fx_mul(cfg_ki, err_hip),
                                -cfg_int_max, cfg_int_max);
            i_hip = int_hip;

            // 微分（フィルタ付き）
            der_hip_raw = fx_mul(cfg_kd, err_hip - prev_err_hip);
            der_hip <= fx_mul(D_LPF_A, der_hip) + fx_mul(D_LPF_B, der_hip_raw);

            t_hip_raw = p_hip + i_hip + der_hip;

            // --- Knee PID ---
            fix32_t p_knee, i_knee, t_knee_raw;

            p_knee = fx_mul(kp_eff, err_knee);

            int_knee <= fx_clamp(int_knee + fx_mul(cfg_ki, err_knee),
                                 -cfg_int_max, cfg_int_max);
            i_knee = int_knee;

            der_knee_raw = fx_mul(cfg_kd, err_knee - prev_err_knee);
            der_knee <= fx_mul(D_LPF_A, der_knee) + fx_mul(D_LPF_B, der_knee_raw);

            t_knee_raw = p_knee + i_knee + der_knee;

            // --- トルク飽和 ---
            saturated <= '0;

            if (t_hip_raw > cfg_torque_max) begin
                torque_hip <= cfg_torque_max;
                saturated  <= 1'b1;
            end else if (t_hip_raw < -cfg_torque_max) begin
                torque_hip <= -cfg_torque_max;
                saturated  <= 1'b1;
            end else begin
                torque_hip <= t_hip_raw;
            end

            if (t_knee_raw > cfg_torque_max) begin
                torque_knee <= cfg_torque_max;
                saturated   <= 1'b1;
            end else if (t_knee_raw < -cfg_torque_max) begin
                torque_knee <= -cfg_torque_max;
                saturated   <= 1'b1;
            end else begin
                torque_knee <= t_knee_raw;
            end
        end
    end

    // -------------------------------------------------------------------------
    // トルク → PWMデューティ変換
    // duty = torque / TORQUE_MAX * PWM_PERIOD
    // -------------------------------------------------------------------------
    always_comb begin
        logic signed [31:0] d_hip32, d_knee32;

        if (cfg_torque_max != '0) begin
            d_hip32  = (torque_hip  * 32'sd(PWM_PERIOD)) / cfg_torque_max;
            d_knee32 = (torque_knee * 32'sd(PWM_PERIOD)) / cfg_torque_max;
        end else begin
            d_hip32  = '0;
            d_knee32 = '0;
        end

        pwm_duty_hip  = 16'(fx_clamp(d_hip32,  -32'sd(PWM_PERIOD), 32'sd(PWM_PERIOD)));
        pwm_duty_knee = 16'(fx_clamp(d_knee32, -32'sd(PWM_PERIOD), 32'sd(PWM_PERIOD)));
    end

endmodule
`endif
