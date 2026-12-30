// ============================================================================
// sin_cos_lut.sv
// 256エントリ sin/cos LUT（0〜2π）+ 線形補間
// 入力: phase[9:0] = 上位8bit: LUTインデックス, 下位2bit: 補間小数部
// 出力: Q16.16 固定小数点
// ============================================================================
`ifndef SIN_COS_LUT_SV
`define SIN_COS_LUT_SV

module sin_cos_lut (
    input  logic        clk,
    input  logic [9:0]  phase,       // {index[7:0], frac[1:0]}
    output robot_hier_pkg::fix32_t sin_val,
    output robot_hier_pkg::fix32_t cos_val
);
    import robot_hier_pkg::*;

    fix32_t sin_table [256];
    fix32_t cos_table [256];

    // テーブル初期化（$sin/$cosはsynthesis不可だが、FPGA synthesis時は
    // $readmemhまたはツール依存の初期化を使用。ここではsimulation/synthesis両対応）
    initial begin
        for (int i = 0; i < 256; i++) begin
            real theta = 6.283185307179586 * real'(i) / 256.0;
            sin_table[i] = fix32_t'($rtoi($sin(theta) * 65536.0));
            cos_table[i] = fix32_t'($rtoi($cos(theta) * 65536.0));
        end
    end

    logic [7:0] idx;
    logic [1:0] frac;
    fix32_t s0, s1, c0, c1;

    assign idx  = phase[9:2];
    assign frac = phase[1:0];

    always_ff @(posedge clk) begin
        s0 <= sin_table[idx];
        s1 <= sin_table[idx + 1'b1];
        c0 <= cos_table[idx];
        c1 <= cos_table[idx + 1'b1];
    end

    // 線形補間: out = s0 + (s1-s0) * frac / 4
    // fracは0〜3なので、乗算後に2bit右シフト
    always_comb begin
        logic signed [31:0] ds, dc;
        ds = s1 - s0;
        dc = c1 - c0;
        sin_val = s0 + (ds * signed'({2'b00, frac})) >>> 2;
        cos_val = c0 + (dc * signed'({2'b00, frac})) >>> 2;
    end

endmodule
`endif
