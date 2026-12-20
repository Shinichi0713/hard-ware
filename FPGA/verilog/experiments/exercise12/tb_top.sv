// tb_top.sv
`timescale 1ns/1ps

module tb_top;

    localparam int unsigned CLK_FREQ_HZ    = 1_000_000; // シミュレーション用に低速化
    localparam int unsigned I2C_FREQ_HZ     = 100_000;
    localparam int unsigned SAMPLE_INTERVAL = 2_000;     // シミュレーション用に短縮

    logic        clk;
    logic        rst_n;
    logic        motor_en;
    logic        scl;
    tri1         sda; // プルアップ想定
    logic        u_h, u_l, v_h, v_l, w_h, w_l;
    logic [15:0] sensor_value;
    logic        sensor_valid;
    logic        i2c_busy;
    logic        i2c_error;
    logic [2:0]  motor_step;

    // I2Cスレーブ(簡易モデル)用
    logic        sda_slave_drive;
    logic        sda_slave_val;
    assign sda = sda_slave_drive ? sda_slave_val : 1'bz;

    // DUT
    top #(
        .CLK_FREQ_HZ    (CLK_FREQ_HZ),
        .I2C_FREQ_HZ     (I2C_FREQ_HZ),
        .SENSOR_ADDR     (7'h48),
        .SENSOR_REG      (8'h00),
        .READ_BYTES      (2),
        .SAMPLE_INTERVAL (SAMPLE_INTERVAL)
    ) dut (
        .clk          (clk),
        .rst_n        (rst_n),
        .motor_en     (motor_en),
        .scl          (scl),
        .sda          (sda),
        .u_h          (u_h),
        .u_l          (u_l),
        .v_h          (v_h),
        .v_l          (v_l),
        .w_h          (w_h),
        .w_l          (w_l),
        .sensor_value (sensor_value),
        .sensor_valid (sensor_valid),
        .i2c_busy     (i2c_busy),
        .i2c_error    (i2c_error),
        .motor_step   (motor_step)
    );

    // 1MHz clock
    always #500 clk = ~clk;

    // ------------------------------------------------------------------------
    // 簡易I2Cスレーブモデル
    //  - アドレス0x48への読み出しに対して 0x2A, 0x80 を返す
    //  - ACKは0をdrive
    // ------------------------------------------------------------------------
    typedef enum logic [2:0] {
        SLV_IDLE,
        SLV_ADDR,
        SLV_REG,
        SLV_ADDR_R,
        SLV_DATA
    } slv_state_t;

    slv_state_t slv_state;
    logic [7:0] slv_shift;
    logic [3:0] slv_bit_cnt;
    logic [1:0] slv_byte_cnt;
    logic [7:0] slv_reg;
    logic       slv_rw;
    logic [15:0] slv_data_word;

    // START検出
    logic sda_d, scl_d;
    always_ff @(posedge clk) begin
        sda_d <= sda;
        scl_d <= scl;
    end

    wire start_cond = scl && scl_d && sda_d && !sda;
    wire stop_cond  = scl && scl_d && !sda_d && sda;

    // SCL立ち上がり/立ち下がり検出
    wire scl_rise = scl && !scl_d;
    wire scl_fall = !scl && scl_d;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            slv_state      <= SLV_IDLE;
            slv_shift      <= 8'h00;
            slv_bit_cnt    <= 4'd0;
            slv_byte_cnt   <= 2'd0;
            slv_reg        <= 8'h00;
            slv_rw         <= 1'b0;
            slv_data_word  <= 16'h2A80; // 返却するセンサ値
            sda_slave_drive <= 1'b0;
            sda_slave_val   <= 1'b0;
        end else begin
            if (start_cond) begin
                slv_state      <= SLV_ADDR;
                slv_bit_cnt    <= 4'd0;
                slv_shift      <= 8'h00;
                sda_slave_drive <= 1'b0;
            end else if (stop_cond) begin
                slv_state      <= SLV_IDLE;
                sda_slave_drive <= 1'b0;
            end else begin
                case (slv_state)
                    SLV_IDLE: begin
                        sda_slave_drive <= 1'b0;
                    end

                    SLV_ADDR: begin
                        // 8bit(7bit addr + R/W)受信 + ACK
                        if (scl_rise) begin
                            slv_shift <= {slv_shift[6:0], sda};
                            slv_bit_cnt <= slv_bit_cnt + 1'b1;
                        end
                        if (scl_fall) begin
                            if (slv_bit_cnt == 4'd8) begin
                                // ACKを返す
                                sda_slave_drive <= 1'b1;
                                sda_slave_val   <= 1'b0;
                            end else if (slv_bit_cnt == 4'd9) begin
                                sda_slave_drive <= 1'b0;
                                slv_bit_cnt <= 4'd0;
                                // アドレス判定
                                if (slv_shift[7:1] == 7'h48) begin
                                    slv_rw <= slv_shift[0];
                                    if (slv_shift[0] == 1'b0) begin
                                        slv_state <= SLV_REG;
                                    end else begin
                                        slv_state    <= SLV_DATA;
                                        slv_byte_cnt <= 2'd0;
                                        // 最初のバイトのMSBを準備
                                        slv_shift <= slv_data_word[15:8];
                                    end
                                end else begin
                                    slv_state <= SLV_IDLE;
                                end
                            end
                        end
                        // ACKビット期間中はdrive維持
                        if (slv_bit_cnt == 4'd8 && !scl_fall && !scl_rise) begin
                            // hold ACK
                        end
                    end

                    SLV_REG: begin
                        // レジスタアドレス受信
                        if (scl_rise) begin
                            slv_shift <= {slv_shift[6:0], sda};
                            slv_bit_cnt <= slv_bit_cnt + 1'b1;
                        end
                        if (scl_fall) begin
                            if (slv_bit_cnt == 4'd8) begin
                                sda_slave_drive <= 1'b1;
                                sda_slave_val   <= 1'b0; // ACK
                            end else if (slv_bit_cnt == 4'd9) begin
                                sda_slave_drive <= 1'b0;
                                slv_reg     <= slv_shift;
                                slv_bit_cnt <= 4'd0;
                                // repeated start待ち(次はADDR_Rに遷移させるためIDLE的に待つ)
                                slv_state <= SLV_ADDR;
                            end
                        end
                    end

                    SLV_ADDR_R: begin
                        // not used (ADDRで共用)
                        slv_state <= SLV_IDLE;
                    end

                    SLV_DATA: begin
                        // マスタへデータ送信 (2バイト)
                        // SCL lowの間にデータを出す
                        if (scl_fall) begin
                            if (slv_bit_cnt < 4'd8) begin
                                sda_slave_drive <= 1'b1;
                                sda_slave_val   <= slv_shift[7 - slv_bit_cnt[2:0]];
                                slv_bit_cnt <= slv_bit_cnt + 1'b1;
                            end else if (slv_bit_cnt == 4'd8) begin
                                // ACKサンプル用に解放
                                sda_slave_drive <= 1'b0;
                                slv_bit_cnt <= slv_bit_cnt + 1'b1;
                            end else begin
                                // 次バイト準備
                                slv_bit_cnt <= 4'd0;
                                if (slv_byte_cnt == 2'd0) begin
                                    slv_byte_cnt <= 2'd1;
                                    slv_shift    <= slv_data_word[7:0];
                                end else begin
                                    slv_state <= SLV_IDLE;
                                    sda_slave_drive <= 1'b0;
                                end
                            end
                        end
                        if (scl_rise) begin
                            // ACK bitのサンプルはマスタ側
                        end
                    end

                    default: slv_state <= SLV_IDLE;
                endcase
            end
        end
    end

    // モニタ
    always_ff @(posedge clk) begin
        if (sensor_valid) begin
            $display("[%0t] SENSOR READ: 0x%04h  motor_step=%0d", $time, sensor_value, motor_step);
        end
    end

    initial begin
        clk = 0;
        rst_n = 0;
        motor_en = 0;
        sda_slave_drive = 0;
        sda_slave_val = 0;

        #5000;
        rst_n = 1;
        #2000;
        motor_en = 1;

        // 十分な時間シミュレーション
        #5_000_000;

        $display("Final sensor_value=0x%04h motor_step=%0d", sensor_value, motor_step);
        $display("Simulation finished.");
        $finish;
    end

endmodule
