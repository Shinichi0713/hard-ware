// imu_mag_reader.sv
// 2つのI2Cセンサからデータを取得するシーケンサ
//   - IMU : MPU-6050 (加速度 + ジャイロ) 7bit addr 0x68
//   - MAG : QMC5883L (地磁気)            7bit addr 0x0D
//
// 同一I2Cバス上の2センサを順番にアクセスする。
// 取得した生データを符号付き16bitで出力する。
module imu_mag_reader #(
    parameter int unsigned CLK_FREQ_HZ    = 50_000_000,
    parameter int unsigned I2C_FREQ_HZ     = 100_000,
    parameter logic [6:0]  IMU_ADDR        = 7'h68, // MPU-6050
    parameter logic [6:0]  MAG_ADDR        = 7'h0D, // QMC5883L
    parameter int unsigned SAMPLE_INTERVAL = 500_000 // サンプリング間隔(クロック数)
) (
    input  logic        clk,
    input  logic        rst_n,

    // IMU (MPU-6050) 生データ
    output logic signed [15:0] accel_x,
    output logic signed [15:0] accel_y,
    output logic signed [15:0] accel_z,
    output logic signed [15:0] gyro_x,
    output logic signed [15:0] gyro_y,
    output logic signed [15:0] gyro_z,

    // MAG (QMC5883L) 生データ
    output logic signed [15:0] mag_x,
    output logic signed [15:0] mag_y,
    output logic signed [15:0] mag_z,

    output logic        data_valid,  // 1サンプル更新完了パルス
    output logic        busy,
    output logic        i2c_error,

    // I2Cピン
    output logic        scl,
    inout  tri   logic  sda
);

    typedef enum logic [3:0] {
        S_IDLE,
        S_IMU_WAKE,
        S_IMU_WAKE_WAIT,
        S_IMU_CFG_ACC,
        S_IMU_CFG_ACC_WAIT,
        S_IMU_CFG_GYR,
        S_IMU_CFG_GYR_WAIT,
        S_MAG_CFG,
        S_MAG_CFG_WAIT,
        S_MAG_SET,
        S_MAG_SET_WAIT,
        S_WAIT_INTERVAL,
        S_IMU_READ,
        S_IMU_READ_WAIT,
        S_MAG_READ,
        S_MAG_READ_WAIT,
        S_PUBLISH
    } state_t;

    state_t state;

    // I2C master制御信号
    logic        i2c_start;
    logic        i2c_rw;
    logic [6:0]  i2c_slave;
    logic [7:0]  i2c_reg;
    logic [7:0]  i2c_wdata;
    logic [3:0]  i2c_rlen;
    logic [7:0]  i2c_rdata;
    logic        i2c_rd_valid;
    logic        i2c_busy;
    logic        i2c_done;
    logic        i2c_ack_error;

    // サンプル間隔カウンタ
    localparam int unsigned CNT_W = (SAMPLE_INTERVAL > 1) ? $clog2(SAMPLE_INTERVAL) : 1;
    logic [CNT_W-1:0] interval_cnt;

    // 読み出しバイト格納
    logic [7:0] imu_buf [0:13]; // 0x3B-0x48 (Accel XYZ, Temp, Gyro XYZ)
    logic [7:0] mag_buf [0:5];  // 0x00-0x05 (X_L,X_H,Y_L,Y_H,Z_L,Z_H)
    logic [3:0] byte_idx;

    // 受信バイト振り分け
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            byte_idx <= 4'd0;
        end else begin
            if (state == S_IMU_READ || state == S_MAG_READ) begin
                // トランザクション開始時にクリア
                byte_idx <= 4'd0;
            end else if (state == S_IMU_READ_WAIT && i2c_rd_valid) begin
                if (byte_idx < 4'd14) imu_buf[byte_idx] <= i2c_rdata;
                byte_idx <= byte_idx + 1'b1;
            end else if (state == S_MAG_READ_WAIT && i2c_rd_valid) begin
                if (byte_idx < 4'd6) mag_buf[byte_idx] <= i2c_rdata;
                byte_idx <= byte_idx + 1'b1;
            end
        end
    end

    // メインシーケンサ
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            i2c_start    <= 1'b0;
            i2c_rw       <= 1'b0;
            i2c_slave    <= 7'h00;
            i2c_reg      <= 8'h00;
            i2c_wdata    <= 8'h00;
            i2c_rlen     <= 4'd0;
            interval_cnt <= '0;
            data_valid   <= 1'b0;
            busy         <= 1'b0;
            i2c_error    <= 1'b0;
            accel_x      <= '0;
            accel_y      <= '0;
            accel_z      <= '0;
            gyro_x       <= '0;
            gyro_y       <= '0;
            gyro_z       <= '0;
            mag_x        <= '0;
            mag_y        <= '0;
            mag_z        <= '0;
        end else begin
            i2c_start  <= 1'b0;
            data_valid <= 1'b0;

            case (state)
                S_IDLE: begin
                    busy         <= 1'b1;
                    interval_cnt <= '0;
                    // MPU6050: PWR_MGMT_1(0x6B) = 0x00 (sleep解除)
                    i2c_slave <= IMU_ADDR;
                    i2c_reg   <= 8'h6B;
                    i2c_wdata <= 8'h00;
                    i2c_rw    <= 1'b0;
                    i2c_rlen  <= 4'd1;
                    i2c_start <= 1'b1;
                    state     <= S_IMU_WAKE;
                end

                S_IMU_WAKE: begin
                    // start発行済み、busy立ち上がり待ち
                    if (i2c_busy) state <= S_IMU_WAKE_WAIT;
                end

                S_IMU_WAKE_WAIT: begin
                    if (i2c_done) begin
                        i2c_error <= i2c_ack_error;
                        // ACCEL_CONFIG(0x1C) = 0x00 (+/-2g)
                        i2c_slave <= IMU_ADDR;
                        i2c_reg   <= 8'h1C;
                        i2c_wdata <= 8'h00;
                        i2c_rw    <= 1'b0;
                        i2c_start <= 1'b1;
                        state     <= S_IMU_CFG_ACC;
                    end
                end

                S_IMU_CFG_ACC: begin
                    if (i2c_busy) state <= S_IMU_CFG_ACC_WAIT;
                end

                S_IMU_CFG_ACC_WAIT: begin
                    if (i2c_done) begin
                        i2c_error <= i2c_error | i2c_ack_error;
                        // GYRO_CONFIG(0x1B) = 0x00 (+/-250deg/s)
                        i2c_slave <= IMU_ADDR;
                        i2c_reg   <= 8'h1B;
                        i2c_wdata <= 8'h00;
                        i2c_rw    <= 1'b0;
                        i2c_start <= 1'b1;
                        state     <= S_IMU_CFG_GYR;
                    end
                end

                S_IMU_CFG_GYR: begin
                    if (i2c_busy) state <= S_IMU_CFG_GYR_WAIT;
                end

                S_IMU_CFG_GYR_WAIT: begin
                    if (i2c_done) begin
                        i2c_error <= i2c_error | i2c_ack_error;
                        // QMC5883L: CTRL_REG1(0x09)=0x1D (OSR=512,RNG=8G,ODR=200Hz,continuous)
                        i2c_slave <= MAG_ADDR;
                        i2c_reg   <= 8'h09;
                        i2c_wdata <= 8'h1D;
                        i2c_rw    <= 1'b0;
                        i2c_start <= 1'b1;
                        state     <= S_MAG_CFG;
                    end
                end

                S_MAG_CFG: begin
                    if (i2c_busy) state <= S_MAG_CFG_WAIT;
                end

                S_MAG_CFG_WAIT: begin
                    if (i2c_done) begin
                        i2c_error <= i2c_error | i2c_ack_error;
                        // QMC5883L: SET/RESET period(0x0B)=0x01 (推奨値)
                        i2c_slave <= MAG_ADDR;
                        i2c_reg   <= 8'h0B;
                        i2c_wdata <= 8'h01;
                        i2c_rw    <= 1'b0;
                        i2c_start <= 1'b1;
                        state     <= S_MAG_SET;
                    end
                end

                S_MAG_SET: begin
                    if (i2c_busy) state <= S_MAG_SET_WAIT;
                end

                S_MAG_SET_WAIT: begin
                    if (i2c_done) begin
                        i2c_error    <= i2c_error | i2c_ack_error;
                        interval_cnt <= '0;
                        state        <= S_WAIT_INTERVAL;
                    end
                end

                S_WAIT_INTERVAL: begin
                    busy <= 1'b1;
                    if (interval_cnt == CNT_W'(SAMPLE_INTERVAL - 1)) begin
                        interval_cnt <= '0;
                        // MPU6050 burst read: ACCEL_XOUT_H(0x3B)から14バイト
                        i2c_slave <= IMU_ADDR;
                        i2c_reg   <= 8'h3B;
                        i2c_rw    <= 1'b1;
                        i2c_rlen  <= 4'd14;
                        i2c_start <= 1'b1;
                        state     <= S_IMU_READ;
                    end else begin
                        interval_cnt <= interval_cnt + 1'b1;
                    end
                end

                S_IMU_READ: begin
                    if (i2c_busy) state <= S_IMU_READ_WAIT;
                end

                S_IMU_READ_WAIT: begin
                    if (i2c_done) begin
                        i2c_error <= i2c_ack_error;
                        // QMC5883L burst read: 0x00から6バイト
                        i2c_slave <= MAG_ADDR;
                        i2c_reg   <= 8'h00;
                        i2c_rw    <= 1'b1;
                        i2c_rlen  <= 4'd6;
                        i2c_start <= 1'b1;
                        state     <= S_MAG_READ;
                    end
                end

                S_MAG_READ: begin
                    if (i2c_busy) state <= S_MAG_READ_WAIT;
                end

                S_MAG_READ_WAIT: begin
                    if (i2c_done) begin
                        i2c_error <= i2c_error | i2c_ack_error;
                        state     <= S_PUBLISH;
                    end
                end

                S_PUBLISH: begin
                    // MPU-6050はビッグエンディアン
                    accel_x <= $signed({imu_buf[0],  imu_buf[1]});
                    accel_y <= $signed({imu_buf[2],  imu_buf[3]});
                    accel_z <= $signed({imu_buf[4],  imu_buf[5]});
                    // imu_buf[6], imu_buf[7] は温度 (未使用)
                    gyro_x  <= $signed({imu_buf[8],  imu_buf[9]});
                    gyro_y  <= $signed({imu_buf[10], imu_buf[11]});
                    gyro_z  <= $signed({imu_buf[12], imu_buf[13]});

                    // QMC5883Lはリトルエンディアン (X_L, X_H, Y_L, Y_H, Z_L, Z_H)
                    mag_x   <= $signed({mag_buf[1], mag_buf[0]});
                    mag_y   <= $signed({mag_buf[3], mag_buf[2]});
                    mag_z   <= $signed({mag_buf[5], mag_buf[4]});

                    data_valid   <= 1'b1;
                    interval_cnt <= '0;
                    state        <= S_WAIT_INTERVAL;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    i2c_master #(
        .CLK_FREQ_HZ (CLK_FREQ_HZ),
        .I2C_FREQ_HZ  (I2C_FREQ_HZ)
    ) u_i2c_master (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (i2c_start),
        .rw         (i2c_rw),
        .slave_addr (i2c_slave),
        .reg_addr   (i2c_reg),
        .wr_data    (i2c_wdata),
        .read_len   (i2c_rlen),
        .rd_data    (i2c_rdata),
        .rd_valid   (i2c_rd_valid),
        .busy       (i2c_busy),
        .done       (i2c_done),
        .ack_error  (i2c_ack_error),
        .scl        (scl),
        .sda        (sda)
    );

endmodule
