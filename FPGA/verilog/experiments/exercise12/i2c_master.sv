// i2c_master.sv
// I2C master (standard mode / 100kHz想定)
// 1バイトのレジスタアドレス送信後、指定バイト数を読み出す
module i2c_master #(
    parameter int unsigned CLK_FREQ_HZ = 50_000_000, // 入力クロック周波数
    parameter int unsigned I2C_FREQ_HZ  = 100_000,   // I2C SCL周波数
    parameter int unsigned READ_BYTES  = 2           // 読み出しバイト数(1 or 2)
) (
    input  logic        clk,
    input  logic        rst_n,

    // 制御
    input  logic        start,          // 1パルスで転送開始
    input  logic [6:0]  slave_addr,     // 7bitスレーブアドレス
    input  logic [7:0]  reg_addr,       // 読み出し対象レジスタ
    output logic [15:0] read_data,      // 読み出しデータ(READ_BYTES=1の場合は下位8bit)
    output logic        busy,
    output logic        done,           // 1パルスで完了通知
    output logic        ack_error,      // NACK検出

    // I2C
    output logic        scl,
    inout  tri   logic  sda
);

    localparam int unsigned DIVIDER = CLK_FREQ_HZ / (I2C_FREQ_HZ * 4);
    localparam int unsigned CNT_W   = (DIVIDER > 1) ? $clog2(DIVIDER) : 1;

    typedef enum logic [3:0] {
        ST_IDLE,
        ST_START,
        ST_SEND_ADDR_W,
        ST_ACK_ADDR_W,
        ST_SEND_REG,
        ST_ACK_REG,
        ST_REP_START,
        ST_SEND_ADDR_R,
        ST_ACK_ADDR_R,
        ST_READ_BYTE,
        ST_SEND_ACK,
        ST_SEND_NACK,
        ST_STOP,
        ST_DONE
    } state_t;

    state_t state;

    logic [CNT_W-1:0] clk_cnt;
    logic [1:0]       phase;      // 0:low-mid,1:high-mid,2:high-end,3:low-end (SCL生成用)
    logic             tick;       // phase更新タイミング

    logic [7:0] tx_shift;
    logic [7:0] rx_shift;
    logic [2:0] bit_idx;
    logic [1:0] byte_idx;        // 読み出しバイトカウンタ
    logic [15:0] rx_data;

    logic sda_oe;   // 1: drive low, 0: release
    logic sda_in;
    logic scl_out;

    assign sda    = sda_oe ? 1'b0 : 1'bz;
    assign sda_in = sda;
    assign scl    = scl_out;

    // 分周カウンタ
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            clk_cnt <= '0;
            tick    <= 1'b0;
        end else begin
            if (clk_cnt == CNT_W-1) begin
                clk_cnt <= '0;
                tick    <= 1'b1;
            end else begin
                clk_cnt <= clk_cnt + 1'b1;
                tick    <= 1'b0;
            end
        end
    end

    // SCL phase生成
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            phase <= 2'd0;
        end else if (tick) begin
            if (state == ST_IDLE || state == ST_DONE) begin
                phase <= 2'd0;
            end else begin
                phase <= phase + 2'd1;
            end
        end
    end

    // メインFSM
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= ST_IDLE;
            sda_oe    <= 1'b0;
            scl_out   <= 1'b1;
            tx_shift  <= 8'h00;
            rx_shift  <= 8'h00;
            rx_data   <= 16'h0000;
            read_data <= 16'h0000;
            bit_idx   <= 3'd7;
            byte_idx  <= 2'd0;
            busy      <= 1'b0;
            done      <= 1'b0;
            ack_error <= 1'b0;
        end else begin
            done <= 1'b0;

            case (state)
                ST_IDLE: begin
                    scl_out   <= 1'b1;
                    sda_oe    <= 1'b0;
                    busy      <= 1'b0;
                    ack_error <= 1'b0;
                    bit_idx   <= 3'd7;
                    byte_idx  <= 2'd0;
                    if (start) begin
                        busy     <= 1'b1;
                        tx_shift <= {slave_addr, 1'b0}; // write
                        state    <= ST_START;
                    end
                end

                ST_START: begin
                    // START: SDA high->low while SCL high
                    if (tick && phase == 2'd0) begin
                        sda_oe  <= 1'b0; // release high
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        sda_oe  <= 1'b1; // pull low (START)
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd2) begin
                        scl_out <= 1'b0; // SCL low, prepare data
                        bit_idx <= 3'd7;
                        state   <= ST_SEND_ADDR_W;
                    end
                end

                ST_SEND_ADDR_W: begin
                    // データビット送信
                    if (tick && phase == 2'd3) begin
                        sda_oe <= ~tx_shift[bit_idx]; // 1->release, 0->drive low
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1; // SCL high (data valid)
                    end
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (bit_idx == 3'd0) begin
                            state <= ST_ACK_ADDR_W;
                        end else begin
                            bit_idx <= bit_idx - 1'b1;
                        end
                    end
                end

                ST_ACK_ADDR_W: begin
                    // ACK受信
                    if (tick && phase == 2'd3) begin
                        sda_oe <= 1'b0; // release
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (sda_in == 1'b1) begin
                            ack_error <= 1'b1;
                            state     <= ST_STOP;
                        end else begin
                            tx_shift <= reg_addr;
                            bit_idx  <= 3'd7;
                            state    <= ST_SEND_REG;
                        end
                    end
                end

                ST_SEND_REG: begin
                    if (tick && phase == 2'd3) begin
                        sda_oe <= ~tx_shift[bit_idx];
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (bit_idx == 3'd0) begin
                            state <= ST_ACK_REG;
                        end else begin
                            bit_idx <= bit_idx - 1'b1;
                        end
                    end
                end

                ST_ACK_REG: begin
                    if (tick && phase == 2'd3) begin
                        sda_oe <= 1'b0;
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (sda_in == 1'b1) begin
                            ack_error <= 1'b1;
                            state     <= ST_STOP;
                        end else begin
                            state <= ST_REP_START;
                        end
                    end
                end

                ST_REP_START: begin
                    // Repeated START
                    if (tick && phase == 2'd3) begin
                        sda_oe  <= 1'b0; // release
                        scl_out <= 1'b0;
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        sda_oe  <= 1'b1; // START condition
                    end
                    if (tick && phase == 2'd2) begin
                        scl_out  <= 1'b0;
                        tx_shift <= {slave_addr, 1'b1}; // read
                        bit_idx  <= 3'd7;
                        state    <= ST_SEND_ADDR_R;
                    end
                end

                ST_SEND_ADDR_R: begin
                    if (tick && phase == 2'd3) begin
                        sda_oe <= ~tx_shift[bit_idx];
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (bit_idx == 3'd0) begin
                            state <= ST_ACK_ADDR_R;
                        end else begin
                            bit_idx <= bit_idx - 1'b1;
                        end
                    end
                end

                ST_ACK_ADDR_R: begin
                    if (tick && phase == 2'd3) begin
                        sda_oe <= 1'b0;
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (sda_in == 1'b1) begin
                            ack_error <= 1'b1;
                            state     <= ST_STOP;
                        end else begin
                            bit_idx  <= 3'd7;
                            rx_shift <= 8'h00;
                            state    <= ST_READ_BYTE;
                        end
                    end
                end

                ST_READ_BYTE: begin
                    if (tick && phase == 2'd3) begin
                        sda_oe <= 1'b0; // release for read
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        // SCL highでサンプリング
                        scl_out <= 1'b0;
                        if (bit_idx == 3'd0) begin
                            if (byte_idx == 2'd0) begin
                                if (READ_BYTES == 1)
                                    rx_data[7:0]  <= {rx_shift[7:1], sda_in};
                                else
                                    rx_data[15:8] <= {rx_shift[7:1], sda_in};
                            end else begin
                                rx_data[7:0] <= {rx_shift[7:1], sda_in};
                            end
                            // ACK/NACK判定
                            if (byte_idx == READ_BYTES - 1) begin
                                state <= ST_SEND_NACK;
                            end else begin
                                state <= ST_SEND_ACK;
                            end
                        end else begin
                            rx_shift[bit_idx] <= sda_in;
                            bit_idx <= bit_idx - 1'b1;
                        end
                    end
                end

                ST_SEND_ACK: begin
                    if (tick && phase == 2'd3) begin
                        sda_oe <= 1'b1; // ACK (drive low)
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        scl_out  <= 1'b0;
                        byte_idx <= byte_idx + 1'b1;
                        bit_idx  <= 3'd7;
                        rx_shift <= 8'h00;
                        state    <= ST_READ_BYTE;
                    end
                end

                ST_SEND_NACK: begin
                    if (tick && phase == 2'd3) begin
                        sda_oe <= 1'b0; // NACK (release)
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        state   <= ST_STOP;
                    end
                end

                ST_STOP: begin
                    if (tick && phase == 2'd3) begin
                        sda_oe  <= 1'b1; // pull low before STOP
                        scl_out <= 1'b0;
                    end
                    if (tick && phase == 2'd0) begin
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        sda_oe <= 1'b0; // release -> STOP condition
                    end
                    if (tick && phase == 2'd2) begin
                        read_data <= rx_data;
                        state     <= ST_DONE;
                    end
                end

                ST_DONE: begin
                    busy  <= 1'b0;
                    done  <= 1'b1;
                    state <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
