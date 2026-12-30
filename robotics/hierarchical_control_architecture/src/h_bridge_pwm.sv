// ============================================================================
// h_bridge_pwm.sv
// HブリッジPWM生成器（三角波比較 + デッドタイム + フェイルセーフ）
//
// 機能:
//   - 三角波キャリア（20kHz）による双極性PWM
//   - デッドタイム挿入（シフトレジスタ方式）
//   - ブレーキモード（duty=0で両下アームON）
//   - 両上アーム同時ON検出（fault出力）
//   - enable信号によるソフトスタート/ストップ
// ============================================================================
`ifndef H_BRIDGE_PWM_SV
`define H_BRIDGE_PWM_SV

module h_bridge_pwm (
    input  logic        clk,              // 50MHz
    input  logic        rst_n,
    input  logic        enable,
    input  logic        brake,            // 1=ブレーキ（両下アームON）
    input  logic signed [15:0] duty,     // -PWM_PERIOD〜+PWM_PERIOD
    output logic        pwm_h,            // ハイサイド
    output logic        pwm_l,            // ローサイド
    output logic        fault,            // 両ON検出
    output logic        active            // PWM動作中フラグ
);
    import robot_hier_pkg::*;

    localparam int PERIOD  = PWM_PERIOD;   // 2500
    localparam int DEAD    = DEAD_TIME;    // 10
    localparam int CNT_W   = $clog2(PERIOD);

    // -------------------------------------------------------------------------
    // 三角波カウンタ（アップダウン）
    // -------------------------------------------------------------------------
    logic [CNT_W-1:0] cnt;
    logic up_dir;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt    <= '0;
            up_dir <= 1'b1;
        end else if (enable) begin
            if (up_dir) begin
                if (cnt == PERIOD - 1) begin
                    cnt    <= cnt - 1'b1;
                    up_dir <= 1'b0;
                end else begin
                    cnt <= cnt + 1'b1;
                end
            end else begin
                if (cnt == '0) begin
                    cnt    <= cnt + 1'b1;
                    up_dir <= 1'b1;
                end else begin
                    cnt <= cnt - 1'b1;
                end
            end
        end
    end

    assign active = enable;

    // -------------------------------------------------------------------------
    // デューティ変換（符号付き → 絶対値 + 極性）
    // -------------------------------------------------------------------------
    logic [15:0] duty_abs;
    logic      duty_pol;  // 1=正転(H ON), 0=逆転(L ON)

    assign duty_abs = (duty < 0) ? 16'(-duty) : 16'(duty);
    assign duty_pol = (duty >= 0);

    // -------------------------------------------------------------------------
    // PWMコンペア（三角波比較）
    // -------------------------------------------------------------------------
    logic raw_h, raw_l;

    always_comb begin
        if (!enable) begin
            raw_h = 1'b0;
            raw_l = 1'b0;
        end else if (brake) begin
            // ブレーキモード：両下アームON（ショートブレーキ）
            raw_h = 1'b0;
            raw_l = 1'b1;
        end else if (duty_abs == '0) begin
            // フリー/ブレーキ（両OFF）
            raw_h = 1'b0;
            raw_l = 1'b0;
        end else if (duty_pol) begin
            // 正転
            raw_h = (cnt < duty_abs);
            raw_l = 1'b0;
        end else begin
            // 逆転
            raw_h = 1'b0;
            raw_l = (cnt < duty_abs);
        end
    end

    // -------------------------------------------------------------------------
    // デッドタイム挿入（シフトレジスタ）
    // raw_h/l の立ち上がりをDEADクロック遅延
    // -------------------------------------------------------------------------
    logic [DEAD-1:0] sh_h, sh_l;
    logic h_rising_delayed, l_rising_delayed;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sh_h <= '0;
            sh_l <= '0;
        end else begin
            sh_h <= {sh_h[DEAD-2:0], raw_h};
            sh_l <= {sh_l[DEAD-2:0], raw_l};
        end
    end

    // 立ち上がり検出 + 遅延
    logic raw_h_d, raw_l_d;
    always_ff @(posedge clk) begin
        raw_h_d <= raw_h;
        raw_l_d <= raw_l;
    end

    logic h_rise, l_rise;
    assign h_rise = raw_h && !raw_h_d;
    assign l_rise = raw_l && !raw_l_d;

    // 立ち上がりをDEADクロック遅延させた信号で制御
    // 実装: 相手がOFFになってからDEADクロック後に自分をON
    logic h_en, l_en;
    logic [3:0] dead_cnt_h, dead_cnt_l;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dead_cnt_h <= '0;
            dead_cnt_l <= '0;
            h_en       <= 1'b0;
            l_en       <= 1'b0;
        end else begin
            if (l_rise) begin
                dead_cnt_h <= 4'(DEAD);
                h_en       <= 1'b0;
            end else if (dead_cnt_h != 0) begin
                dead_cnt_h <= dead_cnt_h - 1'b1;
            end else begin
                h_en <= raw_h;
            end

            if (h_rise) begin
                dead_cnt_l <= 4'(DEAD);
                l_en       <= 1'b0;
            end else if (dead_cnt_l != 0) begin
                dead_cnt_l <= dead_cnt_l - 1'b1;
            end else begin
                l_en <= raw_l;
            end
        end
    end

    assign pwm_h = h_en;
    assign pwm_l = l_en;

    // -------------------------------------------------------------------------
    // フェイルセーフ：両上アーム同時ON検出
    // -------------------------------------------------------------------------
    assign fault = pwm_h && pwm_l;

endmodule
`endif
