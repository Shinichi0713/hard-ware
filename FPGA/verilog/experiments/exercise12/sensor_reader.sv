// sensor_reader.sv
// I2Cセンサを周期的に読み出すモジュール
module sensor_reader #(
    parameter int unsigned CLK_FREQ_HZ    = 50_000_000,
    parameter int unsigned I2C_FREQ_HZ     = 100_000,
    parameter logic [6:0]  SENSOR_ADDR     = 7'h48, // センサの7bit I2Cアドレス
    parameter logic [7:0]  SENSOR_REG      = 8'h00, // 読み出しレジスタ
    parameter int unsigned READ_BYTES      = 2,     // 読み出しバイト数(1 or 2)
    parameter int unsigned SAMPLE_INTERVAL = 50_000 // 読み出し間隔(クロック数)
) (
    input  logic        clk,
    input  logic        rst_n,

    output logic [15:0] sensor_value, // 最新のセンサ値
    output logic        sensor_valid, // 値更新時に1パルス
    output logic        i2c_busy,
    output logic        i2c_error,

    // I2Cピン
    output logic        scl,
    inout  tri   logic  sda
);

    typedef enum logic [1:0] {
        SR_IDLE,
        SR_WAIT_BUSY,
        SR_WAIT_DONE
    } sr_state_t;

    sr_state_t               sr_state;
    logic [$clog2(SAMPLE_INTERVAL+1)-1:0] sample_cnt;
    logic                    start_i2c;
    logic                    done_i2c;
    logic [15:0]             read_data;

    // 周期カウンタ
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sample_cnt <= '0;
        end else if (sr_state == SR_IDLE) begin
            if (sample_cnt == SAMPLE_INTERVAL - 1)
                sample_cnt <= '0;
            else
                sample_cnt <= sample_cnt + 1'b1;
        end
    end

    // 読み出しシーケンス制御
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sr_state     <= SR_IDLE;
            start_i2c    <= 1'b0;
            sensor_value <= 16'd0;
            sensor_valid <= 1'b0;
        end else begin
            start_i2c    <= 1'b0;
            sensor_valid <= 1'b0;

            case (sr_state)
                SR_IDLE: begin
                    if (sample_cnt == SAMPLE_INTERVAL - 1) begin
                        start_i2c <= 1'b1;
                        sr_state  <= SR_WAIT_BUSY;
                    end
                end

                SR_WAIT_BUSY: begin
                    // i2c_masterがbusyを立てるのを待つ
                    if (i2c_busy) begin
                        sr_state <= SR_WAIT_DONE;
                    end
                end

                SR_WAIT_DONE: begin
                    if (done_i2c) begin
                        if (!i2c_error) begin
                            sensor_value <= read_data;
                            sensor_valid <= 1'b1;
                        end
                        sr_state <= SR_IDLE;
                    end
                end

                default: sr_state <= SR_IDLE;
            endcase
        end
    end

    i2c_master #(
        .CLK_FREQ_HZ (CLK_FREQ_HZ),
        .I2C_FREQ_HZ  (I2C_FREQ_HZ),
        .READ_BYTES   (READ_BYTES)
    ) u_i2c_master (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (start_i2c),
        .slave_addr (SENSOR_ADDR),
        .reg_addr   (SENSOR_REG),
        .read_data  (read_data),
        .busy       (i2c_busy),
        .done       (done_i2c),
        .ack_error  (i2c_error),
        .scl        (scl),
        .sda        (sda)
    );

endmodule
