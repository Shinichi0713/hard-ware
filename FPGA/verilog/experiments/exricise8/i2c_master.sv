// i2c_master.sv
// 汎用I2Cマスタ
// - 1バイト書き込み (レジスタアドレス + データ1バイト)
// - Nバイト連続読み出し (レジスタアドレス指定後にRepeated STARTで読出し)
// 2つのセンサを同一バスで共有することを想定し、1トランザクション単位で制御する。
module i2c_master #(
    parameter int unsigned CLK_FREQ_HZ = 50_000_000, // 入力クロック周波数
    parameter int unsigned I2C_FREQ_HZ = 100_000     // I2C SCL周波数
) (
    input  logic       clk,
    input  logic       rst_n,

    // 制御
    input  logic       start,       // 1パルスでトランザクション開始
    input  logic       rw,          // 0: write(1byte), 1: read
    input  logic [6:0] slave_addr,  // 7bitスレーブアドレス
    input  logic [7:0] reg_addr,    // 対象レジスタアドレス
    input  logic [7:0] wr_data,     // 書き込みデータ(rw==0時)
    input  logic [3:0] read_len,    // 読み出しバイト数(rw==1時, 1-15)

    output logic [7:0] rd_data,     // 読み出しバイト
    output logic       rd_valid,    // rd_data有効パルス(1バイト毎)
    output logic       busy,
    output logic       done,        // トランザクション完了パルス
    output logic       ack_error,   // NACK検出

    // I2Cピン
    output logic       scl,
    inout  tri   logic sda
);

    localparam int unsigned DIVIDER = (CLK_FREQ_HZ / (I2C_FREQ_HZ * 4) < 1)
                                      ? 1
                                      : (CLK_FREQ_HZ / (I2C_FREQ_HZ * 4));
    localparam int unsigned CNT_W = (DIVIDER > 1) ? $clog2(DIVIDER) : 1;

    typedef enum logic [4:0] {
        ST_IDLE,
        ST_START,
        ST_SEND_ADDR_W,
        ST_ACK_ADDR_W,
        ST_SEND_REG,
        ST_ACK_REG,
        ST_SEND_DATA,
        ST_ACK_DATA,
        ST_REP_START,
        ST_SEND_ADDR_R,
        ST_ACK_ADDR_R,
        ST_READ_BYTE,
        ST_SEND_ACK,
        ST_SEND_NACK,
        ST_STOP,
        ST_DONE
    } state_t;

    state_t             state;
    logic [CNT_W-1:0]   clk_cnt;
    logic [1:0]         phase;      // 4位相でSCL/SDAを生成
    logic               tick;

    logic [7:0]         tx_shift;
    logic [7:0]         rx_shift;
    logic [2:0]         bit_idx;
    logic [3:0]         byte_cnt;

    // 要求ラッチ
    logic               rw_req;
    logic [6:0]         addr_req;
    logic [7:0]         reg_req;
    logic [7:0]         wr_req;
    logic [3:0]         len_req;

    logic               sda_oe; // 1: drive low, 0: release(Z)
    logic               scl_out;
    logic               sda_in;

    assign sda    = sda_oe ? 1'b0 : 1'bz;
    assign sda_in = sda;
    assign scl    = scl_out;

    // 分周(phase更新用tick生成)
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            clk_cnt <= '0;
            tick    <= 1'b0;
        end else begin
            if (clk_cnt == CNT_W - 1) begin
                clk_cnt <= '0;
                tick    <= 1'b1;
            end else begin
                clk_cnt <= clk_cnt + 1'b1;
                tick    <= 1'b0;
            end
        end
    end

    // SCL phase
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            phase <= 2'd0;
        end else if (tick) begin
            if (state == ST_IDLE || state == ST_DONE)
                phase <= 2'd0;
            else
                phase <= phase + 2'd1;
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
            rd_data   <= 8'h00;
            rd_valid  <= 1'b0;
            bit_idx   <= 3'd7;
            byte_cnt  <= 4'd0;
            busy      <= 1'b0;
            done      <= 1'b0;
            ack_error <= 1'b0;
            rw_req    <= 1'b0;
            addr_req  <= 7'h00;
            reg_req   <= 8'h00;
            wr_req    <= 8'h00;
            len_req   <= 4'd0;
        end else begin
            done     <= 1'b0;
            rd_valid <= 1'b0;

            case (state)
                ST_IDLE: begin
                    scl_out   <= 1'b1;
                    sda_oe    <= 1'b0;
                    busy      <= 1'b0;
                    ack_error <= 1'b0;
                    bit_idx   <= 3'd7;
                    byte_cnt  <= 4'd0;
                    if (start) begin
                        busy     <= 1'b1;
                        rw_req   <= rw;
                        addr_req <= slave_addr;
                        reg_req  <= reg_addr;
                        wr_req   <= wr_data;
                        len_req  <= (read_len == 4'd0) ? 4'd1 : read_len;
                        tx_shift <= {slave_addr, 1'b0}; // write address phase
                        state    <= ST_START;
                    end
                end

                ST_START: begin
                    // START condition: SDA falls while SCL high
                    if (tick && phase == 2'd0) begin
                        sda_oe  <= 1'b0;
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd1) begin
                        sda_oe  <= 1'b1; // SDA low
                        scl_out <= 1'b1;
                    end
                    if (tick && phase == 2'd2) begin
                        scl_out <= 1'b0;
                        bit_idx <= 3'd7;
                        state   <= ST_SEND_ADDR_W;
                    end
                end

                ST_SEND_ADDR_W: begin
                    if (tick && phase == 2'd3) sda_oe  <= ~tx_shift[bit_idx];
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (bit_idx == 3'd0) state <= ST_ACK_ADDR_W;
                        else                  bit_idx <= bit_idx - 1'b1;
                    end
                end

                ST_ACK_ADDR_W: begin
                    if (tick && phase == 2'd3) sda_oe  <= 1'b0; // release
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (sda_in == 1'b1) begin
                            ack_error <= 1'b1;
                            state     <= ST_STOP;
                        end else begin
                            tx_shift <= reg_req;
                            bit_idx  <= 3'd7;
                            state    <= ST_SEND_REG;
                        end
                    end
                end

                ST_SEND_REG: begin
                    if (tick && phase == 2'd3) sda_oe  <= ~tx_shift[bit_idx];
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (bit_idx == 3'd0) state <= ST_ACK_REG;
                        else                  bit_idx <= bit_idx - 1'b1;
                    end
                end

                ST_ACK_REG: begin
                    if (tick && phase == 2'd3) sda_oe  <= 1'b0;
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (sda_in == 1'b1) begin
                            ack_error <= 1'b1;
                            state     <= ST_STOP;
                        end else if (rw_req == 1'b0) begin
                            tx_shift <= wr_req;
                            bit_idx  <= 3'd7;
                            state    <= ST_SEND_DATA;
                        end else begin
                            state <= ST_REP_START;
                        end
                    end
                end

                ST_SEND_DATA: begin
                    // write 1 data byte
                    if (tick && phase == 2'd3) sda_oe  <= ~tx_shift[bit_idx];
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (bit_idx == 3'd0) state <= ST_ACK_DATA;
                        else                  bit_idx <= bit_idx - 1'b1;
                    end
                end

                ST_ACK_DATA: begin
                    if (tick && phase == 2'd3) sda_oe  <= 1'b0;
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (sda_in == 1'b1) ack_error <= 1'b1;
                        state <= ST_STOP;
                    end
                end

                ST_REP_START: begin
                    // Repeated START
                    if (tick && phase == 2'd3) begin
                        sda_oe  <= 1'b0;
                        scl_out <= 1'b0;
                    end
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) sda_oe  <= 1'b1; // SDA low while SCL high
                    if (tick && phase == 2'd2) begin
                        scl_out  <= 1'b0;
                        tx_shift <= {addr_req, 1'b1}; // read
                        bit_idx  <= 3'd7;
                        state    <= ST_SEND_ADDR_R;
                    end
                end

                ST_SEND_ADDR_R: begin
                    if (tick && phase == 2'd3) sda_oe  <= ~tx_shift[bit_idx];
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (bit_idx == 3'd0) state <= ST_ACK_ADDR_R;
                        else                  bit_idx <= bit_idx - 1'b1;
                    end
                end

                ST_ACK_ADDR_R: begin
                    if (tick && phase == 2'd3) sda_oe  <= 1'b0;
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        if (sda_in == 1'b1) begin
                            ack_error <= 1'b1;
                            state     <= ST_STOP;
                        end else begin
                            bit_idx  <= 3'd7;
                            rx_shift <= 8'h00;
                            byte_cnt <= 4'd0;
                            state    <= ST_READ_BYTE;
                        end
                    end
                end

                ST_READ_BYTE: begin
                    if (tick && phase == 2'd3) sda_oe  <= 1'b0; // release for read
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        // sample on SCL high
                        scl_out <= 1'b0;
                        if (bit_idx == 3'd0) begin
                            rd_data  <= {rx_shift[7:1], sda_in};
                            rd_valid <= 1'b1;
                            if (byte_cnt == len_req - 1'b1)
                                state <= ST_SEND_NACK;
                            else
                                state <= ST_SEND_ACK;
                        end else begin
                            rx_shift[bit_idx] <= sda_in;
                            bit_idx <= bit_idx - 1'b1;
                        end
                    end
                end

                ST_SEND_ACK: begin
                    if (tick && phase == 2'd3) sda_oe  <= 1'b1; // ACK (low)
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        scl_out  <= 1'b0;
                        byte_cnt <= byte_cnt + 1'b1;
                        bit_idx  <= 3'd7;
                        rx_shift <= 8'h00;
                        state    <= ST_READ_BYTE;
                    end
                end

                ST_SEND_NACK: begin
                    if (tick && phase == 2'd3) sda_oe  <= 1'b0; // NACK (release)
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) begin
                        scl_out <= 1'b0;
                        state   <= ST_STOP;
                    end
                end

                ST_STOP: begin
                    if (tick && phase == 2'd3) begin
                        sda_oe  <= 1'b1; // pull low
                        scl_out <= 1'b0;
                    end
                    if (tick && phase == 2'd0) scl_out <= 1'b1;
                    if (tick && phase == 2'd1) sda_oe  <= 1'b0; // release -> STOP
                    if (tick && phase == 2'd2) state   <= ST_DONE;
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
