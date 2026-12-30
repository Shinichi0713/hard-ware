// ============================================================================
// mission_planner.sv
// 【上位層】目標速度 → 歩行有効化・歩幅・位相増分を決定
//
// 入力: target_vx, target_vy [m/s], target_omega [rad/s] (Q16.16)
// 出力: walk_active, stride_length, stride_width, phase_inc (Q16.16)
//
// 状態遷移: ST_STAND → ST_WALK (|v| > 閾値 && enable)
//           ST_WALK  → ST_STAND (|v| <= 閾値 || !enable)
// ============================================================================
`ifndef MISSION_PLANNER_SV
`define MISSION_PLANNER_SV

module mission_planner (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        tick_1khz,
    input  logic        enable,               // 外部歩行開始指令
    input  robot_hier_pkg::fix32_t target_vx,
    input  robot_hier_pkg::fix32_t target_vy,
    input  robot_hier_pkg::fix32_t target_omega,
    input  robot_hier_pkg::fix32_t cfg_stride_len,   // AXIレジスタから書き換え可能
    input  robot_hier_pkg::fix32_t cfg_stride_wid,
    input  robot_hier_pkg::fix32_t cfg_speed_thresh, // 歩行開始閾値 [m/s]
    output logic        walk_active,
    output robot_hier_pkg::fix32_t stride_length,
    output robot_hier_pkg::fix32_t stride_width,
    output robot_hier_pkg::fix32_t phase_inc,        // [rad/tick] Q16.16
    output logic [2:0]  gait_state                   // 0=stand, 1=walk
);
    import robot_hier_pkg::*;

    typedef enum logic [2:0] {
        ST_STAND      = 3'd0,
        ST_WALK       = 3'd1,
        ST_TRANSITION = 3'd2
    } state_t;

    state_t state;
    fix32_t speed_norm2;   // |v|^2 = vx^2 + vy^2
    fix32_t speed_norm;    // |v|    = sqrt(|v|^2)
    fix32_t omega_gait;    // 歩行角周波数 [rad/s]
    fix32_t phase_inc_raw; // 位相増分 [rad/tick]
    fix32_t stride_len_eff;
    fix32_t stride_wid_eff;

    // 速度ノルムの2乗: |v|^2 = vx^2 + vy^2
    always_comb begin
        speed_norm2 = fx_mul(target_vx, target_vx)
                    + fx_mul(target_vy, target_vy);
    end

    // 速度ノルム: |v| = sqrt(|v|^2)
    assign speed_norm = fx_sqrt(speed_norm2);

    // 歩行角周波数: ω = |v| / stride_length
    // 位相増分: Δφ = ω * dt = ω / 1000 [rad/tick] (dt = 1ms)
    // Q16.16で dt = 1/1000 = 0.001 = 65.536 ≈ 66
    localparam fix32_t FIX_DT = 32'sd66;  // 0.001 * 65536 ≈ 66

    always_comb begin
        if (stride_len_eff > 0) begin
            omega_gait    = fx_div(speed_norm, stride_len_eff);
            phase_inc_raw = fx_mul(omega_gait, FIX_DT);
        end else begin
            omega_gait    = '0;
            phase_inc_raw = '0;
        end
    end

    // 状態遷移 + 出力ラッチ
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state          <= ST_STAND;
            walk_active    <= 1'b0;
            gait_state     <= 3'd0;
            stride_len_eff <= DEF_STRIDE_LEN;
            stride_wid_eff <= DEF_STRIDE_WID;
            phase_inc      <= '0;
        end else if (tick_1khz) begin
            case (state)
                ST_STAND: begin
                    if (enable && (speed_norm > cfg_speed_thresh)) begin
                        state       <= ST_WALK;
                        walk_active <= 1'b1;
                        gait_state  <= 3'd1;
                    end
                    // パラメータ更新は常時可能
                    stride_len_eff <= cfg_stride_len;
                    stride_wid_eff <= cfg_stride_wid;
                    phase_inc      <= '0;
                end

                ST_WALK: begin
                    if (!enable || (speed_norm <= cfg_speed_thresh)) begin
                        state       <= ST_STAND;
                        walk_active <= 1'b0;
                        gait_state  <= 3'd0;
                        phase_inc   <= '0;
                    end else begin
                        phase_inc <= phase_inc_raw;
                    end
                    stride_len_eff <= cfg_stride_len;
                    stride_wid_eff <= cfg_stride_wid;
                end

                ST_TRANSITION: begin
                    // 将来的な歩容遷移用（trot → walk → pace等）
                    state <= ST_WALK;
                end

                default: state <= ST_STAND;
            endcase
        end
    end

    assign stride_length = stride_len_eff;
    assign stride_width  = stride_wid_eff;

endmodule
`endif
