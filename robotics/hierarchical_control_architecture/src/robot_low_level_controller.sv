// ============================================================================
// Robot Leg Joint Controller - SystemVerilog
// ============================================================================
// 下位層制御器：上位層（MPC/WBC/CPG）からの関節角度指令を受け、
// PID制御 + PWM生成を行い、DCサーボモータを駆動する。
// 
// 対象：1脚 3自由度（hip, thigh, calf）× 4脚 = 12関節
// 制御周期：1kHz（1ms）
// クロック：50MHz
// ============================================================================

// ----------------------------------------------------------------------------
// パッケージ：共通定数・型定義
// ----------------------------------------------------------------------------
package robot_control_pkg;
    // 固定小数点 Q16.16（符号1bit + 整数15bit + 小数16bit）
    typedef logic signed [31:0] fix32_t;

    // 関節インデックス
    localparam int NUM_JOINTS = 12;  // 4脚 × 3自由度
    localparam int NUM_LEGS   = 4;
    localparam int DOF_PER_LEG = 3;

    // 制御パラメータ（Q16.16表現：1.0 = 65536）
    localparam fix32_t FIX_ONE      = 32'sd65536;
    localparam fix32_t FIX_KP_DEFAULT = 32'sd327680;   // 5.0  * 65536
    localparam fix32_t FIX_KI_DEFAULT = 32'sd6554;     // 0.1  * 65536
    localparam fix32_t FIX_KD_DEFAULT = 32'sd13107;    // 0.2  * 65536
    localparam fix32_t FIX_INT_MAX   = 32'sd5242880;   // 80.0 * 65536（積分飽和）
    localparam fix32_t FIX_TORQUE_MAX = 32'sd655360;    // 10.0 * 65536（Nm）

    // クロック分周（50MHz → 1kHz制御周期）
    localparam int CLK_DIV = 50000;

    // PWMパラメータ（50MHz / 2500 = 20kHz PWM周波数）
    localparam int PWM_PERIOD = 2500;
    localparam int PWM_DEAD_TIME = 10;  // デッドタイム（クロック数）
endpackage

// ----------------------------------------------------------------------------
// 固定小数点乗算関数
// ----------------------------------------------------------------------------
function automatic robot_control_pkg::fix32_t fx_mul(
    input robot_control_pkg::fix32_t a,
    input robot_control_pkg::fix32_t b
);
    // Q16.16 × Q16.16 → Q32.32 の中間結果を Q16.16 に戻す
    logic signed [63:0] temp;
    temp = (64'sd(a) * 64'sd(b));
    // 小数16bit分右シフト（0.5で丸め）
    fx_mul = fix32_t'((temp + 64'sd32768) >>> 16);
endfunction

// ----------------------------------------------------------------------------
// モジュール：PID制御器（1関節分）
// ----------------------------------------------------------------------------
module joint_pid_controller #(
    parameter int FRAC_BITS = 16
)(
    input  logic        clk,
    input  logic        rst_n,
    input  logic        tick_1khz,      // 1kHz制御トリガ

    // ゲイン（Q16.16）
    input  robot_control_pkg::fix32_t kp,
    input  robot_control_pkg::fix32_t ki,
    input  robot_control_pkg::fix32_t kd,

    // 指令値・現在値（Q16.16 [rad]）
    input  robot_control_pkg::fix32_t target_pos,
    input  robot_control_pkg::fix32_t current_pos,
    input  robot_control_pkg::fix32_t current_vel,  // 速度フィードバック（オプション）

    // 出力トルク（Q16.16 [Nm]）
    output robot_control_pkg::fix32_t torque_out,
    output logic        saturated
);
    import robot_control_pkg::*;

    fix32_t error, prev_error;
    fix32_t p_term, i_term, d_term;
    fix32_t integral;
    fix32_t torque_raw;
    logic   sat_flag;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            error      <= '0;
            prev_error <= '0;
            integral   <= '0;
            p_term     <= '0;
            i_term     <= '0;
            d_term     <= '0;
            torque_raw <= '0;
            sat_flag   <= '0;
        end else if (tick_1khz) begin
            // 誤差計算
            error <= target_pos - current_pos;
            prev_error <= error;

            // P項
            p_term <= fx_mul(kp, error);

            // I項（積分 + 飽和）
            fix32_t new_integral;
            new_integral = integral + fx_mul(ki, error);
            if (new_integral > FIX_INT_MAX) begin
                integral <= FIX_INT_MAX;
            end else if (new_integral < -FIX_INT_MAX) begin
                integral <= -FIX_INT_MAX;
            end else begin
                integral <= new_integral;
            end
            i_term <= integral;

            // D項（微分：速度フィードバックがあればそれを使用）
            if (current_vel != '0) begin
                // 速度フィードバック直接使用（よりノイズに強い）
                d_term <= fx_mul(kd, -current_vel);
            end else begin
                d_term <= fx_mul(kd, error - prev_error);
            end

            // トルク合成
            torque_raw <= p_term + i_term + d_term;

            // 飽和判定
            if (torque_raw > FIX_TORQUE_MAX) begin
                sat_flag <= 1'b1;
            end else if (torque_raw < -FIX_TORQUE_MAX) begin
                sat_flag <= 1'b1;
            end else begin
                sat_flag <= 1'b0;
            end
        end
    end

    // 飽和後出力
    assign torque_out = (torque_raw > FIX_TORQUE_MAX)  ? FIX_TORQUE_MAX :
                        (torque_raw < -FIX_TORQUE_MAX) ? -FIX_TORQUE_MAX :
                                                         torque_raw;
    assign saturated  = sat_flag;
endmodule

// ----------------------------------------------------------------------------
// モジュール：クアドラチャエンコーダ読み取り
// ----------------------------------------------------------------------------
module quadrature_decoder #(
    parameter int COUNT_WIDTH = 16
)(
    input  logic                    clk,
    input  logic                    rst_n,
    input  logic                    enc_a,      // エンコーダA相
    input  logic                    enc_b,      // エンコーダB相
    input  logic                    index,      // インデックス（Z相、オプション）
    input  logic                    dir_invert, // 回転方向反転
    output logic [COUNT_WIDTH-1:0]  position,   // 現在位置（カウント値）
    output logic                    dir,        // 回転方向
    output logic                    tick        // カウント更新パルス
);
    logic [2:0] a_sync, b_sync;
    logic a_prev, b_prev;
    logic [COUNT_WIDTH-1:0] count;

    // 非同期入力の同期化（2段FF）
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_sync <= '0;
            b_sync <= '0;
        end else begin
            a_sync <= {a_sync[1:0], enc_a};
            b_sync <= {b_sync[1:0], enc_b};
        end
    end

    wire a_clean = a_sync[2];
    wire b_clean = b_sync[2];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_prev   <= '0;
            b_prev   <= '0;
            count    <= '0;
            dir      <= '0;
            tick     <= '0;
        end else begin
            a_prev <= a_clean;
            b_prev <= b_clean;
            tick   <= '0;

            if (index) begin
                count <= '0;  // インデックスでリセット
            end else if ((a_prev ^ a_clean) || (b_prev ^ b_clean)) begin
                // クアドラチャ状態遷移で方向判定
                case ({a_prev, b_prev, a_clean, b_clean})
                    4'b0001, 4'b0111, 4'b1110, 4'b1000: begin
                        count <= dir_invert ? count - 1'b1 : count + 1'b1;
                        dir   <= dir_invert ? 1'b0 : 1'b1;
                        tick  <= 1'b1;
                    end
                    4'b0010, 4'b1011, 4'b1101, 4'b0100: begin
                        count <= dir_invert ? count + 1'b1 : count - 1'b1;
                        dir   <= dir_invert ? 1'b1 : 1'b0;
                        tick  <= 1'b1;
                    end
                    default: ; // 無効遷移は無視
                endcase
            end
        end
    end

    assign position = count;
endmodule

// ----------------------------------------------------------------------------
// モジュール：HブリッジPWM生成器（デッドタイム付き）
// ----------------------------------------------------------------------------
module h_bridge_pwm #(
    parameter int PERIOD = 2500,      // 20kHz @ 50MHz
    parameter int DEAD_TIME = 10
)(
    input  logic        clk,
    input  logic        rst_n,
    input  logic        enable,
    input  logic signed [15:0] duty,   // -PERIOD ~ +PERIOD
    output logic        pwm_h,         // ハイサイド
    output logic        pwm_l,         // ローサイド
    output logic        fault          // デッドタイム違反検出
);
    logic [$clog2(PERIOD)-1:0] counter;
    logic [15:0] duty_abs;
    logic dir;  // 1:正転, 0:逆転

    // カウンタ（三角波）
    logic up_down;  // 1:up, 0:down

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            counter <= '0;
            up_down <= 1'b1;
        end else if (enable) begin
            if (up_down) begin
                if (counter == PERIOD-1) begin
                    counter <= counter - 1'b1;
                    up_down <= 1'b0;
                end else begin
                    counter <= counter + 1'b1;
                end
            end else begin
                if (counter == '0) begin
                    counter <= counter + 1'b1;
                    up_down <= 1'b1;
                end else begin
                    counter <= counter - 1'b1;
                end
            end
        end
    end

    // デューティ変換（符号付き→絶対値+方向）
    assign duty_abs = (duty < 0) ? -duty : duty;
    assign dir      = (duty >= 0);

    // PWMコンペア（三角波比較）
    logic pwm_raw_h, pwm_raw_l;
    always_comb begin
        if (!enable) begin
            pwm_raw_h = 1'b0;
            pwm_raw_l = 1'b0;
        end else begin
            if (duty_abs == '0) begin
                pwm_raw_h = 1'b0;
                pwm_raw_l = 1'b0;  // ブレーキ（ショートブレーキ）
            end else if (dir) begin
                pwm_raw_h = (counter < duty_abs);
                pwm_raw_l = 1'b0;
            end else begin
                pwm_raw_h = 1'b0;
                pwm_raw_l = (counter < duty_abs);
            end
        end
    end

    // デッドタイム挿入（シフトレジスタ方式）
    logic [DEAD_TIME-1:0] h_shift, l_shift;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            h_shift <= '0;
            l_shift <= '0;
        end else begin
            h_shift <= {h_shift[DEAD_TIME-2:0], pwm_raw_h};
            l_shift <= {l_shift[DEAD_TIME-2:0], pwm_raw_l};
        end
    end

    // デッドタイム後出力
    assign pwm_h = h_shift[DEAD_TIME-1];
    assign pwm_l = l_shift[DEAD_TIME-1];

    // フェイルセーフ：両方ONを検出
    assign fault = pwm_h && pwm_l;
endmodule

// ----------------------------------------------------------------------------
// モジュール：カウント値→角度変換（Q16.16 [rad]）
// ----------------------------------------------------------------------------
module encoder_to_angle #(
    parameter int COUNT_WIDTH = 16,
    parameter int PPR = 1024,         // パルス/回転
    parameter int GEAR_RATIO_NUM = 1,
    parameter int GEAR_RATIO_DEN = 6  // 減速比 6:1
)(
    input  logic                    clk,
    input  logic                    rst_n,
    input  logic [COUNT_WIDTH-1:0]  count,
    input  logic                    tick,
    output robot_control_pkg::fix32_t angle_rad
);
    import robot_control_pkg::*;

    // 1カウント = 2π / (PPR * 4 * GEAR_RATIO) [rad]
    // Q16.16で 2π ≈ 411774 (6.283185 * 65536)
    localparam fix32_t TWO_PI = 32'sd411774;
    localparam fix32_t COUNTS_PER_REV = 32'sd(PPR * 4 * GEAR_RATIO_NUM / GEAR_RATIO_DEN);

    fix32_t angle;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            angle <= '0;
        end else if (tick) begin
            // angle = count * 2π / counts_per_rev
            // 固定小数点で：angle = count * TWO_PI / COUNTS_PER_REV
            logic signed [47:0] temp;
            temp = (48'sd(count) * 48'sd(TWO_PI));
            angle <= fix32_t'(temp / 48'sd(COUNTS_PER_REV));
        end
    end

    assign angle_rad = angle;
endmodule

// ----------------------------------------------------------------------------
// モジュール：トルク→PWMデューティ変換
// ----------------------------------------------------------------------------
module torque_to_pwm #(
    parameter int PWM_PERIOD = 2500
)(
    input  logic        clk,
    input  logic        rst_n,
    input  robot_control_pkg::fix32_t torque_in,   // Q16.16 [Nm]
    input  robot_control_pkg::fix32_t torque_max,   // 最大トルク
    output logic signed [15:0] duty_out            // -PWM_PERIOD ~ +PWM_PERIOD
);
    import robot_control_pkg::*;

    logic signed [15:0] duty;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            duty <= '0;
        end else begin
            // duty = torque / torque_max * PWM_PERIOD
            // Q16.16除算→乗算
            if (torque_max != '0) begin
                logic signed [63:0] temp;
                temp = (64'sd(torque_in) * 64'sd(PWM_PERIOD) <<< 16) / 64'sd(torque_max);
                logic signed [31:0] duty_raw;
                duty_raw = fix32_t'(temp);

                // 飽和
                if (duty_raw > PWM_PERIOD) begin
                    duty <= PWM_PERIOD;
                end else if (duty_raw < -PWM_PERIOD) begin
                    duty <= -PWM_PERIOD;
                end else begin
                    duty <= duty_raw[15:0];
                end
            end
        end
    end

    assign duty_out = duty;
endmodule

// ----------------------------------------------------------------------------
// トップレベル：1脚3自由度制御器
// ----------------------------------------------------------------------------
module leg_controller #(
    parameter int LEG_ID = 0
)(
    input  logic        clk,
    input  logic        rst_n,
    input  logic        tick_1khz,

    // SPI/上位インターフェース：関節角度指令（Q16.16 [rad]）
    input  robot_control_pkg::fix32_t target_pos [3],
    input  robot_control_pkg::fix32_t kp [3],
    input  robot_control_pkg::fix32_t ki [3],
    input  robot_control_pkg::fix32_t kd [3],

    // エンコーダ入力
    input  logic        enc_a [3],
    input  logic        enc_b [3],
    input  logic        enc_idx [3],

    // PWM出力（Hブリッジ×3関節）
    output logic        pwm_h [3],
    output logic        pwm_l [3],
    output logic        fault [3],

    // 状態出力（上位層へのフィードバック）
    output robot_control_pkg::fix32_t current_pos [3],
    output robot_control_pkg::fix32_t torque_out [3],
    output logic        saturated [3]
);
    import robot_control_pkg::*;

    genvar j;
    generate
        for (j = 0; j < 3; j++) begin : joint_gen
            logic [15:0] enc_count;
            logic enc_tick;
            fix32_t angle_rad;
            logic signed [15:0] pwm_duty;

            // エンコーダ読み取り
            quadrature_decoder #(.COUNT_WIDTH(16)) enc_dec (
                .clk(clk),
                .rst_n(rst_n),
                .enc_a(enc_a[j]),
                .enc_b(enc_b[j]),
                .index(enc_idx[j]),
                .dir_invert(1'b0),
                .position(enc_count),
                .dir(),
                .tick(enc_tick)
            );

            // カウント→角度変換
            encoder_to_angle #(.COUNT_WIDTH(16), .PPR(1024), 
                               .GEAR_RATIO_NUM(1), .GEAR_RATIO_DEN(6)) enc2ang (
                .clk(clk),
                .rst_n(rst_n),
                .count(enc_count),
                .tick(enc_tick),
                .angle_rad(angle_rad)
            );

            // PID制御器
            joint_pid_controller pid (
                .clk(clk),
                .rst_n(rst_n),
                .tick_1khz(tick_1khz),
                .kp(kp[j]),
                .ki(ki[j]),
                .kd(kd[j]),
                .target_pos(target_pos[j]),
                .current_pos(angle_rad),
                .current_vel('0),  // 速度フィードバック未接続時
                .torque_out(torque_out[j]),
                .saturated(saturated[j])
            );

            // トルク→PWM変換
            torque_to_pwm #(.PWM_PERIOD(PWM_PERIOD)) t2p (
                .clk(clk),
                .rst_n(rst_n),
                .torque_in(torque_out[j]),
                .torque_max(FIX_TORQUE_MAX),
                .duty_out(pwm_duty)
            );

            // PWM生成
            h_bridge_pwm #(.PERIOD(PWM_PERIOD), .DEAD_TIME(PWM_DEAD_TIME)) pwm_gen (
                .clk(clk),
                .rst_n(rst_n),
                .enable(1'b1),
                .duty(pwm_duty),
                .pwm_h(pwm_h[j]),
                .pwm_l(pwm_l[j]),
                .fault(fault[j])
            );

            assign current_pos[j] = angle_rad;
        end
    endgenerate
endmodule

// ----------------------------------------------------------------------------
// システムトップ：4脚12関節統合 + 1kHzタイマー + SPIインターフェース
// ----------------------------------------------------------------------------
module robot_low_level_controller (
    input  logic        clk,            // 50MHz
    input  logic        rst_n,

    // SPIスレーブ（上位層からの指令受信・状態送信）
    input  logic        spi_sclk,
    input  logic        spi_mosi,
    output logic        spi_miso,
    input  logic        spi_cs_n,

    // エンコーダ入力（4脚 × 3関節）
    input  logic [11:0] enc_a,
    input  logic [11:0] enc_b,
    input  logic [11:0] enc_idx,

    // PWM出力（4脚 × 3関節 × 2相）
    output logic [11:0] pwm_h,
    output logic [11:0] pwm_l,

    // フェイルセーフ
    output logic [11:0] fault,
    output logic        emergency_stop,

    // デバッグ
    output logic        tick_led         // 1kHz点滅LED
);
    import robot_control_pkg::*;

    // 1kHzタイマー生成
    logic [$clog2(CLK_DIV)-1:0] tick_counter;
    logic tick_1khz;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tick_counter <= '0;
            tick_1khz    <= '0;
        end else begin
            if (tick_counter == CLK_DIV-1) begin
                tick_counter <= '0;
                tick_1khz    <= 1'b1;
            end else begin
                tick_counter <= tick_counter + 1'b1;
                tick_1khz    <= 1'b0;
            end
        end
    end

    assign tick_led = tick_counter[$clog2(CLK_DIV)-1];  // 点滅用

    // SPIレジスタファイル（簡易実装）
    // レジスタマップ：
    // 0x00-0x02: Leg0 target_pos[0-2]
    // 0x10-0x12: Leg1 target_pos[0-2]
    // ...
    // 0x40-0x42: Leg0 current_pos[0-2]（読み出しのみ）
    // 0x50-0x52: Leg1 current_pos[0-2]
    // ...
    fix32_t target_pos [4][3];
    fix32_t current_pos_fb [4][3];
    fix32_t kp_reg [4][3];
    fix32_t ki_reg [4][3];
    fix32_t kd_reg [4][3];

    // デフォルトゲイン設定
    generate
        genvar l, j;
        for (l = 0; l < 4; l++) begin
            for (j = 0; j < 3; j++) begin
                initial begin
                    kp_reg[l][j] = FIX_KP_DEFAULT;
                    ki_reg[l][j] = FIX_KI_DEFAULT;
                    kd_reg[l][j] = FIX_KD_DEFAULT;
                    target_pos[l][j] = '0;
                end
            end
        end
    endgenerate

    // フェイルセーフ：いずれかのfaultが立ったら全PWM停止
    logic any_fault;
    assign any_fault = (|fault);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            emergency_stop <= 1'b0;
        end else if (any_fault) begin
            emergency_stop <= 1'b1;
        end
    end

    // 4脚インスタンス化
    generate
        for (l = 0; l < 4; l++) begin : leg_inst
            leg_controller #(.LEG_ID(l)) leg (
                .clk(clk),
                .rst_n(rst_n && !emergency_stop),
                .tick_1khz(tick_1khz),
                .target_pos(target_pos[l]),
                .kp(kp_reg[l]),
                .ki(ki_reg[l]),
                .kd(kd_reg[l]),
                .enc_a({enc_a[l*3+2], enc_a[l*3+1], enc_a[l*3]}),
                .enc_b({enc_b[l*3+2], enc_b[l*3+1], enc_b[l*3]}),
                .enc_idx({enc_idx[l*3+2], enc_idx[l*3+1], enc_idx[l*3]}),
                .pwm_h({pwm_h[l*3+2], pwm_h[l*3+1], pwm_h[l*3]}),
                .pwm_l({pwm_l[l*3+2], pwm_l[l*3+1], pwm_l[l*3]}),
                .fault({fault[l*3+2], fault[l*3+1], fault[l*3]}),
                .current_pos(current_pos_fb[l]),
                .torque_out(),
                .saturated()
            );
        end
    endgenerate

endmodule
