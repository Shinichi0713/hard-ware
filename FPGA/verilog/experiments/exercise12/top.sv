// top.sv
// I2Cセンサ読取り値に基づいて同期モータを制御するトップモジュール
module top #(
    parameter int unsigned CLK_FREQ_HZ    = 50_000_000,
    parameter int unsigned I2C_FREQ_HZ     = 100_000,
    parameter logic [6:0]  SENSOR_ADDR     = 7'h48,
    parameter logic [7:0]  SENSOR_REG      = 8'h00,
    parameter int unsigned READ_BYTES      = 2,
    parameter int unsigned SAMPLE_INTERVAL = 50_000
) (
    input  logic clk,
    input  logic rst_n,
    input  logic motor_en,

    // I2Cセンサ接続
    output logic scl,
    inout  tri   logic sda,

    // 同期モータ(3相)ゲート駆動信号
    output logic u_h,
    output logic u_l,
    output logic v_h,
    output logic v_l,
    output logic w_h,
    output logic w_l,

    // デバッグ/モニタ出力
    output logic [15:0] sensor_value,
    output logic        sensor_valid,
    output logic        i2c_busy,
    output logic        i2c_error,
    output logic [2:0]  motor_step
);

    logic [31:0] step_period_unused;

    sensor_reader #(
        .CLK_FREQ_HZ    (CLK_FREQ_HZ),
        .I2C_FREQ_HZ     (I2C_FREQ_HZ),
        .SENSOR_ADDR     (SENSOR_ADDR),
        .SENSOR_REG      (SENSOR_REG),
        .READ_BYTES      (READ_BYTES),
        .SAMPLE_INTERVAL (SAMPLE_INTERVAL)
    ) u_sensor_reader (
        .clk          (clk),
        .rst_n        (rst_n),
        .sensor_value (sensor_value),
        .sensor_valid (sensor_valid),
        .i2c_busy     (i2c_busy),
        .i2c_error    (i2c_error),
        .scl          (scl),
        .sda          (sda)
    );

    sync_motor_ctrl #(
        .CLK_FREQ_HZ (CLK_FREQ_HZ),
        .MIN_PERIOD  (25_000),
        .MAX_PERIOD  (500_000),
        .DEAD_TIME   (100)
    ) u_sync_motor_ctrl (
        .clk          (clk),
        .rst_n        (rst_n),
        .enable       (motor_en),
        .sensor_value (sensor_value),
        .u_h          (u_h),
        .u_l          (u_l),
        .v_h          (v_h),
        .v_l          (v_l),
        .w_h          (w_h),
        .w_l          (w_l),
        .step_index   (motor_step),
        .step_period  (step_period_unused)
    );

endmodule
