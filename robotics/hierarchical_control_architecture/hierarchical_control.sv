// ============================================================================
// 階層型制御アーキテクチャの SystemVerilog モデル
// 上位計算機（脳）と下位計算機（脊髄）を分離した分散制御システム
// ============================================================================

`timescale 1ns / 1ps

// ----------------------------------------------------------------------------
// パラメータ定義
// ----------------------------------------------------------------------------
package robot_pkg;
    // データ幅
    parameter int DATA_WIDTH = 16;
    parameter int CMD_WIDTH  = 8;

    // コマンド定義
    typedef enum logic [CMD_WIDTH-1:0] {
        CMD_NOP     = 8'h00,  // 何もしない
        CMD_TARGET  = 8'h01,  // 目標値設定
        CMD_STOP    = 8'h02,  // 緊急停止
        CMD_RESET   = 8'h03,  // リセット
        CMD_STATUS  = 8'h04   // 状態要求
    } cmd_t;

    // 状態定義
    typedef enum logic [2:0] {
        ST_IDLE     = 3'b000,
        ST_RUNNING  = 3'b001,
        ST_FAULT    = 3'b010,
        ST_ESTOP    = 3'b100
    } state_t;
endpackage

// ----------------------------------------------------------------------------
// 上位計算機（上位層 / 脳）
// 役割：目標値生成、経路計画、AI判断（軽量モデル化）
// 周期：1ms（1kHz）
// ----------------------------------------------------------------------------
module upper_computer (
    input  logic        clk,            // 100MHz システムクロック
    input  logic        rst_n,          // 低アクティブリセット

    // 下位計算機との通信ポート（簡易バス）
    output logic [7:0]  cmd_out,        // コマンド出力
    output logic [15:0] target_val,     // 目標値（速度・位置など）
    output logic        tx_valid,       // 送信有効
    input  logic        tx_ready,       // 送信準備完了

    // 下位計算機からのフィードバック
    input  logic [15:0] feedback_pos,   // 現在位置
    input  logic [15:0] feedback_vel,   // 現在速度
    input  logic [2:0]  lower_state,    // 下位状態
    input  logic        feedback_valid, // フィードバック有効

    // センサー入力（カメラ・LiDARの抽象化）
    input  logic [15:0] sensor_obj_x,   // 物体X座標
    input  logic [15:0] sensor_obj_y,   // 物体Y座標
    input  logic        sensor_valid,   // センサー有効

    // 上位計算機の状態出力
    output logic [2:0]  upper_state,
    output logic [15:0] debug_path_x,   // 生成した経路X
    output logic [15:0] debug_path_y    // 生成した経路Y
);
    import robot_pkg::*;

    // 内部レジスタ
    state_t state_q, state_d;
    logic [15:0] target_x_q, target_y_q;
    logic [23:0] tick_cnt;           // 1ms タイマー（100MHz / 100000 = 1kHz）
    logic        tick_1khz;         // 1kHz ティック
    logic [15:0] path_plan_x, path_plan_y;
    logic [3:0]  plan_step;         // 経路計画ステップ

    // 1kHz ティック生成（1ms周期）
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tick_cnt <= 24'd0;
        end else begin
            if (tick_cnt >= 24'd99_999) begin
                tick_cnt <= 24'd0;
            end else begin
                tick_cnt <= tick_cnt + 24'd1;
            end
        end
    end
    assign tick_1khz = (tick_cnt == 24'd99_999);

    // 状態マシン（順次回路）
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q     <= ST_IDLE;
            target_x_q  <= 16'd0;
            target_y_q  <= 16'd0;
            plan_step   <= 4'd0;
        end else begin
            state_q <= state_d;
            if (tick_1khz) begin
                target_x_q <= path_plan_x;
                target_y_q <= path_plan_y;
                if (state_q == ST_RUNNING) begin
                    plan_step <= plan_step + 4'd1;
                end
            end
        end
    end

    // 組み合わせ回路：次状態生成（経路計画ロジック）
    always_comb begin
        state_d     = state_q;
        path_plan_x = target_x_q;
        path_plan_y = target_y_q;
        cmd_out     = CMD_NOP;
        target_val  = 16'd0;
        tx_valid    = 1'b0;

        case (state_q)
            ST_IDLE: begin
                // センサー入力が有効になったら開始
                if (sensor_valid) begin
                    state_d = ST_RUNNING;
                    cmd_out = CMD_RESET;
                    tx_valid = 1'b1;
                end
            end

            ST_RUNNING: begin
                // 簡易経路計画：物体位置に向かって追従
                // 実際のAI推論の代わりに、物体位置に基づく目標値生成
                if (tick_1khz && tx_ready) begin
                    path_plan_x = sensor_obj_x + {{8{sensor_obj_x[15]}}, sensor_obj_x[15:8]};  // 簡易補間
                    path_plan_y = sensor_obj_y + {{8{sensor_obj_y[15]}}, sensor_obj_y[15:8]};

                    // X方向の目標速度を生成
                    target_val = $signed(sensor_obj_x) > $signed(16'd100) ? 16'd500 :
                                 $signed(sensor_obj_x) < $signed(-16'd100) ? -16'd500 : 16'd0;

                    cmd_out  = CMD_TARGET;
                    tx_valid = 1'b1;
                end

                // 下位からの異常検出
                if (lower_state == ST_FAULT || lower_state == ST_ESTOP) begin
                    state_d = ST_FAULT;
                end
            end

            ST_FAULT: begin
                // 異常状態：停止コマンドを送信
                if (tick_1khz && tx_ready) begin
                    cmd_out  = CMD_STOP;
                    tx_valid = 1'b1;
                end
                // リセット要求で復帰
                if (!sensor_valid) begin
                    state_d = ST_IDLE;
                end
            end

            default: state_d = ST_IDLE;
        endcase
    end

    assign upper_state = state_t'(state_q);
    assign debug_path_x = target_x_q;
    assign debug_path_y = target_y_q;

endmodule

// ----------------------------------------------------------------------------
// 下位計算機（下位層 / 脊髄）
// 役割：PID制御、センサー読み取り、緊急停止、リアルタイム制御
// 周期：100us（10kHz）
// ----------------------------------------------------------------------------
module lower_computer (
    input  logic        clk,            // 100MHz システムクロック
    input  logic        rst_n,          // 低アクティブリセット

    // 上位計算機からのコマンド受信
    input  logic [7:0]  cmd_in,
    input  logic [15:0] target_val_in,  // 上位からの目標値
    input  logic        rx_valid,       // 受信有効
    output logic        rx_ready,       // 受信準備完了

    // 上位計算機へのフィードバック
    output logic [15:0] feedback_pos,
    output logic [15:0] feedback_vel,
    output logic [2:0]  lower_state_out,
    output logic        feedback_valid,

    // アクチュエータ出力（PWMの抽象化）
    output logic [15:0] motor_cmd,      // モーター指令値
    output logic        motor_en,       // モーター有効

    // 物理センサー入力（エンコーダ・IMUの抽象化）
    input  logic [15:0] encoder_pos,    // エンコーダ位置
    input  logic [15:0] imu_vel,        // IMU速度
    input  logic        sensor_tick,    // センサー更新ティック

    // 緊急停止入力
    input  logic        estop_n         // 低アクティブ緊急停止
);
    import robot_pkg::*;

    // PID パラメータ（固定小数点 Q8.8）
    localparam logic [15:0] KP = 16'h0400;  // Kp = 4.0
    localparam logic [15:0] KI = 16'h0080;  // Ki = 0.5
    localparam logic [15:0] KD = 16'h0100;  // Kd = 1.0
    localparam logic [31:0] INTEGRAL_MAX = 32'sh0000_FFFF;

    // 内部レジスタ
    state_t state_q, state_d;
    logic [15:0] target_q;           // 保持した目標値
    logic [15:0] pos_q, vel_q;       // センサー値
    logic [15:0] motor_cmd_q;
    logic        motor_en_q;

    // PID 制御用レジスタ
    logic [15:0] error_q, error_prev;
    logic signed [31:0] integral_q;
    logic signed [31:0] derivative;
    logic signed [31:0] pid_out;

    // 10kHz ティク生成（100us周期）
    logic [13:0] tick_cnt;
    logic        tick_10khz;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tick_cnt <= 14'd0;
        end else begin
            if (tick_cnt >= 14'd9_999) begin
                tick_cnt <= 14'd0;
            end else begin
                tick_cnt <= tick_cnt + 14'd1;
            end
        end
    end
    assign tick_10khz = (tick_cnt == 14'd9_999);

    // センサー値取り込み
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pos_q <= 16'd0;
            vel_q <= 16'd0;
        end else if (sensor_tick) begin
            pos_q <= encoder_pos;
            vel_q <= imu_vel;
        end
    end

    // コマンド受信と状態管理
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q     <= ST_IDLE;
            target_q    <= 16'd0;
            error_prev  <= 16'd0;
            integral_q  <= 32'sd0;
            motor_cmd_q <= 16'd0;
            motor_en_q  <= 1'b0;
        end else begin
            state_q <= state_d;

            // 緊急停止は最優先（非同期に近い処理）
            if (!estop_n) begin
                state_d     <= ST_ESTOP;
                motor_en_q  <= 1'b0;
                motor_cmd_q <= 16'd0;
            end else begin
                // コマンド処理
                if (rx_valid) begin
                    case (cmd_t'(cmd_in))
                        CMD_TARGET: begin
                            target_q <= target_val_in;
                            if (state_q == ST_IDLE) begin
                                state_d <= ST_RUNNING;
                                motor_en_q <= 1'b1;
                            end
                        end
                        CMD_STOP: begin
                            state_d     <= ST_IDLE;
                            motor_en_q  <= 1'b0;
                            motor_cmd_q <= 16'd0;
                            integral_q  <= 32'sd0;
                        end
                        CMD_RESET: begin
                            state_d     <= ST_IDLE;
                            target_q    <= 16'd0;
                            integral_q  <= 32'sd0;
                            error_prev  <= 16'd0;
                            motor_en_q  <= 1'b0;
                            motor_cmd_q <= 16'd0;
                        end
                        default: ;
                    endcase
                end

                // PID 制御（10kHzで実行）
                if (tick_10khz && state_q == ST_RUNNING) begin
                    // 誤差計算
                    error_q <= target_q - pos_q;

                    // 積分項（飽和処理付き）
                    if (((integral_q + {{16{error_q[15]}}, error_q}) > INTEGRAL_MAX) &&
                        (integral_q > 32'sd0))
                        integral_q <= INTEGRAL_MAX;
                    else if (((integral_q + {{16{error_q[15]}}, error_q}) < -INTEGRAL_MAX) &&
                             (integral_q < 32'sd0))
                        integral_q <= -INTEGRAL_MAX;
                    else
                        integral_q <= integral_q + {{16{error_q[15]}}, error_q};

                    // 微分項
                    derivative <= {{16{error_q[15]}}, error_q} - {{16{error_prev[15]}}, error_prev};
                    error_prev <= error_q;

                    // PID 出力計算（Q8.8固定小数点）
                    pid_out <= (KP * {{16{error_q[15]}}, error_q} +
                                KI * integral_q +
                                KD * derivative) >>> 8;

                    // 出力飽和と更新
                    if (pid_out > 32'sd32767)
                        motor_cmd_q <= 16'sd32767;
                    else if (pid_out < -32'sd32768)
                        motor_cmd_q <= -16'sd32768;
                    else
                        motor_cmd_q <= pid_out[15:0];
                end
            end
        end
    end

    // 組み合わせ回路：次状態
    always_comb begin
        state_d = state_q;
        // 異常検出（例：位置が大きくずれた場合）
        if (state_q == ST_RUNNING && ($signed(error_q) > $signed(16'd5000) ||
                                     $signed(error_q) < $signed(-16'd5000))) begin
            state_d = ST_FAULT;
        end
    end

    assign rx_ready       = 1'b1;  // 常に受信可能
    assign feedback_pos   = pos_q;
    assign feedback_vel   = vel_q;
    assign lower_state_out = state_t'(state_q);
    assign feedback_valid = tick_10khz;
    assign motor_cmd      = motor_cmd_q;
    assign motor_en       = motor_en_q;

endmodule

// ----------------------------------------------------------------------------
// 簡易通信バス（上位・下位間のブリッジ）
// ----------------------------------------------------------------------------
module command_bridge (
    input  logic        clk,
    input  logic        rst_n,

    // 上位側ポート
    input  logic [7:0]  upper_cmd,
    input  logic [15:0] upper_target,
    input  logic        upper_tx_valid,
    output logic        upper_tx_ready,

    // 下位側ポート
    output logic [7:0]  lower_cmd,
    output logic [15:0] lower_target,
    output logic        lower_rx_valid,
    input  logic        lower_rx_ready
);
    // 1段のパイプラインで接続
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lower_cmd   <= 8'd0;
            lower_target <= 16'd0;
            lower_rx_valid <= 1'b0;
        end else begin
            if (upper_tx_valid && lower_rx_ready) begin
                lower_cmd    <= upper_cmd;
                lower_target <= upper_target;
                lower_rx_valid <= 1'b1;
            end else if (lower_rx_valid && lower_rx_ready) begin
                lower_rx_valid <= 1'b0;
            end
        end
    end

    assign upper_tx_ready = lower_rx_ready;
endmodule

// ----------------------------------------------------------------------------
// ップレベ：階層型制御システム統合
// ----------------------------------------------------------------------------
module hierarchical_control_top (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        estop_n,        // 緊急停止

    // センサー入力（抽象化）
    input  logic [15:0] sensor_obj_x,
    input  logic [15:0] sensor_obj_y,
    input  logic        sensor_valid,

    // 物理センサー
    input  logic [15:0] encoder_pos,
    input  logic [15:0] imu_vel,
    input  logic        sensor_tick,

    // モーター出力
    output logic [15:0] motor_cmd,
    output logic        motor_en,

    // デバッグ出力
    output logic [2:0]  upper_state,
    output logic [2:0]  lower_state,
    output logic [15:0] debug_path_x,
    output logic [15:0] debug_path_y
);
    // 内部接続信号
    logic [7:0]  bridge_cmd;
    logic [15:0] bridge_target;
    logic        bridge_valid;
    logic        bridge_ready;

    logic [15:0] feedback_pos;
    logic [15:0] feedback_vel;
    logic [2:0]  lower_state_sig;
    logic        feedback_valid;

    // 上位計算機インスタンス
    upper_computer u_upper (
        .clk            (clk),
        .rst_n          (rst_n),
        .cmd_out        (bridge_cmd),
        .target_val     (bridge_target),
        .tx_valid       (bridge_valid),
        .tx_ready       (bridge_ready),
        .feedback_pos   (feedback_pos),
        .feedback_vel   (feedback_vel),
        .lower_state    (lower_state_sig),
        .feedback_valid (feedback_valid),
        .sensor_obj_x   (sensor_obj_x),
        .sensor_obj_y   (sensor_obj_y),
        .sensor_valid   (sensor_valid),
        .upper_state    (upper_state),
        .debug_path_x   (debug_path_x),
        .debug_path_y   (debug_path_y)
    );

    // 通信ブリッジインスタンス
    command_bridge u_bridge (
        .clk            (clk),
        .rst_n          (rst_n),
        .upper_cmd      (bridge_cmd),
        .upper_target   (bridge_target),
        .upper_tx_valid (bridge_valid),
        .upper_tx_ready (bridge_ready),
        .lower_cmd      (),
        .lower_target   (),
        .lower_rx_valid (),
        .lower_rx_ready (1'b1)
    );

    // 下位計算機インスタンス
    lower_computer u_lower (
        .clk            (clk),
        .rst_n          (rst_n),
        .cmd_in         (bridge_cmd),
        .target_val_in  (bridge_target),
        .rx_valid       (bridge_valid),
        .rx_ready       (bridge_ready),
        .feedback_pos   (feedback_pos),
        .feedback_vel   (feedback_vel),
        .lower_state_out(lower_state_sig),
        .feedback_valid (feedback_valid),
        .motor_cmd      (motor_cmd),
        .motor_en       (motor_en),
        .encoder_pos    (encoder_pos),
        .imu_vel        (imu_vel),
        .sensor_tick    (sensor_tick),
        .estop_n        (estop_n)
    );

    assign lower_state = lower_state_sig;

endmodule

// ----------------------------------------------------------------------------
// テストベンチ
// ----------------------------------------------------------------------------
`ifdef SIMULATION
module tb_hierarchical_control;
    import robot_pkg::*;

    logic        clk = 0;
    logic        rst_n;
    logic        estop_n;

    logic [15:0] sensor_obj_x;
    logic [15:0] sensor_obj_y;
    logic        sensor_valid;

    logic [15:0] encoder_pos;
    logic [15:0] imu_vel;
    logic        sensor_tick;

    logic [15:0] motor_cmd;
    logic        motor_en;

    logic [2:0]  upper_state;
    logic [2:0]  lower_state;
    logic [15:0] debug_path_x;
    logic [15:0] debug_path_y;

    // クロック生成（100MHz = 10ns周期）
    always #5 clk = ~clk;

    // DUT インスタス
    hierarchical_control_top dut (
        .clk          (clk),
        .rst_n        (rst_n),
        .estop_n      (estop_n),
        .sensor_obj_x (sensor_obj_x),
        .sensor_obj_y (sensor_obj_y),
        .sensor_valid (sensor_valid),
        .encoder_pos  (encoder_pos),
        .imu_vel      (imu_vel),
        .sensor_tick  (sensor_tick),
        .motor_cmd    (motor_cmd),
        .motor_en     (motor_en),
        .upper_state  (upper_state),
        .lower_state  (lower_state),
        .debug_path_x (debug_path_x),
        .debug_path_y (debug_path_y)
    );

    // テストシーケンス
    initial begin
        $display("========================================");
        $display(" 階層型制御アーキテクチャ シミュレーション開始");
        $display("========================================");

        // 初期化
        rst_n        = 1'b0;
        estop_n      = 1'b1;
        sensor_obj_x = 16'd0;
        sensor_obj_y = 16'd0;
        sensor_valid = 1'b0;
        encoder_pos  = 16'd0;
        imu_vel      = 16'd0;
        sensor_tick  = 1'b0;

        #100;
        rst_n = 1'b1;
        #100;

        $display("[T=%0t] リセット解除", $time);

        // シナリオ1：センサー入力あり、通常運転
        #1000;
        sensor_obj_x = 16'd500;   // 物体が前方500に存在
        sensor_obj_y = 16'd200;
        sensor_valid = 1'b1;
        $display("[T=%0t] センサー有効: obj_x=%d", $time, $signed(sensor_obj_x));

        // エンコーダ値を更新（モーターが動いている様子をシミュレート）
        repeat (200) begin
            #10000;  // 10us
            sensor_tick = 1'b1;
            #10;
            sensor_tick = 1'b0;

            // エンコーダが目標に近づくように変化
            if (encoder_pos < sensor_obj_x)
                encoder_pos <= encoder_pos + 16'd5;
            else if (encoder_pos > sensor_obj_x)
                encoder_pos <= encoder_pos - 16'd5;

            imu_vel <= motor_cmd >>> 2;  // 速度は指令の1/4に近似

            if (encoder_pos % 100 == 0) begin
                $display("[T=%0t] pos=%d cmd=%d en=%b upper=%b lower=%b",
                         $time, $signed(encoder_pos), $signed(motor_cmd),
                         motor_en, upper_state, lower_state);
            end
        end

        // シナリオ2：緊急停止
        #50000;
        $display("[T=%0t] !!! 緊急停止 !!!", $time);
        estop_n = 1'b0;
        #20000;
        $display("[T=%0t] 緊急停止後: cmd=%d en=%b lower_state=%b",
                 $time, $signed(motor_cmd), motor_en, lower_state);

        // シナリオ3：復帰
        #30000;
        $display("[T=%0t] 緊急停止解除", $time);
        estop_n = 1'b1;
        #50000;

        $display("========================================");
        $display(" シミュレーション完了");
        $display("========================================");
        $finish;
    end

    // 波形ダンプ
    initial begin
        $dumpfile("hierarchical_control.vcd");
        $dumpvars(0, tb_hierarchical_control);
    end

endmodule
`endif
