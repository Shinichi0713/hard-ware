// -----------------------------------------------------------------------------
// baro_altitude_top.sv
// Top-level example: read BMP280 barometric pressure over SPI and estimate
// altitude with a 2-state EKF.
//
// Data path:
//   BMP280 (SPI) -> raw pressure -> pressure conversion -> altitude_ekf -> alt/vel
//
// Notes:
// - The BMP280 raw pressure must be compensated using factory calibration
//   constants (dig_T*, dig_P*) to produce pressure in Pa. This example uses a
//   simplified linear scaling placeholder; replace `pressure_compensate` with
//   the full Bosch compensation formula for real measurements.
// - pressure_q is Q20.12 (Pa * 4096).
// - alt_q / vel_q are Q20.12 (m * 4096, m/s * 4096).
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

module baro_altitude_top #(
    parameter int unsigned CLK_HZ      = 50_000_000,
    parameter int unsigned SAMPLE_HZ   = 100,
    parameter int unsigned SPI_CLK_DIV = 16
) (
    input  logic        clk,
    input  logic        rst_n,

    // BMP280 SPI interface
    output logic        spi_cs_n,
    output logic        spi_sclk,
    output logic        spi_mosi,
    input  logic        spi_miso,

    // Estimated outputs (Q20.12)
    output logic signed [31:0] alt_q,
    output logic signed [31:0] vel_q,
    output logic               est_valid
);

    // -------------------------------------------------------------------------
    // Sample tick generator
    // -------------------------------------------------------------------------
    localparam int unsigned SAMPLE_DIV = CLK_HZ / SAMPLE_HZ;
    logic [$clog2(SAMPLE_DIV)-1:0] sample_cnt;
    logic sample_tick;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sample_cnt  <= '0;
            sample_tick <= 1'b0;
        end else begin
            sample_tick <= 1'b0;
            if (sample_cnt == SAMPLE_DIV - 1) begin
                sample_cnt  <= '0;
                sample_tick <= 1'b1;
            end else begin
                sample_cnt <= sample_cnt + 1'b1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // SPI pressure reader
    // -------------------------------------------------------------------------
    logic        spi_start;
    logic        spi_busy;
    logic [19:0] pressure_raw;
    logic        pressure_raw_valid;

    assign spi_start = sample_tick && !spi_busy;

    bmp280_spi_reader #(
        .CLK_DIV(SPI_CLK_DIV)
    ) u_baro_spi (
        .clk          (clk),
        .rst_n        (rst_n),
        .start        (spi_start),
        .busy         (spi_busy),
        .spi_cs_n     (spi_cs_n),
        .spi_sclk     (spi_sclk),
        .spi_mosi     (spi_mosi),
        .spi_miso     (spi_miso),
        .pressure_raw (pressure_raw),
        .data_valid   (pressure_raw_valid)
    );

    // -------------------------------------------------------------------------
    // Raw pressure -> Pa (Q20.12) conversion placeholder
    //
    // Replace this with Bosch BMP280 compensation using calibration registers.
    // Placeholder: assume a pre-compensated/scaled value mapped around 101325 Pa.
    // For a real design, feed the compensated integer Pa value as:
    //   pressure_q = $signed({compensated_pa, 12'b0});
    // -------------------------------------------------------------------------
    logic signed [31:0] pressure_q;
    logic               pressure_valid;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pressure_q     <= 32'sd0;
            pressure_valid <= 1'b0;
        end else begin
            pressure_valid <= 1'b0;
            if (pressure_raw_valid) begin
                // Placeholder scaling: map 20-bit raw to an approximate Pa value.
                // Real BMP280 compensation must be used for meaningful results.
                // Example: pressure_pa ~= 70000 + pressure_raw/16 (demo only)
                pressure_q     <= $signed((32'sd70000 <<< 12) + ({12'd0, pressure_raw} <<< 8));
                pressure_valid <= 1'b1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // EKF altitude estimator
    // -------------------------------------------------------------------------
    altitude_ekf #(
        .P0_Q    (32'sd414986240), // 101325 * 4096
        .C1_Q28  (32'sd31797),     // 0.000118558 * 2^28
        .DT_Q    (32'sd41),        // 0.01 s * 4096 (100 Hz)
        .Q_NOISE (32'sd4),         // process noise tuning parameter
        .R_NOISE (32'sd40960),     // measurement noise tuning parameter
        .P_INIT  (32'sd4096000)
    ) u_ekf (
        .clk        (clk),
        .rst_n      (rst_n),
        .meas_valid (pressure_valid),
        .pressure_q (pressure_q),
        .alt_q      (alt_q),
        .vel_q      (vel_q),
        .out_valid  (est_valid)
    );

endmodule
