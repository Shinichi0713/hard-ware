// ============================================================================
// gait_scheduler.sv
// 【中位層】歩容スケジューラ
// Trot / Walk / Pace / Bound 歩容に対応
// 位相管理 → 各脚の目標足先位置(x,z) → 簡易2自由度逆運動学 → hip/knee目標角
// ============================================================================
`ifndef GAIT_SCHEDULER_SV
`define GAIT_SCHEDULER_SV

module gait_scheduler (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        tick_1khz,
    input  logic        walk_active,
    input  robot_hier_pkg::fix32_t phase_inc,
    input  robot_hier_pkg::fix32_t stride_length,
    input  robot_hier_pkg::fix32_t stride_width,
    input  logic [2:0]  gait_select,       // 0=trot, 1=walk, 2=pace, 3=bound
    input  logic        turn_in_place,     // その場旋回モード
    input  robot_hier_pkg::fix32_t turn_bias, // 旋回時の位相補正
    output robot_hier_pkg::fix32_t target_hip [4],
    output robot_hier_pkg::fix32_t target_knee [4],
    output logic        contact [4],
    output robot_hier_pkg::fix32_t foot_x [4],    // 足先x座標（デバッグ用）
    output robot_hier_pkg::fix32_t foot_z [4],    // 足先z座標（デバッグ用）
    output logic [9:0]  debug_phase
);
    import robot_hier_pkg::*;

    // -------------------------------------------------------------------------
    // 位相レジスタ（10bit = 8bit整数部 + 2bit小数部 → 0〜1023 ≒ 0〜4π）
    // -------------------------------------------------------------------------
    logic [9:0] phase;
    logic [9:0] phase_inc_10;

    // Q16.16 phase_inc → 10bit位相増分への変換
    // phase_inc [rad/tick] * (1024 / 2π) = phase_inc * 1024 / 411774
    always_comb begin
        logic signed [63:0] t;
        t = (64'sd(phase_inc) * 64'sd(1024));
        phase_inc_10 = 10'(t / 64'sd(FIX_2PI));
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            phase <= 10'd0;
        end else if (tick_1khz && walk_active) begin
            phase <= phase + phase_inc_10;
        end
    end

    assign debug_phase = phase;

    // -------------------------------------------------------------------------
    // 歩容ごとの位相差（10bit位相）
    // Trot:  対角脚同相 (FR+HL, FL+HR) → [0, 512, 0, 512]
    // Walk:  順番に接地 → [0, 256, 512, 768]
    // Pace:  左右同相 (FR+FL, HR+HL) → [0, 0, 512, 512]
    // Bound: 前後同相 (FR+FL, HR+HL) → [0, 256, 512, 768]（実際は前後ペア）
    // -------------------------------------------------------------------------
    logic [9:0] leg_phase_offset [4];

    always_comb begin
        case (gait_select)
            3'd0: begin // Trot
                leg_phase_offset[0] = 10'd0;    // FR
                leg_phase_offset[1] = 10'd512;  // FL
                leg_phase_offset[2] = 10'd512;  // HR
                leg_phase_offset[3] = 10'd0;    // HL
            end
            3'd1: begin // Walk
                leg_phase_offset[0] = 10'd0;    // FR
                leg_phase_offset[1] = 10'd256;   // FL
                leg_phase_offset[2] = 10'd512;   // HR
                leg_phase_offset[3] = 10'd768;   // HL
            end
            3'd2: begin // Pace
                leg_phase_offset[0] = 10'd0;    // FR
                leg_phase_offset[1] = 10'd0;    // FL
                leg_phase_offset[2] = 10'd512;  // HR
                leg_phase_offset[3] = 10'd512;  // HL
            end
            3'd3: begin // Bound
                leg_phase_offset[0] = 10'd0;    // FR
                leg_phase_offset[1] = 10'd0;    // FL
                leg_phase_offset[2] = 10'd512;  // HR
                leg_phase_offset[3] = 10'd512;  // HL
            end
            default: begin
                leg_phase_offset[0] = 10'd0;
                leg_phase_offset[1] = 10'd512;
                leg_phase_offset[2] = 10'd512;
                leg_phase_offset[3] = 10'd0;
            end
        endcase
    end

    // -------------------------------------------------------------------------
    // 各脚の位相（旋回補正付き）
    // -------------------------------------------------------------------------
    logic [9:0] leg_phase [4];

    genvar li;
    generate
        for (li = 0; li < 4; li++) begin : phase_gen
            always_comb begin
                if (turn_in_place) begin
                    // 旋回時：内側脚と外側脚で位相をずらす
                    logic [9:0] turn_offset;
                    if (li == 0 || li == 2)  // 右側脚
                        turn_offset = 10'(turn_bias[15:6]);
                    else
                        turn_offset = 10'd0;
                    leg_phase[li] = phase + leg_phase_offset[li] + turn_offset;
                end else begin
                    leg_phase[li] = phase + leg_phase_offset[li];
                end
            end
        end
    endgenerate

    // -------------------------------------------------------------------------
    // sin/cos LUT（各脚独立）
    // -------------------------------------------------------------------------
    fix32_t sin_val [4];
    fix32_t cos_val [4];

    generate
        for (li = 0; li < 4; li++) begin : lut_inst
            sin_cos_lut scl (
                .clk(clk),
                .phase(leg_phase[li]),
                .sin_val(sin_val[li]),
                .cos_val(cos_val[li])
            );
        end
    endgenerate

    // -------------------------------------------------------------------------
    // 接地判定
    // 位相 π〜2π（上位bit=1）を接地期とする
    // 10bit位相の場合：bit9が1 → π〜2π
    // -------------------------------------------------------------------------
    always_comb begin
        for (int i = 0; i < 4; i++) begin
            contact[i] = leg_phase[i][9];
        end
    end

    // -------------------------------------------------------------------------
    // 足先軌道生成（x:前後, z:上下）
    // x = stride_length/2 * sin(phase)
    // z = 遊脚時: -stride_height * cos(phase)  接地時: 0
    // -------------------------------------------------------------------------
    localparam fix32_t STRIDE_HEIGHT = 32'sd3277;  // 0.05 m
    fix32_t fx [4];
    fix32_t fz [4];

    always_comb begin
        for (int i = 0; i < 4; i++) begin
            fix32_t half_stride;
            half_stride = phase_inc[0] ? (stride_length >>> 1) : fx_div(stride_length, FIX_TWO);
            fx[i] = fx_mul(half_stride, sin_val[i]);

            if (!contact[i]) begin
                // 遊脚時：上に上げる
                fz[i] = -fx_mul(STRIDE_HEIGHT, cos_val[i]);
                if (fz[i] > 0) fz[i] = '0;  // 地面より下には行かない
            end else begin
                // 接地時：z = 0
                fz[i] = '0;
            end
        end
    end

    // -------------------------------------------------------------------------
    // 簡易2自由度逆運動学（hip, knee）
    // 2リンク平面モデル：
    //   x = L_thigh*sin(θ_hip) + L_calf*sin(θ_hip + θ_knee)
    //   z = -L_thigh*cos(θ_hip) - L_calf*cos(θ_hip + θ_knee)
    //
    // 解析解（cosine law）：
    //   c2 = (x^2 + z^2 - L1^2 - L2^2) / (2*L1*L2)
    //   s2 = ±sqrt(1 - c2^2)  （膝を曲げる方向を正とする）
    //   θ_knee = atan2(s2, c2)
    //   θ_hip  = atan2(x, -z) - atan2(L2*s2, L1 + L2*c2)
    //
    // ここでは簡易版：
    //   θ_knee ≈ -π/2 + |z|/L_calf  （膝を曲げる）
    //   θ_hip  ≈ x / (L_thigh + L_calf)  （小角度近似）
    // -------------------------------------------------------------------------
    always_comb begin
        for (int i = 0; i < 4; i++) begin
            fix32_t x2, z2, r2;
            fix32_t c2, s2;
            fix32_t theta_knee_raw, theta_hip_raw;
            fix32_t denom;

            x2 = fx_mul(fx[i], fx[i]);
            z2 = fx_mul(fz[i], fz[i]);
            r2 = x2 + z2;

            // c2 = (r2 - L1^2 - L2^2) / (2*L1*L2)
            fix32_t l1l2_2;
            l1l2_2 = fx_mul(L_THIGH, L_CALF) <<< 1;  // 2*L1*L2
            if (l1l2_2 != 0) begin
                c2 = fx_div(r2 - fx_mul(L_THIGH, L_THIGH) - fx_mul(L_CALF, L_CALF), l1l2_2);
                c2 = fx_clamp(c2, -FIX_ONE, FIX_ONE);
            end else begin
                c2 = '0;
            end

            // s2 = sqrt(1 - c2^2)  （膝を前に曲げる = 正）
            fix32_t one_minus_c22;
            one_minus_c22 = FIX_ONE - fx_mul(c2, c2);
            if (one_minus_c22 > 0)
                s2 = fx_sqrt(one_minus_c22);
            else
                s2 = '0;

            // θ_knee = atan2(s2, c2) ≈ s2（小角度）または LUT
            // 簡易：θ_knee = arccos(c2) の近似
            theta_knee_raw = fx_mul(s2, FIX_HALF_PI);  // 近似

            // θ_hip = atan2(x, -z) - atan2(L2*s2, L1 + L2*c2)
            // 簡易：小角度近似 θ_hip ≈ x / (L1 + L2)
            denom = L_THIGH + L_CALF;
            if (denom != 0)
                theta_hip_raw = fx_div(fx[i], denom);
            else
                theta_hip_raw = '0;

            // 出力
            target_hip[i]  = theta_hip_raw;
            target_knee[i] = theta_knee_raw + DEF_KNEE_BIAS;  // 膝バイアスを加える

            foot_x[i] = fx[i];
            foot_z[i] = fz[i];
        end
    end

endmodule
`endif
