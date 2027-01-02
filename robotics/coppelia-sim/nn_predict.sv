`timescale 1ns/1ps

module mlp_fast_infer #(
    parameter int IN_DIM     = 8,
    parameter int HIDDEN_DIM = 16,
    parameter int OUT_DIM    = 4,
    parameter int DATA_W     = 8,
    parameter int ACC_W      = 32,
    parameter string W1_HEX_FILE = "w1.hex",
    parameter string B1_HEX_FILE = "b1.hex",
    parameter string W2_HEX_FILE = "w2.hex",
    parameter string B2_HEX_FILE = "b2.hex"
)(
    input  logic                        clk,
    input  logic                        rst_n,

    // --- 重み・バイアス ロードインタフェース ---
    // layer: 0 = Layer1 (W1/B1), 1 = Layer2 (W2/B2)
    // is_bias: 0 = Weight, 1 = Bias
    input  logic                        w_load_en,
    input  logic                        w_load_layer,
    input  logic                        w_load_is_bias,
    input  logic [15:0]                   w_load_addr,
    input  logic signed [DATA_W-1:0]    w_load_data,

    // --- 推論ストリーミング入力 ---
    input  logic                        in_valid,
    input  logic                        in_last, // 1サンプルの最終入力要素
    input  logic signed [DATA_W-1:0]    in_data,
    output logic                        in_ready,

    // --- 推論出力 ---
    output logic                        out_valid,
    output logic signed [ACC_W-1:0]     out_scores [OUT_DIM],
    output logic [$clog2(OUT_DIM)-1:0]  out_argmax
);

    // ローカルパラメータ
    localparam int IN_IDX_W  = (IN_DIM > 1)     ? $clog2(IN_DIM)     : 1;
    localparam int HID_IDX_W = (HIDDEN_DIM > 1) ? $clog2(HIDDEN_DIM) : 1;
    localparam int OUT_IDX_W = (OUT_DIM > 1)    ? $clog2(OUT_DIM)    : 1;

    // 重み・バイアス メモリ（合成時はBRAM/LUTRAMへ推論されやすい構造）
    logic signed [DATA_W-1:0] w1 [HIDDEN_DIM][IN_DIM];
    logic signed [DATA_W-1:0] b1 [HIDDEN_DIM];
    logic signed [DATA_W-1:0] w2 [OUT_DIM][HIDDEN_DIM];
    logic signed [DATA_W-1:0] b2 [OUT_DIM];

    // シミュレーション用初期ロード（合成時は無効化）
`ifndef SYNTHESIS
    initial begin
        if (W1_HEX_FILE != "") $readmemh(W1_HEX_FILE, w1);
        if (B1_HEX_FILE != "") $readmemh(B1_HEX_FILE, b1);
        if (W2_HEX_FILE != "") $readmemh(W2_HEX_FILE, w2);
        if (B2_HEX_FILE != "") $readmemh(B2_HEX_FILE, b2);
    end
`endif

    // ランタイム重みロード
    always_ff @(posedge clk) begin
        if (w_load_en) begin
            if (!w_load_layer) begin
                if (!w_load_is_bias) begin
                    int h, i;
                    h = w_load_addr / IN_DIM;
                    i = w_load_addr % IN_DIM;
                    if (h < HIDDEN_DIM && i < IN_DIM)
                        w1[h][i] <= w_load_data;
                end else begin
                    if (w_load_addr < HIDDEN_DIM)
                        b1[w_load_addr] <= w_load_data;
                end
            end else begin
                if (!w_load_is_bias) begin
                    int o, h;
                    o = w_load_addr / HIDDEN_DIM;
                    h = w_load_addr % HIDDEN_DIM;
                    if (o < OUT_DIM && h < HIDDEN_DIM)
                        w2[o][h] <= w_load_data;
                end else begin
                    if (w_load_addr < OUT_DIM)
                        b2[w_load_addr] <= w_load_data;
                end
            end
        end
    end

    // 状態遷移（ロード中は推論停止して競合を防止）
    typedef enum logic [1:0] {
        ST_L1_MAC,
        ST_L2_MAC,
        ST_OUT_HOLD
    } state_t;

    state_t state;
    logic [IN_IDX_W-1:0]  in_cnt;
    logic [HID_IDX_W-1:0] l2_h_cnt;

    // パイプライン段1: 入力・有効フラグ
    logic                        s1_valid;
    logic                        s1_last;
    logic signed [DATA_W-1:0]    s1_data;
    logic [IN_IDX_W-1:0]         s1_in_cnt;

    // Layer1 累積器（並列 HIDDEN_DIM 基）
    logic signed [ACC_W-1:0]     acc1 [HIDDEN_DIM];
    logic signed [DATA_W-1:0]    h_act [HIDDEN_DIM]; // ReLU後（再量子化）

    // Layer2 累積器（並列 OUT_DIM 基）
    logic signed [ACC_W-1:0]     acc2 [OUT_DIM];

    // ロード中は推論入力を受け付けない
    assign in_ready = (state == ST_L1_MAC) && !w_load_en;

    // 飽和クリップ関数（INT32 -> INT8、必要に応じてシフト量調整）
    function automatic logic signed [DATA_W-1:0] requant_relu_int8(
        input logic signed [ACC_W-1:0] val,
        input int shift
    );
        logic signed [ACC_W-1:0] shifted;
        begin
            if (val <= 0) begin
                requant_relu_int8 = '0;
            end else begin
                shifted = val >>> shift;
                if (shifted > 127)
                    requant_relu_int8 = 8'sd127;
                else
                    requant_relu_int8 = shifted[DATA_W-1:0];
            end
        end
    endfunction

    // パイプライン段1ラッチ
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s1_valid  <= 1'b0;
            s1_last   <= 1'b0;
            s1_data   <= '0;
            s1_in_cnt <= '0;
        end else begin
            s1_valid  <= in_valid && in_ready;
            s1_last   <= in_last;
            s1_data   <= in_data;
            s1_in_cnt <= in_cnt;
        end
    end

    // --- Layer 1: 並列MAC（全隠れニューロン同時演算） ---
    genvar gh;
    generate
        for (gh = 0; gh < HIDDEN_DIM; gh++) begin : gen_l1_mac
            logic signed [2*DATA_W-1:0] prod1;
            always_comb begin
                prod1 = s1_data * w1[gh][s1_in_cnt];
            end

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    acc1[gh] <= '0;
                    h_act[gh] <= '0;
                end else if (state == ST_L1_MAC && s1_valid) begin
                    logic signed [ACC_W-1:0] next_acc;
                    next_acc = (s1_in_cnt == 0)
                               ? ({{(ACC_W-DATA_W){b1[gh][DATA_W-1]}}, b1[gh]} + {{(ACC_W-2*DATA_W){prod1[2*DATA_W-1]}}, prod1})
                               : (acc1[gh] + {{(ACC_W-2*DATA_W){prod1[2*DATA_W-1]}}, prod1});
                    acc1[gh] <= next_acc;

                    if (s1_last) begin
                        // 固定小数点スケール調整（例: 右シフト6bit）＋ReLU
                        h_act[gh] <= requant_relu_int8(next_acc, 6);
                    end
                end
            end
        end
    endgenerate

    // --- Layer 2: 並列MAC（全出力クラス同時演算） ---
    genvar go;
    generate
        for (go = 0; go < OUT_DIM; go++) begin : gen_l2_mac
            logic signed [2*DATA_W-1:0] prod2;
            always_comb begin
                prod2 = h_act[l2_h_cnt] * w2[go][l2_h_cnt];
            end

            always_ff @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    acc2[go] <= '0;
                end else if (state == ST_L2_MAC) begin
                    if (l2_h_cnt == 0)
                        acc2[go] <= {{(ACC_W-DATA_W){b2[go][DATA_W-1]}}, b2[go]} + {{(ACC_W-2*DATA_W){prod2[2*DATA_W-1]}}, prod2};
                    else
                        acc2[go] <= acc2[go] + {{(ACC_W-2*DATA_W){prod2[2*DATA_W-1]}}, prod2};
                end
            end
        end
    endgenerate

    // 制御ステートマシン＆カウンタ
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= ST_L1_MAC;
            in_cnt    <= '0;
            l2_h_cnt  <= '0;
            out_valid <= 1'b0;
        end else begin
            out_valid <= 1'b0;

            case (state)
                ST_L1_MAC: begin
                    if (in_valid && in_ready) begin
                        if (in_last || (in_cnt == IN_DIM - 1))
                            in_cnt <= '0;
                        else
                            in_cnt <= in_cnt + 1'b1;
                    end
                    if (s1_valid && s1_last) begin
                        state    <= ST_L2_MAC;
                        l2_h_cnt <= '0;
                    end
                end

                ST_L2_MAC: begin
                    if (l2_h_cnt == HIDDEN_DIM - 1) begin
                        state <= ST_OUT_HOLD;
                    end else begin
                        l2_h_cnt <= l2_h_cnt + 1'b1;
                    end
                end

                ST_OUT_HOLD: begin
                    out_valid <= 1'b1;
                    state     <= ST_L1_MAC;
                end

                default: state <= ST_L1_MAC;
            endcase
        end
    end

    // 出力スコアとArgmax計算
    always_comb begin
        logic signed [ACC_W-1:0] best_val;
        logic [$clog2(OUT_DIM)-1:0] best_idx;

        for (int o = 0; o < OUT_DIM; o++) begin
            out_scores[o] = acc2[o];
        end

        best_val = acc2[0];
        best_idx = '0;
        for (int o = 1; o < OUT_DIM; o++) begin
            if (acc2[o] > best_val) begin
                best_val = acc2[o];
                best_idx = o[$clog2(OUT_DIM)-1:0];
            end
        end
        out_argmax = best_idx;
    end

endmodule