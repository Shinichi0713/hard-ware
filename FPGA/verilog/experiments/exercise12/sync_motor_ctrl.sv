// sync_motor_ctrl.sv
// センサ値に応じて3相同期モータ(6ステップ通電)を制御するモジュール
module sync_motor_ctrl #(
    parameter int unsigned CLK_FREQ_HZ = 50_000_000,
    parameter int unsigned MIN_PERIOD  = 25_000,   // 最速時の通電ステップ周期(クロック数)
    parameter int unsigned MAX_PERIOD  = 500_000,  // 最遅時の通電ステップ周期(クロック数)
    parameter int unsigned DEAD_TIME   = 100       // デッドタイム(クロック数)
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        enable,
    input  logic [15:0] sensor_value,   // センサ読取値(速度指令に変換)

    // 3相上側/下側ゲート駆動信号
    output logic        u_h,
    output logic        u_l,
    output logic        v_h,
    output logic        v_l,
    output logic        w_h,
    output logic        w_l,

    output logic [2:0]  step_index,     // 現在の通電ステップ(デバッグ用)
    output logic [31:0] step_period    // 現在のステップ周期(デバッグ用)
);

    typedef enum logic [2:0] {
        STEP_0 = 3'd0, // U+, V-
        STEP_1 = 3'd1, // U+, W-
        STEP_2 = 3'd2, // V+, W-
        STEP_3 = 3'd3, // V+, U-
        STEP_4 = 3'd4, // W+, U-
        STEP_5 = 3'd5  // W+, V-
    } step_t;

    step_t                step;
    logic [31:0]          period_cnt;
    logic [31:0]          target_period;
    logic [31:0]          dead_cnt;
    logic                 in_deadtime;

    // センサ値(0-65535)をステップ周期に変換
    // センサ値が大きいほど高速(周期が短い)
    always_comb begin
        logic [31:0] range;
        logic [31:0] scaled;
        range  = MAX_PERIOD - MIN_PERIOD;
        scaled = (32'(sensor_value) * range) >> 16;
        target_period = MAX_PERIOD - scaled;
        if (target_period < MIN_PERIOD) target_period = MIN_PERIOD;
        if (target_period > MAX_PERIOD) target_period = MAX_PERIOD;
    end

    // ステップ周期カウンタと通電ステップ更新
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            step        <= STEP_0;
            period_cnt  <= 32'd0;
            dead_cnt    <= 32'd0;
            in_deadtime <= 1'b0;
            step_period <= MAX_PERIOD;
        end else if (!enable) begin
            step        <= STEP_0;
            period_cnt  <= 32'd0;
            dead_cnt    <= 32'd0;
            in_deadtime <= 1'b0;
            step_period <= MAX_PERIOD;
        end else begin
            step_period <= target_period;

            if (in_deadtime) begin
                if (dead_cnt == DEAD_TIME - 1) begin
                    dead_cnt    <= 32'd0;
                    in_deadtime <= 1'b0;
                    // デッドタイム完了後にステップを進める
                    case (step)
                        STEP_0:  step <= STEP_1;
                        STEP_1:  step <= STEP_2;
                        STEP_2:  step <= STEP_3;
                        STEP_3:  step <= STEP_4;
                        STEP_4:  step <= STEP_5;
                        default: step <= STEP_0;
                    endcase
                    period_cnt <= 32'd0;
                end else begin
                    dead_cnt <= dead_cnt + 1'b1;
                end
            end else begin
                if (period_cnt >= target_period - 1) begin
                    // 次ステップへ遷移する前にデッドタイムを挿入
                    in_deadtime <= 1'b1;
                    dead_cnt    <= 32'd0;
                end else begin
                    period_cnt <= period_cnt + 1'b1;
                end
            end
        end
    end

    assign step_index = step;

    // 通電パターン生成(デッドタイム中は全OFF)
    always_comb begin
        // デフォルト: 全OFF
        u_h = 1'b0; u_l = 1'b0;
        v_h = 1'b0; v_l = 1'b0;
        w_h = 1'b0; w_l = 1'b0;

        if (enable && !in_deadtime) begin
            case (step)
                STEP_0: begin // U+ V-
                    u_h = 1'b1; v_l = 1'b1;
                end
                STEP_1: begin // U+ W-
                    u_h = 1'b1; w_l = 1'b1;
                end
                STEP_2: begin // V+ W-
                    v_h = 1'b1; w_l = 1'b1;
                end
                STEP_3: begin // V+ U-
                    v_h = 1'b1; u_l = 1'b1;
                end
                STEP_4: begin // W+ U-
                    w_h = 1'b1; u_l = 1'b1;
                end
                STEP_5: begin // W+ V-
                    w_h = 1'b1; v_l = 1'b1;
                end
                default: begin end
            endcase
        end
    end

endmodule
