// ============================================================================
// latch_circuits.sv
// ラッチ回路とフリップフロップのSystemVerilog実装
// ============================================================================

// ----------------------------------------------------------------------------
// 1. Dラッチ（透明ラッチ）- レベルセンシティブ
//    Enable=1 の間は D が Q に反映される（透明）
//    Enable=0 で最後の値を保持
// ----------------------------------------------------------------------------
module d_latch (
    input  logic D,
    input  logic Enable,
    output logic Q,
    output logic Q_n   // Qの反出力
);

    // alwaysブロックでレベルセンシティブに記述するとラッチが推論される
    always_latch begin
        if (Enable)
            Q = D;      // Enable=1: Dをそのまま通す（透明モード）
        // Enable=0: 以前の値を保持（else節なし → ラッチ推論）
    end

    assign Q_n = ~Q;

endmodule


// ----------------------------------------------------------------------------
// 2. SRラッチ（NAND型）- 低アクティブ
//    S̄=0, R̄=1 → Set (Q=1)
//    S̄=1, R̄=0 → Reset (Q=0)
//    S̄=1, R̄=1 → Hold（保持）
//    S̄=0, R̄=0 → Forbidden（禁止状態、Q=Q̄=1）
// ----------------------------------------------------------------------------
module sr_latch_nand (
    input  logic S_n,   // Set（低アクティブ）
    input  logic R_n,   // Reset（低アクティブ）
    output logic Q,
    output logic Q_n
);

    // NAND型SRラッチは、2つのNANDの相互接続で実現
    // Q = ~(S_n & Q_n)  →  S_n=0ならQ=1
    // Q_n = ~(R_n & Q)  →  R_n=0ならQ_n=1

    assign Q   = ~(S_n & Q_n);
    assign Q_n = ~(R_n & Q);

endmodule


// ----------------------------------------------------------------------------
// 3. Dフリップフロップ（エッジトリガ）- 立ち上がりエッジ
//    クロックの立ち上がりでDを取り込み、それ以外は保持
// ----------------------------------------------------------------------------
module d_flipflop (
    input  logic clk,
    input  logic D,
    output logic Q,
    output logic Q_n
);

    always_ff @(posedge clk) begin
        Q <= D;         // クロック立ち上がりでDを取り込む
    end

    assign Q_n = ~Q;

endmodule


// ----------------------------------------------------------------------------
// 4. Dフリップフロップ（非同期リセット付き）
//    Reset_n=0 で強制的にQ=0（クロック非依存）
// ----------------------------------------------------------------------------
module d_flipflop_async_reset (
    input  logic clk,
    input  logic D,
    input  logic Reset_n,   // 低アクティブ非同期リセット
    output logic Q,
    output logic Q_n
);

    always_ff @(posedge clk or negedge Reset_n) begin
        if (!Reset_n)
            Q <= 1'b0;      // リセット時はQ=0
        else
            Q <= D;         // 通常動作
    end

    assign Q_n = ~Q;

endmodule


// ----------------------------------------------------------------------------
// 5. Dフリップフロップ（同期リセット付き）
//    Reset=1 のクロック立ち上がりでQ=0
// ----------------------------------------------------------------------------
module d_flipflop_sync_reset (
    input  logic clk,
    input  logic D,
    input  logic Reset,     // 高アクティブ同期リセット
    output logic Q,
    output logic Q_n
);

    always_ff @(posedge clk) begin
        if (Reset)
            Q <= 1'b0;      // 同期リセット
        else
            Q <= D;
    end

    assign Q_n = ~Q;

endmodule


// ----------------------------------------------------------------------------
// 6. JKフリップフロップ
//    J=0, K=0 → 保持
//    J=1, K=0 → Set (Q=1)
//    J=0, K=1 → Reset (Q=0)
//    J=1, K=1 → トグル（反転）
// ----------------------------------------------------------------------------
module jk_flipflop (
    input  logic clk,
    input  logic J,
    input  logic K,
    output logic Q,
    output logic Q_n
);

    always_ff @(posedge clk) begin
        case ({J, K})
            2'b00: Q <= Q;      // 保持
            2'b01: Q <= 1'b0;   // リセット
            2'b10: Q <= 1'b1;   // セット
            2'b11: Q <= ~Q;     // トグル（反転
        endcase
    end

    assign Q_n = ~Q;

endmodule


// ----------------------------------------------------------------------------
// 7. Tフリップフロップ（トグルフリップフロップ）
//    T=1 でクロック立ち上がりごとにQが反転
//    T=0 で保持
// ----------------------------------------------------------------------------
module t_flipflop (
    input  logic clk,
    input  logic T,
    output logic Q,
    output logic Q_n
);

    always_ff @(posedge clk) begin
        if (T)
            Q <= ~Q;        // T=1: 反転（トグル）
        // T=0: 保持
    end

    assign Q_n = ~Q;

endmodule


// ----------------------------------------------------------------------------
// Testbench: 各記憶回路の動作確認
// ----------------------------------------------------------------------------
`timescale 1ns/1ps

module latch_circuits_tb;

    // Dラッチ用信号
    logic d_en, d_d, d_q, d_qn;

    // SRラッチ用信号
    logic sr_s_n, sr_r_n, sr_q, sr_qn;

    // D-FF用信号
    logic ff_clk, ff_d, ff_q, ff_qn;

    // D-FF（非同期リセット付き）用信号
    logic ff_ar_clk, ff_ar_d, ff_ar_rst_n, ff_ar_q, ff_ar_qn;

    // D-FF（同期リセット付き）用信号
    logic ff_sr_clk, ff_sr_d, ff_sr_rst, ff_sr_q, ff_sr_qn;

    // JK-FF用信号
    logic jk_clk, jk_j, jk_k, jk_q, jk_qn;

    // T-FF用信号
    logic t_clk, t_t, t_q, t_qn;

    // インスタンス化
    d_latch                 u_d_latch     (.D(d_d), .Enable(d_en), .Q(d_q), .Q_n(d_qn));
    sr_latch_nand           u_sr_latch    (.S_n(sr_s_n), .R_n(sr_r_n), .Q(sr_q), .Q_n(sr_qn));
    d_flipflop              u_d_ff        (.clk(ff_clk), .D(ff_d), .Q(ff_q), .Q_n(ff_qn));
    d_flipflop_async_reset  u_d_ff_ar     (.clk(ff_ar_clk), .D(ff_ar_d), .Reset_n(ff_ar_rst_n), .Q(ff_ar_q), .Q_n(ff_ar_qn));
    d_flipflop_sync_reset   u_d_ff_sr     (.clk(ff_sr_clk), .D(ff_sr_d), .Reset(ff_sr_rst), .Q(ff_sr_q), .Q_n(ff_sr_qn));
    jk_flipflop             u_jk_ff       (.clk(jk_clk), .J(jk_j), .K(jk_k), .Q(jk_q), .Q_n(jk_qn));
    t_flipflop              u_t_ff        (.clk(t_clk), .T(t_t), .Q(t_q), .Q_n(t_qn));

    // クロック生成（10ns周期 = 100MHz）
    initial begin
        ff_clk = 0;
        forever #5 ff_clk = ~ff_clk;
    end

    initial begin
        ff_ar_clk = 0;
        forever #5 ff_ar_clk = ~ff_ar_clk;
    end

    initial begin
        ff_sr_clk = 0;
        forever #5 ff_sr_clk = ~ff_sr_clk;
    end

    initial begin
        jk_clk = 0;
        forever #5 jk_clk = ~jk_clk;
    end

    initial begin
        t_clk = 0;
        forever #5 t_clk = ~t_clk;
    end

    // テストシーケンス
    initial begin
        $display("============================================================");
        $display("  ラッチ回路・フリップフロップ 動作テスト");
        $display("============================================================");

        // --------------------------------------------------------
        // Dラッチのテスト
        // --------------------------------------------------------
        $display("\n--- Dラッチ（透明ラッチ）テスト ---");
        d_en = 0; d_d = 0;
        #10;
        $display("Enable=0, D=0 → Q=%b (保持モード、不定のはず)", d_q);

        d_en = 1; d_d = 1;
        #10;
        $display("Enable=1, D=1 → Q=%b (透明モード、Q=D=1)", d_q);

        d_d = 0;
        #10;
        $display("Enable=1, D=0 → Q=%b (透明モード、Q=D=0)", d_q);

        d_en = 0; d_d = 1;
        #10;
        $display("Enable=0, D=1 → Q=%b (ホールドモード、以前の値=0を保持)", d_q);

        // --------------------------------------------------------
        // SRッチ（NAND型）のテスト
        // --------------------------------------------------------
        $display("\n--- SRラッチ（NAND型・低アクティブ）テスト ---");
        sr_s_n = 1; sr_r_n = 1;   // ホールド
        #10;
        $display("S̄=1, R̄=1 → Q=%b, Q̄=%b (ホールド)", sr_q, sr_qn);

        sr_s_n = 0; sr_r_n = 1;   // セット
        #10;
        $display("S̄=0, R̄=1 → Q=%b, Q̄=%b (セット)", sr_q, sr_qn);

        sr_s_n = 1; sr_r_n = 1;   // ホールド
        #10;
        $display("S̄=1, R̄=1 → Q=%b, Q̄=%b (ホールド、セット状態を保持)", sr_q, sr_qn);

        sr_s_n = 1; sr_r_n = 0;   // リセット
        #10;
        $display("S̄=1, R̄=0 → Q=%b, Q̄=%b (リセット)", sr_q, sr_qn);

        sr_s_n = 1; sr_r_n = 1;   // ホールド
        #10;
        $display("S̄=1, R̄=1 → Q=%b, Q̄=%b (ホールド、リセット状態を保持)", sr_q, sr_qn);

        sr_s_n = 0; sr_r_n = 0;   // 禁止状態
        #10;
        $display("S̄=0, R̄=0 → Q=%b, Q̄=%b (禁止状態！Q=Q̄=1)", sr_q, sr_qn);

        sr_s_n = 1; sr_r_n = 1;   // ホールドに戻す
        #10;
        $display("S̄=1, R̄=1 → Q=%b, Q̄=%b (禁止状態解除後、不定の可能性)", sr_q, sr_qn);

        // --------------------------------------------------------
        // Dフリップフロップのテスト
        // --------------------------------------------------------
        $display("\n--- Dフリップフロップ（エッジトリガ）テスト ---");
        ff_d = 1;
        @(posedge ff_clk); #1;
        $display("clk立ち上がりで D=1 を取り込み → Q=%b", ff_q);

        ff_d = 0;
        @(posedge ff_clk); #1;
        $display("clk立ち上がりで D=0 を取り込み → Q=%b", ff_q);

        ff_d = 1;
        #3;  // クロック立ち上がりの前にDを変える
        @(posedge ff_clk); #1;
        $display("clk立ち上がりで D=1 を取り込み → Q=%b", ff_q);

        // --------------------------------------------------------
        // D-FF（非同期リセット付き）テスト
        // --------------------------------------------------------
        $display("\n--- D-FF（非同期リセット付き）テスト ---");
        ff_ar_rst_n = 1; ff_ar_d = 1;
        @(posedge ff_ar_clk); #1;
        $display("リセット無効、D=1 → Q=%b", ff_ar_q);

        ff_ar_rst_n = 0;  // クロック非同期でリセット
        #3;
        $display("Reset_n=0（クロック非同期） → Q=%b (強制リセット)", ff_ar_q);

        ff_ar_rst_n = 1; ff_ar_d = 1;
        @(posedge ff_ar_clk); #1;
        $display("リセット解除後、clk立ち上がりで D=1 → Q=%b", ff_ar_q);

        // --------------------------------------------------------
        // D-FF（同期リセット付き）テスト
        // --------------------------------------------------------
        $display("\n--- D-FF（同期リセット付き）テスト ---");
        ff_sr_rst = 0; ff_sr_d = 1;
        @(posedge ff_sr_clk); #1;
        $display("リセット無効、D=1 → Q=%b", ff_sr_q);

        ff_sr_rst = 1;  // 同期リセット有効
        @(posedge ff_sr_clk); #1;
        $display("Reset=1、clk立ち上がり → Q=%b (同期リセット)", ff_sr_q);

        ff_sr_rst = 0; ff_sr_d = 1;
        @(posedge ff_sr_clk); #1;
        $display("リセット解除後、clk立ち上がりで D=1 → Q=%b", ff_sr_q);

        // --------------------------------------------------------
        // JKフリップフロップのテスト
        // --------------------------------------------------------
        $display("\n--- JKフリップフロップ テスト ---");
        jk_j = 0; jk_k = 0;
        @(posedge jk_clk); #1;
        $display("J=0,K=0(保持) → Q=%b", jk_q);

        jk_j = 1; jk_k = 0;
        @(posedge jk_clk); #1;
        $display("J=1,K=0(セット) → Q=%b", jk_q);

        jk_j = 0; jk_k = 1;
        @(posedge jk_clk); #1;
        $display("J=0,K=1(リセット) → Q=%b", jk_q);

        jk_j = 1; jk_k = 1;
        @(posedge jk_clk); #1;
        $display("J=1,K=1(トグル) → Q=%b", jk_q);

        @(posedge jk_clk); #1;
        $display("J=1,K=1(トグル) → Q=%b", jk_q);

        // --------------------------------------------------------
        // Tフリップフロップのテスト
        // --------------------------------------------------------
        $display("\n--- Tフリップフロップ テスト ---");
        t_t = 0;
        @(posedge t_clk); #1;
        $display("T=0(保持) → Q=%b", t_q);

        t_t = 1;
        @(posedge t_clk); #1;
        $display("T=1(トグル) → Q=%b", t_q);

        @(posedge t_clk); #1;
        $display("T=1(トグル) → Q=%b", t_q);

        @(posedge t_clk); #1;
        $display("T=1(トグル) → Q=%b", t_q);

        t_t = 0;
        @(posedge t_clk); #1;
        $display("T=0(保持) → Q=%b", t_q);

        $display("\n============================================================");
        $display("  テスト完了");
        $display("============================================================");

        $finish;
    end

    // VCDファイル出力（波形確認用）
    initial begin
        $dumpfile("latch_circuits.vcd");
        $dumpvars(0, latch_circuits_tb);
    end

endmodule
