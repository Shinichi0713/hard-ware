// ============================================================================
// hierarchical_robot_controller.sv
// ============================================================================
// 簡易階層制御器：四足ロボットの「方向を目指して歩く」制御を3層で実装
//
// 【上位層】mission_planner
//   目標速度(vx,vy,omega) → 歩行有効化・歩幅・位相増分を決定
//
// 【中位層】gait_scheduler
//   Trot歩容の位相管理 → 各脚の目標関節角(hip/knee)・接地フラグを生成
//
// 【下位層】joint_controller（4脚分生成）
//   PID制御 + 接地/遊脚ゲイン切替 → トルク → PWMデューティ
//
// 固定小数点：Q16.16（1.0 = 65536）
// 制御周期  ：1kHz（50MHzクロックから分周）
// ============================================================================

package hier_robot_pkg;
    typedef logic signed [31:0] fix32_t;

    // 定数（Q16.16）
    localparam fix32_t FIX_ONE      = 32'sd65536;     // 1.0
    localparam fix32_t FIX_PI       = 32'sd205887;    // 3.14159 * 65536
    localparam fix32_t FIX_2PI      = 32'sd411774;    // 6.28318 * 65536
    localparam fix32_t FIX_HALF_PI  = 32'sd102943;   // 1.5708 * 65536
    localparam fix32_t FIX_RAD_PER_ENC = 32'sd161;    // 0.00245 rad/カウント ≈ 2π/2560

    // 歩行パラメータ
    localparam fix32_t STRIDE_LENGTH_DEFAULT = 32'sd6554;   // 0.1 m
    localparam fix32_t STRIDE_WIDTH_DEFAULT  = 32'sd3277;   // 0.05 m
    localparam fix32_t AMP_HIP               = 32'sd6554;  // 0.1 rad hip振幅
    localparam fix32_t AMP_KNEE              = 32'sd13107;  // 0.2 rad knee振幅
    localparam fix32_t KNEE_BIAS             = 32'sd26214;  // 0.4 rad kneeバイアス（膝を少し曲げる）

    // PIDゲイン（Q16.16）
    localparam fix32_t KP_STANCE = 32'sd327680;  // 5.0
    localparam fix32_t KP_SWING  = 32'sd65536;   // 1.0
    localparam fix32_t KI        = 32'sd6554;     // 0.1
    localparam fix32_t KD        = 32'sd13107;  // 0.2
    localparam fix32_t INT_MAX   = 32'sd5242880; // 80.0（積分飽和）
    localparam fix32_t TORQUE_MAX = 32'sd655360;  // 10.0 Nm

    // PWM
    localparam int PWM_PERIOD = 2500;  // 20kHz @ 50MHz
    localparam int CLK_DIV    = 50000; // 50MHz → 1kHz

    // 関数：Q16.16乗算
    function automatic fix32_t fx_mul(input fix32_t a, input fix32_t b);
        logic signed [63:0] t;
        t = (64'sd(a) * 64'sd(b));
        fx_mul = fix32_t'((t + 64'sd32768) >>> 16);
    endfunction

    // 関数：Q16.16除算（a / b）
    function automatic fix32_t fx_div(input fix32_t a, input fix32_t b);
        if (b == 0) fx_div = 0;
        else begin
            logic signed [63:0] t;
            t = (64'sd(a) <<< 16) / 64'sd(b);
            fx_div = fix32_t'(t);
        end
    endfunction
endpackage

// ============================================================================
// sin/cos LUT（256エントリ = 2π周期）
// ============================================================================
module sin_cos_lut (
    input  logic        clk,
    input  logic [7:0]  phase,      // 0〜255 = 0〜2π
    output hier_robot_pkg::fix32_t sin_val,
    output hier_robot_pkg::fix32_t cos_val
);
    import hier_robot_pkg::*;
    fix32_t sin_lut [256];
    fix32_t cos_lut [256];

    initial begin
        for (int i = 0; i < 256; i++) begin
            real theta = 2.0 * 3.14159265358979 * real'(i) / 256.0;
            sin_lut[i] = fix32_t'($rtoi($sin(theta) * 65536.0));
            cos_lut[i] = fix32_t'($rtoi($cos(theta) * 65536.0));
        end
    end

    assign sin_val = sin_lut[phase];
    assign cos_val = cos_lut[phase];
endmodule

// ============================================================================
// 【上位層】mission_planner
// 目標速度 → 歩行有効化・歩幅・位相増分を決定
// ============================================================================
module mission_planner (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        tick_1khz,
    input  logic        enable,         // 外部からの歩行開始指令
    input  hier_robot_pkg::fix32_t target_vx,       // Q16.16 [m/s]
    input  hier_robot_pkg::fix32_t target_vy,
    input  hier_robot_pkg::fix32_t target_omega,    // Q16.16 [rad/s]
    output logic        walk_active,
    output hier_robot_pkg::fix32_t stride_length,   // Q16.16 [m]
    output hier_robot_pkg::fix32_t stride_width,
    output hier_robot_pkg::fix32_t phase_inc         // Q16.16 [rad/tick]
);
    import hier_robot_pkg::*;

    typedef enum logic [1:0] {ST_STAND, ST_WALK} state_t;
    state_t state;

    fix32_t speed_norm;   // |v| = sqrt(vx^2 + vy^2)  ※簡易化のためマンハッタン距離で近似
    fix32_t omega_gait;

    // 速度のノルム近似（マンハッタン距離 + 小定数）
    assign speed_norm = (target_vx > 0 ? target_vx : -target_vx)
                      + (target_vy > 0 ? target_vy : -target_vy)
                      + FIX_ONE;  // +1.0 でゼロ除算回避

    // 歩行角周波数 ω = |v| / stride_length
    // phase_inc = ω * dt = ω / 1000 [rad/tick] （dt=1ms）
    assign omega_gait = fx_div(speed_norm, STRIDE_LENGTH_DEFAULT);
    assign phase_inc  = fx_div(omega_gait, 32'sd65536000); // ÷1000 in Q16.16

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= ST_STAND;
            walk_active <= 1'b0;
        end else if (tick_1khz) begin
            case (state)
                ST_STAND: begin
                    if (enable && (speed_norm > FIX_ONE)) begin
                        state       <= ST_WALK;
                        walk_active <= 1'b1;
                    end
                end
                ST_WALK: begin
                    if (!enable || (speed_norm <= FIX_ONE)) begin
                        state       <= ST_STAND;
                        walk_active <= 1'b0;
                    end
                end
            endcase
        end
    end

    assign stride_length = STRIDE_LENGTH_DEFAULT;
    assign stride_width  = STRIDE_WIDTH_DEFAULT;
endmodule

// ============================================================================
// 【中位層】gait_scheduler
// Trot歩容：対角脚ペア（Leg0-Leg2 / Leg1-Leg3）で位相差π
// 位相 → 各脚の目標関節角(hip/knee)・接地フラグ
// ============================================================================
module gait_scheduler (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        tick_1khz,
    input  logic        walk_active,
    input  hier_robot_pkg::fix32_t phase_inc,
    input  hier_robot_pkg::fix32_t stride_length,
    input  hier_robot_pkg::fix32_t stride_width,
    output hier_robot_pkg::fix32_t target_hip [4],   // Q16.16 [rad]
    output hier_robot_pkg::fix32_t target_knee [4],  // Q16.16 [rad]
    output logic        contact [4],                 // 1=接地(stance), 0=遊脚(swing)
    output logic [7:0]  debug_phase
);
    import hier_robot_pkg::*;

    // 位相：8bit unsigned（0〜255 = 0〜2π）
    logic [7:0] phase;
    logic [7:0] leg_phase [4];

    // Trot gait 位相差
    // Leg0(FR) と Leg2(HL) 同相
    // Leg1(FL) と Leg3(HR) 逆相（+128 = π）
    always_comb begin
        leg_phase[0] = phase;
        leg_phase[1] = phase + 8'd128;
        leg_phase[2] = phase;
        leg_phase[3] = phase + 8'd128;
    end

    // 位相更新（1kHz）
    // phase_inc は Q16.16 [rad/tick]。8bit位相への変換：
    // phase += (phase_inc * 256 / 2π) = phase_inc * 256 / 411774
    logic [7:0] phase_delta;
    assign phase_delta = 8'((phase_inc * 32'sd256) / FIX_2PI);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            phase <= 8'd0;
        end else if (tick_1khz && walk_active) begin
            phase <= phase + phase_delta;
        end
    end

    assign debug_phase = phase;

    // sin/cos LUT（共有）
    fix32_t sin_val [4];
    fix32_t cos_val [4];

    genvar li;
    generate
        for (li = 0; li < 4; li++) begin : lut_gen
            sin_cos_lut scl (
                .clk(clk),
                .phase(leg_phase[li]),
                .sin_val(sin_val[li]),
                .cos_val(cos_val[li])
            );
        end
    endgenerate

    // 目標関節角生成
    // hip:  正弦波（遊脚で前後に振る）
    // knee: 正弦波 + バイアス（遊脚で上げ下げ）
    // contact判定: 位相 π〜2π（128〜255）を接地期とする
    always_comb begin
        for (int i = 0; i < 4; i++) begin
            // contact: phase π〜2π（上位bit=1）が接地
            contact[i] = leg_phase[i][7];  // bit7 = 位相 π〜2π

            // hip目標角 = AMP_HIP * sin(phase)
            target_hip[i]  = fx_mul(AMP_HIP, sin_val[i]);

            // knee目標角 = KNEE_BIAS + AMP_KNEE * sin(phase + π/2)
            // sin(θ+π/2) = cos(θ) なので cos_val を使用
            target_knee[i] = KNEE_BIAS + fx_mul(AMP_KNEE, cos_val[i]);
        end
    end
endmodule

// ============================================================================
// 【下位層】joint_controller（1脚分 = hip + knee 2関節）
// PID制御 + 接地/遊脚ゲイン切替 + トルク飽和 + PWM変換
// ============================================================================
module joint_controller (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        tick_1khz,
    input  logic        contact,            // 1=接地(stance), 0=遊脚(swing)
    input  hier_robot_pkg::fix32_t target_hip,
    input  hier_robot_pkg::fix32_t target_knee,
    input  hier_robot_pkg::fix32_t enc_hip,     // 現在の関節角（Q16.16 rad）
    input  hier_robot_pkg::fix32_t enc_knee,
    output hier_robot_pkg::fix32_t torque_hip,
    output hier_robot_pkg::fix32_t torque_knee,
    output logic signed [15:0] pwm_hip,       // -2500〜2500
    output logic signed [15:0] pwm_knee,
    output logic        saturated
);
    import hier_robot_pkg::*;

    // PID状態（hip/knee）
    fix32_t err_hip, err_knee;
    fix32_t prev_err_hip, prev_err_knee;
    fix32_t int_hip, int_knee;
    fix32_t der_hip, der_knee;
    fix32_t kp_eff;  // 接地時は高剛性、遊脚時は低剛性

    assign kp_eff = contact ? KP_STANCE : KP_SWING;

    // 誤差計算
    assign err_hip  = target_hip  - enc_hip;
    assign err_knee = target_knee - enc_knee;

    // PID更新（1kHz）
    fix32_t p_hip, p_knee;
    fix32_t i_hip, i_knee;
    fix32_t d_hip, d_knee;
    fix32_t t_hip_raw, t_knee_raw;
    logic   sat_flag;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prev_err_hip  <= '0;
            prev_err_knee <= '0;
            int_hip       <= '0;
            int_knee      <= '0;
            torque_hip    <= '0;
            torque_knee   <= '0;
            saturated     <= '0;
        end else if (tick_1khz) begin
            prev_err_hip  <= err_hip;
            prev_err_knee <= err_knee;

            // --- Hip PID ---
            p_hip = fx_mul(kp_eff, err_hip);

            // 積分（飽和付き）
            int_hip <= int_hip + fx_mul(KI, err_hip);
            if (int_hip > INT_MAX)  int_hip <= INT_MAX;
            if (int_hip < -INT_MAX) int_hip <= -INT_MAX;
            i_hip = int_hip;

            // 微分
            d_hip = fx_mul(KD, err_hip - prev_err_hip);

            t_hip_raw = p_hip + i_hip + d_hip;

            // --- Knee PID ---
            p_knee = fx_mul(kp_eff, err_knee);

            int_knee <= int_knee + fx_mul(KI, err_knee);
            if (int_knee > INT_MAX)  int_knee <= INT_MAX;
            if (int_knee < -INT_MAX) int_knee <= -INT_MAX;
            i_knee = int_knee;

            d_knee = fx_mul(KD, err_knee - prev_err_knee);

            t_knee_raw = p_knee + i_knee + d_knee;

            // トルク飽和
            if (t_hip_raw > TORQUE_MAX) begin
                torque_hip <= TORQUE_MAX;
                sat_flag   <= 1'b1;
            end else if (t_hip_raw < -TORQUE_MAX) begin
                torque_hip <= -TORQUE_MAX;
                sat_flag   <= 1'b1;
            end else begin
                torque_hip <= t_hip_raw;
            end

            if (t_knee_raw > TORQUE_MAX) begin
                torque_knee <= TORQUE_MAX;
                sat_flag    <= 1'b1;
            end else if (t_knee_raw < -TORQUE_MAX) begin
                torque_knee <= -TORQUE_MAX;
                sat_flag    <= 1'b1;
            end else begin
                torque_knee <= t_knee_raw;
            end

            saturated <= sat_flag;
        end
    end

    // トルク → PWMデューティ変換
    // duty = torque / TORQUE_MAX * PWM_PERIOD
    always_comb begin
        logic signed [31:0] d_hip32, d_knee32;
        d_hip32  = (torque_hip  * 32'sd(PWM_PERIOD)) / TORQUE_MAX;
        d_knee32 = (torque_knee * 32'sd(PWM_PERIOD)) / TORQUE_MAX;

        if (d_hip32 > PWM_PERIOD)  pwm_hip = PWM_PERIOD;
        else if (d_hip32 < -PWM_PERIOD) pwm_hip = -PWM_PERIOD;
        else pwm_hip = d_hip32[15:0];

        if (d_knee32 > PWM_PERIOD)  pwm_knee = PWM_PERIOD;
        else if (d_knee32 < -PWM_PERIOD) pwm_knee = -PWM_PERIOD;
        else pwm_knee = d_knee32[15:0];
    end
endmodule

// ============================================================================
// HブリッジPWM生成器（三角波比較、デッドタイム付き）
// ============================================================================
module h_bridge_pwm_simple (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        enable,
    input  logic signed [15:0] duty,     // -PWM_PERIOD〜+PWM_PERIOD
    output logic        pwm_h,
    output logic        pwm_l,
    output logic        fault
);
    localparam int PERIOD = hier_robot_pkg::PWM_PERIOD;
    localparam int DEAD = 10;

    logic [$clog2(PERIOD)-1:0] cnt;
    logic dir;  // 三角波方向

    // 三角波カウンタ
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt <= '0;
            dir <= 1'b1;
        end else if (enable) begin
            if (dir) begin
                if (cnt == PERIOD-1) begin
                    cnt <= cnt - 1'b1;
                    dir <= 1'b0;
                end else cnt <= cnt + 1'b1;
            end else begin
                if (cnt == '0) begin
                    cnt <= cnt + 1'b1;
                    dir <= 1'b1;
                end else cnt <= cnt - 1'b1;
            end
        end
    end

    logic raw_h, raw_l;
    logic signed [15:0] duty_abs;
    logic pol;

    assign duty_abs = (duty < 0) ? -duty : duty;
    assign pol      = (duty >= 0);

    always_comb begin
        if (!enable) begin
            raw_h = 1'b0;
            raw_l = 1'b0;
        end else if (duty_abs == 0) begin
            raw_h = 1'b0;  // ブレーキ（両方OFF）
            raw_l = 1'b0;
        end else if (pol) begin
            raw_h = (cnt < duty_abs);
            raw_l = 1'b0;
        end else begin
            raw_h = 1'b0;
            raw_l = (cnt < duty_abs);
        end
    end

    // デッドタイム（シフトレジスタ）
    logic [9:0] sh_h, sh_l;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sh_h <= '0; sh_l <= '0;
        end else begin
            sh_h <= {sh_h[8:0], raw_h};
            sh_l <= {sh_l[8:0], raw_l};
        end
    end

    assign pwm_h = sh_h[9];
    assign pwm_l = sh_l[9];
    assign fault = pwm_h & pwm_l;  // 両方ONはフェイル
endmodule

// ============================================================================
// トップレベル：hierarchical_robot_controller
// 上位層 → 中位層 → 下位層（4脚）を接続
// ============================================================================
module hierarchical_robot_controller (
    input  logic        clk,              // 50MHz
    input  logic        rst_n,
    input  logic        enable,           // 歩行開始指令
    input  hier_robot_pkg::fix32_t target_vx,     // Q16.16 [m/s]
    input  hier_robot_pkg::fix32_t target_vy,
    input  hier_robot_pkg::fix32_t target_omega,  // Q16.16 [rad/s]

    // エンコーダフィードバック（4脚 × hip/knee）
    input  hier_robot_pkg::fix32_t enc_hip [4],
    input  hier_robot_pkg::fix32_t enc_knee [4],

    // PWM出力（4脚 × hip/knee × H/L）
    output logic        pwm_hip_h [4],
    output logic        pwm_hip_l [4],
    output logic        pwm_knee_h [4],
    output logic        pwm_knee_l [4],

    // 状態出力
    output logic        leg_contact [4],
    output logic        walk_active,
    output logic [7:0]  debug_phase,
    output logic        emergency_fault
);
    import hier_robot_pkg::*;

    // 1kHzタイマー
    logic [$clog2(CLK_DIV)-1:0] tick_cnt;
    logic tick_1khz;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tick_cnt <= '0;
            tick_1khz <= 1'b0;
        end else begin
            if (tick_cnt == CLK_DIV-1) begin
                tick_cnt <= '0;
                tick_1khz <= 1'b1;
            end else begin
                tick_cnt <= tick_cnt + 1'b1;
                tick_1khz <= 1'b0;
            end
        end
    end

    // 上位層 ←→ 中位層 接続信号
    fix32_t stride_length;
    fix32_t stride_width;
    fix32_t phase_inc;

    // 中位層 ←→ 下位層 接続信号
    fix32_t target_hip [4];
    fix32_t target_knee [4];

    // 下位層内部信号
    fix32_t torque_hip [4];
    fix32_t torque_knee [4];
    logic signed [15:0] duty_hip [4];
    logic signed [15:0] duty_knee [4];
    logic leg_saturated [4];

    // 上位層インスタンス
    mission_planner u_planner (
        .clk(clk),
        .rst_n(rst_n),
        .tick_1khz(tick_1khz),
        .enable(enable),
        .target_vx(target_vx),
        .target_vy(target_vy),
        .target_omega(target_omega),
        .walk_active(walk_active),
        .stride_length(stride_length),
        .stride_width(stride_width),
        .phase_inc(phase_inc)
    );

    // 中位層インスタンス
    gait_scheduler u_gait (
        .clk(clk),
        .rst_n(rst_n),
        .tick_1khz(tick_1khz),
        .walk_active(walk_active),
        .phase_inc(phase_inc),
        .stride_length(stride_length),
        .stride_width(stride_width),
        .target_hip(target_hip),
        .target_knee(target_knee),
        .contact(leg_contact),
        .debug_phase(debug_phase)
    );

    // 下位層：4脚分生成
    genvar gi;
    generate
        for (gi = 0; gi < 4; gi++) begin : leg_ctrl_gen
            joint_controller u_joint (
                .clk(clk),
                .rst_n(rst_n),
                .tick_1khz(tick_1khz),
                .contact(leg_contact[gi]),
                .target_hip(target_hip[gi]),
                .target_knee(target_knee[gi]),
                .enc_hip(enc_hip[gi]),
                .enc_knee(enc_knee[gi]),
                .torque_hip(torque_hip[gi]),
                .torque_knee(torque_knee[gi]),
                .pwm_hip(duty_hip[gi]),
                .pwm_knee(duty_knee[gi]),
                .saturated(leg_saturated[gi])
            );

            // Hip PWM
            h_bridge_pwm_simple u_pwm_hip (
                .clk(clk),
                .rst_n(rst_n),
                .enable(walk_active),
                .duty(duty_hip[gi]),
                .pwm_h(pwm_hip_h[gi]),
                .pwm_l(pwm_hip_l[gi]),
                .fault()  // 個別faultはORで統合
            );

            // Knee PWM
            h_bridge_pwm_simple u_pwm_knee (
                .clk(clk),
                .rst_n(rst_n),
                .enable(walk_active),
                .duty(duty_knee[gi]),
                .pwm_h(pwm_knee_h[gi]),
                .pwm_l(pwm_knee_l[gi]),
                .fault()
            );
        end
    endgenerate

    // フェイルセーフ：いずれかの脚で飽和が続く場合に警告
    assign emergency_fault = |leg_saturated;

endmodule
