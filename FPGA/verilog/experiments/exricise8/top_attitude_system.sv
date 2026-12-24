// top_attitude_system.sv
// 2つのI2Cセンサ(MPU-6050 + QMC5883L)を用いて
// 機体の姿勢(roll/pitch)と方位(yaw)を算出するトップモジュール
//
// 構成:
//   - imu_mag_reader : 2センサのI2C初期化・周期読取り
//   - attitude_calc  : 生データから姿勢/方位を算出
//
// 接続例:
//   clk    : FPGAシステムクロック
//   rst_n  : アクティブLowリセット
//   scl/sda: I2Cバス (外部プルアップ抵抗が必要)
module top_attitude_system #(
    parameter int unsigned CLK_FREQ_HZ    = 50_000_000,
    parameter int unsigned I2C_FREQ_HZ     = 100_000,
    parameter logic [6:0]  IMU_ADDR        = 7'h68, // MPU-6050
    parameter logic [6:0]  MAG_ADDR        = 7'h0D, // QMC5883L
    parameter int unsigned SAMPLE_INTERVAL = 500_000 // センサ読取り間隔(クロック数)
) (
    input  logic        clk,
    input  logic        rst_n,

    // I2C bus (2センサ共有)
    output logic        scl,
    inout  tri   logic  sda,

    // 姿勢・方位出力 (0.01度単位)
    output logic signed [15:0] roll_cd,    // ロール角
    output logic signed [15:0] pitch_cd,   // ピッチ角
    output logic signed [15:0] yaw_cd,     // ヨー角/磁気方位
    output logic               attitude_valid,

    // デバッグ出力
    output logic signed [15:0] accel_x,
    output logic signed [15:0] accel_y,
    output logic signed [15:0] accel_z,
    output logic signed [15:0] gyro_x,
    output logic signed [15:0] gyro_y,
    output logic signed [15:0] gyro_z,
    output logic signed [15:0] mag_x,
    output logic signed [15:0] mag_y,
    output logic signed [15:0] mag_z,
    output logic               sensor_data_valid,
    output logic               i2c_busy,
    output logic               i2c_error
);

    imu_mag_reader #(
        .CLK_FREQ_HZ    (CLK_FREQ_HZ),
        .I2C_FREQ_HZ     (I2C_FREQ_HZ),
        .IMU_ADDR        (IMU_ADDR),
        .MAG_ADDR        (MAG_ADDR),
        .SAMPLE_INTERVAL (SAMPLE_INTERVAL)
    ) u_imu_mag_reader (
        .clk        (clk),
        .rst_n      (rst_n),
        .accel_x    (accel_x),
        .accel_y    (accel_y),
        .accel_z    (accel_z),
        .gyro_x     (gyro_x),
        .gyro_y     (gyro_y),
        .gyro_z     (gyro_z),
        .mag_x      (mag_x),
        .mag_y      (mag_y),
        .mag_z      (mag_z),
        .data_valid (sensor_data_valid),
        .busy       (i2c_busy),
        .i2c_error  (i2c_error),
        .scl        (scl),
        .sda        (sda)
    );

    attitude_calc u_attitude_calc (
        .clk            (clk),
        .rst_n          (rst_n),
        .accel_x        (accel_x),
        .accel_y        (accel_y),
        .accel_z        (accel_z),
        .mag_x          (mag_x),
        .mag_y          (mag_y),
        .mag_z          (mag_z),
        .data_valid     (sensor_data_valid),
        .roll_cd        (roll_cd),
        .pitch_cd       (pitch_cd),
        .yaw_cd         (yaw_cd),
        .attitude_valid (attitude_valid),
        .busy           ()
    );

endmodule
