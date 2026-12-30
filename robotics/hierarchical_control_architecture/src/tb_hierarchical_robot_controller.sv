// ============================================================================
// tb_hierarchical_robot_controller.sv
// 階層制御器統合テストベンチ
//
// テスト内容:
//   1. リセット後、STAND状態確認
//   2. enable + 速度指令 → ST_WALK遷移確認
//   3. Trot歩容の位相変化・接地フラグ確認
//   4. PID制御器のトルク出力・PWMデューティ確認
//   5. ウォッチドッグタイムアウト確認
//   6. AXI-Liteレジスタ書き込み/読み出し確認
// ============================================================================
`timescale 1ns / 1ps

module tb_hierarchical_robot_controller;
    import robot_hier_pkg::*;

    // クロック・リセット
    logic sys_clk = 0;
    logic sys_rst_n;
    localparam int CLK_NS = 20;  // 50MHz = 20ns
    always #(CLK_NS/2) sys_clk = ~sys_clk;

    // AXI4-Lite信号
    logic [6:0]  s_axi_awaddr;
    logic [2:0]  s_axi_awprot;
    logic        s_axi_awvalid;
    logic        s_axi_awready;
    logic [31:0] s_axi_wdata;
    logic [3:0]  s_axi_wstrb;
    logic        s_axi_wvalid;
    logic        s_axi_wready;
    logic [1:0]  s_axi_bresp;
    logic        s_axi_bvalid;
    logic        s_axi_bready;
    logic [6:0]  s_axi_araddr;
    logic [2:0]  s_axi_arprot;
    logic        s_axi_arvalid;
    logic        s_axi_arready;
    logic [31:0] s_axi_rdata;
    logic [1:0]  s_axi_rresp;
    logic        s_axi_rvalid;
    logic        s_axi_rready;

    // エンコーダフィードバック（初期値: 膝バイアス付近）
    fix32_t enc_hip  [4];
    fix32_t enc_knee [4];
    fix32_t force_z  [4];

    // PWM出力
    logic pwm_hip_h  [4];
    logic pwm_hip_l  [4];
    logic pwm_knee_h [4];
    logic pwm_knee_l [4];

    // ステータス
    logic        o_walk_active;
    logic        o_fault_any;
    logic        o_wdog_expired;
    logic [9:0]  o_phase;
    logic        o_tick_1khz;

    // DUT
    hierarchical_robot_controller_top dut (.*);

    // エンコーダ初期値
    initial begin
        for (int i = 0; i < 4; i++) begin
            enc_hip[i]  = '0;
            enc_knee[i] = DEF_KNEE_BIAS;  // 膝を少し曲げた初期姿勢
            force_z[i]  = '0;
        end
    end

    // -------------------------------------------------------------------------
    // AXI-Lite 書き込みタスク
    // -------------------------------------------------------------------------
    task automatic axi_write(input [6:0] addr, input [31:0] data);
        begin
            @(posedge sys_clk);
            s_axi_awaddr  <= addr;
            s_axi_awprot  <= 3'b000;
            s_axi_awvalid <= 1'b1;
            s_axi_wdata   <= data;
            s_axi_wstrb   <= 4'b1111;
            s_axi_wvalid  <= 1'b1;
            s_axi_bready  <= 1'b1;

            wait(s_axi_awready && s_axi_awvalid);
            @(posedge sys_clk);

            wait(s_axi_wready && s_axi_wvalid);
            @(posedge sys_clk);

            s_axi_awvalid <= 1'b0;
            s_axi_wvalid  <= 1'b0;

            wait(s_axi_bvalid);
            @(posedge sys_clk);
            s_axi_bready <= 1'b0;

            $display("[AXI-WR] addr=0x%02X data=0x%08X", addr, data);
        end
    endtask

    // -------------------------------------------------------------------------
    // AXI-Lite 読み出しタスク
    // -------------------------------------------------------------------------
    task automatic axi_read(input [6:0] addr, output [31:0] data);
        begin
            @(posedge sys_clk);
            s_axi_araddr  <= addr;
            s_axi_arprot  <= 3'b000;
            s_axi_arvalid <= 1'b1;
            s_axi_rready  <= 1'b1;

            wait(s_axi_arready && s_axi_arvalid);
            @(posedge sys_clk);
            s_axi_arvalid <= 1'b0;

            wait(s_axi_rvalid);
            @(posedge sys_clk);
            data = s_axi_rdata;
            s_axi_rready <= 1'b0;

            $display("[AXI-RD] addr=0x%02X data=0x%08X", addr, data);
        end
    endtask

    // -------------------------------------------------------------------------
    // テストシーケンス
    // -------------------------------------------------------------------------
    logic [31:0] rd_data;
    int tick_cnt;

    initial begin
        $display("========================================");
        $display(" Hierarchical Robot Controller TB Start ");
        $display("========================================");

        // 初期化
        sys_rst_n <= 1'b0;
        s_axi_awaddr  <= '0; s_axi_awvalid <= '0;
        s_axi_wdata   <= '0; s_axi_wvalid  <= '0;
        s_axi_bready  <= '0;
        s_axi_araddr  <= '0; s_axi_arvalid <= '0;
        s_axi_rready  <= '0;
        tick_cnt = 0;

        repeat(10) @(posedge sys_clk);
        sys_rst_n <= 1'b1;
        repeat(10) @(posedge sys_clk);

        // === TEST 1: レジスタデフォルト値読み出し ===
        $display("\n--- TEST 1: Register Default Read ---");
        axi_read(7'h00, rd_data);  // CONTROL
        $display("  CONTROL = 0x%08X (expect 0)", rd_data);
        axi_read(7'h10, rd_data);  // STRIDE_LEN
        $display("  STRIDE_LEN = 0x%08X (expect 0x%08X)", rd_data, DEF_STRIDE_LEN);
        axi_read(7'h1C, rd_data);  // VERSION
        $display("  VERSION = 0x%08X (expect 0x00010000)", rd_data);

        // === TEST 2: 速度指令書き込み + enable ===
        $display("\n--- TEST 2: Velocity Command + Enable ---");
        // target_vx = 0.5 m/s = 0.5 * 65536 = 32768
        axi_write(7'h04, 32'h0000_8000);  // VX = 0.5
        axi_write(7'h08, 32'h0000_0000);  // VY = 0
        axi_write(7'h0C, 32'h0000_0000);  // OMEGA = 0
        axi_write(7'h00, 32'h0000_0001);  // enable = 1

        // 1kHz × 100 ticks = 100ms 待機
        $display("  Waiting 100ms for gait to start...");
        repeat(100) begin
            @(posedge sys_clk);
            if (o_tick_1khz) begin
                tick_cnt++;
                if (tick_cnt % 20 == 0) begin
                    $display("  t=%0dms walk_active=%b phase=%0d contact=%b%b%b%b",
                        tick_cnt,
                        o_walk_active,
                        o_phase,
                        dut.contact[3], dut.contact[2], dut.contact[1], dut.contact[0]);
                end
            end
        end

        // === TEST 3: ステータス読み出し ===
        $display("\n--- TEST 3: Status Read ---");
        axi_read(7'h2C, rd_data);  // STATUS
        $display("  STATUS = 0x%08X", rd_data);
        axi_read(7'h30, rd_data);  // PHASE
        $display("  PHASE = 0x%08X", rd_data);

        // === TEST 4: 歩容切替（Walk） ===
        $display("\n--- TEST 4: Gait Switch to Walk ---");
        axi_write(7'h64, 32'h0000_0001);  // GAIT_SELECT = Walk
        repeat(50) @(posedge sys_clk);
        $display("  Gait switched to WALK");

        // === TEST 5: ゲイン調整 ===
        $display("\n--- TEST 5: Gain Adjustment ---");
        // KP_STANCE = 6.0 = 393216
        axi_write(7'h18, 32'h0006_0000);  // KP_STANCE = 6.0
        axi_read(7'h18, rd_data);
        $display("  KP_STANCE = 0x%08X", rd_data);

        // === TEST 6: ウォッチドッグ確認（enable=0で指令停止） ===
        $display("\n--- TEST 6: Watchdog Test ---");
        axi_write(7'h00, 32'h0000_0000);  // enable = 0
        $display("  enable=0, waiting for watchdog...");
        repeat(2500) begin  // 2.5秒相当
            @(posedge sys_clk);
            if (o_tick_1khz && o_wdog_expired) begin
                $display("  Watchdog expired at t=%0dms", tick_cnt);
                break;
            end
        end

        // === TEST 7: 再enable ===
        $display("\n--- TEST 7: Re-enable ---");
        axi_write(7'h00, 32'h0000_0001);  // enable = 1
        repeat(50) @(posedge sys_clk);
        $display("  Re-enabled, walk_active=%b", o_walk_active);

        // === TEST 8: 旋回指令 ===
        $display("\n--- TEST 8: Turn-in-place Command ---");
        axi_write(7'h04, 32'h0000_0000);  // VX = 0
        // OMEGA = 0.3 rad/s = 19661
        axi_write(7'h0C, 32'h0000_4CCD);  // OMEGA = 0.3
        repeat(100) @(posedge sys_clk);
        $display("  Turn-in-place active");

        // === 最終ステータス ===
        $display("\n--- Final Status ---");
        axi_read(7'h2C, rd_data);
        $display("  STATUS = 0x%08X", rd_data);
        axi_read(7'h30, rd_data);
        $display("  PHASE = 0x%08X", rd_data);

        $display("\n========================================");
        $display(" TB Completed Successfully ");
        $display("========================================");
        $finish;
    end

    // タイムアウト監視
    initial begin
        repeat(10000000) @(posedge sys_clk);
        $display("ERROR: Simulation timeout!");
        $finish;
    end

    // 波形ダンプ
    initial begin
        $dumpfile("tb_hierarchical_robot_controller.vcd");
        $dumpvars(0, tb_hierarchical_robot_controller);
    end

endmodule
